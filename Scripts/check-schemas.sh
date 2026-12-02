#!/usr/bin/env bash
# Confere na API da Anthropic se cada schema de saída estruturada do Órbita compila
# (ex.: "The compiled grammar is too large") e se a busca na web do buscador de nomes (Haiku,
# ferramenta básica) é aceita. Cada pedido pede poucos tokens e uma busca só: custa centavos.
# A chave sai do Keychain (a mesma que o app salvou) e não aparece na tela.
#
#   Scripts/check-schemas.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

ORBITA_DUMP_SCHEMAS="$OUT" "$ROOT/Scripts/test.sh" --filter "SchemaShapeTests" >/dev/null 2>&1 || {
  echo "Não consegui gerar os schemas (Scripts/test.sh --filter SchemaShapeTests)."; exit 1; }

KEY="$(security find-generic-password -s dev.orbita.assistente -a provider.anthropic -w 2>/dev/null)" || {
  echo "Sem chave da Anthropic no Keychain: salve na tela Modelos do Órbita."; exit 1; }

status=0
for file in "$OUT"/*.json; do
  base="$(basename "$file" .json)"
  name="${base%%.*}"
  model="${base#*.}"
  body="$(python3 -I - "$file" "$model" <<'PY'
import json, sys
schema = json.load(open(sys.argv[1]))
print(json.dumps({
    "model": sys.argv[2], "max_tokens": 16,
    "messages": [{"role": "user", "content": "Responda no formato pedido."}],
    "output_config": {"format": {"type": "json_schema", "schema": schema}},
}))
PY
)"
  response="$(curl -sS https://api.anthropic.com/v1/messages \
    -H "x-api-key: $KEY" -H "anthropic-version: 2026-10-21" -H "content-type: application/json" \
    -d "$body" -w $'\n%{http_code}')"
  code="${response##*$'\n'}"
  payload="${response%$'\n'*}"
  if [[ "$code" == "200" ]]; then
    echo "ok     $name ($model)"
  else
    status=1
    message="$(printf '%s' "$payload" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("error",{}).get("message","?"))' 2>/dev/null || echo "?")"
    echo "FALHOU $name ($model): $code $message"
  fi
done
# A busca de nomes: Haiku com a versão básica da ferramenta, uma busca no máximo.
search="$(curl -sS https://api.anthropic.com/v1/messages \
  -H "x-api-key: $KEY" -H "anthropic-version: 2026-10-21" -H "content-type: application/json" \
  -d '{"model":"claude-haiku-5-5","max_tokens":256,"messages":[{"role":"user","content":"Busque um exoplaneta com nome de músico."}],"tools":[{"type":"web_search_20250305","name":"web_search","max_uses":1,"allowed_domains":["wikipedia.org"]}]}' \
  -w $'\n%{http_code}')"
code="${search##*$'\n'}"
if [[ "$code" == "200" ]]; then
  echo "ok     busca na web (claude-haiku-5-5)"
else
  status=1
  message="$(printf '%s' "${search%$'\n'*}" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("error",{}).get("message","?"))' 2>/dev/null || echo "?")"
  echo "FALHOU busca na web (claude-haiku-5-5): $code $message"
fi
exit $status
