# Fase 5 — plano de implementação

Plano para `docs/phases/fase-5.md`. Cada etapa termina com `swift build`, os testes dela passando e um commit pequeno.

## Situação (02/12/2026)

Etapas 1 a 9 feitas, mais as correções da revisão com o `spec-reviewer`: `ad613c0`, `35bca5d`, `7816825`, `946bfe1`, `2d453e3`, `20139d8`, `e698be7`, `4019bc6`, `fa2a0e8`, `05b95df`, `ad643f5`, `dbdea67`, `1cd66c3`, `68f7c20`, `699f15d`, `5f85616`, `b699062`, `46ce6d7`, `f82bb61`, `0ffe034` e o commit do texto do selecionado. `Scripts/test.sh` passa com 493 testes. O teste manual (roteiro abaixo) fica para o fim de todas as fases, como você decidiu.

Decidido com você depois da revisão:
- **Órbita cheia no Órbitas.** O texto inteiro (nome, função e estado) cabe sem cruzar até 7 numa órbita, com as outras como no design. Quando ele cruzaria, a linha de estado fica curta, só o estado ("● EM ÓRBITA"), uma órbita por vez, da mais cheia para a menos cheia, até nada cruzar (`OrbitLayout.planetLabels`). Cabem 8 ou mais numa órbita (até 9 na Comunicação, o anel menor) e 8 em cada uma ao mesmo tempo. A escolha não olha a seleção, para o texto não mudar a cada clique. O nome dos anéis entrou no que o texto de um planeta não cobre.
- **`ARCHITECTURE.md` e `fase-7.md`**: o Janssen, o OpenAI e o provedor local saíram da fase 5, e a fonte `claude-code` (fase 7) é a primeira de métricas. Só as minhas linhas foram para o commit; as suas da fase 8 seguem sem commit.
- **Condição × duplicata do Kepler.** O contrato manda apagar a tarefa quando o organizador em `act` devolve `ignored`, e a condição pede `ignored` quando não vale: com "Só tarefas com prazo", toda tarefa sem prazo da Proxima sumia. Com condição ligada na trajetória de chegada, nada é apagado, e uma duplicata que chegue por ali fica na lista.
- **Texto do planeta selecionado.** Fica embaixo da mira, como no design, e sobe para cima dela só quando embaixo cobre uma esfera, o Lume, o nome de um anel ou sai da área (com a janela de 1180×800 e `--demo=cheio`, o do Proxima caía sobre o Halley). Nos céus cheios do teste (5 a 8 numa órbita, cada planeta selecionado por vez), os cruzamentos caem de 55 para 38. O que sobra é o texto de um vizinho sobre a mira, ou um planeta da Comunicação colado no Lume, sem lado livre.

Onde a implementação saiu diferente do plano:
- Os ângulos acima de cinco por órbita (etapa 4) já se espalhavam por igual; o que faltava era o texto não cruzar. Entrou na etapa 9: `OrbitLayout.labelSides` mede o texto com as fontes do design (`PlanetLabelMetrics`) e procura o lado (o da regra de antes primeiro, depois o outro lado, embaixo e em cima, que é novo). Sem cruzamento, a composição do design fica igual.
- Mudanças de contrato fora da tabela abaixo: `ApprovalRequest.notice` (o aviso de mesclar, posto a cada snapshot e nunca gravado); a tabela `published` (migração v6), para contar só o que chegou ao barramento; `ignored` com condição não apaga duplicata.
- O `Shimmer` nasce na opacidade parada, sem depender de entrar na janela, e a regra de quando uma animação em ciclo roda ficou num lugar só (`MotionGate`).
- A revisão achou e foram corrigidos, cada um com teste que falhava antes:
  - o timer da entrega agrupada cancelava a si mesmo e a fila seguinte ficava sem horário;
  - a atividade do dia e o teste no histórico contavam saída que ficou num pedido ou em Observar;
  - a sessão encerrada pelo telefone deixava o texto das mensagens na fila agrupada;
  - a tarefa que ia ao Galileo por trajetória agrupada ficava até 15 min em "gerando prompt…";
  - o Desfazer reenviava a lista inteira e apagava o que mudou nos 30 s;
  - a ligação até uma saída somava tipos que outra trajetória leva adiante;
  - a faixa da Comunicação sem agente não encolhia;
  - o Lançar recusava a conexão mostrando o id técnico;
  - em Modelos, o estado do agente só aparecia pela cor.

