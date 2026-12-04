# Órbita — assistente de IA com agentes

App macOS em que agentes de IA ("planetas") orbitam um orquestrador ("Lume"): escutam o WhatsApp, criam tarefas, organizam por projeto e geram prompts para o Claude Code. Os modelos da Anthropic são chamados pela chave de API ou, desde a fase 8, pelo Claude Code logado no Mac, no limite do plano.

O app foi construído fase a fase com o Claude Code, a partir da especificação em `docs/` (o histórico das fases fica em `docs/phases/`). Ele está pronto: a fase 9 (planetas editáveis), a última, fechou em 04/12/2026, e o trabalho daqui em diante são ajustes e implementações pedidos direto, sem fases novas.

## Como mudar com o Claude Code

1. Abra uma sessão na raiz e descreva o ajuste ou a implementação.
2. Se a mudança altera algo descrito em `docs/`, o documento muda no mesmo commit.
3. Para mudanças maiores, peça ao final: "use o subagente spec-reviewer para revisar contra o que pedi".
4. Verifique com `swift build` e `Scripts/test.sh` antes do commit.

## Onde está cada coisa

| Arquivo | Conteúdo |
| --- | --- |
| `CLAUDE.md` | Regras e comandos que o Claude Code carrega em toda sessão |
| `.claude/settings.json` | Hook que exige `swift build` passando antes de encerrar; bloqueio de leitura de segredos |
| `.claude/rules/` | Regras que só carregam ao mexer em interface, WhatsApp ou runtime |
| `.claude/agents/spec-reviewer.md` | Subagente que revisa o código contra o pedido e os contratos |
| `docs/ARCHITECTURE.md` | Arquitetura |
| `docs/CONTRACTS.md` | Tipos, JSON Schema, XPC e JSON-RPC (fonte da verdade) |
| `docs/DESIGN.md` | Tokens, componentes, estados e telas |
| `docs/AGENTS.md` | Prompts e saídas de cada agente, como o Lume escolhe nomes de planetas |
| `docs/phases/` | Histórico da construção: uma fase por arquivo, com escopo, critérios de aceite e plano |
| `docs/design/` | Imagens, versões standalone e fontes HTML das telas |
| `LICENSES/orbita-MIT.txt` | Licença MIT do Orbita antigo (`../orbita`), de onde vieram a leitura e a matemática dos limites do Claude Code (fase 7) |
