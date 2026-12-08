#!/bin/sh
set -e
umask 077

: "${BRIDGE_TOKEN:?Defina BRIDGE_TOKEN com pelo menos 32 caracteres aleatórios}"
if [ "${#BRIDGE_TOKEN}" -lt 32 ]; then
  echo "BRIDGE_TOKEN deve ter pelo menos 32 caracteres aleatórios" >&2
  exit 1
fi

export BRIDGE_PORT="${BRIDGE_PORT:-8080}"
export BRIDGE_HOST="${BRIDGE_HOST:-127.0.0.1}"
export BRIDGE_DB_PATH="${BRIDGE_DB_PATH:-/data/bridge/whatsapp.db}"
export GLEAM_URL="${GLEAM_URL:-http://127.0.0.1:${PORT:-4000}/webhook}"
export MEDIA_TEMP_DIR="${MEDIA_TEMP_DIR:-/tmp/amelie-media}"

mkdir -p "$(dirname "$BRIDGE_DB_PATH")"

echo "[amelie-bridge] Iniciando bridge whatsmeow (${BRIDGE_HOST}:${BRIDGE_PORT})..."
exec /usr/local/bin/amelie-bridge
