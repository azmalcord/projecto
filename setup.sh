#!/usr/bin/env bash
# AORTIC EDU — clean production installer
set -Eeuo pipefail

APP="AORTIC EDU"
REPO="https://github.com/azmalcord/projecto"
BRANCH="main"
DIR="${PROJECT_DIR:-/opt/aortic-edu}"
PORT=8080
LOG_DIR="/var/log/aortic-edu"
LOG_FILE="$LOG_DIR/setup.log"
TMP=""

R=$'\033[0m'; B=$'\033[1m'; D=$'\033[2m'
C=$'\033[38;5;51m'; P=$'\033[38;5;141m'; G=$'\033[38;5;82m'
Y=$'\033[38;5;220m'; RED=$'\033[38;5;196m'; W=$'\033[97m'; GR=$'\033[38;5;245m'
if [[ ! -t 1 ]]; then R= B= D= C= P= G= Y= RED= W= GR=; fi

cleanup(){ [[ -n "$TMP" && -d "$TMP" ]] && rm -rf -- "$TMP"; }
trap cleanup EXIT
trap 'echo; fail "Installer interrupted."; exit 130' INT TERM
info(){ printf '  %b›%b %s\n' "$C" "$R" "$*"; }
ok(){ printf '  %b✔%b %s\n' "$G" "$R" "$*"; }
warn(){ printf '  %b!%b %s\n' "$Y" "$R" "$*"; }
fail(){ printf '  %b✖ %s%b\n' "$RED" "$*" "$R" >&2; }
section(){ printf '\n%b━━ %s %b\n' "$P" "$1" "$R"; }
banner(){
  [[ -t 1 ]] && clear 2>/dev/null || true
  printf '%b' "$C$B"
  cat <<'EOF'
     ▄████▄   ▒█████   ██▀███  ▄▄▄█████▓ ██▓ ▄████▄
    ▒██▀ ▀█  ▒██▒  ██▒▓██ ▒ ██▒▓  ██▒ ▓▒▓██▒▒██▀ ▀█
    ▒▓█    ▄ ▒██░  ██▒▓██ ░▄█ ▒▒ ▓██░ ▒░▒██▒▒▓█    ▄
    ▒▓▓▄ ▄██▒▒██   ██░▒██▀▀█▄  ░ ▓██▓ ░ ░██░▒▓▓▄ ▄██▒
    ▒ ▓███▀ ░░ ████▓▒░░██▓ ▒██▒  ▒██▒ ░ ░██░▒ ▓███▀ ░
EOF
  printf '%b\n' "$R"
  printf '  %bAORTIC EDU%b  %b/ PRODUCTION INSTALLER%b\n' "$P$B" "$R" "$GR$D"
  printf '  %b━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━%b\n\n' "$C" "$R"
}
banner
[[ $EUID -eq 0 ]] || { fail "Run as root: sudo bash setup.sh"; exit 1; }
command -v apt-get >/dev/null || { fail "This installer supports Debian/Ubuntu only."; exit 1; }
DIR="$(realpath -m -- "$DIR")"
case "$DIR" in /|/root|/home|/home/*|/opt|/usr|/etc|/var|/tmp|/boot|/dev|/proc|/sys) fail "Unsafe project directory: $DIR"; exit 1;; esac

section "DEPLOYMENT SETTINGS"
printf '  App       : %s\n  Source    : %s (%s)\n  Directory : %s\n  Port      : %s\n  Log       : %s\n' "$APP" "$REPO" "$BRANCH" "$DIR" "$PORT" "$LOG_FILE"
printf '\n%bThis will replace the project files in the target directory.%b\n' "$Y" "$R"
printf '  Existing .env will be preserved. Other local changes will not.\n\n'
if [[ "${CONFIRM_INSTALL:-0}" != "1" ]]; then
  [[ -t 0 ]] || { fail "Interactive confirmation required. Set CONFIRM_INSTALL=1 to approve."; exit 1; }
  read -r -p "  Type INSTALL to continue: " answer
  [[ "$answer" == INSTALL ]] || { warn "Cancelled; nothing changed."; exit 0; }
fi

mkdir -p "$LOG_DIR"
touch "$LOG_FILE"
exec > >(tee -a "$LOG_FILE") 2>&1

section "1 / SYSTEM PACKAGES"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y git curl ca-certificates gnupg procps
ok "System tools ready."

section "2 / NODE.JS RUNTIME"
major=0
if command -v node >/dev/null 2>&1; then major="$(node -p 'Number(process.versions.node.split(".")[0])')"; fi
if (( major < 20 )); then
  info "Installing Node.js 20 LTS..."
  curl -fsSL https://deb.nodesource.com/setup_20.x | bash -
  apt-get install -y nodejs
fi
command -v node >/dev/null && command -v npm >/dev/null || { fail "Node.js/npm installation failed."; exit 1; }
ok "Node $(node --version) · npm $(npm --version)"

section "3 / CHECK EXISTING SERVICE"
if [[ -f "$DIR/run.sh" ]]; then
  info "Stopping the existing AORTIC EDU instance..."
  (cd "$DIR" && bash ./run.sh stop) || warn "Could not stop previous instance; continuing."
fi
if command -v fuser >/dev/null 2>&1 && fuser -n tcp "$PORT" >/dev/null 2>&1; then
  fail "Port $PORT is already in use. No unrelated process was terminated."
  fuser -v -n tcp "$PORT" 2>&1 || true
  echo "  Stop the service using port $PORT, then run setup.sh again."
  exit 1
fi
ok "Port $PORT is available."

section "4 / FETCH APPLICATION"
parent="$(dirname "$DIR")"
mkdir -p "$parent"
TMP="$(mktemp -d "$parent/.aortic-edu-install.XXXXXX")"
if [[ -f "$DIR/.env" ]]; then cp -p "$DIR/.env" "$TMP/.env.saved"; ok "Saved existing .env."; fi
info "Downloading repository..."
git clone --depth 1 --branch "$BRANCH" "$REPO" "$TMP/app"
[[ -f "$TMP/app/package.json" && -f "$TMP/app/run.sh" ]] || { fail "Repository is missing required application files."; exit 1; }

if [[ -f "$TMP/.env.saved" ]]; then
  cp -p "$TMP/.env.saved" "$TMP/app/.env"
elif [[ -f "$TMP/app/.env.example" ]]; then
  cp "$TMP/app/.env.example" "$TMP/app/.env"
  warn "Created .env from .env.example; review its values if needed."
fi

section "5 / INSTALL & BUILD"
cd "$TMP/app"
npm ci --no-audit --no-fund
npm run build
ok "Production build completed."

section "6 / ACTIVATE DEPLOYMENT"
# Keep the previous folder recoverable until the new copy is in place.
OLD="${DIR}.previous"
rm -rf -- "$OLD"
if [[ -e "$DIR" ]]; then mv "$DIR" "$OLD"; fi
if mv "$TMP/app" "$DIR"; then
  rm -rf -- "$OLD"
else
  [[ -e "$OLD" ]] && mv "$OLD" "$DIR"
  fail "Could not activate new deployment."
  exit 1
fi
TMP=""
chmod +x "$DIR"/*.sh 2>/dev/null || true
cd "$DIR"
bash ./run.sh start

section "7 / DEPLOYMENT SUMMARY"
printf '  %b%s is ready.%b\n' "$G$B" "$APP" "$R"
printf '  Local URL : %bhttp://localhost:%s%b\n' "$C" "$PORT" "$R"
ipaddr="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
[[ -n "$ipaddr" ]] && printf '  LAN URL   : %bhttp://%s:%s%b\n' "$C" "$ipaddr" "$PORT" "$R"
printf '  Directory : %s\n  Logs      : %s/.run.log\n  Installer : %s\n\n' "$DIR" "$DIR" "$LOG_FILE"
printf '  Manage    : cd %q && ./run.sh {start|stop|restart|logs|status}\n' "$DIR"
printf '  Remove    : cd %q && ./delete.sh\n\n' "$DIR"
