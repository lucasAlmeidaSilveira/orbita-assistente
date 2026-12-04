#!/usr/bin/env bash
# Monta build/Orbita.app a partir do código. Só precisa das Command Line Tools
# (xcode-select --install); não precisa do Xcode.
#
#   Scripts/build-app.sh              monta ./build/Orbita.app
#   Scripts/build-app.sh --open       monta e abre o app
#   Scripts/build-app.sh --no-bridge  monta sem o conector do WhatsApp
#
# O conector do WhatsApp (Sidecars/whatsapp-bridge) roda no Node instalado na máquina
# (22.18 ou mais novo) e é montado com o pnpm. Sem eles o app é montado sem o conector
# e avisa isso na tela do Proxima.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/build/Orbita.app"
AGENT_PLIST="dev.orbita.assistente.helper.plist"
BRIDGE_SOURCE="$ROOT/Sidecars/whatsapp-bridge"
OPEN=0
BRIDGE=1

for argument in "$@"; do
  case "$argument" in
    --open) OPEN=1 ;;
    --no-bridge) BRIDGE=0 ;;
    *) echo "opção desconhecida: $argument" >&2; exit 64 ;;
  esac
done

# O Node que o Helper vai chamar. Guarda o caminho como o shell o encontra (o atalho do
# Homebrew continua valendo depois de uma atualização; o caminho dentro do Cellar não).
NODE=""
if [[ "$BRIDGE" -eq 1 ]]; then
  NODE="$(command -v node || true)"
  if [[ -z "$NODE" ]] || ! command -v pnpm >/dev/null; then
    echo "aviso: Node ou pnpm não encontrados; o app será montado SEM o conector do WhatsApp." >&2
    BRIDGE=0
  elif ! "$NODE" -e 'const [a, b] = process.versions.node.split(".").map(Number); process.exit(a > 22 || (a === 22 && b >= 18) ? 0 : 1)'; then
    echo "aviso: o conector do WhatsApp precisa do Node 22.18 ou mais novo (achei $("$NODE" --version)); o app será montado SEM ele." >&2
    BRIDGE=0
  fi
fi

if [[ "$BRIDGE" -eq 1 ]]; then
  echo "==> Compilando o whatsapp-bridge"
  pnpm --dir "$BRIDGE_SOURCE" install --frozen-lockfile --prefer-offline --silent
  pnpm --dir "$BRIDGE_SOURCE" run --silent build
fi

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
# Ícone do app, gerado por Scripts/make-icon.swift (rode de novo só quando a marca ou os tokens mudarem).
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

# O conector vai com o código compilado e só as dependências de produção, copiadas para
# dentro do pacote (sem atalhos para o cache do pnpm).
if [[ "$BRIDGE" -eq 1 ]]; then
  echo "==> Empacotando o whatsapp-bridge"
  SIDECARS="$APP/Contents/Resources/Sidecars"
  BUNDLED="$SIDECARS/whatsapp-bridge"
  mkdir -p "$BUNDLED"
  cp -R "$BRIDGE_SOURCE/dist" "$BUNDLED/dist"
  cp "$BRIDGE_SOURCE/package.json" "$BRIDGE_SOURCE/pnpm-lock.yaml" "$BRIDGE_SOURCE/pnpm-workspace.yaml" "$BUNDLED/"
  pnpm --dir "$BUNDLED" install --prod --frozen-lockfile --prefer-offline --silent \
    --config.package-import-method=copy --config.node-linker=hoisted
  rm -f "$BUNDLED/pnpm-lock.yaml" "$BUNDLED/pnpm-workspace.yaml" "$BUNDLED/node_modules/.modules.yaml"
  rm -rf "$BUNDLED/node_modules/.pnpm"
  # Atalhos de linha de comando das dependências: não servem aqui e são os únicos links do pacote.
  find "$BUNDLED/node_modules" -name .bin -type d -prune -exec rm -rf {} +
  printf '%s\n' "$NODE" > "$SIDECARS/node-path"
fi

# Assinatura ad-hoc: basta para rodar no Mac que compilou, sem conta da Apple.
echo "==> Assinando (ad-hoc)"
codesign --force --sign - --identifier dev.orbita.assistente.helper "$APP/Contents/MacOS/OrbitaHelper"
codesign --force --sign - "$APP"

echo "==> Pronto: $APP"
if [[ "$BRIDGE" -eq 1 ]]; then
  echo "    conector do WhatsApp: $(du -sh "$APP/Contents/Resources/Sidecars" | cut -f1), Node em $NODE"
else
  echo "    sem o conector do WhatsApp"
fi

if [[ "$OPEN" -eq 1 ]]; then
  open "$APP"
fi
