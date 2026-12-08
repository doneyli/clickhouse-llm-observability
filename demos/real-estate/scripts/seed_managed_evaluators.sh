#!/usr/bin/env bash
# Provision Langfuse-managed LLM-as-a-Judge evaluators for the demo's project
# (default 'real-estate', override via LANGFUSE_PROJECT_NAME) so they run
# AUTOMATICALLY on live traffic (visible under Evaluators).
#
# These are Langfuse-native evaluators (not the client-side judges the demo also
# ships): the Langfuse worker runs them using the Anthropic LLM connection and
# writes scores back, with no evaluator code in our app.
#
# BOTH modes provision the judges automatically — there is no manual UI step in
# either. They differ in mechanism, and in two consequences worth knowing:
#
#   self-hosted (localhost)          [implemented below]
#     The stable REST API does not expose `job_configurations`, so — like this
#     repo's other evaluator seeders — we INSERT into the Langfuse Postgres
#     directly (also needs a `default_llm_models` row). Observation-level
#     (`target_object='event'`) on the turn's ROOT span, same shape as the Cloud
#     rules. Scores NEW traffic only.
#
#     The trace-level rules this path used to write (`re-managed-*`) are
#     DEPRECATED in Langfuse v4. They are never deleted: while one is still
#     ACTIVE the observation-level successors are written INACTIVE (so the two
#     never double-score a turn), and the switch is an explicit step:
#       --cutover   successors ACTIVE, legacy trace rules INACTIVE
#       --rollback  successors INACTIVE, legacy trace rules ACTIVE
#     A project with no active legacy rule gets ACTIVE successors directly.
#
#   remote / Langfuse Cloud          [delegated to seed_managed_evaluators_cloud.py]
#     No DB access, so it all happens over HTTP against the STABLE evaluator API
#     (`/api/public/v2/evaluators` + `/api/public/v2/evaluation-rules`).
#     Observation-level. Scores NEW traffic only — a trace ingested before the
#     rules existed gets nothing, so backfill it from the UI:
#     Traces -> select -> Actions -> Evaluate.
#
#     This used to POST to `/api/public/unstable/evaluation-rules`. Those
#     endpoints were REMOVED from Langfuse Cloud on 2026-09-04 and now 404, and
#     because this script degrades to "warn + print a UI recipe + exit 0", a
#     fresh project came out of run_demo.sh with NO judges while the run still
#     looked green. The port to v2 is not a rename — the request bodies,
#     idempotency model and rule->evaluator linkage all changed. The Python
#     module's docstring is the record of what changed and why.
#
# Self-hosted is idempotent by `ON CONFLICT (id) DO UPDATE`. The Cloud path goes
# further and RECONCILES: a rule whose filter has drifted is PATCHed back rather
# than skipped, because a silently-unmatched rule is exactly how the
# conversation-level judge stopped scoring for 20 days unnoticed.
#
# Usage:  ./scripts/seed_managed_evaluators.sh [--cutover|--rollback]   (self-hosted)
#         (Cloud flags pass straight through, e.g. --dry-run, --no-reconcile)
set -euo pipefail
cd "$(dirname "$0")/.."
[ -f .env ] && set -a && source .env && set +a

PG_CONTAINER="${LANGFUSE_POSTGRES_CONTAINER:-langfuse-postgres}"
REDIS_CONTAINER="${LANGFUSE_REDIS_CONTAINER:-langfuse-redis}"
EVAL_MODEL="${MANAGED_EVAL_MODEL:-claude-sonnet-4-6}"

green(){ printf '  \033[0;32m✓\033[0m %s\n' "$1"; }
warn(){  printf '  \033[1;33m⚠\033[0m %s\n' "$1"; }

EXPECTED_PROJECT="${LANGFUSE_PROJECT_NAME:-real-estate}"

# ---- Langfuse Cloud / remote host: no direct DB access ----------------------
# There is no DB to write, so the whole remote path lives in Python, where the
# three judge definitions and their JSON request bodies are readable and the
# prompt text does not need three levels of shell escaping. Exit code is passed
# through: non-zero only for the project guard (refusing to write to the wrong
# project); an API failure still exits 0 after printing a UI fallback, so
# run_demo.sh keeps flowing.
case "${LANGFUSE_HOST:-http://localhost:3001}" in
  http://localhost*|https://localhost*|http://127.0.0.1*|https://127.0.0.1*)
    ;;  # self-hosted: fall through to DB seeding
  *)
    echo "Remote Langfuse host detected (${LANGFUSE_HOST}) — seeding over the v2 evaluator API."
    PY_BIN="./.venv/bin/python"
    [ -x "$PY_BIN" ] || PY_BIN="$(command -v python3 || true)"
    if [ -z "$PY_BIN" ]; then
      echo "No Python found (tried ./.venv/bin/python and python3)." >&2
      exit 1
    fi
    exec "$PY_BIN" scripts/seed_managed_evaluators_cloud.py "$@"
    ;;