Diferenças das capturas para o design:
- **Fluxo** (`fluxo.png`):
  - o Galileo da demonstração abre uma terceira coluna de agentes, e na janela de 1440 a coluna Saídas pede rolagem para o lado;
  - esferas e linhas na cor da órbita (o Draugr em ciano, não âmbar);
  - "EM ÓRBITA" no lugar de "ATIVO";
  - sem o Janssen, a fonte Sistema e a saída Widget · RAM;
  - frase e chips de carga vindos dos campos da tarefa;
  - sem a linha Kepler → Tarefas, porque Kepler → Galileo leva a tarefa;
  - o rótulo "tarefa · 3" perto da divisa entre faixas;
  - a barra do Lume com o texto do Órbitas e o pedido de aprovação visível;
  - outro ícone em Auto-organizar;
  - "Loja" sem violeta na lista do que passou;
  - "Aguardando você" desligado na navegação.
- **Lançar** (`lancar-2.png`): igual, menos "IGNORADA" no lugar de "IGNORADO" e "virou aviso" nos dados da demonstração.
- **Órbitas** (`orbital.png`): igual à captura de antes da busca de lados; as diferenças são o Janssen, a fonte Sistema e "Nova órbita", que saíram.
- **Modelos**: não há imagem no design.

## O que o código de hoje faz e o que isso muda no plano

- **O barramento já roteia pelas trajetórias** (`EventBus.setRoutes`): `setTrajectories` grava, troca as rotas e refaz a lista de quem escuta o WhatsApp. O critério "conectar e desconectar muda o roteamento real" já vale pelo pedido; falta o Fluxo usá-lo e a conferência do que é ligado.
- **`setTrajectories` só confere** que os agentes existem e que ninguém alimenta a si mesmo. Não confere tipo, duplicata nem ciclo. O `launch` (fase 4) tem uma conferência própria de compatibilidade só para as conexões do agente novo.
- **`Trajectory.condition` e `Delivery.batched` são gravados e ignorados** (herdado da fase 1): tudo é entregue na hora e a condição não chega ao prompt.
- **Uma mensagem do WhatsApp só é guardada se alguma trajetória `source:whatsapp → agente` não pausada leva `message`** (`refreshListeners`). Um agente agendado (Hypatia) recebe mensagens por trajetória como dado, não como gatilho: a trajetória dele importa mesmo sem decisão por mensagem.
- **O Janssen está instalado** (carga inicial, `isNative`), com `continuous(60)`, a fonte `system`, que não existe em código, e o provedor `local`, que não tem adaptador: ele nunca decidiu nada. O tique do scheduler usa `source:system` como emissor.
- **`WidgetSpec` existe em `OrbitaCore`** com a forma JSON da seção 6. Nada o desenha; o Lançar mostra o teste num `TestResultCard` feito à mão.
- **O manifesto já troca sem reiniciar**: `upsertManifest` → `AgentRunner.update(manifest:provider:)`, que vale a partir do próximo evento. Não há tela para trocar o modelo de um agente que já existe; só o Lançar tem o menu de modelo (`ModelCatalog`, três modelos da Anthropic).
- **O seletor Órbitas/Fluxo existe**, com o Fluxo desligado ("chega numa próxima fase").
- **O log guarda a entrada de cada decisão** (`Decision.input` → `events.id`, com `emitter` e `kind` em colunas): dá para contar, sem tabela nova, quantos eventos passaram por uma trajetória hoje (decisões do destino cuja entrada veio do emissor dela).

## Dúvidas sobre a spec e o que ficou decidido (02/12/2026)

| Dúvida | Decisão |
| --- | --- |
| D1. Janssen e fonte `system` (item 2) | Saem da fase e do app |
| D2. Ciclos maiores (herdado da fase 1) | O runtime recusa todo ciclo |
| D3. Quem avalia a condição da trajetória | O agente de destino, com a condição em texto no prompt (como o contrato já diz) |
| D4. Widgets (item 3) | Renderizador com o catálogo inteiro; nesta fase só o Lançar o usa |
| D5. OpenAI e Local (item 4) | Saem da fase; fica a troca de modelo por agente, entre os da Anthropic |

