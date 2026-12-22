#!/usr/bin/env bash
# Start (or restart) the demo's services, detached, logs in logs/:
#   policy-admin MCP server :8767 (app venv)   doc-intake A2A service :9210 (Strands venv)
#   the same pair for the self-hosted Enterprise target on :8768 / :9211
#   examiner workbench portal :8095 (app venv, if portal/server.py exists)
# Processes do NOT hot-reload: restart after every code change.
#   ./scripts/run_services.sh          start/restart all
#   ./scripts/run_services.sh stop     stop all
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p logs
# Stop only this folder's own services: another app can hold one of these ports (Okta Verify listens
# on 8769), and another checkout of this demo can run its own copies.
HERE="$(pwd -P)"
OWN_RE='claims\.mcp_server|doc_intake\.service|portal\.server:app'
binds=" 8767 9210 8768 9211 "  # the ports this script starts services on
[ -f portal/server.py ] && binds="${binds}8095 "
[ -f .env.selfhosted-annuities ] && binds="${binds}8770 "
own="" foreign=""
# 8769 was the annuities MCP port before 8770; still stopped so an old server does not linger.
for p in 8767 9210 8095 8768 9211 8770 8769; do
  for pid in $(lsof -tiTCP:"$p" -sTCP:LISTEN 2>/dev/null); do
    cmd="$(ps -o command= -p "$pid" 2>/dev/null || true)"
    if [[ "$cmd" =~ $OWN_RE ]] && [ "$(lsof -a -p "$pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -1)" = "$HERE" ]; then
      own="$own $pid"
    elif [[ "$binds" == *" $p "* ]]; then
      foreign="$foreign $p:$pid"
    fi
  done
done
# Refuse to start while another program holds a port this script binds: its service would fail to bind
# and the health checks below could get their answer from that program. Nothing is stopped then.
if [ "${1:-}" != "stop" ] && [ -n "$foreign" ]; then
  for f in $foreign; do
    echo "✗ :${f%%:*} is held by pid ${f#*:} ($(ps -o comm= -p "${f#*:}" 2>/dev/null || true)), not by this folder's claims services" >&2
  done
  echo "  Not started. Stop that program, then run this again." >&2
  exit 1
fi
for pid in $own; do kill "$pid" 2>/dev/null || true; done
[ "${1:-}" = "stop" ] && { echo "stopped"; exit 0; }
for _ in $(seq 1 40); do  # wait for the services stopped above to exit and free their ports
  alive=""
  for pid in $own; do kill -0 "$pid" 2>/dev/null && alive=1; done
  [ -z "$alive" ] && break
  sleep 0.25
done
# Services for the self-hosted Enterprise target run as a second set (their spans export to :3200).
CLAIMS_PROFILE=selfhosted CLAIMS_MCP_PORT=8768 nohup .venv/bin/python -m claims.mcp_server > logs/mcp-selfhosted.log 2>&1 & disown
CLAIMS_PROFILE=selfhosted DOC_INTAKE_PORT=9211 nohup doc_intake/.venv/bin/python -m doc_intake.service > logs/doc-intake-selfhosted.log 2>&1 & disown
# The retirement / annuities project on the self-hosted instance has its own keys, so its own MCP server (:8770).
[ -f .env.selfhosted-annuities ] && { CLAIMS_PROFILE=selfhosted-annuities CLAIMS_MCP_PORT=8770 nohup .venv/bin/python -m claims.mcp_server > logs/mcp-annuities.log 2>&1 & disown; }
nohup .venv/bin/python -m claims.mcp_server > logs/mcp.log 2>&1 & disown
nohup doc_intake/.venv/bin/python -m doc_intake.service > logs/doc-intake.log 2>&1 & disown
if [ -f portal/server.py ]; then
  nohup .venv/bin/python -m uvicorn portal.server:app --host 127.0.0.1 --port 8095 > logs/portal.log 2>&1 & disown
fi
for i in $(seq 1 30); do
  up=0
  curl -s -o /dev/null -m 2 http://127.0.0.1:9210/.well-known/agent-card.json && up=$((up+1))
  curl -s -o /dev/null -m 2 -X POST http://127.0.0.1:8767/mcp && up=$((up+1))
  [ "$up" = 2 ] && break; sleep 1
done
[ "$up" = 2 ] || { echo "✗ the MCP server (:8767) or doc-intake (:9210) did not come up in 30 s; see logs/mcp.log and logs/doc-intake.log" >&2; exit 1; }
echo "policy-admin MCP  http://127.0.0.1:8767/mcp   (logs/mcp.log)"
echo "doc-intake A2A    http://127.0.0.1:9210/      (logs/doc-intake.log)"
echo "self-hosted set   MCP :8768, A2A :9211        (CLAIMS_PROFILE=selfhosted CLAIMS_MCP_URL=http://localhost:8768/mcp DOC_INTAKE_URL=http://localhost:9211)"
[ -f portal/server.py ] && echo "workbench portal  http://127.0.0.1:8095/      (logs/portal.log)"
exit 0
