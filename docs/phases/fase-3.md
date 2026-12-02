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

## Herdado da fase 2
- O consumidor interno de tarefas já transforma cada evento `task` publicado em `TaskItem` e, quando outro agente publica uma tarefa da mesma correlação, atualiza a existente e acrescenta o agente à origem. Falta o Kepler do outro lado e a trajetória Proxima → Kepler; hoje o projeto vem só do `projectHint` do Proxima (nome do projeto, sem acento nem maiúsculas) ou cai na Caixa geral.
- Projetos têm nome, pessoas e sinais, editados na tela do Proxima. `repositoryPath` e `stack` existem no tipo e no banco, mas nenhuma tela os edita ainda.
- A tela de Tarefas mostra a lista por projeto e um detalhe simples (origem, prazo, concluir). `needsCode` já aparece como etiqueta; os estados `generatingPrompt`, `promptReady` e `inProgress` existem no tipo e ainda não têm texto na lista.
- No log, a etiqueta de alerta não distingue URGENTE de ATENÇÃO: a `DecisionEntry` não leva a urgência da saída. Entra com o Draugr.
- `ManifestFieldRow` (citado no "Ler antes" da fase 2) não foi criado: nenhuma tela da fase 2 o usa. Fica para o Lançar (fase 4).
- "Lume propõe uma regra nova" é escrito pelo modelo do próprio agente corrigido; o cartão "Lume sugere: escutar Fulano" ficou de fora. Os dois passam ao Lume na fase 4.
- A lista de pessoas de um grupo ("Só Thiago e Ana") oferece as conversas diretas conhecidas: o contrato do bridge não tem um método para listar participantes.

## Critérios de aceite
- Tarefa com pessoas/sinais de um projeto cai nele; sem correspondência, Caixa geral.
- Tarefa duplicada é ignorada com o motivo no log.
- Prompt sempre tem as 5 seções na ordem; nada inventado vira lacuna marcada ⟨…⟩.
- Responder uma lacuna gera nova versão do prompt sem o marcador.
- "Abrir no Claude Code" abre o Terminal na pasta certa com o prompt carregado.

## Prompt sugerido
> Leia `docs/phases/fase-3.md` e os arquivos citados. Planeje em `docs/phases/fase-3-plano.md`.