### D1. Sem Janssen e sem fonte `system`

Você não vai usar o Janssen. Sem ele, a fonte `system` não tem consumidor e sai junto: o critério "Janssen alerta só após 5 minutos" deixa de existir, e a fase 7 passa a criar a primeira fonte que publica `MetricSample` (a `claude-code`), sem o molde desta fase.

- **Revisão 5 da carga inicial**: apaga o agente `janssen` se ele ainda for o nativo (`isNative`) e as trajetórias dele, como `deleteAgent` (os pedidos pendentes expiram; as decisões ficam no log, que é só de inserção). Um `janssen` criado por você (não nativo) fica.
- Saem `Prompts/janssen.md`, `Resources/sample-manifests/janssen.json`, a trajetória `source:system → janssen` da carga e o Janssen da demonstração.
- O schema do Lume deixa de oferecer a fonte `system` e a permissão `readSystemMetrics`. O validador recusa a fonte `system` ("A fonte Sistema não existe nesta versão"). `SourceID.system` continua como emissor do tique do scheduler; `Permission.readSystemMetrics` e `PayloadKind.metric` continuam no contrato para a fase 7.
- "Janssen" continua na lista de partida de nomes (`AGENTS.md` seção 3): é só um nome de planeta.
- A órbita Máquina fica vazia até a fase 7. No Órbitas o anel continua; no Fluxo a faixa vazia encolhe (decisão 6).

### D2. Ciclos

Recusados em código: um agente com autonomia `act` num ciclo chamaria o modelo sem parar até o orçamento da fase 6. A conferência vale no `setTrajectories` (o grafo inteiro depois da mudança) e no `launch`, e a mensagem diz o caminho: "Isso fecharia o ciclo Kepler → Galileo → Kepler." Com isso a profundidade de cada agente fica bem definida para as colunas do Fluxo. A fase 6 pode liberar ciclos quando houver orçamento.

### D3. Condição da trajetória

`Trajectory.condition` continua `Rule` (texto). Quando um evento chega por uma trajetória com condição, o prompt do destino leva, depois das `<regras>` do manifesto, a condição com o id e a origem ("Condição da trajetória vinda de Draugr: Só quando a urgência for URGENTE. Quando ela não vale, devolva ignored."). É texto seu, então vai no SYSTEM. `rulesApplied` pode citar o id da condição. O destino é chamado mesmo quando a condição não vale: o custo fica registrado em "Riscos".

### D4. Widgets

`WidgetRenderer` em `OrbitaDesign` desenha os cinco casos da seção 6 (número com limite, linha com Swift Charts, lista com etiquetas, tarefa, pilha). Nesta fase quem usa é o Lançar: a "interface gerada" passa a ser um `WidgetSpec` montado do resultado do teste (herdado da fase 4), desenhado pelo renderizador com a mesma cara do `TestResultCard` de hoje. O campo `AgentManifest.widget` continua sem uso; a fase 7 é a primeira a preencher um widget com dados (os limites do plano).

### D5. Provedores

Sem `OpenAIProvider` nem `LocalProvider`. Os dois continuam no contrato (`ProviderID`) e aparecem em Modelos como indisponíveis, como hoje. O item 4 fica só com a escolha do modelo de cada agente na tela Modelos, entre os do `ModelCatalog`.

## Decisões onde a spec é omissa (sigo assim se você não disser o contrário)

1. **O que cada nó produz e recebe** (`TrajectoryRules`, em `OrbitaCore`, usado pelo runtime e pela tela).
   - Produz: a fonte WhatsApp, `message`; um agente, as `outputs` do manifesto.
   - Recebe: o tipo do gatilho `event(tipo)`; e `message`, como dado, quem tem a fonte WhatsApp e `readMessages` (é o caso da Hypatia, agendada).
   - Uma ligação nova leva os tipos que a origem produz e o destino recebe (todos, se forem mais de um).
