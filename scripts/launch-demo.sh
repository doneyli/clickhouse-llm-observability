#!/usr/bin/env bash
# Launch a demo's presenter portal, or report that it is already running.
# One deterministic step: nothing is installed, seeded or verified.
#
#   scripts/launch-demo.sh <demo>    a name or alias from PORTALS below, e.g. bank, insurance, real-estate
#   scripts/launch-demo.sh --list    every portal demo with its port, folder and status
#
# Folder a demo runs from: the line `<name>=<folder>` in .claude/demo-homes (gitignored, one per
# machine; a relative folder is relative to the repo root), else demos/<name> in the main checkout.
# That folder must already hold the demo's .env and its .venv or node_modules.
#
# Exit 0: the portal is up (started now or already running). 1: not started, reason printed. 2: usage.
set -uo pipefail

# name | aliases | port to wait for | launch command, run from the demo folder | detach (the command
# backgrounds its own services and returns) or fg (it blocks, so it is started detached) | .env
# variable that overrides the port, if any | what to show: empty = http://localhost:<port>, langfuse =
# the demo's Langfuse project (a demo without a portal) | one line printed after it is up, if any
PORTALS='
bank-assistant|bank|8090|./scripts/run_portal.sh|detach||||
insurance-claims|insurance claims|8095|./scripts/run_services.sh|detach||||
real-estate|realestate property|8080|./run_portal.sh|fg||||
analytics-agentic-speed|analytics scenario-explorer|8099|./run_ui.sh|fg||||
marketing-agent-debugging|marketing|8097|.venv/bin/python webapp/server.py|fg||||
multi-agent-handoff|handoff a2a|9310|./scripts/run_services.sh|detach||langfuse|A2A agents up (billing :9310, tech-support :9311). Hero turn: .venv/bin/python scripts/run_scenario.py hero-outage-credit --topology a2a|
bank-assistant-workshop|workshop bank-workshop|8090|.venv/bin/python workshop.py serve|fg|WORKSHOP_PORT|||
langfuse-enterprise-operations|enterprise operations ops|8091|./scripts/run-portal.sh|fg||||
langfuse-rls|rls|3000|npm run dev|fg||||
'

# Run from a file or from stdin (git show origin/main:scripts/launch-demo.sh | bash -s -- bank).
src="${BASH_SOURCE[0]:-}"
if [ -n "$src" ] && [ -f "$src" ]; then start_dir="$(cd "$(dirname "$src")" && pwd)"; else start_dir="$PWD"; fi
common="$(git -C "$start_dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" \
  || { echo "✗ run this inside the clickhouse-llm-observability repository"; exit 2; }
REPO="$(dirname "$common")"   # the main checkout, also when this copy sits in a worktree
LOG_DIR="$REPO/.claude/demo-logs"

lookup() {  # $1 = name or alias; sets NAME ALIASES PORT CMD MODE PORT_VAR SHOW HINT
  local n a p c m v s h
  while IFS='|' read -r n a p c m v s h _; do
    [ -z "$n" ] && continue
    if [ "$1" = "$n" ] || [[ " $a " == *" $1 "* ]]; then
      NAME=$n ALIASES=$a PORT=$p CMD=$c MODE=$m PORT_VAR=$v SHOW=$s HINT=$h
      return 0
    fi
  done <<< "$PORTALS"
  return 1
}

env_value() {  # $1 = folder, $2 = variable; its value in the folder's .env, quotes stripped
  [ -f "$1/.env" ] || return 0
  grep -E "^$2=" "$1/.env" | tail -1 | cut -d= -f2- | sed -e "s/^[\"']//" -e "s/[\"']\$//"
}

langfuse_link() {  # $1 = folder; the Langfuse project its .env keys belong to
  local base id pk sk
  base="$(env_value "$1" LANGFUSE_BASE_URL)"; base="${base:-https://cloud.langfuse.com}"; base="${base%/}"
  id="$(env_value "$1" LANGFUSE_PROJECT_ID)"
  if [ -z "$id" ]; then
    pk="$(env_value "$1" LANGFUSE_PUBLIC_KEY)"; sk="$(env_value "$1" LANGFUSE_SECRET_KEY)"
    [ -n "$pk" ] && [ -n "$sk" ] && id="$(printf 'user = "%s:%s"\n' "$pk" "$sk" \
      | curl -s -m 5 -K - "$base/api/public/projects" \
      | /usr/bin/python3 -c 'import json, sys; d = json.load(sys.stdin).get("data") or []; print(d[0]["id"] if d else "")' 2>/dev/null)"
  fi
  if [ -n "$id" ]; then printf '%s/project/%s\n' "$base" "$id"; else printf '%s\n' "$base"; fi
}

target_of() {  # $1 = folder; what to open
  if [ "$SHOW" = langfuse ]; then langfuse_link "$1"; else printf 'http://localhost:%s\n' "$PORT"; fi
}

