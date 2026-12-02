#!/usr/bin/env bash
# Monta o Órbita com o código atual e abre. A cópia anterior deste projeto (app e Helper)
# é encerrada pelo build-app.sh; o outro app "Orbita" (/Applications/Orbita.app) não é tocado.
#
#   Scripts/run.sh                         monta e abre
#   Scripts/run.sh --no-bridge             monta sem o conector do WhatsApp
#   Scripts/run.sh -- --demo               depois de "--", opções do app (--demo, --screen=tarefas…)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/build/Orbita.app"

BUILD_ARGS=()
APP_ARGS=()
while [[ $# -gt 0 ]]; do
  if [[ "$1" == "--" ]]; then
    shift
    APP_ARGS=("$@")
    break
  fi
  BUILD_ARGS+=("$1")
  shift
done

"$ROOT/Scripts/build-app.sh" ${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"}

echo "==> Abrindo $APP"
# Pelo caminho, nunca pelo nome: o outro app instalado também se chama Orbita.
if [[ ${#APP_ARGS[@]} -gt 0 ]]; then
  open "$APP" --args "${APP_ARGS[@]}"
else
  open "$APP"
fi
