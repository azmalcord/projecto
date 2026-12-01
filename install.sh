#!/usr/bin/env bash
# ================================================================
# AORTIC EDU — COMPLETE INSTALLER
# Order: copy repository first -> install runtime -> install deps
#        -> build -> configure and start systemd service.
#
# Usage:
#   sudo bash install.sh
#
# Optional:
#   PROJECT_DIR=/opt/aortic-edu PORT=8080 sudo -E bash install.sh
#
# Existing .env is preserved. No unrelated process is killed.
# ================================================================

set -Eeuo pipefail
umask 022

APP_NAME="aortic-edu"
REPO="${REPO:-https://github.com/azmalcord/projecto.git}"
BRANCH="${BRANCH:-main}"
APP_DIR="${PROJECT_DIR:-/opt/aortic-edu}"
APP_PORT="${PORT:-8080}"
SERVICE_FILE="/etc/systemd/system/${APP_NAME}.service"
LOG_DIR="/var/log/${APP_NAME}"
LOG_FILE="${LOG_DIR}/install.log"
BUILD_HEAP_MB="${BUILD_HEAP_MB:-512}"
STAGE=""

if [[ -t 1 ]]; then
  RESET=$'\033[0m'; BOLD=$'\033[1m'; CYAN=$'\033[36m'
  GREEN=$'\033[32m'; YELLOW=$'\033[33m'; RED=$'\033[31m'
else
  RESET=""; BOLD=""; CYAN=""; GREEN=""; YELLOW=""; RED=""
fi

info()    { printf '  %s➜%s %s\n' "$CYAN" "$RESET" "$*"; }
ok()      { printf '  %s✔%s %s\n' "$GREEN" "$RESET" "$*"; }
warn()    { printf '  %s!%s %s\n' "$YELLOW" "$RESET" "$*"; }
die()     { printf '  %s✖ ERROR:%s %s\n' "$RED" "$RESET" "$*" >&2; exit 1; }
section() { printf '\n%s━━ %s%s\n' "$BOLD" "$*" "$RESET"; }

cleanup() {
  if [[ -n "$STAGE" && -d "$STAGE" ]]; then
    rm -rf -- "$STAGE"
  fi
}
trap cleanup EXIT

on_error() {
  local code=$?
  printf '\n%sInstallation failed (exit %s).%s\n' "$RED" "$code" "$RESET" >&2
  if [[ -f "$LOG_FILE" ]]; then
    echo "Recent installer log:"
    tail -n 35 "$LOG_FILE" >&2 || true
  fi
  exit "$code"
}
trap on_error ERR

[[ "$EUID" -eq 0 ]] || die "Run as root: sudo bash install.sh"
command -v apt-get >/dev/null 2>&1 || die "Debian/Ubuntu with apt is required."
[[ "$APP_PORT" =~ ^[0-9]+$ ]] && (( APP_PORT >= 1 && APP_PORT <= 65535 )) ||
  die "PORT must be between 1 and 65535."
[[ "$BUILD_HEAP_MB" =~ ^[0-9]+$ ]] && (( BUILD_HEAP_MB >= 384 && BUILD_HEAP_MB <= 768 )) ||
  die "BUILD_HEAP_MB must be between 384 and 768 on this low-memory installer."

