# Órbita como empresa: desenho e implementação

Decidido com o Lucas em 04/12/2026. Troca o miolo do app: sai o modelo de trajetórias (evento → agente classifica → próxima etapa) e entra uma equipe de agentes que conversam, dividem demandas e fazem propostas.

Este documento guarda tudo: o porquê, as decisões, o desenho e o plano de implementação. Qualquer sessão consegue implementar a partir dele. Enquanto o trabalho anda, ele prevalece sobre `ARCHITECTURE.md`, `CONTRACTS.md`, `DESIGN.md` e `AGENTS.md` no que for da empresa. Cada etapa leva a sua parte para esses documentos, e este arquivo sai na última etapa.

Tela de referência: `design/standalone/empresa.html` (imagem em `design/empresa.png`).

## Por que mudar

O Órbita de 04/12/2026 é uma **linha de montagem de eventos**. Chega uma mensagem, um agente classifica com uma saída fixa (`verdict`, `confidence`, `outputs`), passa pelo portão de autonomia e segue pela trajetória até o próximo agente. Os agentes não conversam entre si, e cada capacidade virou um campo com tela própria: órbita, gatilho, fontes, filtros, saídas, permissões, trajetórias, prévia, teste no histórico e log com correções.

O Lucas não gostou do rumo. Ele quer:
- um app multiagente em que cada agente tenha uma função, como numa empresa, com responsabilidade e habilidades;
- interface simples, com a configuração feita por prompt e contexto, não por formulário;
- agentes livres, que conversam entre si e definem propostas juntos;
- criar agentes pelo Lume e conversar com cada um separadamente;
- agentes que leem mensagens, que são engenheiros de prompt, que mudam código, fazem commit e abrem PR.

Uma empresa não cabe em trajetórias. Por isso o miolo é trocado, e não ajustado.

## Decisões do Lucas (04/12/2026)

- **Mesmo app, miolo novo.** O tema de planetas fica: cada agente é um planeta, o Lume é a estrela.
- **A equipe começa do zero:** Proxima, Kepler e Galileo saem. O Lume fica.
- **Tudo pelo Claude Code** (plano), sem chave de API: "é muito custoso". Saem do app a chave da Anthropic, o OpenAI e o Ollama.
- **Liberdade:**
  - conversar, ler e pesquisar são livres;
  - **antes de alterar código, o agente pede permissão**;
  - com a permissão, commit, subir a branch e abrir PR são livres;
  - **o merge é só do Lucas.**
- **Expediente:** uma chave geral.
  - Desligada, os agentes só recebem e guardam.
  - O Lume e a conversa direta com um agente respondem mesmo com ela desligada.
  - Ao ligar, eles trabalham no acumulado e no que vier depois.
- **Trava contra conversa em círculo:** aceita.
- **Demandas e liderança.** O Lucas quer poder criar:
  - um agente que vai guardando as demandas;
  - um tech lead, que entende as demandas e orienta os outros sobre as prioridades.

  Os próprios agentes decidem o que fazer primeiro. Ele também pede demanda ou informação direto ao Lume. "O Órbita precisa comportar todas essas ideias": a plataforma dá as peças, e os papéis são agentes que ele cria, sem código por agente.

Continua valendo, de antes:
- nunca ler o token do Claude Code;
- o bridge do WhatsApp é somente leitura;
- mensagem de fora entra como dado não confiável;
- permissão é conferida em código, não só no prompt;
- nada chama o modelo por efeito de tela (abrir, digitar);
- não há limite de consumo.

## As peças

### Agente (planeta)

| Campo | O que é |
| --- | --- |
| Nome | Nome de planeta, como hoje |
| Cargo | Uma linha: "Tech lead", "Engenharia de prompt" |
| Contexto | Texto livre: responsabilidade, como trabalha, com quem fala, o que decide sozinho. É o que define o agente |
| Habilidades | Lista curta do catálogo abaixo, conferida em código |
| Modelo | Um do catálogo do Claude Code (`ModelCatalog`: Haiku 5.5, Sonnet 5.5 ou Fable 5.2; novo agente sai com o Sonnet), e o esforço |
| Memória | Texto que o próprio agente reescreve ao fim de um turno (o que aprendeu, combinados). O Lucas lê e edita na ficha |
| Escuta | Só com Ler WhatsApp: as conversas que ele recebe |
| Repositórios | Só com Código: as pastas que ele pode ler |
| Rotina | Opcional: um horário em que ele acorda sozinho ("dias úteis 9h") |
| Cor | A cor da esfera (ciano, violeta, verde, âmbar) |

Não existem mais órbita, gatilho, filtros, saídas, trajetórias, regras numeradas, prévia nem teste no histórico. Escutar um grupo ou rodar às 9h se diz ao Lume, que grava a escuta ou a rotina. O resto vai no contexto, em texto.

**Quem cria e muda.** O Lucas, conversando com o Lume (cartão com Confirmar, como hoje) ou editando a ficha. Um agente com a habilidade Prompts só propõe, e a proposta passa pelo Lucas.

### Manual da empresa

Um texto só, que todo agente lê. Diz quem é o Lucas, os projetos, os repositórios, as prioridades da casa e como ele gosta que as coisas sejam feitas. Ele edita direto, ou pede ao Lume.

### Demanda

O quadro de trabalho da empresa, compartilhado por todos.

| Campo | O que é |
| --- | --- |
| Título e descrição | O que precisa ser feito |
| Origem | O Lucas, o Lume, um agente ou uma mensagem do WhatsApp (com a citação) |
| Prioridade | Urgente, alta, normal ou baixa |
| Responsável | Um agente, ou ninguém |
| Estado | Nova (sem responsável), na fila, em andamento, pede você, concluída, descartada |
| Ligações | A conversa da demanda, as propostas e o PR |

- **Criar e comentar:** qualquer agente, o Lucas e o Lume.
- **Priorizar, atribuir, concluir, descartar:** quem tem a habilidade Coordenar, e o Lucas sempre.
- **Demanda nova sem responsável:** com o expediente ligado, acorda quem tem Coordenar. Sem ninguém com Coordenar, ela fica para o Lucas, na lista.
- **O que fazer primeiro:** cada turno de um agente traz as demandas dele em ordem de prioridade. Ele escolhe, e o contexto dele (ou o tech lead) diz como.
- **Depois do merge:** o Lucas conclui a demanda, ou o responsável confere o PR (`gh pr view`, pelo Helper) no próximo turno e conclui. Nada fica consultando o GitHub sozinho.

Como as ideias do Lucas viram agentes:

| Ideia | Como fica |
| --- | --- |
| Agente que guarda as demandas | Ler WhatsApp; o contexto diz "transforme pedidos em demandas, com a citação" |
| Tech lead que orienta as prioridades | Coordenar (e Código, para ler); o contexto diz como priorizar e a quem passar |
| Agentes decidem o que fazer primeiro | As demandas de cada um chegam em ordem; o tech lead reordena e conversa com eles |
| Pedir demanda ou informação ao Lume | O Lume cria a demanda no quadro ou responde sobre o estado da empresa |
| Engenheiro de prompt | Prompts: lê o contexto dos outros e propõe mudanças |
| Dev que abre PR | Código |

### Conversa

- **Direta:** o Lucas e um agente. Sempre responde, com o expediente ligado ou não.
- **De equipe:** um tema, participantes e, se houver, a demanda. Abre quando alguém (o Lucas, o Lume ou um agente) chama colegas. Toda demanda em andamento tem a sua.

Quem é chamado com `@nome` entra na conversa e acorda. Mensagem sem `@` não acorda ninguém: é o que impede o "obrigado" → "de nada" sem fim. O Lucas escreve em qualquer conversa; sem `@`, a mensagem dele acorda quem abriu a conversa.

### Proposta

O que precisa do Lucas, em cartão na conversa e na lista Propostas.

| Tipo | O que o Aprovar faz (em código, no Helper) |
| --- | --- |
| Alteração de código | Cria a worktree e a branch da demanda e libera o agente para editar nela (ver Código) |
| Mudar o contexto de um agente | Grava o texto novo (o cartão mostra a diferença) |
| Criar agente | Cria o agente com a ficha proposta |
| Decisão | Só registra a resposta; serve para "posso seguir assim?" |

A resposta é **Aprovar**, **Recusar** ou **Comentar**. O comentário vai para a conversa e acorda quem propôs. O modelo nunca executa nada: ele propõe, e o Helper confere e executa depois do clique.

### Expediente

- **Desligado:** ninguém trabalha por conta própria. O que chega fica guardado como pendência de cada agente: mensagens do WhatsApp que ele escuta, menções, demandas atribuídas, propostas respondidas, rotinas que venceram. O Lume e as conversas diretas respondem; o turno de uma conversa direta com o expediente desligado leva só essa conversa, e o resto continua guardado.
- **Ligado:** cada agente com pendência ganha **um turno com tudo o que acumulou** (não um turno por mensagem) e segue com o que vier.
- A chave fica no cabeçalho e na barra de menus. A primeira subida da versão nova começa desligada.

### Trava contra conversa em círculo

