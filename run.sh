#!/usr/bin/env bash
# AORTIC EDU — production process manager
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"
APP="AORTIC EDU"; PORT=8080
PIDFILE="$ROOT/.run.pid"; LOGFILE="$ROOT/.run.log"

R=$'\033[0m'; B=$'\033[1m'; C=$'\033[38;5;51m'; P=$'\033[38;5;141m'
G=$'\033[38;5;82m'; Y=$'\033[38;5;220m'; RED=$'\033[38;5;196m'; GR=$'\033[38;5;245m'
if [[ ! -t 1 ]]; then R= B= C= P= G= Y= RED= GR=; fi
say(){ printf '  %b›%b %s\n' "$C" "$R" "$*"; }
ok(){ printf '  %b✔%b %s\n' "$G" "$R" "$*"; }
warn(){ printf '  %b!%b %s\n' "$Y" "$R" "$*"; }
err(){ printf '  %b✖ %s%b\n' "$RED" "$*" "$R" >&2; }
banner(){
 [[ -t 1 ]] && clear 2>/dev/null || true
 printf '%b' "$C$B"
 cat <<'EOF'
      ▄████▄   ▒█████   ██▀███  ▄▄▄█████▓ ██▓ ▄████▄
     ▒██▀ ▀█  ▒██▒  ██▒▓██ ▒ ██▒▓  ██▒ ▓▒▓██▒▒██▀ ▀█
     ▒▓█    ▄ ▒██░  ██▒▓██ ░▄█ ▒▒ ▓██░ ▒░▒██▒▒▓█    ▄
     ▒▓▓▄ ▄██▒▒██   ██░▒██▀▀█▄  ░ ▓██▓ ░ ░██░▒▓▓▄ ▄██▒
EOF
 printf '%b\n' "$R"
 printf '  %bAORTIC EDU%b %b/ SERVER CONTROL%b\n\n' "$P$B" "$R" "$GR"
}
load_env(){
 if [[ -f "$ROOT/.env" ]]; then
   set -a
   # shellcheck disable=SC1091
   source "$ROOT/.env"
   set +a
 fi
 PORT="${PORT:-8080}"
 [[ "$PORT" =~ ^[0-9]+$ ]] && (( PORT > 0 && PORT < 65536 )) || { err "Invalid PORT in .env."; return 1; }
}
pid_alive(){ [[ -s "$PIDFILE" ]] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; }
port_open(){ (exec 3<>"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null; }
stop_server(){
 if ! pid_alive; then rm -f "$PIDFILE"; warn "No managed server is running."; return 0; fi
 local pid; pid="$(cat "$PIDFILE")"
 say "Stopping $APP (PID $pid)..."
 # Start is launched in its own session, so terminate its complete process group.
 kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null || true
 for _ in {1..30}; do kill -0 "$pid" 2>/dev/null || break; sleep .2; done
 kill -KILL -- "-$pid" 2>/dev/null || true
 rm -f "$PIDFILE"
 ok "Server stopped."
}
start_server(){
 load_env
 command -v node >/dev/null || { err "Node.js is missing. Run setup.sh first."; return 1; }
 command -v npm >/dev/null || { err "npm is missing."; return 1; }
 [[ -f package.json ]] || { err "package.json not found in $ROOT."; return 1; }
 if pid_alive; then
   if port_open; then ok "$APP is already online at http://localhost:$PORT (PID $(cat "$PIDFILE"))."; return 0; fi
   warn "Removing stale PID file."; rm -f "$PIDFILE"
 fi
 if port_open; then err "Port $PORT is occupied by another process; refusing to kill it."; return 1; fi
 if [[ ! -d node_modules ]]; then say "Installing dependencies..."; npm ci --no-audit --no-fund; fi
 if [[ ! -d .next ]]; then say "Building production application..."; npm run build; fi
 : > "$LOGFILE"
 say "Launching production server..."
 if command -v setsid >/dev/null 2>&1; then
   setsid npm run start >>"$LOGFILE" 2>&1 < /dev/null &
 else
   npm run start >>"$LOGFILE" 2>&1 < /dev/null &
 fi
 local pid=$!
 echo "$pid" > "$PIDFILE"
 for _ in {1..40}; do
   if port_open; then
     ok "$APP is online."
     printf '  URL : %bhttp://localhost:%s%b\n  PID : %s\n  Log : %s\n\n' "$C" "$PORT" "$R" "$pid" "$LOGFILE"
     return 0
   fi
   if ! kill -0 "$pid" 2>/dev/null; then break; fi
   sleep .5
 done
 err "Server did not become ready. Recent logs:"
 tail -n 35 "$LOGFILE" 2>/dev/null || true
 stop_server || true
 return 1
}
status_server(){
 load_env
 if pid_alive && port_open; then ok "$APP is ONLINE · PID $(cat "$PIDFILE") · port $PORT"; return 0; fi
 warn "$APP is OFFLINE."
}
case "${1:-start}" in
 start) banner; start_server ;;
 stop) banner; stop_server ;;
 restart) banner; stop_server; start_server ;;
 status) status_server ;;
 logs) [[ -f "$LOGFILE" ]] || { err "No log file yet."; exit 1; }; tail -n 80 -f "$LOGFILE" ;;
 foreground)
   load_env
   command -v npm >/dev/null || { err "npm is not installed."; exit 1; }
   [[ -d node_modules ]] || npm ci --no-audit --no-fund
   [[ -d .next ]] || npm run build
   exec npm run start
   ;;
 *)
   echo "Usage: $0 {start|stop|restart|status|logs|foreground}"
   exit 2
   ;;
esac
