#!/usr/bin/env bash
# Monta build/Orbita.app a partir do código. Só precisa das Command Line Tools
# (xcode-select --install); não precisa do Xcode.
#
#   Scripts/build-app.sh          monta ./build/Orbita.app
#   Scripts/build-app.sh --open   monta e abre o app
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/build/Orbita.app"
AGENT_PLIST="dev.orbita.assistente.helper.plist"
OPEN=0

for argument in "$@"; do
  case "$argument" in
    --open) OPEN=1 ;;
    *) echo "opção desconhecida: $argument" >&2; exit 64 ;;
  esac
done

echo "==> Compilando (release)"
swift build --package-path "$ROOT" -c release --product Orbita
swift build --package-path "$ROOT" -c release --product OrbitaHelper
BIN="$(swift build --package-path "$ROOT" -c release --show-bin-path)"

# Encerra só as cópias deste pacote, para o launchd subir o Helper novo na próxima conexão:
# o app pelo caminho completo do binário e o Helper pelo rótulo do LaunchAgent.
# Nunca pelo nome: o outro app "Orbita" (/Applications/Orbita.app) tem o mesmo nome de processo.
pkill -f "^$APP/Contents/MacOS/Orbita( |$)" 2>/dev/null || true
launchctl kill SIGTERM "gui/$(id -u)/dev.orbita.assistente.helper" 2>/dev/null || true

echo "==> Montando Orbita.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Library/LaunchAgents"
cp "$BIN/Orbita" "$BIN/OrbitaHelper" "$APP/Contents/MacOS/"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/$AGENT_PLIST" "$APP/Contents/Library/LaunchAgents/$AGENT_PLIST"

# Recursos em Contents/Resources (os bundles do SwiftPM na raiz do .app quebrariam a assinatura).
cp -R "$ROOT/Sources/OrbitaDesign/Fonts" "$APP/Contents/Resources/Fonts"
cp -R "$ROOT/Sources/OrbitaRuntime/Prompts" "$APP/Contents/Resources/Prompts"
cp -R "$ROOT/Resources/sample-manifests" "$APP/Contents/Resources/sample-manifests"
cp "$ROOT/Resources/sample-trajectories.json" "$APP/Contents/Resources/sample-trajectories.json"

# Assinatura ad-hoc: basta para rodar no Mac que compilou, sem conta da Apple.
echo "==> Assinando (ad-hoc)"
codesign --force --sign - --identifier dev.orbita.assistente.helper "$APP/Contents/MacOS/OrbitaHelper"
codesign --force --sign - "$APP"

echo "==> Pronto: $APP"

if [[ "$OPEN" -eq 1 ]]; then
  open "$APP"
fi