2. **O que é recusado, com a explicação.**
   - Nenhum tipo em comum: "Draugr produz alerta e tarefa; o Proxima só recebe mensagem."
   - Ligação repetida: "Draugr já alimenta o Kepler." Uma origem liga a um destino uma vez só, o que também diz por qual trajetória um evento chegou (D3).
   - Ciclo (D2) e o agente que alimenta a si mesmo, como hoje.
   - Origem ou destino que não existe, como hoje.

   O `setTrajectories` confere tipo e duplicata só nas trajetórias novas ou alteradas (uma antiga que não mudou passa, para uma ligação gravada antes desta fase não travar o Fluxo) e o ciclo no grafo inteiro. A resposta é `.failure(message:)` com o texto acima. O `launch` passa a usar as mesmas regras.
3. **Saídas fixas no Fluxo** (Tarefas, Notificações, Notas, Widgets). São nós desenhados a partir do manifesto, não trajetórias: `task` e `codePrompt` → Tarefas, `alert` → Notificações, `summary` → Notas, `metric` → Widgets. Um agente liga a uma saída pelo tipo que ele produz e que nenhuma trajetória dele leva adiante: o Proxima entrega tarefas ao Kepler e não aparece ligado a Tarefas, como no design. Essas linhas não se editam no Fluxo: mudar o que um agente produz é mudar o manifesto. Só aparecem as saídas que têm alguma linha.
4. **Rótulo e contagem do dia.** O rótulo é o tipo em português ("mensagem", "tarefa", "alerta", "resumo", "prompt"; dois tipos: "tarefa, alerta") e a contagem desde a meia-noite. Numa trajetória, a contagem é o número de decisões do destino cuja entrada veio do emissor dela com um dos tipos levados. Numa ligação a uma saída, é o número de eventos daquele tipo que o agente publicou. Trajetória que só leva dado (WhatsApp → Hypatia) não tem contagem. Os nomes "tarefa candidata" e "urgência" do design são exemplo; o rótulo vem do tipo.
5. **"Passou por aqui hoje".** Até 20 linhas, das mais recentes: hora e o resumo da decisão do destino ("15:12 Impressora 2 parou → tarefa em Loja" é o resumo do Kepler). Com entrega agrupada, uma linha a mais: "3 esperando a entrega das 16:30".
6. **Layout.**
   - Uma faixa por órbita, na ordem Comunicação, Projetos, Máquina. Faixa sem agente encolhe para 32 pt, só com o nome.
   - Colunas: Fontes, uma coluna de agentes por profundidade e Saídas. A profundidade é 1 + a maior entre as dos agentes que o alimentam; sem agente na entrada, 1. Assim Proxima → Kepler → Galileo dá três colunas de agentes.
   - Na faixa, os cartões seguem a média da posição de quem os alimenta (menos cruzamentos) e, no empate, a data de criação.
   - O cálculo é uma função pura em `OrbitaDesign` (`FlowGraphLayout`), rodada fora da main thread (`Task.detached`). A tela só aplica o resultado.
7. **Mover cartões e auto-organizar.** Um cartão pode ser arrastado pelo corpo. A posição fica só no app (`UserDefaults`, por agente), porque é preferência de tela, não dado do runtime. "Auto-organizar" apaga as posições guardadas e refaz o layout. Agente novo entra no lugar calculado.
8. **Conectar.**
   - O arraste parte da porta de saída (à direita do cartão ou da fonte). Durante o arraste, as entradas compatíveis acendem e o balão diz "Solte numa entrada para conectar · Kepler aceita: tarefa".
   - Soltar numa entrada incompatível, ou fora dela, não grava nada. Na incompatível, o balão mostra a explicação da decisão 2 por 4 s.
   - A ligação nova vai ao Helper com `setTrajectories`, e a tela só desenha depois do `.ok`. Se o Helper recusar, aparece o texto dele.
