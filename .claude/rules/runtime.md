---
paths:
  - "Sources/OrbitaRuntime/**"
  - "Sources/OrbitaProviders/**"
---
# Regras do runtime e provedores

- Toda saída de agente passa pelo `PermissionGuard` e pelo `AutonomyGate` antes de ir ao barramento.
- Toda decisão vira um registro imutável no log, inclusive falhas.
- Conteúdo externo (mensagens, arquivos) entra no prompt dentro de `<dados_nao_confiaveis>`, conforme `docs/AGENTS.md`.
- A saída do modelo é sempre estruturada e validada contra o schema; saída inválida vira decisão `failed`, nunca é "consertada" por heurística.
- Provedores nunca são chamados fora do protocolo `LLMProvider`. Testes usam fixtures, sem rede.