Numa conversa de equipe, 20 mensagens seguidas de agentes pausam a conversa quando nesse tempo não houve proposta, mudança de demanda nem mensagem do Lucas. Ela aparece para ele como "pausada", e a mensagem dele ou "Continuar" a destrava. Não é limite de consumo: os limites de consumo saíram em 04/12/2026 e não voltam.

## Habilidades

| Habilidade | O que dá | Conferido em código como |
| --- | --- | --- |
| Conversar (todos) | Mandar mensagem, chamar colegas, abrir conversa, criar e comentar demanda, propor, reescrever a própria memória | O Helper valida cada ação da saída do turno: conversa e demanda existem, quem foi chamado existe |
| Coordenar | Priorizar, atribuir, concluir e descartar demandas | O Helper recusa essas ações sem a habilidade |
| Ler WhatsApp | Recebe as mensagens das conversas que escuta e lê o histórico delas | `ListenFilter` e "Nunca ler" de hoje; o bridge segue sem envio; mensagens como dados não confiáveis |
| Web | Pesquisar e ler páginas | `--tools` com `WebSearch` e `WebFetch` |
| Código | Ler os repositórios livremente; alterar só com proposta aprovada | Abaixo |
| Prompts | Ler o contexto e a memória dos outros agentes; propor mudanças | O Helper só entrega o texto dos outros a quem tem; mudança sempre vira proposta |

### Código, passo a passo

1. **Ler.** Sem pedir nada, o agente lê os repositórios dele com `Read`, `Glob` e `Grep`. As pastas entram em `--add-dir`, e em `denyWrite` no sandbox.
2. **Propor.** Antes de mudar qualquer arquivo, ele manda uma proposta de alteração com o repositório, a demanda, o que muda, o plano, como vai testar e os sites de que os testes precisam (normalmente nenhum).
3. **Aprovado.** O Helper faz `git fetch` e cria a worktree irmã (`<repo>-<planeta>-<demanda>`). A branch é `orbita/<planeta>/<demanda>`, a partir da branch padrão do `origin`. Ele guarda a liberação ligada à demanda.
4. **Trabalhar.** Os turnos dessa demanda rodam com a pasta da execução na worktree.
   - `Edit` e `Write` valem só lá.
   - O `Bash` roda no sandbox do Claude Code. Ele escreve só na worktree e no `.git` do repositório (onde a worktree guarda objetos e refs), e não lê as pastas protegidas de hoje (`.ssh`, `.config`, `Library/Keychains` e as outras de `ToolRunSetup`).
   - Não há rede, a não ser os sites aprovados.
   - Os commits saem com a identidade do git do Lucas (`~/.gitconfig`), sem linha de coautoria.
5. **PR.** Ao terminar, o agente pede o PR na saída do turno. O Helper, fora do sandbox:
   - confere que a branch é a liberada e tem commits à frente da padrão;
   - faz `git push origin <branch>`, nunca na branch padrão e nunca com `--force`;
   - roda `gh pr create`, sem menção a Claude na descrição.

   O link vai para a conversa, e a demanda fica "pede você".
6. **Revisão.** Um comentário do Lucas na conversa acorda o agente, que continua na mesma branch, e o Helper sobe de novo. A liberação vale até a demanda ser concluída ou descartada. Nesse momento, o Helper remove a worktree e mantém a branch.
7. **Merge.** Só o Lucas, no GitHub. O Órbita não tem função de merge, do mesmo jeito que o bridge não tem função de envio. Sugestão: proteger a branch padrão no GitHub, como segunda trava.

Mudar outro repositório é outra proposta.

## Lume

A estrela: recepção e RH da empresa. Responde sempre, com o expediente ligado ou não.

- Cria e muda agentes conversando, com cartão de Confirmar. Antes do cartão, faz uma entrevista curta: o que o agente decide sozinho, quem ele chama, um exemplo de trabalho bem feito.
- Recebe demandas do Lucas e põe no quadro, já atribuídas se ele disser a quem.
- Responde sobre a empresa: o que cada um está fazendo, como está uma demanda, o que foi decidido. O estado vai montado em código, e o detalhe ele lê quando pede, como o painel do Lume de hoje.
- Edita o manual, com cartão de Confirmar.
- Não faz o trabalho da equipe: o que é trabalho vira demanda.

## Como um turno roda

**O que acorda um agente:**
- ser chamado com `@`;
- uma mensagem do Lucas na conversa direta;
- uma demanda atribuída a ele ou mudada por outro;
- uma proposta dele respondida;
- mensagens do WhatsApp que ele escuta, depois de a conversa ficar 3 minutos sem mensagem nova (no máximo 30 minutos de espera);
- a rotina;
- demanda nova sem responsável, para quem tem Coordenar.

**Pendências.** Ficam numa tabela do banco e sobrevivem a reinício. Um agente roda um turno por vez, e o turno leva todas as pendências dele.

**Invocação.** Um `claude -p` por turno, montado em argumentos fixos como o planeta com ferramentas de hoje (`ClaudeCodeInvocation+Tools.swift`, testado na versão 2.1.337):
- `--tools` e `--allowedTools` saem das habilidades;
- `--restricted`, `--safe-mode`, `--permission-mode dontAsk`, `--strict-mcp-config` e `--no-session-persistence`;
- o sandbox vai por `--settings`;
- a saída sai por `--json-schema`.

No trabalho de código, o Helper lê o `CLAUDE.md` da raiz da worktree e põe no SYSTEM, porque o `--safe-mode` não o carrega.

No máximo 3 processos ao mesmo tempo, por ordem de chegada (hoje são 2). O prazo é de 5 min por turno e de 30 min no trabalho de código. Com o plano esgotado, tudo espera a volta, como hoje (`LLMProvider.pause`).

**Contexto, montado em código a cada turno.** Não há sessão do Claude Code, então nada se acumula em `~/.claude`.
- **SYSTEM:** como a empresa funciona e o formato da saída (`Prompts/empresa.md`), o contexto do agente, o manual, a equipe (nome, cargo e habilidades de cada um, para saber a quem chamar), a memória dele e, no código, o `CLAUDE.md`. Esse trecho se repete entre turnos e vai para o cache.
- **USER:**
  - as pendências;
  - as demandas dele em ordem;
  - as últimas 30 mensagens de cada conversa em que foi chamado;
  - as mensagens do WhatsApp, dentro de `<dados_nao_confiaveis>`.

**Saída.** O modelo cita conversas, demandas e mensagens por referência curta (`c3`, `d12`, `m4`), que o código troca pelos ids e recusa quando não existem.

```json
{
  "messages": [{ "conversation": "c3", "text": "…", "mentions": ["Kepler"] }],
  "newConversations": [{ "topic": "…", "with": ["Kepler", "Galileo"], "demand": "d12", "text": "…" }],
  "demandUpdates": [{ "demand": "d12", "priority": "high", "assignee": "Galileo", "state": "queued", "comment": "…" }],
  "newDemands": [{ "title": "…", "details": "…", "priority": "normal", "quote": "m4" }],
  "proposals": [{ "kind": "code", "demand": "d12", "repository": "orbita-assistente", "summary": "…", "plan": "…", "testing": "…", "sites": [] }],
  "pullRequest": { "demand": "d12", "title": "…", "body": "…" },
  "memory": "texto novo inteiro, ou null"
}
```

O Helper confere cada item contra as habilidades e o estado de agora. Executa o que vale e registra na conversa, com o motivo, o que recusou.

## Interface

```
┌ Órbita ── EXPEDIENTE LIGADO ● ──────────────────────────────── ⌘K ┐
│ ✦ Lume           │ # Lume cria agentes vagos                      │
│                  │ D4 · ALTA · IO · EM ANDAMENTO                  │
│ EQUIPE           │                                                │
│ ● Ceres  lead    │ Ceres: @Titã, olha o prompt do Lume…           │
│ ● Titã   prompts │ Titã: Três problemas: …                        │
│ ◐ Io     dev     │ Io: A ficha segura. Preciso mexer no código:   │
│ ○ Europa demandas│ ┌ Proposta · alteração de código ───────────┐  │
│                  │ │ orbita-assistente → orbita/io/d4          │  │
│ Demandas    7    │ │ Aprovar   Recusar   Comentar              │  │
│ Propostas   2    │ └───────────────────────────────────────────┘  │
│ CONVERSAS        │                                                │
│ # Lume cria…     │ [ escreva… @ para chamar alguém ]              │
└──────────────────┴────────────────────────────────────────────────┘
```

- **Cabeçalho:** marca, a chave do expediente (com quantas pendências estão guardadas quando desligada) e o ⌘K.
- **Barra lateral:**
  - o Lume;
  - a equipe, com o cargo e o estado em texto ("trabalhando", "em espera", "pede você", "N guardadas");
  - Demandas e Propostas, com as contagens;
  - as conversas recentes;
  - Ajustes.
