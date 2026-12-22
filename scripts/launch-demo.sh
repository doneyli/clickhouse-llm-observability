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

# name | aliases | ports | launch command, run from the demo folder | detach (the command backgrounds
# its own services and returns) or fg (it blocks, so it is started detached) | probe (below) | what to
# show: empty = http://localhost:<first port>, langfuse = the demo's Langfuse project (a demo without a
# portal) | one line printed once it is up, if any.
# Ports: every service the demo needs, the one to open first. VAR:port means the demo reads that port
# from VAR, port being its default. ?port: the launch command also starts or stops something there, but
# the demo counts as up without it; it is only checked for another folder's process.
# Probe: Python run with the demo's .venv in its folder, printing VAR=value lines. A demo that reads
# its settings from env files gets one, so the ports checked are the ones its own config resolves
# (profile overlays and precedence included); for the rest, VAR comes from the shell, else the default.
# For a langfuse demo it also prints LANGFUSE_BASE_URL, LANGFUSE_PROJECT_ID and the keys. Double
# quotes only, and no pipe character.
PORTALS='
bank-assistant|bank|PORTAL_PORT:8090 8765|./scripts/run_portal.sh|detach|||
insurance-claims|insurance claims|8095 CLAIMS_MCP_PORT:8767 DOC_INTAKE_PORT:9210 ?8768 ?9211 ?8770|./scripts/run_services.sh|detach|from claims import config; print("CLAIMS_MCP_PORT=%s" % config.MCP_PORT); print("DOC_INTAKE_PORT=%s" % config.DOC_INTAKE_PORT)||
real-estate|realestate property|PORT:8080|./run_portal.sh|fg|||
analytics-agentic-speed|analytics scenario-explorer|PORT:8099|./run_ui.sh|fg|||
marketing-agent-debugging|marketing|8097|.venv/bin/python webapp/server.py|fg|||
multi-agent-handoff|handoff a2a|BILLING_PORT:9310 TECH_SUPPORT_PORT:9311|./scripts/run_services.sh|detach|from handoff import config as c; print("BILLING_PORT=%s" % c.PORTS["billing"]); print("TECH_SUPPORT_PORT=%s" % c.PORTS["tech-support"]); print("LANGFUSE_BASE_URL=%s" % c.LANGFUSE_BASE_URL); [print("%s=%s" % (k, c.setting(k) or "")) for k in ("LANGFUSE_PROJECT_ID", "LANGFUSE_PUBLIC_KEY", "LANGFUSE_SECRET_KEY")]|langfuse|Both A2A agents are up. Hero turn: .venv/bin/python scripts/run_scenario.py hero-outage-credit --topology a2a
bank-assistant-workshop|workshop bank-workshop|WORKSHOP_PORT:8090 NORTHWIND_MCP_PORT:8765|.venv/bin/python workshop.py serve|fg|import sys; sys.path.insert(0, "src"); from northwind import config; print("WORKSHOP_PORT=%s" % config.PORT); print("NORTHWIND_MCP_PORT=%s" % config.MCP_PORT)||
langfuse-enterprise-operations|enterprise operations ops|8091|./scripts/run-portal.sh|fg|||
langfuse-rls|rls|PORT:3000|npm run dev|fg|||
'

# Run from a file or from stdin (git show origin/main:scripts/launch-demo.sh | bash -s -- bank).
src="${BASH_SOURCE[0]:-}"
if [ -n "$src" ] && [ -f "$src" ]; then start_dir="$(cd "$(dirname "$src")" && pwd)"; else start_dir="$PWD"; fi
common="$(git -C "$start_dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" \
  || { echo "✗ run this inside the clickhouse-llm-observability repository"; exit 2; }
REPO="$(dirname "$common")"   # the main checkout, also when this copy sits in a worktree
LOG_DIR="$REPO/.claude/demo-logs"
# Shell-exported Langfuse keys outrank the demo's .env in several demos (see CLAUDE.md). Unset before
# any probe, so probes see what the launched demo will see.
unset LANGFUSE_PUBLIC_KEY LANGFUSE_SECRET_KEY LANGFUSE_HOST LANGFUSE_BASE_URL