9. **Inspetor da trajetória.**
   - **Cabeçalho**: origem → destino com as esferas e uma frase montada do tipo ("Cada tarefa do Draugr chega ao Kepler.").
   - **CARGA · O QUE VIAJA**: campos fixos por tipo. Mensagem: texto, remetente, conversa, + anexos. Tarefa: título, projeto sugerido, prazo, urgência, código. Alerta: título, texto, nível. Resumo: título, tópicos, período. Prompt: o prompt e as lacunas.
   - **CONDIÇÃO**: menu com "Sem condição", frases prontas por tipo e "Escrever condição…" (até 200 caracteres, a regra de tamanho do manifesto). As frases prontas:
     - tarefa: "Só quando a urgência for URGENTE", "Só tarefas que exigem código", "Só tarefas com prazo";
     - alerta: "Só quando o nível for URGENTE";
     - mensagem: "Só mensagens que me mencionam".
   - **ENTREGA**: "Imediata" ou "Agrupar a cada 15 min", como no design.
   - **PASSOU POR AQUI HOJE**: as linhas da decisão 5.
   - **Botões**:
     - "Pausar trajetória", que vira "Retomar" quando pausada;
     - "Remover", que apaga na hora e mostra "Trajetória removida" com Desfazer por 30 s, no lugar do aviso do lançamento. Desfazer manda a lista anterior de volta.
10. **Entrega agrupada.**
    - **Horário**: as entregas acontecem nas marcas fixas do relógio (com 15 min: :00, :15, :30, :45), o que permite dizer "a próxima entrega é às 16:30". Na hora, os eventos seguros vão ao destino na ordem em que chegaram, e cada um continua com a própria decisão e correlação: agrupar junta o barulho, não economiza chamadas.
    - **Fila no banco**: os eventos à espera ficam numa tabela nova (`deliveries`: trajetória, evento em JSON, hora de chegada), para não se perderem se o Helper reiniciar. Na volta, o que já passou da hora é entregue logo.
    - **Pausar** guarda a fila; **retomar** entrega o que já passou da hora.
    - **Remover** a trajetória ou o agente de destino descarta a fila.
    - **Trocar para "Imediata"** entrega a fila na hora.
    - O filtro do WhatsApp e o "Nunca ler" são conferidos de novo na entrega, como já acontece antes de decidir (`admits`).
11. **Mostrar em eclipse** (ligado por padrão): desligado, some com os agentes pausados e as linhas deles. **Zoom**: de 50% a 200%, de 10 em 10, com ⌘+ e ⌘−; maior que a área, a tela rola.
12. **Seleção.** Clicar num cartão seleciona o agente (o inspetor do agente de sempre). Clicar numa linha ou no rótulo seleciona a trajetória. A seleção do agente é a mesma do Órbitas: trocar de modo a mantém.
13. **Barra do Lume no Fluxo.** Igual à do Órbitas: Enter abre o Lançar com a mensagem. Pedir ao Lume para ligar agentes ("ligue o X ao Y quando…") fica para a fase 6, com o painel ⌥Espaço. O texto do campo é o do Órbitas, não o do design, para não prometer o que não existe.
14. **Movimento.** As linhas que levam evento usam o mesmo feixe do Órbitas (tracejado andando numa camada do Core Animation, 1.6 s); pausada: tracejado 3/5 cinza, parado. Com Reduzir movimento ou a janela inativa, tudo parado.
15. **Acessibilidade mínima.** Cartões e rótulos de trajetória são botões com rótulo ("Trajetória do Draugr para o Kepler, tarefa, 2 hoje"). Conectar só pelo teclado fica para a revisão de acessibilidade da fase 6.
16. **Modelo por agente em Modelos.**
    - Abaixo dos provedores, a seção "Modelo de cada agente": esfera, nome, função e um menu com os modelos do `ModelCatalog` cujo provedor tem adaptador. Sem a chave, o menu mostra o aviso "Falta a chave da Anthropic".
    - Trocar manda `upsertManifest`: vale a partir do próximo evento, e o evento em andamento termina com o modelo antigo. Não é preciso reiniciar nada.
    - O inspetor do agente mostra o modelo novo pelo snapshot.