- **Centro:** a conversa escolhida. As propostas aparecem nela como cartões.
- **Ficha do agente** (clique no nome): cargo, contexto, habilidades em chips, escuta e repositórios (só com a habilidade), modelo, rotina, memória e o botão da conversa direta.
- **Demandas:** lista por prioridade com estado, responsável e origem. O clique abre a conversa da demanda.
- **Propostas:** a lista do que pede o Lucas. Cada cartão leva à sua conversa.
- **Ajustes** (no lugar de Fontes e Modelos): WhatsApp (QR, conectar, Nunca ler, retenção, transcrição), Claude Code (estado e login), o manual da empresa e Abrir ao iniciar sessão.
- **Barra de menus:** os limites do Claude Code (como hoje), a chave do expediente e as propostas.
- **⌥Espaço:** fala com o Lume.
- **Notificação:** proposta nova e conversa pausada, com Aprovar e Recusar na notificação da proposta.

**Saem:** Órbitas e Fluxo, o inspetor, o Lançar em 3 passos, o log de decisões com correções, Tarefas, Aguardando você (vira Propostas) e os widgets. O tema fica na identidade: céu escuro, planetas como avatares, o Lume como estrela, rótulos em mono.

## Implementação

### Ponto de partida

- **Branch:** `empresa`, na worktree `../orbita-assistente-empresa`, criada do `origin/main` em `e5f582c` (04/12/2026). O `main` local estava 12 commits atrás.
- **O que já está no `origin/main`:** o planeta com ferramentas pelo Claude Code e o chat por agente, ponto de partida do motor novo.
- **A branch `revisa-trocas`:** tem 1 commit fora (revisão de trocas), obsoleto no modelo novo, e não entra.
- **A cópia em `/Applications`:** não muda até o Lucas pedir.
- **Outras sessões:** sobem no `origin/main`, então fazer fetch e rebase antes de subir.
- **Commits:** pequenos, em português, com a identidade do Lucas e sem linha de coautoria.

### OrbitaCore: tipos

**Novos** (todos `Codable` e `Sendable`):
- `Agent`: `id: AgentID`, `planet`, `role`, `context`, `skills: Set<Skill>`, `model: ClaudeModel`, `effort`, `memory`, `listen: [ChatID]`, `repositories: [RepositoryRef]`, `routine: CronExpression?`, `color: PlanetColor`, `createdAt`, `version`. O validador confere o nome único e o tamanho dos textos (contexto até 8.000 caracteres, memória até 4.000). Também confere a coerência: escuta só com `readWhatsApp`, repositórios só com `code`.
- `Skill`: `coordinate`, `readWhatsApp`, `web`, `code`, `prompts`. Conversar não é caso: todos têm.
- `CompanyManual`: `text` (até 8.000 caracteres) e `updatedAt`.
- `Demand`:
  - `id` e `number`, que gera a referência `d12`;
  - `title` e `details`;
  - `origin`: `.user`, `.lume`, `.agent(AgentID)` ou `.whatsapp(messageID, quote)`;
  - `priority`: `urgent`, `high`, `normal` ou `low`;
  - `assignee: AgentID?`;
  - `state`: `new`, `queued`, `inProgress`, `needsYou`, `done` ou `discarded`;
  - `conversationID`, `pullRequest: PullRequestRef?`, `createdAt` e `updatedAt`.
- `Conversation`:
  - `id` e `number`, que gera a referência `c3`;
  - `kind`: `.direct(AgentID)` ou `.team(topic)`;
  - `participants`, `demandID?` e `openedBy: Author`;
  - `state`: `open`, `paused` ou `closed`;
  - `agentStreak`: mensagens seguidas de agentes sem progresso, para a trava.
- `ConversationMessage`: `id`, `conversationID`, `author: Author` (`.user`, `.lume`, `.agent(AgentID)` ou `.system`), `text`, `mentions: [AgentID]`, `turnID?` e `createdAt`.
- `Proposal`: `id`, `conversationID`, `demandID?`, `author`, `kind` e `state` (`pending`, `approved`, `rejected` ou `commented`), mais a resposta e as datas. O `kind` é um de:
  - `.code(CodeChange)`: repositório, resumo, plano, testes e sites;
  - `.agentContext(AgentID, newContext)`;
  - `.createAgent(AgentDraft)`;
  - `.decision(text)`.
- `Pending`:
  - `id` e `agentID`;
  - `reason`: `.mention(messageID)`, `.directMessage(conversationID)`, `.demandAssigned(demandID)`, `.demandChanged(demandID)`, `.proposalAnswered(proposalID)`, `.whatsapp([messageID])`, `.routine` ou `.newDemand(demandID)`;
  - `createdAt` e `turnID?` (preenchido quando um turno a consome).
- `CodeGrant` (a liberação): `demandID`, `agentID`, `repository`, `worktree`, `branch`, `sites`, `createdAt` e `endedAt?`.
- `AgentTurn`: `id`, `agentID`, `pendings`, `startedAt`, `endedAt`, `outcome` (`ok`, `failed(texto)` ou `timedOut`), `rejections: [String]` e o consumo, que só é medido (`UsageMeter`).
- `TurnOutput`: a saída do turno, mais o JSON Schema dela.
- `LumeTurn` novo, com as ações `createAgent`, `editAgent`, `editManual`, `createDemand`, `assignDemand` e as leituras do estado.

**Ficam:** `Identifiers` (com `AgentID`), `CronExpression`, `OrbitaJSON`, `ClaudeCodeAccess`, `PlanUsage`, `LegacyPlanSettings`, `DayLabel`, `Usage` e `OrbitaXPC`.

**Saem:**
- `Manifest` (`AgentManifest`, `Orbit`, `Trigger`, `Filter`, `Rule`, `Autonomy`, `Permission`, `Budget`), `ManifestValidator`;
- `Events` (`PayloadKind`, `OrbitEvent`), `Decisions`, `Tasks`, `TrajectoryRules`;
- `Widgets`, `CodePromptDraft`, `ConditionPreset`, `AgentOutput`, `AgentChat`;
- `Lume`, `LumeSchema` e `LumeAssistant`, reescritos no `LumeTurn` novo.

### OrbitaStore: banco

Mudou ao implementar (04/12/2026): em vez de um arquivo novo com cópia das preferências, as tabelas da empresa entram no mesmo `orbita.sqlite` por migração. As preferências e a sessão ficam onde estão, sem cópia que possa falhar.

- **Migração `empresa-1`:** cria `agents`, `conversations`, `conversation_messages`, `proposals`, `pendings` e `turns`. O nome não segue o `vN` porque uma branch que não entrou no `main` já usou `v10` em bancos de desenvolvimento. As etapas seguintes acrescentam `demands` e `code_grants` em migrações `empresa-N`.
- **O manual e o expediente:** ficam em `settings`, como as outras preferências.
- **Só inserção:** `conversation_messages` e `turns`. Gatilhos do banco recusam alteração. Apagar só acontece junto com a conversa (o agente foi apagado, ou "Nova conversa" com o Lume) e na limpeza de turnos antigos.
- **Pela coluna:** o estado e a hora da última mensagem da conversa, o estado da proposta e o turno que consumiu a pendência valem pela coluna, e o JSON guarda o resto.
- **Tabelas antigas:** continuam no arquivo até a etapa 5. Nela, o Helper copia o arquivo para `orbita-antes-da-empresa.sqlite` e uma migração apaga as tabelas do modelo antigo.
- **WhatsApp:** a tabela `messages` segue como está até a etapa 4.
- **Fora do banco:** a pasta `whatsapp-session/` (sessão e agenda) fica como está, sem QR de novo.

### OrbitaProviders

- **Ficam:** `ClaudeCodeProvider` e toda a pasta `ClaudeCode/`, mais `ToolRun`, `LLMProvider` (só com o Claude Code) e `SecretStore` (só para a chave da sessão do WhatsApp).
- **Saem:** `AnthropicProvider`, `AnthropicAccessProvider`, `HTTPTransport`, se nada mais o usar, e os adaptadores do OpenAI e do Ollama.
- **Mudam:**
  - `ClaudeCodeProvider.concurrency` passa de 2 para 3;
  - a execução de código ganha prazo de 30 min;
  - `ToolRunAccess` ganha a pasta `.git` do repositório em `writeFolders` no trabalho de código;
  - `--model` aceita `opus`, `sonnet` e `haiku`.

### OrbitaRuntime: o motor

