# Órbita — assistente de IA com agentes

App macOS em que agentes de IA ("planetas") orbitam um orquestrador ("Lume"): escutam o WhatsApp, criam tarefas, organizam por projeto e geram prompts para o Claude Code. Os modelos da Anthropic são chamados pela chave de API ou, desde a fase 8, pelo Claude Code logado no Mac, no limite do plano.

Este repositório começa só com a especificação. O código é construído fase a fase com o Claude Code.

## Como construir com o Claude Code

1. `git init && git add -A && git commit -m "Especificação inicial"`
2. Abra uma sessão nova em modo plano na raiz: `claude --permission-mode plan`
3. Cole o "Prompt sugerido" de `docs/phases/fase-1.md` (e as imagens das telas da fase).
4. Revise o plano gravado em `docs/phases/fase-1-plano.md`, ajuste e só então saia do modo plano para implementar.
5. Ao final, peça: "use o subagente spec-reviewer para revisar contra docs/phases/fase-1.md".
6. Commit, `/clear` e repita para a próxima fase.

## Onde está cada coisa

| Arquivo | Conteúdo |
| --- | --- |
| `CLAUDE.md` | Regras e comandos que o Claude Code carrega em toda sessão |
| `.claude/settings.json` | Hook que exige `swift build` passando antes de encerrar; bloqueio de leitura de segredos |
| `.claude/rules/` | Regras que só carregam ao mexer em interface, WhatsApp ou runtime |
| `.claude/agents/spec-reviewer.md` | Subagente que revisa o código contra a fase |
| `docs/ARCHITECTURE.md` | Arquitetura |
| `docs/CONTRACTS.md` | Tipos, JSON Schema, XPC e JSON-RPC (fonte da verdade) |
| `docs/DESIGN.md` | Tokens, componentes, estados e telas |
| `docs/AGENTS.md` | Prompts e saídas de cada agente, como o Lume escolhe nomes de planetas |
| `docs/phases/` | Uma fase por arquivo, com escopo, critérios de aceite e prompt |
| `docs/design/` | Imagens, versões standalone e fontes HTML das telas |
| `LICENSES/orbita-MIT.txt` | Licença MIT do Orbita antigo (`../orbita`), de onde vieram a leitura e a matemática dos limites do Claude Code (fase 7) |
