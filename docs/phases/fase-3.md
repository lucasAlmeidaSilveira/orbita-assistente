# Fase 3 — Kepler e Galileo

## Objetivo
Um pedido no WhatsApp vira tarefa no projeto certo e, se exigir código, um prompt que você cola no Claude Code sem editar.

## Ler antes
`docs/CONTRACTS.md` seção 5, `docs/AGENTS.md` (Kepler, Galileo), `docs/DESIGN.md` (PromptEditor, GapCard), `docs/design/source/Tarefa.dc.html`.

## Escopo
1. Projetos com pessoas, sinais, repositório local e stack (detecção simples por arquivos: `package.json`, `Package.swift`, etc.).
2. Agente Kepler: classificação por projeto, duplicatas, `needsApproval` para mover/mesclar.
3. Trajetórias nativas: Proxima → Kepler (`task`), Kepler → Galileo (`task` com `needsCode`).
4. Agente Galileo: lê `CLAUDE.md` e a árvore do repositório (permissão `readRepository`), gera `CodePrompt` com seções fixas e lacunas.
5. Tela de Tarefas completa: lista por projeto, detalhe com origem, andamento, prompt editável com versões, lacunas que atualizam o prompt, contexto usado.
6. Ações: Copiar (⌘C), Abrir no Claude Code (Terminal na pasta do repositório rodando `claude` com o prompt; `--permission-mode plan` se o toggle estiver ligado).

## Herdado da fase 1
- `AgentOutput.Item` ainda não aceita `codePrompt`: hoje a saída do Galileo viraria decisão `failed`. Falta o item, o schema e a conversão de `{ markdown, gaps, context }` (o que o modelo devolve, `AGENTS.md`) para `CodePromptPayload` (que tem `taskID`).

## Critérios de aceite
- Tarefa com pessoas/sinais de um projeto cai nele; sem correspondência, Caixa geral.
- Tarefa duplicada é ignorada com o motivo no log.
- Prompt sempre tem as 5 seções na ordem; nada inventado vira lacuna marcada ⟨…⟩.
- Responder uma lacuna gera nova versão do prompt sem o marcador.
- "Abrir no Claude Code" abre o Terminal na pasta certa com o prompt carregado.

## Prompt sugerido
> Leia `docs/phases/fase-3.md` e os arquivos citados. Planeje em `docs/phases/fase-3-plano.md`.