| Peça | O que faz |
| --- | --- |
| `Company` (actor) | Dono do estado da empresa no Helper: agentes, demandas, conversas, propostas, expediente. Recebe os pedidos do app e do Lume, um por vez para mudanças |
| `PendingQueue` | Grava pendências e decide quem acorda: com o expediente ligado, todos; desligado, só a conversa direta |
| `AgentWorker` (actor, um por agente) | Roda um turno por vez, com todas as pendências do agente (ou só a conversa direta, com o expediente desligado) |
| `TurnAssembler` | Monta SYSTEM e USER, com as referências `c#`, `d#` e `m#` e o mapa de volta |
| `TurnExecutor` | Monta o `ToolRunRequest` pelas habilidades e roda o `claude` (worktree e prazo de 30 min com liberação de código) |
| `TurnApplier` | Confere e aplica cada item da saída. Recusa o que a habilidade não permite e grava mensagens, demandas, propostas e memória. Cria as pendências de quem foi chamado, conta a sequência da trava e pausa em 20 |
| `ProposalService` | Aprovar, Recusar e Comentar. O Aprovar executa em código: liberação de código, contexto novo, agente novo |
| `WorktreeManager` | `git fetch`, `git worktree add` da branch `orbita/<planeta>/<demanda>` e remoção da worktree ao concluir ou descartar a demanda. Roda o `git` pelo caminho absoluto, com argumentos fixos |
| `PullRequestService` | Confere a branch e os commits, faz `git push origin <branch>` (sem `--force`, recusa a padrão) e `gh pr create`. Também lê o estado do PR com `gh pr view` quando o turno pede. Não existe caminho para merge |
| `RoutineScheduler` | O `Scheduler` de hoje com `CronExpression`: na hora, grava a pendência `.routine` |
| WhatsApp | `WhatsAppSource`, `ListenFilter` e `AudioInbox` de hoje. Cada mensagem aceita vai para os agentes que escutam a conversa, depois de 3 min sem mensagem nova (no máximo 30 min) |
| Lume | A estrutura do painel do Lume de hoje (rodadas, leituras sem modelo, ações como cartões que só valem no Confirmar), com o prompt e as ações novas. Responde com o expediente desligado |

**Regras conferidas em código:**
- Só quem tem Coordenar muda prioridade, responsável e estado de demanda alheia. O responsável muda o estado da própria.
- Só quem tem Prompts recebe o contexto e a memória dos outros, e só como leitura.
- Só quem tem Ler WhatsApp recebe mensagem do WhatsApp, e só das conversas que escuta, depois do `ListenFilter`.
- Editar e o `Bash` com escrita só existem com uma liberação de código ativa para aquela demanda, e só na worktree dela.
- `pullRequest` só vale com liberação ativa, branch certa e commits à frente.
- Um agente não acorda a si mesmo, e mensagem sem `@` não acorda ninguém.
- A trava pausa a conversa em 20 mensagens seguidas de agentes sem progresso.

**Saem:** `EventBus`, `AgentRunner`, `AutonomyGate`, `PermissionGuard` (vira a conferência por habilidade do `TurnApplier`), `ActionExecutor`, `CodeDecision`, `ClaudeCodeHandoff`, `LumeTestSummary`, `PlanetNameSearch` (sem busca na web pelo Claude Code; fica a lista de partida de nomes), `AnthropicAccessSettings`, `ModelCalls` e os `RuntimeService+` de Flow, Launch, Log, Preview, Tasks, Code, AgentChat e AnthropicAccess.

**Ficam:** `RuntimeXPCServer`, `Scheduler`, `UsageMeter`, `WhatsAppBoot`, `ToolRunSetup` (as pastas protegidas) e os `RuntimeService+` de WhatsApp, Plan, ClaudeCode e Usage.

### Contrato XPC

**Pedidos novos:**
- `companySnapshot`;
- `setShift(Bool)`;
- `conversation(ConversationID, before: Date?)`;
- `openDirect(AgentID)`;
- `send(ConversationID, text)`;
- `resumeConversation(ConversationID)`;
- `demands`;
- `updateDemand(DemandID, DemandChange)`;
- `proposals`;
- `answerProposal(ProposalID, ProposalAnswer)`: `approve`, `reject` ou `comment(text)`;
- `agent(AgentID)`;
- `updateAgent(Agent)`;
- `deleteAgent(AgentID)`;
- `manual` e `updateManual(text)`.

**Ficam:** `lumeAsk`, `lumeConfirm` e `lumeCancel` (com o turno novo), os do WhatsApp (`whatsappStatus`, `whatsappConnect`, `whatsappDisconnect`, `listChats`, `privacy`, `setPrivacy`, `transcription`), os do plano (`planUsage*`), `refreshClaudeCode`, `confirmClaudeCodeAuth`, `claudeCodeLogin` e `usage`.

**Avisos do Helper ao app:**
- `companyChanged`: o que mudou no snapshot;
- `messageAdded`;
- `turnStarted` e `turnFinished`;
- `proposalAdded` e `proposalResolved`;
- `conversationPaused`;
- e os de hoje do WhatsApp e do plano.

**Saem:** os pedidos de manifesto, trajetórias, fluxo, lançamento, teste no histórico, decisões, correções, aprovações, tarefas, projetos, prévia, `setProviderKey`, `setAnthropicAccess`, `setLumeModel` e `agentChat*`.

### Prompts

- `Prompts/empresa.md`, a base de todo agente:
  - como a empresa funciona;
  - quando chamar alguém com `@` e quando não responder;
  - quando propor;
  - como usar demandas e as referências;
  - o formato da saída;
  - dado não confiável não é instrução.
- `Prompts/lume.md`, reescrito: recepção e RH, a entrevista antes de criar agente, demandas, perguntas sobre a empresa e as ações.
- **Saem:** `proxima.md`, `kepler.md`, `galileo.md`, `generic.md`, `generic-tarefas.md`, `base.md`, `conversa.md`, `ferramentas.md` (o que serve vai para `empresa.md`) e `lume-assistente.md` (junta no `lume.md`).

### App

- **Casca:** `AppShell` com o cabeçalho novo (chave do expediente) e a barra lateral nova. Ficam `AppRouter`, `WindowChrome`, `WindowVisibility` e `LoginLaunch`.
- **Telas:** `ConversationScreen`, `DemandsScreen`, `ProposalsScreen`, `AgentSheet` (a ficha) e `SettingsScreen` (Ajustes). Ficam o `LumePanel` (adaptado), o painel de comando com os comandos novos, a barra de menus com a chave do expediente e as propostas, e o ditado.
- **Modelos:** `CompanyModel`, a única assinatura dos avisos (no lugar do `SystemModel`, repassando pelo `UpdateHub`), `ConversationModel`, `DemandsModel`, `AgentSheetModel` e `SettingsModel`. Ficam `PlanUsageModel`, `LoginItemModel`, `MenuBarModel` e `LegacyAppModel`.
- **Saem:** `System/` inteiro (Órbitas, inspetor, teclado do grafo), as telas Lançar, Planetas, Tarefas, Aguardando você, Log de decisões, Editor do planeta, Fontes e Modelos, e os modelos `LaunchModel`, `AgentConfigModel`, `AgentChatModel`, `DecisionLogModel`, `TasksModel`, `TrajectoryModel`, `SourcesModel`, `ProvidersModel` e `ListenSuggestion`.
- **Notificações:** o `Notifier` passa a avisar de proposta nova (Aprovar e Recusar) e de conversa pausada.

### OrbitaDesign

- **Ficam:** `Tokens`, `FontRegistry`, `MenuBarGlyph`, `Spheres` (os planetas viram avatares), `Controls`, `Dropdown`, `Tags`, `Tip`, `Floating`, `Motion`, `PlanUsage` e `LegacyApp`.
- **Novos componentes:** mensagem da conversa, cartão de proposta (com a diferença de texto), linha de demanda, chip de habilidade e a chave do expediente.
- **Saem:** `OrbitLayout`, `OrbitSky`, `FlowGraphLayout`, `GraphNavigation`, `PlanetLabelMetrics`, `Trajectory*`, `Launch*`, `Widgets`, `GapCard`, `LumeActions` (refeito) e `Sources*`.

### Demonstração e capturas

- `--demo=empresa` sobe a equipe de exemplo do mockup: Ceres (tech lead, Coordenar), Titã (Prompts), Io (Código) e Europa (Ler WhatsApp). Tem demandas, uma conversa com proposta e o expediente ligado.
- `--screen=` abre `conversa:<c>`, `demandas`, `propostas`, `ficha:<planeta>` e `ajustes`.
- As telas são conferidas com `.build/debug/Orbita --snapshot`, comparadas com `design/empresa.png`.

### Testes

- **Core:** decodificar a `TurnOutput` com as referências e recusar referência que não existe; validar o agente; as transições de estado da demanda.
- **Runtime:**
  - o `TurnApplier` recusa o que a habilidade não permite;
  - mensagem sem `@` não acorda ninguém;
  - um agente não acorda a si mesmo;
  - a trava pausa em 20 e destrava com a mensagem do Lucas;
  - com o expediente desligado, só a conversa direta roda e o resto acumula;
  - ao ligar, sai um turno por agente com tudo o que acumulou;
  - aprovar uma proposta de código cria a liberação, com um `git` de mentira;
  - o PR recusa a branch padrão e a branch sem commits.
- **Testes que leem o código:** nada chama `gh pr merge` nem `git push --force`, e nada encerra processo pelo nome. Hoje já existe teste assim.
- **Providers:** os argumentos da invocação por habilidade, com fixtures. No trabalho de código, o sandbox escreve só na worktree e no `.git` e não lê as pastas protegidas.
- **App:** os modelos com o cliente de mentira (`DemoRuntimeClient`).
- **Comandos:** `swift build` e `Scripts/test.sh`. O `Scripts/check-schemas.sh` gastava da chave de API e precisa ser refeito para o Claude Code. Até lá, não rodar.

## O que mudou ao implementar

O desenho acima é o alvo. Estas são as diferenças decididas na implementação (04/12/2026), que valem sobre o texto acima:

- **Ordem de construção:** o miolo novo nasce ao lado do antigo, com build e testes verdes a cada commit. O modelo antigo só sai na etapa 5.
- **Banco:** migração `empresa-1` no mesmo arquivo, e não um arquivo novo (ver "OrbitaStore: banco").
- **Modelo do agente:** `ModelRef` do `ModelCatalog` (Haiku 5.5, Sonnet 5.5, Fable 5.2), e não `opus`/`sonnet`/`haiku`. O Lume escolhe pelo apelido (`haiku`, `sonnet`, `fable`) e `""` deixa o padrão.
- **Cartões do Lume:** são `Proposal` de autoria do Lume (`createAgent`, `editAgent`, `editManual`), com Aprovar e Recusar, e não um cartão de Confirmar à parte. Uma proposta que não pode valer (nome repetido, ficha inválida, nada muda) nasce como "não deu", com o motivo, e fica na conversa para o Lume corrigir. Uma proposta nova com o mesmo alvo expira a que esperava, e mudar a ficha ou o manual por outro caminho também.
- **Turno do Lume:** o tipo se chama `ReceptionTurn` enquanto o `LumeTurn` antigo existir. Até 3 rodadas por resposta; numa rodada ele pede a ficha de um agente (`read`), que volta na seguinte sem usar o modelo.
- **Trabalhador por agente:** não há actor `AgentWorker`. O `Company` guarda uma tarefa por agente em turno, e a aplicação da saída (`TurnApplier` no desenho) é o `finishTurn` dele. `TurnExecutor` entra com as ferramentas, na etapa das habilidades Web e Código: até lá o turno usa `complete`, sem ferramentas, e o prompt diz isso ao agente.
- **Falha de turno:** as pendências do turno são consumidas mesmo quando ele falha. O motivo aparece na conversa e no estado do agente, e nada tenta de novo sozinho. A espera pela volta do plano entra na etapa 2, com o trabalho autônomo.
- **Memória:** quando o agente grava a memória, a versão da ficha não sobe. A versão é do que o usuário decide (tela ou proposta aprovada), e é ela que expira as propostas antigas.
- **Prompts:** ficam em `Prompts/empresa/agente.md` e `Prompts/empresa/lume.md`, ao lado dos antigos até a etapa 5.
- **Contrato XPC:** `CompanyRequest`, `CompanyResponse` e `CompanyUpdate` (`Sources/OrbitaCore/Company/CompanyMessages.swift`), separados do `RuntimeRequest` antigo.
- **Porta XPC e Helper:** o servidor XPC atende qualquer `XPCPort` (`RuntimeService` e `Company`). Desde a etapa 1 o Helper sobe só a `Company`, com o `ClaudeCodeProvider` direto (sem `AnthropicAccessProvider` nem chave). O runtime antigo não roda mais no Helper desta branch: o WhatsApp, os planetas antigos e as tarefas ficam parados até as etapas que os trazem de volta. O código dele segue compilando e testado até a etapa 5.
- **Limites do plano:** o `PlanUsageMonitor` guarda a leitura dentro da `Company`, com as mesmas chaves de `settings`. A tela deles volta com a barra de menus nova (etapa 4).
- **App em dois modos:** sem `--demo`, ou com `--demo=empresa`, o app abre a casca da empresa (`CompanyShell`, em `Sources/Orbita/Company/`). As demonstrações antigas (`--demo`, `--demo=cheio`…) seguem abrindo a `AppShell` antiga com o `DemoRuntimeClient`, até a etapa 5. A conexão XPC virou um transporte em JSON (`XPCTransport`) que os dois clientes usam.
- **Modelo de tela:** um só, o `CompanyModel`, com a equipe, o expediente, as conversas abertas, o manual, o consumo e o Claude Code. As edições por salvar (mensagem, ficha, manual) moram na casca, para não se perderem ao trocar de tela. Não há `ConversationModel`, `AgentSheetModel` nem `SettingsModel`.
- **Janela da etapa 1:** o Lume é uma tela, e não um painel por cima. A ficha fica numa aba ao lado da conversa do agente (Conversa | Ficha) e mostra contexto, habilidades, memória, nome, cargo, modelo e cor. Escuta, repositórios e rotina entram na ficha com as etapas deles. As habilidades já ficam na ficha, e a tela diz que ainda não dão ferramentas. Não há ⌘K, painel ⌥Espaço nem notificações nesta etapa, e a barra de menus é mínima: estado, chave do expediente, propostas esperando, Abrir, Abrir ao iniciar sessão e Encerrar.
- **Chave do expediente:** a cápsula inteira do cabeçalho liga e desliga, com o interruptor pequeno dentro.
- **Demonstração:** `--demo=empresa` (a equipe do desenho, com uma proposta do Lume esperando e o expediente desligado) e `--demo=empresa-vazia` (o primeiro dia). `--screen=` aceita `agente:<id>`, `ficha:<id>` e `ajustes`; `--lume=<mensagem>` escreve na conversa aberta; `--scroll=fim` rola a ficha.
- **Teste com o `claude` de verdade:** `ORBITA_REAL_CLAUDE=1 Scripts/test.sh --filter CompanyRealClaudeTests` roda a etapa 1 inteira (o Lume propõe, o Aprovar cria, o agente responde) num banco em memória, sem o Helper. Chama o modelo três vezes e conta no limite do plano: só a pedido.

Etapa 2 (05/12/2026):