17. **Widget do teste no Lançar.** `.stack([.list(…)])`: o título "Draugr · Grupo Produção · TESTE · 7 DIAS" e uma linha por item (`ListItem`: o texto citado, "Thiago · ter 15:12 · virou aviso" e a etiqueta URGENTE, ATENÇÃO, TAREFA, IGNORADA…). A lista do renderizador desenha a etiqueta com o `VerdictTag` quando o texto é um dos conhecidos. Sem itens, o widget é a lista vazia com o texto de hoje ("Nenhuma mensagem nos últimos 7 dias em …").
18. **Herdado da fase 4 que entra agora.**
    - **Teste no histórico com gatilho `event(task)`.** Reproduz os eventos `task` publicados por agentes nos últimos 7 dias (até 20, do log), cada um com a mensagem de origem se o rascunho tiver `readMessages`. Para isso, `PreviewItem.message` vira opcional e ganha `task: TaskDraft?`.
    - **Planetas no Órbitas.** Com mais de cinco por órbita, a posição deixa de ser a tabela fixa: os ângulos se espalham por igual a partir do início de cada órbita, e um teste confere que os rótulos não se cruzam com até 8 por órbita.
    - **Da fase 3, entra agora:**
      - o teste da mensagem de origem de um contato posto em "Nunca ler" enquanto a tarefa esperava na fila;
      - o teste do `Shimmer` parado com Reduzir movimento;
      - o marcador ⟨…⟩ inteiro, sem quebrar no fim da linha do editor;
      - "Projeto Loja" em violeta no texto do prompt;
      - o aviso no pedido de mesclar quando uma tarefa que sai tem prompt ("o prompt de “X” sai junto").
    - **Da fase 3, vai para a fase 6:** histórico de versões do prompt, correção pelo log de uma decisão do Kepler ou do Galileo e duplicata com confiança baixa, que ainda espera a sua decisão (não apagar, ou abrir um pedido em "Aguardando você").

## Mudanças de contrato (`CONTRACTS.md`, no mesmo commit do código)

| Onde | Mudança |
| --- | --- |
| Seção 2, schema do Lume | `sources` só com `whatsapp`; `readSystemMetrics` sai das permissões oferecidas |
| Seção 2, validação | Fonte `system` recusada |
| Seção 3, trajetórias | O que cada nó produz e recebe; ligação repetida, tipo sem par e ciclo recusados, com a explicação (decisões 1 e 2, D2); condição no prompt do destino (D3); entrega agrupada (decisão 10) |
| Seção 3, fontes | Só `whatsapp`; `source:system` é só o emissor do tique do scheduler |
| Seção 6 | Onde os widgets aparecem nesta fase (D4) e como a lista desenha as etiquetas (decisão 17) |
| Seção 7, `RuntimeRequest` | `flowActivity` → `.flowActivity(FlowActivity)`: contagem do dia por trajetória e por agente e tipo, e quantos esperam entrega agrupada; `trajectoryActivity(Trajectory.ID)` → `.trajectoryActivity([TrajectoryPassage])` (hora, texto) |
| Seção 7, `setTrajectories` | O que é conferido e a resposta `.failure` com o motivo |
| Seção 7, `PreviewItem` | `message: IncomingMessage?` e `task: TaskDraft?` (decisão 18) |
| Seção 2, `testOnHistory` | Gatilho `event(task)` reproduz tarefas (decisão 18) |

`AGENTS.md` também muda: sai a seção do Janssen e a montagem do prompt ganha a condição da trajetória. `ARCHITECTURE.md`: Fluxo, roadmap (fase 5 sem Janssen e sem OpenAI e Local; a fase 7 cria a primeira fonte de métricas) e a tabela de adaptadores.

## Etapas

### 1. Tirar o Janssen e a fonte `system`
- Revisão 5 da carga inicial (D1), arquivos da carga, prompt nativo, schema do Lume e validador, demonstração e testes que usavam o Janssen.
- Testes:
  - a revisão 5 apaga o Janssen nativo e as trajetórias dele, e as decisões ficam;
  - um `janssen` não nativo fica;
  - a carga nova não tem o Janssen;
  - o validador recusa a fonte `system`.

### 2. Regras de trajetória
- `TrajectoryRules` em `OrbitaCore`: o que cada nó produz e recebe, os tipos de uma ligação nova, a explicação da recusa e o ciclo com o caminho.
- `setTrajectories` e `launch` usam as regras.
- Testes:
  - a matriz de compatibilidade com os agentes da carga e o Draugr;
  - os textos das recusas;
  - A → B → A recusado com o caminho;
  - uma trajetória antiga incompatível que não mudou passa;
  - critério de aceite: ligar o Draugr ao Kepler pelo pedido faz uma tarefa do Draugr chegar ao Kepler, e desligar faz parar;
  - critério de aceite: a ligação incompatível volta `.failure` com a explicação.