APP_DIR="$(realpath -m -- "$APP_DIR")"
case "$APP_DIR" in
  /|/root|/home|/home/*|/opt|/var|/usr|/etc|/tmp|/boot|/dev|/proc|/sys)
    die "Unsafe project directory: $APP_DIR"
    ;;
esac

mkdir -p "$LOG_DIR"
touch "$LOG_FILE"
exec > >(tee -a "$LOG_FILE") 2>&1

echo
echo "             AORTIC EDU / COMPLETE INSTALLER"
echo "  Repository : $REPO ($BRANCH)"
echo "  Target     : $APP_DIR"
echo "  Port       : $APP_PORT"
echo

# ------------------------------------------------
# PHASE 1: MINIMUM TOOLS, THEN COPY REPOSITORY FIRST
# ------------------------------------------------
section "01 / PREPARE REPOSITORY DOWNLOAD"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y --no-install-recommends git ca-certificates curl
command -v git >/dev/null 2>&1 || die "Git installation failed."

STAGE="$(mktemp -d /tmp/aortic-edu-source.XXXXXX)"
info "Cloning the repository before installing the application runtime..."
git clone --depth 1 --branch "$BRANCH" "$REPO" "$STAGE/source"

[[ -f "$STAGE/source/package.json" ]] || die "Downloaded repository has no package.json."
[[ -f "$STAGE/source/package-lock.json" ]] || die "Downloaded repository has no package-lock.json."
[[ -f "$STAGE/source/run.sh" ]] || warn "run.sh is not present; systemd will manage the app directly."
ok "Repository copied successfully to temporary staging."

# Preserve existing environment before replacing source.
if [[ -f "$APP_DIR/.env" ]]; then
  cp -p "$APP_DIR/.env" "$STAGE/source/.env"
  ok "Existing .env copied into the new repository."
elif [[ -f "$STAGE/source/.env.example" ]]; then
  cp "$STAGE/source/.env.example" "$STAGE/source/.env"
  chmod 600 "$STAGE/source/.env"
  warn "Created .env from .env.example; review it before public use."
else
  warn "No .env or .env.example found."
fi

# ------------------------------------------------
# PHASE 2: SYSTEM DEPENDENCIES
# ------------------------------------------------
section "02 / INSTALL SYSTEM DEPENDENCIES"
apt-get install -y --no-install-recommends \
  build-essential python3 make g++ procps psmisc util-linux
ok "System dependencies installed."

# ------------------------------------------------
# PHASE 3: NODE.JS 20+
# ------------------------------------------------
section "03 / INSTALL NODE.JS"
NODE_MAJOR=0
if command -v node >/dev/null 2>&1; then
  NODE_MAJOR="$(node -p 'Number(process.versions.node.split(".")[0])')"
fi

if (( NODE_MAJOR < 20 )); then
  info "Installing Node.js 20..."
  curl -fsSL https://deb.nodesource.com/setup_20.x -o /tmp/aortic-nodesource-setup.sh
  bash /tmp/aortic-nodesource-setup.sh
  apt-get install -y nodejs
  rm -f /tmp/aortic-nodesource-setup.sh
fi

command -v node >/dev/null 2>&1 || die "Node.js is unavailable."
command -v npm >/dev/null 2>&1 || die "npm is unavailable."
NODE_VERSION="$(node --version)"
NODE_MAJOR="$(node -p 'Number(process.versions.node.split(".")[0])')"
(( NODE_MAJOR >= 20 )) || die "Node.js 20+ required; found $NODE_VERSION."
ok "Node.js $NODE_VERSION / npm $(npm --version)"

# ------------------------------------------------
# PHASE 4: SWAP STATUS (do not create duplicate swap)
# ------------------------------------------------
section "04 / MEMORY CHECK"
if swapon --noheadings --show 2>/dev/null | grep -q .; then
  ok "Swap is already enabled:"
  swapon --show
else
  warn "No swap is enabled. The installer will not resize partitions or alter disks."
  warn "For a 1 GB VPS, configure a 2 GB swapfile separately if disk space permits."
fi
free -h

# ------------------------------------------------
# PHASE 5: INSTALL NPM DEPENDENCIES AND BUILD IN STAGING
# ------------------------------------------------
section "05 / INSTALL APPLICATION DEPENDENCIES"
cd "$STAGE/source"
export NEXT_TELEMETRY_DISABLED=1
export NODE_OPTIONS="--max-old-space-size=${BUILD_HEAP_MB}"
npm_config_maxsockets=2 npm ci --no-audit --no-fund
ok "npm dependencies installed."

section "06 / BUILD PRODUCTION APPLICATION"
npm run build
[[ -d .next ]] || die "Next.js build did not create .next."
ok "Production build completed."

# ------------------------------------------------
# PHASE 7: SWITCH SOURCE INTO PLACE
# ------------------------------------------------
section "07 / DEPLOY APPLICATION FILES"
mkdir -p "$(dirname "$APP_DIR")"

# Stop only this app's systemd service if it exists.
if systemctl list-unit-files "${APP_NAME}.service" --no-legend 2>/dev/null | grep -q "${APP_NAME}.service"; then
  systemctl stop "${APP_NAME}.service" || true
fi

# Stop a process started by this project's own run.sh PID file only.
if [[ -f "$APP_DIR/.run.pid" ]]; then
  OLD_PID="$(cat "$APP_DIR/.run.pid" 2>/dev/null || true)"
  if [[ "$OLD_PID" =~ ^[0-9]+$ ]] && kill -0 "$OLD_PID" 2>/dev/null; then
    if [[ "$(readlink -f "/proc/$OLD_PID/cwd" 2>/dev/null || true)" == "$APP_DIR" ]]; then
      kill "$OLD_PID" 2>/dev/null || true
    else
      warn "PID file points outside the project; leaving that process untouched."
    fi
  fi
fi

# Keep a rollback copy until the new deployment has been moved into place.
BACKUP="${APP_DIR}.previous"
rm -rf -- "$BACKUP"
if [[ -d "$APP_DIR" ]]; then
  mv "$APP_DIR" "$BACKUP"
fi

if ! mv "$STAGE/source" "$APP_DIR"; then
  [[ ! -d "$APP_DIR" && -d "$BACKUP" ]] && mv "$BACKUP" "$APP_DIR"
  die "Could not move the staged repository into $APP_DIR."
fi
chmod +x "$APP_DIR"/*.sh 2>/dev/null || true
rm -rf -- "$BACKUP"
ok "Repository deployed to $APP_DIR."

# ------------------------------------------------
# PHASE 8: PORT SAFETY
# ------------------------------------------------
section "08 / PORT CHECK"
if command -v ss >/dev/null 2>&1 && ss -H -ltn "sport = :$APP_PORT" | grep -q .; then
  echo "A process is already listening on port $APP_PORT:"
  ss -ltnp "sport = :$APP_PORT" || true
  die "Port $APP_PORT is occupied. No unrelated process was killed. Change PORT or stop the owning service."
fi
ok "Port $APP_PORT is available."

# ------------------------------------------------
# PHASE 9: SYSTEMD SERVICE
# ------------------------------------------------
section "09 / CONFIGURE AUTOSTART SERVICE"
cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=AORTIC EDU Next.js Application
After=network.target

[Service]
Type=simple
User=root
WorkingDirectory=$APP_DIR
Environment=NODE_ENV=production
Environment=PORT=$APP_PORT
Environment=HOSTNAME=0.0.0.0
Environment=NEXT_TELEMETRY_DISABLED=1
Environment=NODE_OPTIONS=--max-old-space-size=384
ExecStart=/usr/bin/npm run start
Restart=on-failure
RestartSec=5
TimeoutStartSec=90
TimeoutStopSec=20
KillSignal=SIGTERM
NoNewPrivileges=true

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable "$APP_NAME.service"
ok "systemd service configured and enabled."

# ------------------------------------------------
# PHASE 10: START AND HEALTH CHECK
# ------------------------------------------------
section "10 / START APPLICATION"
systemctl restart "$APP_NAME.service"

HEALTHY=0
for _ in $(seq 1 45); do
  if curl -fsS --connect-timeout 2 --max-time 3 "http://127.0.0.1:${APP_PORT}/" -o /dev/null; then
    HEALTHY=1
    break
  fi
  if ! systemctl is-active --quiet "$APP_NAME.service"; then
    break
  fi
  sleep 2
done

if (( HEALTHY != 1 )); then
  echo
  systemctl status "$APP_NAME.service" --no-pager || true
  journalctl -u "$APP_NAME.service" -n 60 --no-pager || true
  die "Application did not pass HTTP health check. Review service logs above."
fi

ok "AORTIC EDU is responding on port $APP_PORT."

# ------------------------------------------------
# FINAL REPORT
# ------------------------------------------------
section "INSTALLATION COMPLETE"
echo "  Application : AORTIC EDU"
echo "  Status      : $(systemctl is-active "$APP_NAME.service")"
echo "  Directory   : $APP_DIR"
echo "  Port        : $APP_PORT"
echo "  Local URL   : http://127.0.0.1:$APP_PORT"
echo "  Public URL  : http://YOUR_VPS_IP:$APP_PORT"
echo "  Service     : $APP_NAME"
echo
echo "Management:"
echo "  Start   : systemctl start $APP_NAME"
echo "  Stop    : systemctl stop $APP_NAME"
echo "  Restart : systemctl restart $APP_NAME"
echo "  Status  : systemctl status $APP_NAME"
echo "  Logs    : journalctl -u $APP_NAME -f"
echo "  Install log: $LOG_FILE"
echo
echo "Note: allow TCP/$APP_PORT in your VPS firewall/security group if accessing directly."