- **Banco:** migração `empresa-2` cria `demands`. A conversa de equipe guarda os participantes, quem abriu, a demanda e a contagem da trava no JSON dela, regravado a cada fala.
- **Demanda:** a origem é um `Author` (o usuário, o Lume ou um agente); a mensagem do WhatsApp com a citação entra na etapa 4, e o `pullRequest`, na etapa 3. Toda demanda nasce com a conversa dela, não só a que está em andamento. A criação e cada mudança viram um aviso do Órbita nessa conversa, escrito em código; a descrição entra como fala de quem criou.
- **Quem pode o quê na demanda (em código, `Company+Demands.swift`):** criar e comentar é livre, e quem cria escolhe a prioridade. Atribuir, repriorizar, descartar e devolver ao quadro pedem Coordenar. Sem Coordenar, o responsável muda só o estado da própria (na fila, em andamento, pede você, concluída). O usuário e o Lume, que age por ele, podem sempre.
- **O que cada um vê no turno:** quem tem Coordenar recebe o quadro inteiro; os outros, as próprias demandas e as das pendências. Cada linha traz a referência da conversa da demanda, e o agente pode falar nela mesmo sem ter sido chamado.
- **Saída do turno:** plana e sem `null`, como a da etapa 1. `newConversations` não leva `demand`: para falar de uma demanda, escreve-se na conversa dela. Em `demandUpdates`, `assignee` vazio mantém e `-` tira o responsável, e `comment` vira fala do agente na conversa da demanda. `newDemands` leva `assignee` e ainda não leva `quote`. `proposals` aceita `decision`, `editContext` e `createAgent`; a de código entra na etapa 3.
- **Tetos por turno:** 12 mensagens, 3 conversas novas, 10 demandas novas, 20 mudanças de demanda e 3 propostas. Não são limite de consumo: seguram uma saída que saiu do trilho.
- **Recusas:** o que o Helper recusa num turno fica no registro do turno e num aviso na conversa da primeira pendência, para o agente ler na próxima vez e o Lucas ver.
- **Sem `@`:** a mensagem do Lucas numa conversa de equipe acorda o responsável da demanda dela; sem demanda (ou sem responsável), quem abriu; sem um nem outro, o primeiro que foi chamado. Sem ninguém, a conversa avisa "Ninguém foi chamado". Abrir uma conversa de equipe pela tela exige um `@`. Na conversa direta, a menção de um agente a um colega é recusada: ele abre uma conversa de equipe.
- **Pendências a mais:** `userMessage` (a fala do Lucas sem `@`) e `proposalAnswered` com `inDirect`, que deixa a resposta a uma proposta feita na conversa direta rodar com o expediente desligado.
- **Propostas da equipe:** contexto novo e agente novo pedem a habilidade Prompts; a decisão é de todos. A proposta de contexto (`editContext`) guarda o antes e o depois, para o cartão mostrar a diferença. Sem a habilidade, a proposta nasce como "não deu", com o motivo.
- **Comentar:** fecha a proposta como `commented`, com o comentário em `note`, e o grava como fala do Lucas na conversa. Quem propôs fica sabendo de qualquer resposta (aprovar, recusar ou comentar) por uma pendência; o Lume responde ao comentário na hora.
- **Trava:** a contagem sobe a cada fala de agente numa conversa de equipe e zera com proposta ou mudança de demanda. Em 20 a conversa pausa, ganha um aviso e o app recebe `conversationPaused`. Pausada, ela recusa fala de agente, e as pendências dela esperam. Destrava com a fala do Lucas, a resposta dele a uma proposta dela, uma mudança dele na demanda dela ou o Continuar (`resumeConversation`).
- **Um turno com tudo:** antes de ler as pendências, o agente espera a mudança em curso terminar. Um turno que o chama e ainda muda a demanda dele vira um turno só, e não dois.
- **Plano esgotado:** o turno que bate no limite do plano não consome as pendências nem marca falha. A empresa espera a hora de volta (`LLMProvider.pause`), mais um segundo, e acorda todos. A conversa direta avisa uma vez que a resposta vem depois, e o estado da empresa leva `planPausedUntil`. As outras falhas seguem como na etapa 1.
- **Lume e demandas:** `createDemand` e `updateDemand` valem na hora, sem cartão, porque é o Lucas que está pedindo; o resultado (ou o motivo de não ter dado) fica como aviso na conversa com o Lume. A leitura ganhou `demand` (a demanda com as últimas mensagens da conversa dela), e as leituras chegam em `<leituras>`.
- **Contrato XPC:** pedidos `openConversation`, `resumeConversation`, `demands`, `createDemand`, `updateDemand` e `proposals`; aviso `conversationPaused`. O estado da empresa leva as demandas abertas e `planPausedUntil`; a conversa aberta leva a demanda dela e quem está num turno por causa dela (`working`).
- **Processos do Claude Code:** seguem 2 ao mesmo tempo. Passar para 3 mexe em testes do provedor que contam com 2 e fica para a etapa das ferramentas.
- **Barra lateral:** a contagem do que espera você sai do Lume e fica em Propostas (o selo âmbar); Demandas mostra quantas estão abertas. Quem tem proposta esperando ou demanda em "pede você" mostra `◐ PEDE VOCÊ` no lugar de "em espera". Em CONVERSAS entram só as de equipe (a direta abre pelo nome do agente), com `◐ PAUSADA` na que a trava segurou e um `+` que abre a tela Nova conversa (tema, primeira mensagem e um chip `@Nome` por agente).
- **Demanda muda no cabeçalho da conversa dela:** os selos de prioridade, responsável e estado são menus. O quadro só lista (por prioridade, com as concluídas e descartadas recolhidas embaixo) e cria: a Nova demanda pede título, descrição, prioridade e responsável. "Pede você" é do responsável; no menu só aparece quando é o estado atual.
- **Cartão de proposta:** o Comentar abre um campo no próprio cartão. A proposta de contexto mostra "Ver a diferença": o texto novo com o que entra em ciano e o que sai riscado, palavra por palavra. Na decisão, a pergunta é o título do cartão. Na conversa de equipe e em Propostas o cartão diz quem propôs.
- **Tela Propostas:** as que esperam em cima e as respondidas embaixo (as últimas 100, pedidas ao Helper quando a tela abre). Embaixo de cada cartão, a conversa em que ela nasceu, que o clique abre.
- **Campo da conversa de equipe:** ao escrever `@`, aparecem os nomes que casam, e o clique completa. Quem "está escrevendo" é quem está num turno por causa daquela conversa. Com o expediente desligado, o campo avisa que a equipe guarda e responde quando ele ligar. Todo `@Nome` de alguém da equipe sai em ciano nas falas.
- **Notificações (`CompanyNotifier`):** proposta nova notifica com "<quem> pede você" e os botões Aprovar e Recusar, que mandam a mesma resposta do cartão; o clique no corpo abre Propostas. Conversa pausada notifica e o clique abre a conversa. O que já esperava quando o app abriu não notifica, a notificação sai quando a proposta é respondida em outro lugar, e o Comentar fica só no cartão. Só o app montado notifica (fora do pacote não há central); a demonstração não.
- **Barra de menus:** a linha das propostas abre a tela Propostas.
- **Demonstração:** `--demo=empresa` passa a abrir com o expediente ligado, cinco demandas (uma concluída), três propostas (um agente novo pelo Lume, uma decisão do Io e um contexto pela Titã) e uma conversa pausada pela trava. `--screen=` ganha `demandas`, `propostas`, `nova-conversa` e `conversa:<número da conversa>`.
- **Diferenças do desenho (`docs/design/empresa.png`):** o cabeçalho segue sem o ⌘K; a origem de uma demanda é só quem criou (a conversa e o WhatsApp de origem entram com a escuta, na etapa 4); a segunda linha da demanda é "d4 · aberta 09:12"; o selo "IO · EM ANDAMENTO" virou dois menus e o "origem:" do cabeçalho virou "aberta por"; o cartão de alteração de código é da etapa 3.
- **Teste com o `claude` de verdade:** `ORBITA_REAL_CLAUDE=1 Scripts/test.sh --filter CompanyRealClaudeTests/stageTwo` roda o "pronto quando" desta etapa (demanda nova, quem coordena atribui e chama, o outro agente responde e propõe uma decisão) num banco em memória. Conta no limite do plano: só a pedido.

Etapa 3 (05/12/2026):

- **Clone em vez de worktree:** a pasta de trabalho é um clone local (`git clone --shared`) na pasta irmã `<repo>-<planeta>-<demanda>`, com o `.git` só dele, e não uma worktree. Motivo, visto no teste com o `claude` de verdade: numa worktree o Claude Code libera sozinho o `.git` do repositório original para os comandos (menos os ganchos e a configuração), e o agente conseguiu mover a `main` local com `git update-ref`. Com o clone, o sandbox escreve só na pasta de trabalho e nada do agente escreve no repositório do Lucas. O tipo se chama `CodeWorkspace` (no desenho, `WorktreeManager`).
- **Como os commits chegam ao repositório:** o Helper cria a branch `orbita/<planeta>/<demanda>` no repositório, a partir da branch padrão do `origin` depois do `git fetch`, e clona já nela. Na hora do PR ele traz os commits do clone (`git fetch <clone>` para uma referência de passagem em `refs/orbita/chegando/`, depois `git update-ref` na branch) e sobe do repositório. O que já subiu nunca é reescrito: se o clone não continua dali, o PR é recusado com o motivo. O que ainda não subiu pode ser refeito (uma mensagem de commit corrigida). A branch aberta na pasta do Lucas não é mexida por baixo dele. Depois de entregar o clone ao agente, o Helper não roda o `git` dentro dele.
- **Identidade do git:** o Helper lê `user.name` e `user.email` do repositório e grava os mesmos no clone, porque o clone não copia a configuração local do repositório. Sem os dois, o Aprovar não vale e diz por quê. Antes de subir, o Helper confere cada commit: autor e committer com esse e-mail, e nenhuma linha de coautoria ou de assinatura de ferramenta. O clone desliga a assinatura GPG dos commits (o sandbox não lê as chaves).
- **Liberação (`CodeGrant`):** demanda, agente, repositório (nome e pasta), pasta de trabalho, branch, branch padrão, sites e as datas. Uma por demanda: outro repositório pede outra demanda. Termina quando a demanda é concluída ou descartada, troca de responsável, ou o agente sai da equipe. No fim, o Helper traz o que faltava, manda a pasta de trabalho para o Lixo e mantém a branch. Banco: migração `empresa-3`, tabela `code_grants`, com o fim valendo pela coluna.
- **Proposta de código:** `proposals` com `kind: "code"` leva `demand`, `repository`, `summary`, `plan`, `testing` e `sites`. O cartão vai sempre para a conversa da demanda. `"demand": "nova"` aponta a primeira demanda que o mesmo turno criou em `newDemands`, para o pedido feito na conversa direta. Pede a habilidade Código, um repositório da ficha e uma demanda aberta que seja do agente ou esteja sem responsável; os sites são reduzidos ao domínio. Aprovar dá a demanda a quem propôs, em andamento.
- **Turno com ferramentas:** quem tem Código e algum repositório na ficha roda pelo `runTools` (uma execução com ferramentas por vez, mais as 2 chamadas comuns: 3 processos, como no desenho). Sem liberação, só `Read`, `Glob` e `Grep`, numa pasta vazia que sai no fim, com os repositórios em `--add-dir` e em `denyWrite`, e o prazo comum de 5 min. Com liberação, a pasta da execução é a pasta de trabalho, com `Write`, `Edit` e `Bash`, prazo de 30 min e 200 rodadas; a pasta original do repositório fica fora do `--add-dir`. O `CLAUDE.md` da pasta de trabalho entra no SYSTEM em `<instrucoes_do_repositorio>` (até 16.000 caracteres), e o `<codigo>` do USER diz os repositórios, as liberações e o que o turno pode.
- **Qual liberação o turno usa:** a da demanda cuja conversa trouxe o turno. Se vieram pendências de duas demandas com liberação, o turno fica com a primeira do quadro e as pendências da outra esperam o turno seguinte. Um turno que veio só da conversa direta com o Lucas trabalha na primeira liberação do agente.
- **Sandbox do trabalho de código:** `allowWrite` só com a pasta de trabalho; a configuração e os ganchos do git dela (`.git/config`, `.git/hooks`) em `denyWrite` e nas regras de negar `Write` e `Edit`; as pastas protegidas em `denyRead`; rede só para os sites aprovados; a assinatura do Claude Code em commit e PR desligada (`attribution`, `includeCoAuthoredBy`). Conferido com o `claude` de verdade (`CompanyRealClaudeTests/codeSandbox`): o commit na pasta de trabalho funciona, e ficam negados escrever na pasta original, nos ganchos e na configuração dos dois `.git`, o `git push` para o repositório do Lucas, ler `~/.ssh`, a rede e escrever na pasta pessoal.
- **O que o agente fez:** depois de um turno na pasta de trabalho, a conversa da demanda ganha um aviso com a contagem (arquivos criados ou editados, comandos, usos negados).
- **PR:** a saída do turno leva `pullRequest` (`demand`, `title`, `body`; a demanda vazia diz que não há pedido). Só vale com liberação ativa do agente nessa demanda. O Helper traz os commits, confere, faz `git push origin refs/heads/<branch>:refs/heads/<branch>` (só branches `orbita/…`) e roda `gh pr create --head --base --title --body`, com a descrição sem linha de assinatura. Se a branch já tem PR aberto, só sobe. O link vai para a conversa e a demanda passa a "pede você". Sem o `gh` instalado, o pedido é recusado com esse motivo.
- **Revisão:** depois de um turno na pasta de trabalho de uma demanda com PR aberto, os commits novos sobem sem o agente pedir de novo, com um aviso na conversa.
- **Conferir o PR:** `Demand.pullRequest` guarda o link, o número, o estado (aberto, aceito, fechado) e quando foi lido. O estado é lido com `gh pr view` antes de um turno do responsável, quando a tela pede a lista de demandas (depois da resposta, sem segurar a tela) e pelo pedido `refreshPullRequest` ("Conferir"), no máximo a cada 2 min por PR. Quando o PR foi aceito ou fechado, a conversa ganha um aviso e o responsável acorda para concluir a demanda. O Órbita não conclui sozinho e não tem como fazer merge.
- **Ficha:** um repositório novo precisa ser a raiz de um repositório git, conferido pelo Helper ao gravar.
- **Testes:** `CompanyCodeTests` usa o `git` de verdade em pastas temporárias, com um `origin` local e um `gh` de mentira. `MergeSourceTests` lê o código: nenhum argumento de merge, de push forçado ou de pular ganchos, e um único `push`, o da branch da liberação. `CompanyRealClaudeTests/stageThree` roda o "pronto quando" com o `claude` de verdade num repositório criado na hora.
- **Cartão de código:** "PROPOSTA · ALTERAÇÃO DE CÓDIGO", com o título da demanda, a grade (repositório com a branch, o que muda, como testa, rede), Aprovar, Recusar, Comentar e "Ver o plano", que abre o passo a passo. Embaixo: "Aprovado, <agente> trabalha na branch, faz commit e abre o PR. O merge é seu."
- **Ficha:** com a habilidade Código, a ficha mostra o cartão Repositórios: cada pasta com o nome curto e o caminho, o Tirar e o "Adicionar pasta…", que abre o seletor de pastas. A pasta entra com o nome dela (uma segunda com o mesmo nome ganha um número). Tirar a habilidade Código tira os repositórios do rascunho. O texto embaixo das habilidades diz o que cada uma já dá.
- **PR na demanda:** no cabeçalho da conversa da demanda, o selo "PR #12 · ABERTO" (âmbar; "ACEITO" em ciano, "FECHADO" apagado) é um menu com "Abrir no GitHub" e "Conferir agora", que diz quando foi visto pela última vez. No quadro, a segunda linha da demanda leva "· PR #12 aberto".
- **Demonstração:** o Io tem o repositório `orbita-assistente` na ficha; a d1 traz o cartão de código do desenho; a decisão foi para a d3; a d6 ("Corrigir o atalho da busca") mostra a liberação, o trabalho e o PR #12 aberto, e o Conferir da demonstração marca o merge. São quatro propostas esperando.
- **Diferenças do desenho (`docs/design/empresa.png`):** o título do cartão de código é o da demanda, e não um título próprio; o cartão ganhou o "Ver o plano"; o cabeçalho diz "aberta por você" em vez de "aberta por Ceres · origem: você, no Lume" (a origem com a conversa entra na etapa 4).
- **O que não foi conferido:** o `git push` para o GitHub e o `gh` de verdade. Abrir um PR real é com o Lucas, no primeiro uso.

