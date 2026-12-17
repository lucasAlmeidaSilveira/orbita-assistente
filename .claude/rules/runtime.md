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
- Pelo Kaggle, o `claude` fala só com a portaria da execução (`KaggleGate`), com um bilhete sorteado: o endereço e o token do notebook ficam no Helper, e o token só a `KaggleConnection` lê. O turno enxuto (`TurnAssembler+Lean.swift`) corta texto, nunca a marca de dado não confiável nem uma conferência.
- `git` e `gh` rodam pelo `CommandRunning`, com caminho absoluto e argumentos em lista, fora do sandbox do agente. O merge só pelo pedido do painel (`mergePullRequest` → `PullRequestService.merge`, com `--match-head-commit`), nunca pela saída de um turno; nada de `--admin`, `--auto`, push forçado, push fora de `orbita/…` ou pular ganchos.
- Consulta a banco de dados só sai do Helper depois do `ReadOnlySQL`, pelo `db-query`, numa sessão só de leitura. A conexão vem do `.env` da ficha na hora da consulta e vai ao conector pela entrada padrão: nunca é gravada, nem vai para prompt, log ou argumento de processo.
- Chamada de API só sai do Helper depois de conferida em `Company.runCalls`: a API está marcada na ficha de quem tem Rotas de API, o caminho passa no `ApiPath.isValid`, a consulta e o corpo servem, e o endereço fica no host da API (o agente chama qualquer rota dela, nunca outro endereço). Nenhuma sai no turno com mensagens do WhatsApp, e o turno que pode chamar não leva a citação da demanda. A chave sai do Keychain na hora e vai só no cabeçalho do pedido: nunca em prompt, log, banco ou argumento de processo, e a que voltar na resposta vira `[chave]`. O `claude` não ganha ferramenta de rede por causa disso: o turno segue no `--safe-mode`.
- Processo se encerra pelo PID, nunca pelo nome.