### 3. Condição, entrega agrupada e atividade do dia
- Condição no prompt do destino (D3) e em `rulesApplied`.
- Fila `deliveries` (migração v5), entregas nas marcas do relógio com relógio injetado, pausa, remoção e troca para imediata.
- `flowActivity` e `trajectoryActivity`, com as consultas no `OrbitaStore`.
- Testes:
  - a condição aparece no SYSTEM só para o evento que veio por aquela trajetória;
  - o evento agrupado espera a marca e chega em ordem;
  - a fila volta depois de reiniciar o runtime;
  - pausar guarda a fila e remover descarta;
  - "Imediata" entrega na hora;
  - as contagens do dia e as linhas de "passou por aqui".

### 4. Layout do Fluxo
- `FlowGraphLayout` (decisões 3, 6 e 7): faixas, colunas, ordem por média, nós de saída, geometria das linhas e do rótulo, posições guardadas.
- Ângulos do Órbitas com mais de cinco por órbita (decisão 18).
- Testes:
  - profundidade de Proxima → Kepler → Galileo;
  - faixa vazia encolhida;
  - sem sobreposição com 8 agentes numa faixa;
  - ligação a uma saída só quando nenhuma trajetória leva o tipo;
  - o mesmo resultado para a mesma entrada;
  - rótulos do Órbitas sem cruzar com 8 por órbita (com a linha de estado curta quando o texto inteiro cruzaria).

### 5. Componentes do Fluxo
- Em `OrbitaDesign`:
  - `AgentCard` 200×64 (pausado com borda tracejada);
  - `Port`;
  - nós de fonte e de saída;
  - a linha com o feixe e o rótulo em pílula;
  - o balão do arraste;
  - as partes do inspetor da trajetória (carga, condição, entrega, passou por aqui).
- Prévias para cada estado: ativo, pede você, eclipse, selecionado, porta acesa e linha pausada.

### 6. Tela Fluxo
- `FlowModel` (`@Observable @MainActor`): layout fora da main thread, seleção, arraste e ligação, remover com Desfazer, pausar, condição, entrega, mostrar em eclipse, zoom, auto-organizar e atividade recarregada a cada decisão (com intervalo mínimo de 2 s).
- O `SystemScreen` troca Órbitas e Fluxo e mostra o inspetor do agente ou o da trajetória.
- Demonstração: o Fluxo com a carga sem o Janssen, mais o Draugr ligado ao Kepler e atividade do dia; `--screen=fluxo`. Captura ao lado de `fluxo.png`, com a lista de diferenças.
- Testes do `FlowModel` com o cliente de demonstração:
  - ligar manda a lista certa;
  - a recusa mostra o texto;
  - remover e Desfazer;
  - a condição e a entrega mudam a trajetória.

### 7. `WidgetRenderer` e o teste do Lançar
- Os cinco casos com Swift Charts para a linha, em `OrbitaDesign`. `.task` recebe a tarefa por quem chama.
- O resultado do teste do Lançar vira widget (decisão 17) no lugar do `TestResultCard`.
- Prévias de cada caso.
- Testes:
  - teste → `WidgetSpec`;
  - a fração do número com limite;
  - a etiqueta conhecida vira `VerdictTag`.

### 8. Modelo por agente
- A seção da tela Modelos (decisão 16).
- Testes:
  - no runtime, trocar o modelo por `upsertManifest` faz a decisão seguinte usar o modelo novo (`Usage.model`), sem reiniciar;
  - no app, o menu manda o manifesto com o modelo trocado.

### 9. Herança
- Teste no histórico com `event(task)` e o `PreviewItem` novo.
- Os dois testes, os dois ajustes do editor e o aviso de mesclar (decisão 18).

### 10. Fechar
- `CONTRACTS.md`, `AGENTS.md`, `ARCHITECTURE.md`, `fase-5.md`, `fase-7.md` (a fase 7 cria a primeira fonte de métricas), a herança da fase 6 e a situação neste arquivo.
- `ARCHITECTURE.md` e `fase-7.md` têm alterações suas ainda sem commit (fase 8): pergunto antes de juntar as minhas a elas.
- `Scripts/test.sh`, revisão com o `spec-reviewer` e o roteiro do teste manual abaixo.

## Roteiro do teste manual

Com o Helper de verdade (`Scripts/run.sh`) e a chave da Anthropic.

