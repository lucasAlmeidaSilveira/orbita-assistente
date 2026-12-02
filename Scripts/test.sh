#!/usr/bin/env bash
# Roda os testes. Com o Xcode instalado, `swift test` puro funciona. Só com as
# Command Line Tools, o SwiftPM compila os testes mas NÃO os executa (e sai com 0),
# porque não acha o Swift Testing sozinho; por isso os caminhos vão à mão.
#
#   Scripts/test.sh                         todos os testes
#   Scripts/test.sh --filter NomeDoTeste    um teste ou suíte
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEVELOPER_DIR_PATH="$(xcode-select -p)"

if [[ "$DEVELOPER_DIR_PATH" == *CommandLineTools* ]]; then
  FRAMEWORKS="$DEVELOPER_DIR_PATH/Library/Developer/Frameworks"
  exec swift test --package-path "$ROOT" \
    -Xswiftc -F -Xswiftc "$FRAMEWORKS" \
    -Xswiftc -plugin-path -Xswiftc "$DEVELOPER_DIR_PATH/usr/lib/swift/host/plugins/testing" \
    -Xlinker -F -Xlinker "$FRAMEWORKS" \
    -Xlinker -rpath -Xlinker "$FRAMEWORKS" \
    -Xlinker -rpath -Xlinker "$DEVELOPER_DIR_PATH/Library/Developer/usr/lib" \
    "$@"
fi

exec swift test --package-path "$ROOT" "$@"