folder_of() {  # $1 = demo name
  local line="" folder=""
  [ -f "$REPO/.claude/demo-homes" ] && line="$(grep -E "^$1=" "$REPO/.claude/demo-homes" | tail -1)"
  folder="${line#*=}"
  [ -z "$folder" ] && folder="demos/$1"
  case "$folder" in /*) ;; *) folder="$REPO/$folder" ;; esac
  printf '%s\n' "${folder%/}"
}

port_in() {  # $1 = folder; the port, after the folder's .env override
  local value=""
  [ -n "$PORT_VAR" ] && value="$(env_value "$1" "$PORT_VAR" | tr -d ' ')"
  printf '%s\n' "${value:-$PORT}"
}

not_installed() {  # $1 = folder; prints why $CMD cannot start there, or nothing
  local word
  if [ ! -d "$1" ]; then echo "folder not found: $1"; return; fi
  for word in $CMD; do  # files the command names: ./scripts/x.sh, .venv/bin/python, webapp/server.py
    case "$word" in */*|*.py) [ -e "$1/$word" ] || { echo "no $word in $1"; return; } ;; esac
  done
  if [ -f "$1/requirements.txt" ] && [ ! -x "$1/.venv/bin/python" ]; then echo "no .venv in $1"
  elif [ -f "$1/package.json" ] && [ ! -d "$1/node_modules" ]; then echo "no node_modules in $1"
  fi
}

listener() { lsof -nP -iTCP:"$1" -sTCP:LISTEN -t 2>/dev/null | head -1; }

state_of() {  # $1 = folder, $2 = port; prints running | stopped | busy:<who> | missing:<why>
  local pid cwd real why
  pid="$(listener "$2")"
  if [ -n "$pid" ]; then
    cwd="$(lsof -a -p "$pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -1)"
    real="$(cd "$1" 2>/dev/null && pwd -P)"
    if [ -n "$real" ] && { [ "$cwd" = "$real" ] || [[ "$cwd" == "$real"/* ]]; }; then echo running; return; fi
    echo "busy:pid $pid ($(basename "$(ps -o comm= -p "$pid")")) running from ${cwd:-unknown folder}"
    return
  fi
  why="$(not_installed "$1")"
  if [ -n "$why" ]; then echo "missing:$why"; else echo stopped; fi
}

relative() { case "$1" in "$REPO"/*) printf '%s\n' "${1#"$REPO"/}" ;; *) printf '%s\n' "$1" ;; esac; }

if [ "${1:-}" = "--list" ]; then
  printf '%-31s %-28s %-5s %-9s %s\n' DEMO ALIASES PORT STATUS FOLDER
  while IFS='|' read -r n _ _ _ _ _; do
    [ -z "$n" ] && continue
    lookup "$n"
    dir="$(folder_of "$NAME")"; port="$(port_in "$dir")"; state="$(state_of "$dir" "$port")"
    printf '%-31s %-28s %-5s %-9s %s\n' "$NAME" "$ALIASES" "$port" "${state%%:*}" "$(relative "$dir")"
  done <<< "$PORTALS"
  exit 0
fi

if [ -z "${1:-}" ] || [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  sed -n '2,13p' "$src" 2>/dev/null || echo "usage: launch-demo.sh <demo> | --list"
  exit 2
fi

if ! lookup "$1"; then
  manifest="$(cat "$REPO/demos/$1/demo.yaml" 2>/dev/null || git -C "$REPO" show "origin/main:demos/$1/demo.yaml" 2>/dev/null)"
  if [ -n "$manifest" ]; then
    echo "✗ $1 has no portal to launch. Its demo.yaml run command (from the folder its profile names):"
    printf '%s\n' "$manifest" | grep -E '^\s+run:' | head -1 | sed 's/^ *run: */  /'
  else
    echo "✗ unknown demo '$1'. Portal demos:"
    while IFS='|' read -r n a _ _ _ _; do [ -n "$n" ] && echo "  $n ($a)"; done <<< "$PORTALS"
  fi
  exit 2
fi

DIR="$(folder_of "$NAME")"
PORT="$(port_in "$DIR")"
up() {  # $1 = how it got here; prints what to open, then exits 0
  echo "✓ $NAME $1 → $(target_of "$DIR")"
  [ -n "$HINT" ] && echo "  $HINT"
  exit 0
}
state="$(state_of "$DIR" "$PORT")"
case "$state" in
  running) up "is already running" ;;
  busy:*)
    echo "✗ :$PORT is taken by ${state#busy:}"
    echo "  Not started. Stop that process, or point .claude/demo-homes at its folder if it is this demo."
    exit 1 ;;
  missing:*)
    echo "✗ $NAME is not installed: ${state#missing:}"
    echo "  Not started. Install it there (demo.yaml commands.install) or set $NAME=<folder> in .claude/demo-homes."
    exit 1 ;;
esac

# Shell-exported Langfuse keys outrank the demo's .env in several demos (see CLAUDE.md).
unset LANGFUSE_PUBLIC_KEY LANGFUSE_SECRET_KEY LANGFUSE_HOST LANGFUSE_BASE_URL
mkdir -p "$LOG_DIR"
log="$LOG_DIR/$NAME.log"
cd "$DIR" || exit 1
echo "• $NAME: $CMD  (in $(relative "$DIR"))"
if [ "$MODE" = detach ]; then
  bash -c "$CMD" 2>&1 | tee -a "$log"
  rc=${PIPESTATUS[0]}
  [ "$rc" -eq 0 ] || { echo "✗ $CMD exited $rc (log: $log)"; exit 1; }
else
  echo "  log: $log"
  nohup bash -c "exec $CMD" >> "$log" 2>&1 < /dev/null &
  started=$!
  disown "$started" 2>/dev/null || true
fi

for _ in $(seq 1 120); do
  [ -n "$(listener "$PORT")" ] && up "is up"
  if [ -n "${started:-}" ] && ! kill -0 "$started" 2>/dev/null; then
    echo "✗ $CMD exited before :$PORT opened. Last log lines ($log):"
    tail -15 "$log"
    exit 1
  fi
  sleep 0.5
done
echo "✗ nothing listens on :$PORT after 60 s. Last log lines ($log):"
tail -15 "$log"
exit 1