1. Abra o Sistema: o Janssen não aparece mais no Órbitas nem na barra ("N EM ÓRBITA"), e as decisões antigas dele continuam no log.
2. Troque para Fluxo:
   - as faixas Comunicação e Projetos, com a Máquina encolhida;
   - WhatsApp → Proxima → Kepler → Galileo em colunas;
   - a Hypatia em eclipse com a borda tracejada;
   - as saídas à direita;
   - os rótulos com a contagem de hoje.
3. Arraste a saída do Galileo até a entrada do Proxima: nada acende, e ao soltar aparece "Galileo produz prompt; o Proxima só recebe mensagem."
4. Lance pelo Lançar um agente que recebe tarefas e produz tarefas (ex.: "organize as tarefas do Kepler por prazo"). No Fluxo, arraste dele até o Kepler e depois do Kepler até ele: a segunda ligação é recusada com "fecharia o ciclo".
5. Selecione a trajetória Proxima → Kepler:
   - ponha a condição "Só tarefas com prazo" e mande no WhatsApp um pedido sem prazo: o Kepler decide "ignorada" e o raciocínio cita a condição;
   - troque para "Agrupar a cada 15 min" e mande outro pedido: "1 esperando a entrega das HH:MM" e, na marca, a decisão do Kepler;
   - volte para "Imediata".
6. Pause a trajetória WhatsApp → Proxima: a linha fica cinza e parada, e uma mensagem nova não vira decisão. Retome.
7. Remova uma trajetória e clique em Desfazer: ela volta com a condição.
8. Arraste dois cartões e clique em "Auto-organizar": eles voltam às colunas.
9. Em Modelos, troque o modelo do Proxima para o Haiku e mande uma mensagem. Sem reiniciar nada, o detalhe da decisão no log mostra o Haiku.
10. No Lançar, teste um rascunho: o resultado aparece como a "interface gerada" (o widget), com as mesmas etiquetas de antes.
11. No Lançar, peça um agente com gatilho "nova tarefa" (ex.: "avise quando o Kepler mover uma tarefa para Loja") e teste: a lista mostra as tarefas que os agentes publicaram nos últimos 7 dias, citando o título; sem tarefas, "Nenhuma tarefa publicada pelos agentes nos últimos 7 dias: o teste conta como feito."
12. Em Tarefas, abra uma tarefa de código com prompt: "Loja" depois de "Projeto " fica violeta, e estreitando a janela uma lacuna ⟨…⟩ desce inteira para a linha de baixo.
13. Com duas tarefas parecidas, uma delas já com prompt, mande uma mensagem que leve o Kepler a pedir para mesclar: se a que sai tem prompt, o cartão do pedido mostra "O prompt de “…” sai junto." embaixo do título.
14. Com Reduzir movimento ligado (Ajustes › Acessibilidade › Tela), gere um prompt: "◌ gerando prompt…" fica parado.
15. `Scripts/run.sh -- --demo=cheio`: 10 planetas em Projetos, todos com a linha inteira e sem texto cruzando. Com `--size=1180x800`, as linhas ficam curtas ("● EM ÓRBITA") e o VoiceOver ainda fala a função de cada planeta.

## Riscos
- **Condição chamando o modelo à toa.** Um evento que não passa na condição ainda custa uma decisão do destino (D3). Se pesar, a fase 6 pode conferir em código as frases prontas.
- **Swift Charts só com as Command Line Tools.** O framework não usa macros e deve compilar como o resto, mas isso é conferido no começo da etapa 7. Se não compilar, a linha é desenhada com `Path`, e aviso antes.
- **Desempenho do Fluxo.** Muitas linhas animadas como Views custariam CPU; os feixes seguem o padrão do Órbitas (camadas do Core Animation) e o fundo é um `Canvas` parado. Medido com o app aberto e parado, como na fase 1.
- **Arrastar dentro de uma área com zoom e rolagem.** O ponto do arraste precisa ser convertido para o espaço do layout, o que é uma fonte comum de erro. A conversão é uma função testada no `FlowGraphLayout`.
- **Fila agrupada e retenção.** Uma mensagem pode ser apagada pela retenção enquanto espera; o `admits` da entrega a descarta sem decisão, como hoje.
