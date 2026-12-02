#!/usr/bin/env bash
set -Eeuo pipefail

PROJECT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT_DIR"

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

SERVICE_USER="$(id -un)"

[[ "$(uname -s)" == Linux ]] || fail "Linux only."
[[ "$EUID" -ne 0 ]] || fail "Do not run this installer with sudo. Run it as a regular user."
command -v sudo >/dev/null || fail "sudo is required for system configuration."

if [[ -r /etc/os-release ]]; then
    . /etc/os-release
    echo "Distribution: ${PRETTY_NAME:-Linux}"
fi

command -v python3 >/dev/null || fail "Python 3 is missing."
python3 -c 'import sys; assert sys.version_info >= (3,11), "Python 3.11+ required"'

command -v docker >/dev/null || fail "Docker Engine is missing."
docker compose version >/dev/null || fail "Docker Compose plugin is missing."

if command -v google-chrome >/dev/null 2>&1; then
    CHROME_PATH="$(command -v google-chrome)"
elif command -v chromium >/dev/null 2>&1; then
    CHROME_PATH="$(command -v chromium)"
elif command -v chromium-browser >/dev/null 2>&1; then
    CHROME_PATH="$(command -v chromium-browser)"
else
    fail "Google Chrome or Chromium is required for PDF reports."
fi

echo "PDF browser: $CHROME_PATH"

echo "--- Python environment ---"
python3 -m venv .venv
.venv/bin/python -m pip install --upgrade pip
.venv/bin/python -m pip install -r requirements.txt

echo "--- Environment configuration ---"
if [[ ! -f .env ]]; then
    cp .env.example .env
    echo "Created .env from .env.example."
else
    echo "Existing .env found; valid settings will be preserved."
fi

CHROME_PATH="$CHROME_PATH" .venv/bin/python - <<'PYTHON'
from pathlib import Path
import os
import secrets

p = Path(".env")
lines = p.read_text(encoding="utf-8").splitlines()

current = {}
for line in lines:
    if "=" in line and not line.lstrip().startswith("#"):
        key, value = line.split("=", 1)
        current[key.strip()] = value.strip()

secret_key = current.get("SECRET_KEY", "")
if not secret_key or secret_key.startswith("replace-with-"):
    secret_key = secrets.token_urlsafe(48)

db_password = current.get("DB_PASSWORD", "")
if not db_password or db_password.startswith("replace-with-"):
    db_password = secrets.token_urlsafe(32)

chrome_path = current.get("CHROME_BIN", "")
if not chrome_path or not Path(chrome_path).is_file():
    chrome_path = os.environ["CHROME_PATH"]

updates = {
    "SECRET_KEY": secret_key,
    "DB_PASSWORD": db_password,
    "CHROME_BIN": chrome_path,
}

result = []
written = set()

for line in lines:
    if "=" in line and not line.lstrip().startswith("#"):
        key = line.split("=", 1)[0].strip()
        if key in updates:
            if key not in written:
                result.append(f"{key}={updates[key]}")
                written.add(key)
            continue
    result.append(line)

for key, value in updates.items():
    if key not in written:
        result.append(f"{key}={value}")

p.write_text("\n".join(result) + "\n", encoding="utf-8")
PYTHON

chmod 600 .env

echo "Environment configuration checked."
echo "--- Docker group permission ---"
getent group docker >/dev/null || fail "Docker group does not exist."

if id -nG "$SERVICE_USER" | tr ' ' '\n' | grep -qx docker; then
    echo "$SERVICE_USER is already in docker group."
else
    cat <<WARN

SECURITY WARNING:
Membership in the docker group grants privileges effectively equivalent to root.
The application service needs this access to manage its PostgreSQL container.
WARN

    read -r -p "Add $SERVICE_USER to docker group? [y/N] " answer
    case "$answer" in
        y|Y|yes|YES)
            sudo usermod -aG docker "$SERVICE_USER"
            echo "A new login session is required for this change."
            ;;
        *)
            fail "Docker group access declined. Installation stopped."
            ;;
    esac
fi

echo "--- Preparing systemd unit ---"
UNIT_TMP="$(mktemp)"
trap 'rm -f "$UNIT_TMP"' EXIT

sed \
    -e "s|@SERVICE_USER@|$SERVICE_USER|g" \
    -e "s|@PROJECT_DIR@|$PROJECT_DIR|g" \
    deploy/systemd/food-ticket.service > "$UNIT_TMP"

if grep -qE '@SERVICE_USER@|@PROJECT_DIR@' "$UNIT_TMP"; then
    fail "Systemd unit contains unresolved placeholders."
fi

sudo install -m 644 "$UNIT_TMP" /etc/systemd/system/food-ticket.service
sudo systemctl daemon-reload

rm -f "$UNIT_TMP"
trap - EXIT

echo
echo "Base installation prepared."
echo "The service has NOT been enabled or started."
echo "Database initialization must be completed first."