esac

MODE="${1:-}"
case "$MODE" in
  ""|--cutover|--rollback) ;;
  *) echo "Unknown option '${MODE}' (self-hosted accepts --cutover or --rollback)." >&2; exit 2 ;;
esac

docker ps --format '{{.Names}}' | grep -q "^${PG_CONTAINER}$" \
  || { echo "Postgres container ${PG_CONTAINER} not running."; exit 1; }

q(){ docker exec -i "$PG_CONTAINER" sh -c 'psql -v ON_ERROR_STOP=1 -q -t -A -U "$POSTGRES_USER" -d "$POSTGRES_DB"'; }
# Escape single quotes for safe interpolation into SQL string literals.
sql_esc(){ printf "%s" "$1" | sed "s/'/''/g"; }

PK_ESC=$(sql_esc "${LANGFUSE_PUBLIC_KEY}")
PROJECT_ID=$(echo "SELECT project_id FROM api_keys WHERE public_key='${PK_ESC}' LIMIT 1;" | q)
[ -n "$PROJECT_ID" ] || { echo "Could not resolve project for the configured public key."; exit 1; }

# Key-isolation guard (mirrors config.verify_project): refuse to write to any
# project other than the expected one so a stale/wrong shell key can't pollute another.
PID_ESC=$(sql_esc "${PROJECT_ID}")
PROJECT_NAME=$(echo "SELECT name FROM projects WHERE id='${PID_ESC}' LIMIT 1;" | q)
if [ "$PROJECT_NAME" != "$EXPECTED_PROJECT" ]; then
  echo "Refusing: keys resolve to project '${PROJECT_NAME:-?}' (id ${PROJECT_ID}), expected '${EXPECTED_PROJECT}'."
  exit 1
fi
green "Project: ${PROJECT_ID} (${PROJECT_NAME})"

echo ""
echo "Provisioning managed LLM-as-a-Judge evaluators (model: ${EVAL_MODEL})…"

# 1) Default evaluation model — powered by the Anthropic LLM connection.
LLM_KEY_ID=$(echo "SELECT id FROM llm_api_keys WHERE project_id='${PROJECT_ID}' AND adapter='anthropic' LIMIT 1;" | q)
if [ -z "$LLM_KEY_ID" ]; then
  warn "No Anthropic LLM connection on this project — add one in Settings > LLM Connections, then re-run."
  exit 1
fi
EVAL_MODEL_ESC=$(sql_esc "${EVAL_MODEL}")
LLM_KEY_ID_ESC=$(sql_esc "${LLM_KEY_ID}")
echo "INSERT INTO default_llm_models (id, project_id, llm_api_key_id, provider, adapter, model, model_params, created_at, updated_at)
      SELECT 'default-eval-${PID_ESC}', '${PID_ESC}', '${LLM_KEY_ID_ESC}', provider, adapter, '${EVAL_MODEL_ESC}', '{}'::jsonb, now(), now()
      FROM llm_api_keys WHERE id='${LLM_KEY_ID_ESC}'
      ON CONFLICT (project_id) DO UPDATE SET llm_api_key_id=EXCLUDED.llm_api_key_id, model=EXCLUDED.model, updated_at=now();" | q > /dev/null
green "Default evaluation model set (${EVAL_MODEL})"

# 2) Observation-level judges on the turn's ROOT span.
#
# This replaces two trace-level rules (`target_object='trace'`, ids
# `re-managed-helpfulness` / `re-managed-relevance`) that read trace input/output.
# Trace-target evaluators are deprecated in Langfuse v4; the successor targets
# the observation that already carries the same values: the root span
# `handle-concierge-chat-message`, whose input/output agent/concierge.py sets
# with `root.update()` (v4 derives the trace's input/output from it).
#
# Do NOT "fix" a quiet judge by re-adding `set_current_trace_io()`. It exists
# only to feed legacy trace-target rules, and these successors do not need it.
#
# Filters, all evaluated on the observation itself:
#   type = SPAN, name = handle-concierge-chat-message  -> only the root span,
#                                                        one score per turn
#   tags any of [real-estate]                          -> live turns only. The
#     tag comes from `propagate_attributes`, which concierge.py skips inside an
#     experiment, so experiment items (scored by their own rule) never match.
# The legacy rule's filter was the tag alone; the type and name filters keep the
# score count at one per turn instead of one per tagged child observation.
#
# Mapping: query = input.query (the question; the root input is
# {"query": ..., "history": [...]}), generation = output (the answer). Same
# mapping as the Cloud rules in seed_managed_evaluators_cloud.py.
OBS_NAME="handle-concierge-chat-message"
OBS_MAP='[{"templateVariable":"query","langfuseObject":"event","selectedColumnId":"input","jsonSelector":"query"},{"templateVariable":"generation","langfuseObject":"event","selectedColumnId":"output"}]'
OBS_FILTER='[{"type":"stringOptions","value":["SPAN"],"column":"type","operator":"any of"},{"type":"stringOptions","value":["'"${OBS_NAME}"'"],"column":"name","operator":"any of"},{"type":"arrayOptions","value":["real-estate"],"column":"tags","operator":"any of"}]'
LEGACY_IDS="'re-managed-helpfulness','re-managed-relevance'"

