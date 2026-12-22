# LLM Observability Demo with ClickHouse

> **Deploying?** Follow [AGENTS.md](AGENTS.md) — the non-interactive deploy runbook
> with verification steps. If the user says "deploy this demo", use that file.

## Project Skills

Lifecycle tasks have project skills in `.agents/skills/` (auto-discovered via
`.claude/skills/` symlinks) — prefer them over improvising:

- **deploy-demo** — deploy + verify the full stack (wraps AGENTS.md)
- **run-demo** — present/rehearse a demo: pre-flight, fresh traces, act-by-act guidance
- **troubleshoot** — triage order and recovery ladder for a broken stack
- **langfuse** — query Langfuse data via CLI, access Langfuse docs
- **new-demo** — start a demo or bring one up to the standard: scaffold, spec, build, check, register

**Adding or changing a demo:** follow [demos/CONTRIBUTING.md](demos/CONTRIBUTING.md).

For presenter-facing material, see [docs/SA_FIELD_GUIDE.md](docs/SA_FIELD_GUIDE.md)
(demo selection, talk track, objections) and [docs/USE_CASES.md](docs/USE_CASES.md)
(11 use cases with 2-minute demo paths). [docs/README.md](docs/README.md) indexes all
docs by persona.

## Architecture

LLM apps (Text-to-SQL, Vector RAG, LibreChat) instrument with the Langfuse SDK. Langfuse stores traces in ClickHouse (OLAP backend). The demo supports two deployment modes:

- **self-hosted** (default): Full Docker stack (~12 containers including Langfuse, PostgreSQL, Redis, MinIO, ClickHouse)
- **cloud**: Langfuse Cloud + only ~5 local containers (set `DEPLOY_MODE=cloud` in `.env`)

## Launching a Demo

"Launch demo X" means one step: run `scripts/launch-demo.sh X` and give the user the URL it prints.
The script starts the demo's portal, or reports that it is already running. Do not install, seed,
pre-flight, send test turns or read traces unless the script fails or the user asks. If the script
reports a problem (port taken, not installed), relay it as printed. `scripts/launch-demo.sh --list`
shows every portal demo with its port and status. The folder a demo runs from is set per machine in
`.claude/demo-homes` (gitignored, `name=folder`); without a line there it is `demos/<name>`. If
this checkout's branch has no copy of the script, run main's:
`git show origin/main:scripts/launch-demo.sh | bash -s -- X`.

## Key Commands

```bash
./scripts/launch-demo.sh bank           # Start a demo's portal (or report it running); --list for all
./setup.sh                              # Idempotent setup (also provisions Langfuse LLM connection + 5 LibreChat agents)
ANTHROPIC_API_KEY=sk-... ./setup.sh     # Non-interactive (CI / coding agents)
./setup.sh --seed                       # Setup + seed demo traces
./setup.sh --status                     # Service status + demo readiness checklist
./setup.sh --cleanup                    # Stop containers (preserves data)
./scripts/seed-demo-data.sh             # Populate sample traces
./scripts/seed-demo-data.sh --quick     # Skip test scenarios
./scripts/seed-demo-data.sh --datasets  # Also seed evaluation datasets
./scripts/reset.sh                      # Full destructive reset
./scripts/validate-langfuse.sh          # Validate Langfuse integration
./scripts/seed-code-evaluators.sh       # Provision code evaluators (deterministic TS evals; see docs/CODE_EVALUATORS.md)
./scripts/seed-llm-judge-evaluators.sh  # Provision observation-level LLM-as-a-Judge evaluators (upgrades legacy ones)
./scripts/seed-agentic-rag-evaluators.sh # Independent managed judges for agentic-rag (faithfulness/context-relevance/answer-relevance) — complements the in-graph self-grades
python scripts/seed-app-prompts.py      # Prompt management (Deploy node): seed text-to-sql + vector-rag prompts to Langfuse
# Prompt CI quality gate (Deploy node, real-estate demo) — .github/workflows/langfuse-prompt-ci.yml
cd demos/real-estate && ./.venv/bin/python scripts/prompt_gate.py --prompt-label first-draft   # exits 1: gate blocks a bad prompt
./scripts/seed-librechat-agents.sh      # Create LibreChat agents with MCP tools
./scripts/langfuse-cli.sh api observations list  # Langfuse CLI (npm i -g @langfuse/cli); `api` is required, and span data is read via `observations` — `traces list` is removed in v4
python scripts/new-demo.py <name> --profile standalone  # Scaffold a demo from demos/_template (also container, workshop)
python scripts/check-demo-structure.py  # Demo standard checker (DS-* rules); --demo NAME, --strict, --format github
python scripts/gen-demo-index.py        # Regenerate the demo index in demos/README.md + each README's demo card; --check in CI
```