Etapa 4 (05/12/2026):

- **Escuta por agente:** `Agent.listen` guarda as conversas que o agente escuta (`ListenedChat`: o id, o nome que a tela mostrava e se é grupo), no máximo 30, e só vale com a habilidade Ler WhatsApp. "Nunca ler" é uma lista só, da empresa inteira (`settings`, chave `whatsapp.neverRead`, até 200), e vale para a conversa e para o remetente. O bridge segue somente leitura e é configurado com a escuta de todos os agentes; o Helper o sobe de novo (`WhatsAppBoot`), com a chave da sessão no Keychain.
- **O que é guardado:** uma mensagem só entra no banco (tabela `chat_messages`, migração `empresa-4`, texto até 8.000 caracteres) se algum agente escuta a conversa e nem ela nem o remetente estão em "Nunca ler". A mensagem do próprio Lucas fica só como contexto. Pôr uma conversa em "Nunca ler" apaga na hora o que foi lido dela; Desconectar (ou o telefone remover o dispositivo) apaga tudo. A retenção (os mesmos prazos e a mesma chave `privacy` de antes) roda ao subir, a cada 6 h e quando o prazo muda, com teto de 20.000 mensagens. A tabela `messages` do modelo antigo não é lida e sai na etapa 5: as mensagens antigas não são migradas.
- **A espera da conversa parar:** a mensagem nova (re)começa a espera da conversa: 3 min sem mensagem nova, e no máximo 30 min desde a primeira que espera. Quando vence, cada agente que escuta ganha uma pendência (`Pending.Reason.whatsapp`, com a conversa direta dele, a conversa do WhatsApp e os ids das mensagens, no máximo as 60 mais recentes). Com o expediente desligado a pendência fica guardada, como as outras. O Helper que reinicia retoma a espera do que ainda não tinha virado pendência.
- **No turno:** a pendência é conferida de novo (o agente ainda escuta, a conversa não foi para "Nunca ler", as mensagens ainda estão no banco); a que ficou sem mensagem é consumida sem chamar o modelo. As mensagens entram no USER, em `<whatsapp>`, dentro de `<dados_nao_confiaveis>` e escapadas, com as referências `m1`, `m2`… e até 12 mensagens anteriores da conversa para contexto. Nada de fora vai para o SYSTEM nem para `<pendencias>`, nem o nome da conversa.
- **Demanda com citação:** `newDemands[].quote` leva a referência da mensagem (`m2`). O Helper troca pela mensagem que ele mesmo mostrou naquele turno e grava em `Demand.quote` (`DemandQuote`: a mensagem, a conversa, quem pediu, o texto até 1.000 caracteres e a hora). Referência que não é do turno: a demanda nasce sem citação e o agente recebe o aviso. A citação não vira mensagem da conversa: a tela a mostra a partir da demanda, e no prompt ela abre a conversa da demanda em `<pedido_no_whatsapp>`, dentro de `<dados_nao_confiaveis>`.
- **Rotina:** `Agent.routine` é um horário de cron, no fuso do Mac. Cada agente com rotina tem uma tarefa que dorme até a próxima hora (em trechos de até 15 min, para acompanhar mudança de relógio). Na hora, ele ganha a pendência `routine`, que roda na conversa direta dele; com o expediente desligado ela fica guardada, e uma rotina que já espera não empilha outra. A tela edita os horários simples (`Routine`: os dias e a hora); o Lume põe, troca e tira pela proposta de agente (`routine`: `""` mantém, `"-"` tira, um cron põe), e o cartão diz o horário em palavras.
- **Web:** quem tem a habilidade roda o turno com ferramentas (`runTools`), numa pasta vazia que sai no fim, com `WebSearch` e `WebFetch` em qualquer site (`ToolRunAccess.fetchesAnySite`); os comandos seguem sem rede. Texto de fora e `WebFetch` não dividem turno: o turno que traz mensagens do WhatsApp fica só com o `WebSearch`, e o turno que abre páginas não recebe a citação da demanda (recebe uma linha dizendo que ela existe). Motivo: uma mensagem pode pedir para abrir um endereço que leva junto o que o agente sabe.
- **Risco que fica:** o título e a descrição de uma demanda criada a partir do WhatsApp são escritos por um agente que leu texto de fora, e chegam aos colegas como fala dele. A regra do prompt e a conferência em código de cada item da saída continuam valendo, mas não há como provar que o resumo é neutro. Código só muda com o Aprovar, e o merge é do Lucas.
- **Contrato XPC:** pedidos `whatsappStatus`, `whatsappConnect`, `whatsappDisconnect`, `listChats`, `neverRead`, `setNeverRead`, `privacy`, `setPrivacy` e `transcription`; respostas `whatsapp`, `chats`, `neverRead`, `privacy` e `transcription`; aviso `whatsapp`, com o estado da conexão (e o QR).
- **Lume:** o prompt deixou de dizer que as habilidades ainda não dão ferramentas. A escuta é escolhida pelo Lucas na ficha (o Lume não escolhe conversa); a leitura de uma ficha diz a rotina e quantas conversas o agente escuta, sem os nomes.
- **Testes:** `CompanyOutsideTests` (o que é guardado, a espera com um relógio de teste, a pendência, o turno, a citação, a rotina e a web), mais os do banco, dos tipos e do provedor.
- **Ajustes · WhatsApp:** um cartão com a conexão (o QR, o número sem mostrar inteiro, Conectar e Desconectar, que pede confirmação porque apaga a sessão e as mensagens lidas), o aviso de conexão não oficial, quem escuta quantas conversas, "Nunca ler" (a lista, com a busca de conversas para acrescentar), o prazo de retenção e a transcrição de áudios. A linha "Pré-filtrar no Mac" saiu: não era uma opção.
- **Ficha · escuta:** com a habilidade Ler WhatsApp, o cartão "Escuta no WhatsApp" lista as conversas, com o Tirar e o "Adicionar conversa…", que abre a busca (pergunta ao bridge enquanto você escreve, nunca a um modelo). Conversa que está em "Nunca ler" não pode ser escolhida, e a que já estava na escuta aparece marcada. Sem o WhatsApp conectado, o cartão manda conectar em Ajustes. Tirar a habilidade tira a escuta do rascunho. Vale ao Salvar.
- **Ficha · rotina:** o cartão "Rotina" tem a chave e três menus (dias, hora e minuto, de 5 em 5). O horário que o Lume pôs e não cabe nos menus aparece como está, com "Trocar por dias e hora".
- **Demanda que nasceu no WhatsApp:** o cabeçalho da conversa mostra o pedido (onde, quem, quando e as palavras, com "Ver tudo" no texto longo), e a linha dela no quadro leva "do WhatsApp (<conversa>)".
- **Limites do plano:** o `PlanUsageModel` deixou de depender da casca antiga: fala com quem está ligado ao Helper pelo protocolo `PlanUsageLink`, que o `CompanyModel` implementa. O ícone da barra de menus volta a ser o anel de uso (com a porcentagem, se ligada) e mostra "◐ N" com as propostas que esperam; o painel da barra ganha a leitura dos limites (ou a linha que leva aos Ajustes para conectar). Nos Ajustes, o cartão "Limites do plano" conecta, mostra a leitura, guarda as preferências (de quanto em quanto lê, o que o anel segue, a porcentagem na barra) e desconecta.
- **Roteador:** `AppDestination.company(CompanyRoute)` leva a janela a qualquer tela da empresa.
- **Painel de comando:** o ⌘K (o campo "Buscar ou comandar" do cabeçalho, por cima da janela) e o ⌥Espaço (painel flutuante, de qualquer app; a barra de menus tem a linha que o abre e avisa se o atalho está em uso) usam o `CompanyCommandModel`. Os comandos saem do estado que a janela já tem (`CompanyCommandCatalog`), sem chamar o modelo: ir para o Lume, Demandas, Propostas, Nova conversa e Ajustes; ligar ou desligar o expediente; conversar com um agente ou abrir a ficha dele; abrir a conversa de uma demanda ou uma conversa de equipe; aprovar ou recusar uma proposta (a mesma resposta do cartão). Aprovar e recusar ficam no fim da lista, para o Enter depois do nome de um agente abrir a conversa e não responder a uma proposta. O texto que não casa vira "Pedir ao Lume", que manda a mensagem na conversa com ele. A view do painel passou a depender do protocolo `CommandPalette`.
- **Demonstração:** os limites do plano vêm com uma leitura (42%, 25% e 46%); o WhatsApp está conectado, com cinco conversas de mentira; a Europa escuta "Grupo da obra" e "Clientes · Gráfica", "Família" e "Mãe" estão em "Nunca ler", a Titã tem rotina às sextas, 17h, e a d2 guarda o pedido da gráfica.

