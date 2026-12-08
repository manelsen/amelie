#!/bin/sh
set -e
umask 077

: "${BRIDGE_TOKEN:?Defina BRIDGE_TOKEN com pelo menos 32 caracteres aleatórios}"
if [ "${#BRIDGE_TOKEN}" -lt 32 ]; then
  echo "BRIDGE_TOKEN deve ter pelo menos 32 caracteres aleatórios" >&2
  exit 1
fi

BRIDGE_PORT="${BRIDGE_PORT:-8080}"
GLEAM_PORT="${PORT:-4000}"

export WHATSMEOW_URL="${WHATSMEOW_URL:-http://127.0.0.1:${BRIDGE_PORT}}"
export MEDIA_TEMP_DIR="${MEDIA_TEMP_DIR:-/tmp/amelie-media}"

echo "[amelie-app] Iniciando aplicação Gleam (porta ${GLEAM_PORT})..."
exec erl \
  -pa /app/build/erlang-shipment/*/ebin \
  -eval "'amelie@@main':run(amelie)." \
  -noshell