lookup() {  # $1 = name or alias; sets NAME ALIASES PORT_SPEC CMD MODE PROBE SHOW HINT
  local n a p c m e s h
  while IFS='|' read -r n a p c m e s h; do
    [ -z "$n" ] && continue
    if [ "$1" = "$n" ] || [[ " $a " == *" $1 "* ]]; then
      NAME=$n ALIASES=$a PORT_SPEC=$p CMD=$c MODE=$m PROBE=$e SHOW=$s HINT=$h
      return 0
    fi
  done <<< "$PORTALS"
  return 1
}

folder_of() {  # $1 = demo name
  local line="" folder=""
  [ -f "$REPO/.claude/demo-homes" ] && line="$(grep -E "^$1=" "$REPO/.claude/demo-homes" | tail -1)"
  folder="${line#*=}"
  [ -z "$folder" ] && folder="demos/$1"
  case "$folder" in /*) ;; *) folder="$REPO/$folder" ;; esac
  printf '%s\n' "${folder%/}"
}

probe() {  # $1 = folder; runs $PROBE there, sets PROBED (VAR=value lines; empty when it fails)
  PROBED=""
  [ -n "$PROBE" ] && [ -x "$1/.venv/bin/python" ] \
    && PROBED="$(cd "$1" && .venv/bin/python -c "$PROBE" 2>/dev/null)"
  return 0
}

probed() { printf '%s\n' "$PROBED" | sed -n "s/^$1=//p" | tail -1; }  # $1 = variable

resolve_ports() {  # $1 = folder; sets PORTS (required, in order), OPT_PORTS (?port), OPEN_PORT (the
  # first; not PORT, which some demos read), and BAD_PORT when a value is not a port number
  local tok var value optional
  PORTS="" OPT_PORTS="" BAD_PORT=""
  probe "$1"
  for tok in $PORT_SPEC; do
    optional=""
    case "$tok" in \?*) optional=1; tok="${tok#\?}" ;; esac
    case "$tok" in
      *:*)
        var="${tok%%:*}"
        value="$(probed "$var")"
        [ -z "$value" ] && value="${!var:-}"
        [ -z "$value" ] && value="${tok#*:}" ;;
      *) var="" value="$tok" ;;
    esac
    [[ "$value" =~ ^[0-9]+$ ]] || BAD_PORT="${BAD_PORT:-${var:-port} is '$value', not a port number}"
    if [ -n "$optional" ]; then OPT_PORTS="$OPT_PORTS $value"; else PORTS="$PORTS $value"; fi
  done
  PORTS="${PORTS# }" OPT_PORTS="${OPT_PORTS# }"
  OPEN_PORT="${PORTS%% *}"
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

listeners() { lsof -nP -iTCP:"$1" -sTCP:LISTEN -t 2>/dev/null | sort -u; }  # every pid: two can share a port on different addresses

cwd_of() { lsof -a -p "$1" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -1; }

foreign() {  # $1 = pid, $2 = the demo folder (physical path); true unless the pid runs from exactly
  # that folder (every launcher cds there; a subfolder can be another demo, e.g. workshop/original-demo)
  [ -z "$2" ] || [ "$(cwd_of "$1")" != "$2" ]
}

holder() {  # $1 = port, $2 = pid
  local cwd
  cwd="$(cwd_of "$2")"
  echo ":$1 is taken by pid $2 ($(basename "$(ps -o comm= -p "$2")")) running from ${cwd:-an unknown folder}"
}

state_of() {  # $1 = folder; prints running | partial | stopped | busy:<who> | missing:<why>
  local real p pid pids up=0 total=0 why
  real="$(cd "$1" 2>/dev/null && pwd -P)"
  for p in $PORTS; do
    total=$((total + 1))
    pids="$(listeners "$p")"
    [ -z "$pids" ] && continue
    for pid in $pids; do foreign "$pid" "$real" && { echo "busy:$(holder "$p" "$pid")"; return; }; done
    up=$((up + 1))
  done
  if [ "$up" -eq "$total" ]; then echo running; return; fi
  for p in $OPT_PORTS; do  # the launch command is about to run: it touches these too
    for pid in $(listeners "$p"); do foreign "$pid" "$real" && { echo "busy:$(holder "$p" "$pid")"; return; }; done
  done
  why="$(not_installed "$1")"
  if [ -n "$why" ]; then echo "missing:$why"
  elif [ "$up" -gt 0 ]; then echo partial
  else echo stopped
  fi
}

all_listening() { local p; for p in $PORTS; do [ -n "$(listeners "$p")" ] || return 1; done; }

langfuse_link() {  # the Langfuse project the demo's keys belong to, from its probe
  local base id pk sk
  base="$(probed LANGFUSE_BASE_URL)"; base="${base:-https://us.cloud.langfuse.com}"; base="${base%/}"  # the demos' default
  id="$(probed LANGFUSE_PROJECT_ID)"
  if [ -z "$id" ]; then
    pk="$(probed LANGFUSE_PUBLIC_KEY)"; sk="$(probed LANGFUSE_SECRET_KEY)"
    [ -n "$pk" ] && [ -n "$sk" ] && id="$(printf 'user = "%s:%s"\n' "$pk" "$sk" \
      | curl -s -m 5 -K - "$base/api/public/projects" \
      | /usr/bin/python3 -c 'import json, sys; d = json.load(sys.stdin).get("data") or []; print(d[0]["id"] if d else "")' 2>/dev/null)"
  fi
  if [ -n "$id" ]; then printf '%s/project/%s\n' "$base" "$id"; else printf '%s\n' "$base"; fi
}

target_of() {  # what to open
  if [ "$SHOW" = langfuse ]; then langfuse_link; else printf 'http://localhost:%s\n' "$OPEN_PORT"; fi
}

relative() { case "$1" in "$REPO"/*) printf '%s\n' "${1#"$REPO"/}" ;; *) printf '%s\n' "$1" ;; esac; }

if [ "${1:-}" = "--list" ]; then
  printf '%-31s %-28s %-5s %-9s %s\n' DEMO ALIASES PORT STATUS FOLDER
  while IFS='|' read -r n _; do
    [ -z "$n" ] && continue
    lookup "$n"
    dir="$(folder_of "$NAME")"; resolve_ports "$dir"; state="$(state_of "$dir")"; [ -n "$BAD_PORT" ] && state=badport
    printf '%-31s %-28s %-5s %-9s %s\n' "$NAME" "$ALIASES" "$OPEN_PORT" "${state%%:*}" "$(relative "$dir")"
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
    while IFS='|' read -r n a _; do [ -n "$n" ] && echo "  $n ($a)"; done <<< "$PORTALS"
  fi
  exit 2
fi

DIR="$(folder_of "$NAME")"
resolve_ports "$DIR"
[ -n "$BAD_PORT" ] && { echo "✗ $NAME not started: $BAD_PORT"; exit 1; }
up() {  # $1 = how it got here; prints what to open, then exits 0
  echo "✓ $NAME $1 → $(target_of)"
  [ -n "$HINT" ] && echo "  $HINT"
  exit 0
}
state="$(state_of "$DIR")"
case "$state" in
  running) up "is already running" ;;
  busy:*)
    echo "✗ ${state#busy:}"
    echo "  Not started. Stop that process, or point .claude/demo-homes at its folder if it is this demo."
    exit 1 ;;
  missing:*)
    echo "✗ $NAME is not installed: ${state#missing:}"
    echo "  Not started. Install it there (demo.yaml commands.install) or set $NAME=<folder> in .claude/demo-homes."
    exit 1 ;;
  partial)
    if [ "$MODE" = fg ]; then  # one process binds every port, and it will not start while any is taken
      echo "✗ $NAME is partly up: of ports $PORTS, only some answer."
      echo "  Not started. Stop the part that is running, then launch again."
      exit 1
    fi
    echo "• $NAME is partly up (ports $PORTS); running its launch command to start the rest" ;;
esac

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
  all_listening && up "is up"
  if [ -n "${started:-}" ] && ! kill -0 "$started" 2>/dev/null; then
    echo "✗ $CMD exited before ports $PORTS were all open. Last log lines ($log):"
    tail -15 "$log"
    exit 1
  fi
  sleep 0.5
done
echo "✗ ports $PORTS were not all open after 60 s. Last log lines ($log):"
tail -15 "$log"
exit 1