## Dataset & Import Scripts

```bash
# Seed evaluation datasets (coding quality + security)
python scripts/seed-datasets.py                    # Create all datasets
python scripts/seed-datasets.py --dataset quality  # Only quality dataset
python scripts/seed-datasets.py --dry-run          # Preview without creating

# Import traces from an external Langfuse instance
SOURCE_LANGFUSE_PUBLIC_KEY=<pk> SOURCE_LANGFUSE_SECRET_KEY=<sk> \
  python scripts/import-external-traces.py --limit 30 --scrub --add-tag claude-code-demo
```

## Running the Dashboard

```bash
docker compose --profile langfuse --profile dashboard up -d   # Start with dashboard
# Open http://localhost:8005
```

## Running Demo Apps

```bash
docker compose run --rm text-to-sql python main.py              # 3 demo queries
docker compose run --rm text-to-sql python main.py --interactive # Interactive mode
docker compose run --rm vector-rag python main.py               # 3 RAG queries
./demos/litellm-gateway/run_demo.sh                             # Gateway call + trace verification
docker compose --profile tools run --rm test-scenarios           # 40 test scenarios
```

## Code Conventions

- **Langfuse SDK**: **v4** (`langfuse>=4.7,<5.0`; `demos/real-estate` floors at `>=4.13.1` for multi-modal dataset items + `api.experiments.*`) — `start_as_current_observation(as_type=...)`, `propagate_attributes(...)`, `dataset.run_experiment(...)`. Put overall input/output on the **root observation** (`root.update(input=…, output=…)`): v4 is observations-first and derives a trace's input/output from it. Do **not** add `set_current_trace_io()` — it is deprecated and exists only for legacy *trace*-target LLM-as-a-judge rules. See `demos/text-to-sql/langfuse_config.py` for setup and [docs/LANGFUSE_V4_MIGRATION_SPEC.md](docs/LANGFUSE_V4_MIGRATION_SPEC.md) for the migration record. The self-hosted server stays on **v3** (`langfuse/langfuse:3.221.1`); the v4 SDK supports it (minimum server 3.63.0). Read-API caveat, measured against 3.221.1 — the boundary is **per-endpoint**, not "v2 vs v3": `GET /api/public/v2/observations`, `/v2/metrics`, `/experiments` and `/experiment-items` all **404** on a v3 server (so self-hosted code must use `api.legacy.observations_v1` / `api.legacy.metrics_v1` and the `datasets/{name}/runs` reads), while `/v3/scores`, `/v2/datasets` and `/otel/v1/traces` all work on v3. Cloud code has no such limit and must not use the deprecated endpoints — they are removed 2026-11-16; see §15 of [docs/LANGFUSE_V4_MIGRATION_SPEC.md](docs/LANGFUSE_V4_MIGRATION_SPEC.md) for what is migrated vs. blocked, and `demos/real-estate/agent/config.py` for the v4 read helpers.
- **Langfuse keys**: never rely on shell-exported `LANGFUSE_*`. `docker-compose.yaml` resolves `${LANGFUSE_PUBLIC_KEY:-}`, and **shell exports outrank `.env`** — a key for another project silently sends traces there while your queries read a different one, producing false 404s. Before running or verifying demos: `unset LANGFUSE_PUBLIC_KEY LANGFUSE_SECRET_KEY LANGFUSE_HOST LANGFUSE_BASE_URL`, and confirm which project a key maps to (`GET /api/public/projects`) before trusting a 404.
- **Docker profiles**: `langfuse` (Langfuse stack), `demo` (app demos + LiteLLM gateway), `tools` (test-scenarios), `dashboard` (LLM Observatory)
- **Environment**: `.env` file sourced by setup.sh. Never commit `.env`. Template is `.env.example`.
- **LANGFUSE_INTERNAL_URL**: Docker-internal Langfuse URL. Unset in self-hosted (falls back to `http://langfuse-web:3000`), set to cloud URL in cloud mode.
- **Scripts**: All scripts `cd` to project root and `source .env`. Check `DEPLOY_MODE` before assuming local services.

