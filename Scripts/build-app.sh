#!/usr/bin/env bash
# Monta build/Orbita.app a partir do código. Só precisa das Command Line Tools
# (xcode-select --install); não precisa do Xcode.
#
#   Scripts/build-app.sh              monta ./build/Orbita.app
#   Scripts/build-app.sh --open       monta e abre o app
#   Scripts/build-app.sh --no-bridge  monta sem o conector do WhatsApp
#
# Os conectores (Sidecars/whatsapp-bridge e Sidecars/db-query, o das consultas a banco de dados)
# rodam no Node instalado na máquina (22.18 ou mais novo) e são montados com o pnpm. Sem eles o
# app é montado sem os conectores: os Ajustes avisam no cartão do WhatsApp, e a consulta de um
# agente a um banco volta com o aviso de que o conector não está instalado.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/build/Orbita.app"
AGENT_PLIST="dev.orbita.assistente.helper.plist"
BRIDGE_SOURCE="$ROOT/Sidecars/whatsapp-bridge"
DATABASE_SOURCE="$ROOT/Sidecars/db-query"
OPEN=0
BRIDGE=1
DATABASE=1

for argument in "$@"; do
  case "$argument" in
    --open) OPEN=1 ;;
    --no-bridge) BRIDGE=0 ;;
    *) echo "opção desconhecida: $argument" >&2; exit 64 ;;
  esac
done

# O Node que o Helper vai chamar. Guarda o caminho como o shell o encontra (o atalho do
# Homebrew continua valendo depois de uma atualização; o caminho dentro do Cellar não).
NODE="$(command -v node || true)"
if [[ -z "$NODE" ]] || ! command -v pnpm >/dev/null; then
  echo "aviso: Node ou pnpm não encontrados; o app será montado SEM os conectores (WhatsApp e banco de dados)." >&2
  BRIDGE=0
  DATABASE=0
elif ! "$NODE" -e 'const [a, b] = process.versions.node.split(".").map(Number); process.exit(a > 22 || (a === 22 && b >= 18) ? 0 : 1)'; then
  echo "aviso: os conectores precisam do Node 22.18 ou mais novo (achei $("$NODE" --version)); o app será montado SEM eles." >&2
  BRIDGE=0
  DATABASE=0
fi

if [[ "$BRIDGE" -eq 1 ]]; then
  echo "==> Compilando o whatsapp-bridge"
  pnpm --dir "$BRIDGE_SOURCE" install --frozen-lockfile --prefer-offline --silent
  pnpm --dir "$BRIDGE_SOURCE" run --silent build
fi
if [[ "$DATABASE" -eq 1 ]]; then
  echo "==> Compilando o db-query"
  pnpm --dir "$DATABASE_SOURCE" install --frozen-lockfile --prefer-offline --silent
  pnpm --dir "$DATABASE_SOURCE" run --silent build
fi

echo "==> Compilando (release)"
swift build --package-path "$ROOT" -c release --product Orbita
swift build --package-path "$ROOT" -c release --product OrbitaHelper
BIN="$(swift build --package-path "$ROOT" -c release --show-bin-path)"

# Encerra só as cópias deste pacote, para o launchd subir o Helper novo na próxima conexão:
# o app pelo caminho completo do binário e o Helper pelo rótulo do LaunchAgent.
# Nunca pelo nome: a cópia instalada (/Applications/Orbita.app) tem o mesmo nome de processo.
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
# Ícone do app, gerado por Scripts/make-icon.swift (rode de novo só quando a marca ou os tokens mudarem).
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

# Um conector vai com o código compilado e só as dependências de produção, copiadas para
# dentro do pacote (sem atalhos para o cache do pnpm).
SIDECARS="$APP/Contents/Resources/Sidecars"
bundle_sidecar() {
  local source="$1" bundled="$SIDECARS/$(basename "$1")"
  echo "==> Empacotando o $(basename "$source")"
  mkdir -p "$bundled"
  cp -R "$source/dist" "$bundled/dist"
  cp "$source/package.json" "$source/pnpm-lock.yaml" "$source/pnpm-workspace.yaml" "$bundled/"
  pnpm --dir "$bundled" install --prod --frozen-lockfile --prefer-offline --silent \
    --config.package-import-method=copy --config.node-linker=hoisted
  rm -f "$bundled/pnpm-lock.yaml" "$bundled/pnpm-workspace.yaml" "$bundled/node_modules/.modules.yaml"
  rm -rf "$bundled/node_modules/.pnpm"
  # Atalhos de linha de comando das dependências: não servem aqui e são os únicos links do pacote.
  find "$bundled/node_modules" -name .bin -type d -prune -exec rm -rf {} +
  printf '%s\n' "$NODE" > "$SIDECARS/node-path"
}
if [[ "$BRIDGE" -eq 1 ]]; then bundle_sidecar "$BRIDGE_SOURCE"; fi
if [[ "$DATABASE" -eq 1 ]]; then bundle_sidecar "$DATABASE_SOURCE"; fi

# Assinatura ad-hoc: basta para rodar no Mac que compilou, sem conta da Apple.
echo "==> Assinando (ad-hoc)"
codesign --force --sign - --identifier dev.orbita.assistente.helper "$APP/Contents/MacOS/OrbitaHelper"
codesign --force --sign - "$APP"

echo "==> Pronto: $APP"
if [[ "$BRIDGE" -eq 1 ]]; then
  echo "    conector do WhatsApp: $(du -sh "$SIDECARS/whatsapp-bridge" | cut -f1), Node em $NODE"
else
  echo "    sem o conector do WhatsApp"
fi
if [[ "$DATABASE" -eq 1 ]]; then
  echo "    conector de banco de dados: $(du -sh "$SIDECARS/db-query" | cut -f1)"
else
  echo "    sem o conector de banco de dados"
fi

if [[ "$OPEN" -eq 1 ]]; then
  open "$APP"
fi