if [ "$MODE" = "--cutover" ]; then
  echo "UPDATE job_configurations SET status='INACTIVE', updated_at=now()
        WHERE project_id='${PID_ESC}' AND id IN (${LEGACY_IDS}) AND target_object='trace';" | q > /dev/null
  green "Legacy trace-level rules set INACTIVE (kept for rollback)"
elif [ "$MODE" = "--rollback" ]; then
  echo "UPDATE job_configurations SET status='ACTIVE', updated_at=now()
        WHERE project_id='${PID_ESC}' AND id IN (${LEGACY_IDS}) AND target_object='trace';" | q > /dev/null
  green "Legacy trace-level rules set ACTIVE again"
fi

ACTIVE_LEGACY=$(echo "SELECT count(*) FROM job_configurations
                      WHERE project_id='${PID_ESC}' AND id IN (${LEGACY_IDS})
                        AND target_object='trace' AND status='ACTIVE';" | q)
if [ "${ACTIVE_LEGACY:-0}" -gt 0 ]; then
  SUCCESSOR_STATUS="INACTIVE"
else
  SUCCESSOR_STATUS="ACTIVE"
fi

seed_judge(){
  local cfg="$1" template="$2" score="$3"
  local tid
  tid=$(echo "SELECT id FROM eval_templates WHERE project_id IS NULL AND name='${template}' AND type='LLM_AS_JUDGE' AND coalesce(partner,'')='' ORDER BY version DESC LIMIT 1;" | q)
  if [ -z "$tid" ]; then warn "template '${template}' not found — skipped"; return; fi
  echo "INSERT INTO job_configurations (id, project_id, job_type, eval_template_id, score_name, filter, target_object, variable_mapping, sampling, delay, status, time_scope, created_at, updated_at)
        VALUES ('${cfg}', '${PROJECT_ID}', 'EVAL', '${tid}', '${score}', '${OBS_FILTER}'::jsonb, 'event', '${OBS_MAP}'::jsonb, 1.0, 0, '${SUCCESSOR_STATUS}', ARRAY['NEW'], now(), now())
        ON CONFLICT (id) DO UPDATE SET eval_template_id=EXCLUDED.eval_template_id, filter=EXCLUDED.filter, target_object=EXCLUDED.target_object, variable_mapping=EXCLUDED.variable_mapping, status=EXCLUDED.status, blocked_at=NULL, block_reason=NULL, block_message=NULL, time_scope=EXCLUDED.time_scope, updated_at=now();" | q > /dev/null
  green "${score} (managed, observation-level, ${SUCCESSOR_STATUS})"
}

# Both score 1 = good, consistent with the code + custom scores. We intentionally
# do NOT seed the built-in "Hallucination" template here: it scores 1 = BAD
# (inverted), which is confusing next to everything else — the custom
# 'groundedness' judge (1 = good) covers that concern in the consistent direction.
seed_judge "re-obs-helpfulness"   "Helpfulness"   "Helpfulness"
seed_judge "re-obs-relevance"     "Relevance"     "Relevance"

# 3) Clear the worker's "no evaluators" cache so it picks up traffic now.
if docker ps --format '{{.Names}}' | grep -q "^${REDIS_CONTAINER}$"; then
  docker exec "$REDIS_CONTAINER" redis-cli del \
    "langfuse:eval:no-event-and-experiment-job-configs:${PROJECT_ID}" \
    "langfuse:eval:no-trace-and-dataset-job-configs:${PROJECT_ID}" > /dev/null 2>&1 || true
  green "Cleared evaluator config cache"
fi

echo ""
if [ "$SUCCESSOR_STATUS" = "ACTIVE" ]; then
  green "Managed evaluators active. View: ${LANGFUSE_HOST:-http://localhost:3001}/project/${PROJECT_ID}/evals"
  echo "  They score NEW root spans of turns tagged 'real-estate' automatically."
else
  warn "Observation-level successors written INACTIVE: ${ACTIVE_LEGACY} legacy trace-level rule(s) still ACTIVE."
  echo "  Validate on new traffic, then switch:  ./scripts/seed_managed_evaluators.sh --cutover"
  echo "  View: ${LANGFUSE_HOST:-http://localhost:3001}/project/${PROJECT_ID}/evals"
fi
