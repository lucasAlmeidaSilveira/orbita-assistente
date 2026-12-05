---
paths:
  - "Sidecars/whatsapp-bridge/**"
  - "Sources/OrbitaConnectors/**"
---
# Regras do conector WhatsApp

- O bridge é somente leitura. A superfície JSON-RPC é exatamente a de `docs/CONTRACTS.md`; nenhum método que envie, edite, apague, marque como lida ou reaja a mensagens.
- Existe um teste que falha se a superfície RPC ganhar métodos novos fora da lista. Não o desative.
- O `ListenFilter` roda em Swift, antes de gravar ou enviar qualquer coisa a um modelo: só passa a mensagem de conversa que algum agente escuta e que não está em "Nunca ler". Mensagem filtrada é descartada em memória.
- Nunca registre o conteúdo de mensagens, nem nomes de contatos, em logs de depuração.