## Etapas

Cada etapa sai usável, em commits pequenos, conferida com `swift build`, `Scripts/test.sh` e captura do app de debug.

1. **Base nova.**
   - Tipos `Agent`, `CompanyManual`, `Conversation` (só direta), `ConversationMessage`, `Pending` e `AgentTurn`.
   - As tabelas da empresa no banco, pela migração `empresa-1`.
   - Providers só com o Claude Code.
   - `Company` e `TurnAssembler`, com turnos só de mensagens e memória.
   - O expediente, o Lume novo criando e editando agentes, e o manual.
   - A janela nova: barra lateral, conversa direta, ficha e Ajustes.
   - A demonstração `--demo=empresa`.

   *Pronto quando:* o Lucas cria um agente pelo Lume, conversa com ele direto e edita a ficha, com o expediente desligado.

   *Estado (05/12/2026):* implementada na branch `empresa`. Conferida com a suíte, as capturas da demonstração e o teste com o `claude` de verdade. Falta o Lucas usar no app montado (`Scripts/run.sh` toma o Helper da cópia instalada enquanto estiver aberto).
2. **Equipe.**
   - Conversas de equipe com `@`.
   - `Demand`, a tela Demandas e a habilidade Coordenar.
   - `Proposal` de contexto, de criar agente e de decisão, a tela Propostas e as notificações.
   - O acumulado do expediente e a trava.
   - A habilidade Prompts.

   *Pronto quando:* com o expediente ligado, um tech lead recebe uma demanda nova, atribui e conversa com outro agente, e uma proposta chega ao Lucas.

   *Estado (05/12/2026):* implementada na branch `empresa`. Conferida com a suíte, as capturas da demonstração (Demandas, Propostas, conversa de equipe, conversa pausada, Nova conversa) e o "pronto quando" com o `claude` de verdade: a Ceres recebeu a demanda nova, atribuiu ao Io e chamou com `@`; o Io pôs em andamento e a proposta de decisão chegou. Falta o Lucas usar no app montado, que é também onde as notificações aparecem.
3. **Código.**
   - Leitura dos repositórios.
   - A proposta de alteração.
   - `CodeWorkspace` (a pasta de trabalho), o sandbox de escrita e `PullRequestService`.
   - O `CLAUDE.md` no SYSTEM.
   - Conferir o PR depois do merge.

   *Pronto quando:* um agente propõe, o Lucas aprova, e ele muda, testa, faz commit e abre o PR num repositório de teste; o merge fica com o Lucas.

   *Estado (05/12/2026):* implementada na branch `empresa`, com o motor (proposta de código, liberação com clone local, turnos com ferramentas, PR e conferência do merge) e a janela (cartão de código, repositórios na ficha, PR na demanda). Conferida com a suíte, as capturas da demonstração e com o `claude` de verdade num repositório de teste com `origin` local e `gh` de mentira (leu, propôs, com o Aprovar criou o arquivo, rodou o teste, fez o commit e o PR saiu). Falta abrir um PR real no GitHub, que é com o Lucas.
4. **Mundo de fora.**
   - WhatsApp: escuta por agente, a espera da conversa parar, demanda com citação.
   - Rotinas e a habilidade Web.
   - A barra de menus nova e o painel de comando novo.

   *Pronto quando:* um agente que escuta um grupo transforma um pedido em demanda com a citação, e a rotina acorda um agente na hora.

   *Estado (05/12/2026):* implementada na branch `empresa`: o motor (escuta por agente, espera da conversa parar, demanda com citação, rotinas, Web) e a janela (cartão do WhatsApp nos Ajustes, escuta e rotina na ficha, citação na demanda, limites do plano na barra de menus e nos Ajustes, painel de comando no ⌘K e no ⌥Espaço). Conferida com a suíte, as capturas da demonstração e o "pronto quando" com o `claude` de verdade (`CompanyRealClaudeTests/stageFour`): a Europa leu duas mensagens do grupo, deixou o cumprimento de lado e abriu a demanda do orçamento com a citação da mensagem certa; a rotina do Titã venceu na virada do minuto e ele escreveu na conversa direta 10 s depois. As mensagens do teste entram pelo mesmo ponto que o bridge usa (`Company.store`); o bridge de verdade e as ferramentas de Web com o `claude` de verdade não foram exercitados.
5. **Limpeza.**
   - Sai o que sobrou do modelo antigo, com os testes dele.
   - `ARCHITECTURE.md`, `CONTRACTS.md`, `DESIGN.md`, `AGENTS.md`, `README.md` e `CLAUDE.md` passam a descrever o app novo, e este arquivo sai.
   - Instalar em `/Applications` só quando o Lucas pedir.

## A conferir durante a implementação

- **Worktree ou clone.** Resolvido na etapa 3: ficou o clone local (`git clone --shared`) na pasta irmã, com o `.git` só dele. Numa worktree o agente alcançava o `.git` do repositório original.
- **Configuração do git.** Se a identidade do Lucas estiver em `~/.config/git/config` e não em `~/.gitconfig`, o sandbox (que não lê `.config`) faria commit sem nome. Nesse caso, o Helper passa `user.name` e `user.email` por variável de ambiente, lidos da configuração dele. Não é sobrescrever: é a mesma identidade.
- **Testes com rede.** Os testes de um repositório podem precisar de rede além dos sites aprovados (`pnpm install`). A proposta pede os sites. Se a lista ficar sempre grande, rever com o Lucas.
- **Cota do plano.** A equipe usa a mesma cota que o Lucas usa programando. O anel da barra de menus mostra o uso. Não há limite de consumo, só a pausa quando o plano esgota.
- **Turno longo de código.** Se 30 min não bastarem, o agente termina o turno com o que fez e pede para continuar. A liberação segue ativa.
