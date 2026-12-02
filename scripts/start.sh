#!/usr/bin/env bash
set -Eeuo pipefail

PROJECT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT_DIR"

PYTHON="$PROJECT_DIR/.venv/bin/python"

if [[ ! -x "$PYTHON" ]]; then
    echo "Python virtual environment not found. Run scripts/install.sh first." >&2
    exit 1
fi

if [[ ! -f .env ]]; then
    echo ".env file not found. Configure it first." >&2
    exit 1
fi

if ! command -v docker >/dev/null 2>&1; then
    echo "Docker is not installed." >&2
    exit 1
fi

echo "Waiting for Docker..."
DOCKER_READY=false

for ((attempt=1; attempt<=60; attempt++)); do
    if docker info >/dev/null 2>&1; then
        DOCKER_READY=true
        break
    fi
    sleep 2
done

if [[ "$DOCKER_READY" != true ]]; then
    echo "Docker did not become ready within 120 seconds." >&2
    exit 1
fi

docker compose up -d postgres

echo "Waiting for PostgreSQL..."

for ((attempt=1; attempt<=60; attempt++)); do
    if "$PYTHON" -c 'from database import test_connection; test_connection()' >/dev/null 2>&1; then
        echo "PostgreSQL is ready. Starting Food Ticket System..."
        exec "$PYTHON" run.py
    fi
    sleep 2
done

echo "PostgreSQL did not become ready within 120 seconds." >&2
exit 1