## Service URLs (self-hosted defaults)

| Service | URL |
|---------|-----|
| LibreChat | http://localhost:3080 |
| Langfuse | http://localhost:3001 (demo@example.com / demodemo1!) |
| Text-to-SQL API | http://localhost:8002 |
| Vector RAG API | http://localhost:8003 |
| LiteLLM Gateway | http://localhost:4000 |
| LLM Observatory | http://localhost:8005 |

## Project Layout

```
setup.sh                    # Idempotent setup script
docker-compose.yaml         # Service orchestration (profiles: langfuse, demo, tools)
.env.example                # Environment template (DEPLOY_MODE, keys, ports)
demos/                      # One folder per demo; demos/README.md is the generated index, demos/CONTRIBUTING.md the standard
librechat/                  # LibreChat customizations (Dockerfile.api, entrypoint.sh, nginx.conf)
test-scenarios/             # 40 synthetic traces for evaluation testing
evaluators/                 # Langfuse code evaluators (TypeScript, seeded into Langfuse by setup)
dashboard/                  # LLM Observatory analytics dashboard (FastAPI + Alpine.js)
mcp-clickhouse/             # ClickHouse MCP Server
scripts/                    # Utility scripts (seed, reset, validate, CLI, import, datasets)
docs/                       # Documentation (see docs/README.md for the persona-based index)
.github/workflows/          # Prompt CI: eval a changed prompt version, block the deploy on a regression
.agents/skills/             # Project skills (deploy-demo, run-demo, troubleshoot, langfuse, new-demo)
.claude/settings.json       # Shared Claude Code permissions for this repo's common commands
```

<!-- agent-autonomy:begin project v1 -->
## Agent workflow (this repo)
- Default branch: `main`. Setup in a fresh worktree: `python -m pip install pyyaml` (use `python3` if `python` is not on PATH), and for each demo you change, its `commands.install` from `demos/<name>/demo.yaml`, run in the demo's folder (env files come from the main checkout).
- Tests to run before opening a PR: `python -m unittest discover -s scripts/tests && python scripts/check-demo-structure.py && python scripts/gen-demo-index.py --check`, then for each demo you changed its `commands.test` from `demo.yaml`, run in the demo's folder, and `bash -n` on each shell script you changed; none of these need the stack.
- Shared stack: the Docker stack that `./setup.sh` and `docker compose ... up` start (about a dozen containers with fixed names and ports, no compose project name) belongs to the main checkout. From a worktree use only `./setup.sh --status` (read-only), not `docker compose run`; never `up`, `down` or `restart` it.
- After a merge: nothing deploys. A push to `main` runs the `Demo integrity` workflow (`.github/workflows/demo-integrity.yml`); the prompt CI workflows (`langfuse-prompt-ci.yml` and the `*-prompt-gate.yml` files) run only on a Langfuse prompt change or a manual dispatch.
<!-- agent-autonomy:end project v1 -->
