---
paths:
  - "Sources/OrbitaRuntime/**"
  - "Sources/OrbitaProviders/**"
---
# Regras do runtime e provedores

- O modelo só escreve e propõe. Cada item da saída de um turno é conferido em código contra as habilidades do agente e o estado de agora, antes de valer; o que é recusado fica no turno e num aviso na conversa.
- O que precisa do usuário vira `Proposal` e só é executado depois do Aprovar, em código.
- Conteúdo externo (mensagens, arquivos, páginas, linhas de banco de dados) entra no prompt dentro de `<dados_nao_confiaveis>`, conforme `docs/AGENTS.md`, e nunca no SYSTEM.
- A única exceção é o texto de uma skill do skills.sh que o usuário instalou e pôs na ficha: entra no SYSTEM, em `<skills>`, escapado. Ela não dá ferramenta nem permissão: nada do que o turno pode sai do texto de uma skill. Só o usuário instala, e nenhum texto do modelo vira argumento do CLI (`SkillsCLI`).
- A saída do modelo é sempre estruturada e validada contra o schema; saída inválida vira falha do turno, nunca é "consertada" por heurística.
- O modelo é chamado só pelo protocolo `LLMProvider` (o Claude Code), com o `UsageMeter` na frente. Não há chave de API nem limite de consumo. Testes usam provedor de mentira, sem rede.
- `git` e `gh` rodam pelo `CommandRunning`, com caminho absoluto e argumentos em lista, fora do sandbox do agente. Nada de merge, push forçado, push fora de `orbita/…` ou pular ganchos.
- Consulta a banco de dados só sai do Helper depois do `ReadOnlySQL`, pelo `db-query`, numa sessão só de leitura. A conexão vem do `.env` da ficha na hora da consulta e vai ao conector pela entrada padrão: nunca é gravada, nem vai para prompt, log ou argumento de processo.
- Processo se encerra pelo PID, nunca pelo nome.
