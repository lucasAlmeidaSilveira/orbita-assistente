# Fase 4 — plano de implementação

Plano para `docs/phases/fase-4.md`. Cada etapa termina com `swift build`, os testes dela passando e um commit pequeno.

## Situação (02/12/2026)

Fase concluída: etapas 1 a 8 (`cb8fe20`, `0fd5476`, `0611e10`, `81e36ed`, `a88d91c`, `28f3b72`, `17c2108` e o commit de fechamento). `Scripts/test.sh` passa com 390 testes.

Teste manual interrompido em 02/12/2026, para seguir depois (o usuário vai começar a fase 5):
- a primeira mensagem ao Lume com a API de verdade falhou com "The compiled grammar is too large": o formato do Lume foi achatado (`d02d6d2`) e não foi conferido na API depois disso;
- a busca de nomes e o Galileo passaram do Fable para o Haiku (revisão 4 da carga inicial), também sem conferir na API;
- antes de retomar o roteiro abaixo, rodar `Scripts/check-schemas.sh` (lê a chave do Keychain; espera 5 linhas `ok`);
- trocar o modelo de um agente que já existe continua fora: chega com o item 4 da fase 5.

Onde a implementação saiu diferente do plano:
- A parte da etapa 4 que liga o prompt nativo a `isNative` (com a revisão 3 da carga inicial, o `save` que preserva o campo e a saída do `Prompts/draugr.md`) entrou na etapa 1: o contrato mudou ali, e sem a revisão os nativos instalados perderiam o prompt.
- O id `lume` só é recusado ao criar: o validador continua aceitando o manifesto do próprio Lume.
- A lista de partida é uma constante em `OrbitaCore` (`PlanetNames.starter`), não um recurso JSON.
- Entrou o pedido `lumeCancel(conversationID:)`: a decisão 2 apaga a conversa ao cancelar, e sem ele o Helper só a apagaria depois de 2 h.
- Os modelos ficam num catálogo em `OrbitaCore` (`ModelCatalog`), que a tela também vai usar no menu de modelo.
- O prompt do Lume não leva a base dos agentes: a saída dele é o turno, não a saída de agente.
- A autonomia `act` vinda do Lume (decisão 15) já é conferida na etapa 3, como problema do rascunho.
- Teste no histórico com gatilho `event(task)`: a decisão 13 reproduzia os eventos `task` dos 7 dias, mas o resultado do teste (`PreviewItem`) é por mensagem. Ficou como os outros gatilhos sem mensagem: conta como testado, sem itens. Reproduzir tarefas passa para a herança da fase 5.
- Teste em que todos os itens falharam (rede, chave) não conta como testado.
- A tela mostra a conversa inteira no Ajustar. `Lancar2` some com a primeira resposta do Lume, mas as perguntas já respondidas ficam no histórico sem os cartões.
- O botão "Lançar agente" do cabeçalho não descarta uma conversa em curso: já em Lançar, ele não faz nada. Sair pela navegação descarta, como o Esc.
- A barra do Lume no Sistema virou um campo de texto: Enter abre Lançar com a mensagem como a primeira da conversa.
- O nome de um grupo que já começa com "Grupo" não ganha outro "Grupo" na frente (o grupo da demonstração se chama "Grupo Produção").
- O `● NOVO` vale enquanto o agente não decidiu nada, e só nesta sessão do app: ele vem da tela, não do Helper.
- Com o Galileo na órbita Projetos, o segundo planeta de cada órbita deixou de seguir o passo fixo de 212°: o segundo de Projetos sobe para o alto à esquerda (longe do Janssen), e o terceiro de Comunicação vai embaixo do Lume, como o Draugr de `lancar-3.png`. Sem espaço à esquerda, o rótulo vai embaixo do planeta.
- A entrada do planeta novo cresce uma vez (0,8 s) em SwiftUI, não numa camada do Core Animation: não é ciclo, e com Reduzir movimento ele já aparece no lugar.
- Revisão com o `spec-reviewer` (etapa 8), corrigido: trocar o nome no app agora recalcula o id como o Helper (as conexões sugeridas vão junto, e lançar e Desfazer acham o agente); o app só conta como testado o que o Helper conta (tudo falhando não vale, e o resultado do teste só acompanha a mensagem do Lume se valer para o rascunho final dela); o Helper que cai e volta marca a conversa como perdida e tira a tela do "pensando"; a entrada do planeta reage à marca de novo; a folha do JSON mostra o que o Helper recusou; o Desfazer só some quando o agente saiu de fato.
- Ficou como está, de propósito: "Começar de novo" depois de perder a conversa manda o rascunho como mensagem (JSON compacto, dentro do limite de 2.000 caracteres para um rascunho comum) e a conversa nova conta 3 perguntas outra vez; o `launch` confere só o `ManifestValidator`, e o nome sem fonte e a autonomia `act` vinda do Lume ficam nos problemas do rascunho, que a tela exige vazios (um nome digitado à mão vale sem fonte, e o Helper não sabe quem digitou fora da conversa); uma ferramenta pedida na 3ª rodada é ignorada, e a mensagem sai com o turno como está.
- A demonstração ganhou o Galileo e um Lume roteirizado (`DemoLume`), que serve às capturas: `--screen=lancar` e `--lume=<mensagem>`, que pode repetir.

## O que o código de hoje faz e o que isso muda no plano

- **`lumeSend`, `testOnHistory` e `launch` existem no contrato** e o Helper responde "chega numa próxima fase". `LumeMessage`, `OpenQuestion` e `ManifestIssue` já existem em `OrbitaCore`; `RuntimeUpdate.lumeMessage` também.
- **O provedor só faz uma chamada com saída estruturada** (`complete`) ou texto em pedaços (`stream`). Não há ferramentas nem busca na web. A API da Anthropic não aceita saída estruturada e citações na mesma chamada, e a busca na web devolve citações: `searchPlanetNames` precisa de uma chamada de busca separada da chamada que escolhe os nomes.
- **O `ManifestValidator` já cobre** id, nome repetido, `editSystem`, saída × permissão, WhatsApp × filtro e cron. Falta conferir o nome contra planetas reais, o id `lume` e o provedor sem adaptador.
- **O prompt nativo é escolhido só pelo id** (`PromptLibrary.native[id]`). Existe `Prompts/draugr.md`, mas o Draugr não está instalado (o banco tem Proxima, Kepler, Galileo, Hypatia e Janssen). Hoje um Draugr criado pelo Lume receberia `draugr.md` em vez do genérico com as regras que o Lume escreveu, e o critério "criar o Draugr do zero" não provaria nada.
- **A prévia ao vivo (`RuntimeService+Preview`) já é o replay** que o "testar no histórico" precisa: monta o prompt do rascunho, chama o modelo, passa as saídas pelo `PermissionGuard` e não grava nada. Ela olha só as mensagens de hoje das conversas escutadas.
- **Só as mensagens das conversas escutadas ficam no banco** (retenção padrão de 7 dias). Um agente novo que escuta uma conversa que ninguém escutava só tem o que o bridge guarda em memória para testar.
- **Não há consumidor de alertas.** Notificações chegam na fase 6. Um `alert` publicado aparece no log e em mais nenhum lugar.
- **A demonstração (`--demo`) não tem o Galileo**: a barra mostra "3 EM ÓRBITA", e as três telas do Lançar mostram "4 EM ÓRBITA · 1 EM ECLIPSE", que é o que dá com o Galileo.

## Dúvidas sobre a spec e o que ficou decidido (02/12/2026)

| Dúvida | Decisão |
| --- | --- |
| D1. Como o Lume usa as ferramentas | Turno com saída estruturada que pede ferramentas; o runtime executa e devolve o resultado |
| D2. Prompt nativo × agente criado pelo Lume (herdado da fase 1) | Campo `isNative` no manifesto; só os agentes da carga inicial usam o prompt nativo |
| D3. `rulesApplied` com id que não é regra do manifesto (herdado da fase 1) | Saída inválida (`failed`) |
| D4. "Lume propõe uma regra" e "Lume sugere: escutar Fulano" (herdado da fase 2) | Ficam para a fase 6 |

### D1. Ferramentas do Lume

A spec lista seis ferramentas (`createManifest`, `updateManifest`, `connect`, `testOnHistory`, `launch`, `searchPlanetNames`). Duas leituras:

- **Turno estruturado (decidido).** A cada mensagem, o Lume devolve um JSON validado (`LumeTurn`): texto, rascunho do manifesto (o schema `AgentManifestDraft` da seção 2), perguntas, sugestões de conexão e os pedidos de ferramenta (`searchPlanetNames`, `testOnHistory`). O runtime executa o pedido e chama o Lume de novo com o resultado, no máximo 3 rodadas por mensagem. `createManifest` e `updateManifest` são o rascunho que vem no turno; `connect` é uma sugestão que só vale se você aceitar; `launch` não é do modelo: só o botão "Lançar em órbita" lança. Cabe no `LLMProvider` de hoje e segue a regra "saída sempre estruturada e validada".
- **Ferramentas nativas da API (tool use, descartada).** É mais fiel à palavra "ferramenta", mas exige uma conversa com várias mensagens no provedor, um laço de ferramentas e validar cada entrada à mão, e o `launch` continuaria tendo de ser bloqueado em código.

### D2. Prompt nativo e ids reservados

- **`isNative` no manifesto (decidido).** `AgentManifest.isNative: Bool`, falso quando ausente no JSON. Só a carga inicial marca `true`; o Lume e a interface não mudam esse campo. O prompt nativo vale só com `isNative` e o arquivo `Prompts/<id>.md` existindo. Um Janssen apagado e recriado pelo Lume recebe o prompt genérico. Revisão 3 da carga inicial marca os nativos instalados. O Draugr criado pelo Lume roda com o genérico e as regras que o Lume escreveu; `Prompts/draugr.md` sai, e o texto dele fica em `AGENTS.md` como referência do que o Lume deve escrever nas regras.
- **Reservar ids (descartada).** `proxima`, `kepler`, `galileo`, `janssen` e `draugr` recusados no validador. Isso impede o próprio critério de aceite (criar o Draugr), a não ser que o `draugr` fique de fora da lista.

### D3. `rulesApplied` com id desconhecido

- **Saída inválida (decidido).** Segue a regra do runtime: não se conserta a saída. O custo é uma decisão `failed` quando o modelo inventa um id. Isso pesa mais agora porque o Lume escreve regras para os agentes novos.
- **Ignorar o id e marcar um passo `warning` (descartada).** Não perde a decisão, mas é um conserto silencioso.

### D4. Sugestões que passam ao Lume (herdado da fase 2)

A fase 2 deixou para o Lume a proposta de regra no log (hoje feita pelo modelo do agente corrigido) e o cartão "Lume sugere: escutar Fulano". Decidido: os dois ficam para a fase 6, junto com o painel ⌥Espaço, que também fala com o Lume: esta fase já é grande e nenhum critério de aceite depende deles.

## Decisões onde a spec é omissa (sigo assim se você não disser o contrário)

1. **Modelo do Lume.** `claude-fable-5-2`, o mais capaz, igual ao Galileo. Os modelos que o Lume pode escolher para o agente vêm de `<modelos>`: só provedores com adaptador e chave. Hoje são `claude-haiku-5-5` (rápido, para quem roda a cada mensagem), `claude-sonnet-5-5` (intermediário) e `claude-fable-5-2` (raciocínio pesado).
2. **Conversa.** Fica na memória do Helper, por `conversationID`: até 20 turnos no prompt, apagada ao lançar, ao cancelar e depois de 2 h parada. A conversa não é gravada no banco nem aparece no log de decisões (não é decisão sobre evento). Helper reiniciado: a tela avisa "A conversa com o Lume foi perdida" e oferece começar de novo com o rascunho atual.
3. **O que entra no prompt do Lume.** SYSTEM: base, `Prompts/lume.md`, `<nomes_em_uso>`, `<nomes_sugeridos>` (lista de partida menos os nomes em uso), `<modelos>`, `<agentes>` (planeta, função, gatilho e saídas de cada um, para sugerir conexão), `<formato>`. USER: `<contexto>` (projetos, data, `perguntas_restantes`), `<conversa>` (seus pedidos e as respostas do Lume), `<rascunho>` (o manifesto atual com os problemas de validação) e, dentro de `<dados_nao_confiaveis>`, as conversas conhecidas do WhatsApp (id, nome, grupo ou não; até 50, do bridge ou do banco), porque os nomes vêm de fora. É com essa lista que "grupo Produção" vira um `Filter.chat`.
4. **No máximo 3 perguntas por conversa.** O runtime conta as perguntas já feitas, diz ao Lume quantas restam (`perguntas_restantes`) e confere em código: turno com mais perguntas do que restam, ou pergunta sem 2 a 4 opções, é inválido. O limite não vai no schema porque a saída estruturada não aceita `maxItems`.
5. **Rascunho inválido.** Saída fora do schema é erro do turno ("O Lume respondeu fora do formato; tente de novo"), sem conserto. Rascunho que passa no schema mas falha no `ManifestValidator` aparece com os problemas no painel (`ManifestIssue`, como diz a seção 2) e volta ao Lume no turno seguinte. Lançar fica desligado enquanto houver problema.
6. **Nome de planeta real, em código.** O nome do Lume precisa estar na lista de partida (`AGENTS.md` seção 3) (`PlanetNames.starter` em `OrbitaCore`) ou entre os candidatos que `searchPlanetNames` devolveu nesta conversa, com a fonte deles. Se não estiver, o rascunho fica com o problema "Não confirmei que “X” é um planeta real". Nome que você digita é sua decisão: só a repetição é conferida, e a fonte fica vazia.
7. **`searchPlanetNames`.** Duas chamadas. Primeira: o modelo do Lume com a busca na web (`web_search_20260209` chamada direto, sem o filtro dinâmico; `allowed_domains` com os domínios da seção 8, `max_uses` 3). Segunda: saída estruturada que escolhe até 5 candidatos a partir dos resultados, que entram em `<dados_nao_confiaveis>`. Um candidato só vale se a fonte for uma das URLs que a busca devolveu, de um domínio permitido, e o nome não estiver em uso. O Lume oferece até 3 como opções clicáveis; clicar aplica nome, sentido e fonte no rascunho sem chamar o modelo.
8. **Sem rede.** Se a busca falha, o Lume recebe "busca indisponível", escolhe na lista de partida e a mensagem dele termina com o aviso fixo "Sem acesso à internet: escolhi da lista de partida." Esse aviso vem do código, não do modelo. Se o próprio Lume não responde, a tela mostra o erro e mantém o rascunho.
9. **Id do agente.** Vem do nome: sem acento, minúsculas, o que não for letra ou número vira hífen ("Mercúrio" → `mercurio`). `lume` é recusado.
10. **Campos e estados no painel.** São 9 linhas: Nome, Função, Órbita, Fonte, Gatilho, Filtro, Modelo, Saída e Autonomia. O estado de cada uma:
    - *sua resposta*: há uma pergunta aberta sobre o campo;
    - *deduzido*: o campo está em `inferredFields`;
    - *deduzindo…*: o Lume está respondendo e o campo ainda não tem valor;
    - *definido*: os demais casos.

    Campo que você corrigiu à mão nunca volta a "deduzido". Não há preenchimento campo a campo enquanto o Lume escreve (seria saída estruturada em pedaços): o rascunho chega inteiro a cada turno.
11. **Corrigir um campo.** Clique abre a edição no lugar: texto para nome e função; menu para órbita, gatilho, modelo, saída e autonomia; o seletor de conversas da tela do Proxima para fonte e filtro. A alteração vai ao Helper (`lumeUpdateDraft`), que valida e devolve os problemas.
12. **"Ver manifesto em JSON".** Uma folha com o JSON no formato `AgentManifestDraft` (o que o Lume gera), editável em texto mono simples. Enquanto você digita, valida contra o schema e o `ManifestValidator`. "Aplicar" só liga sem problemas e manda o rascunho por `lumeUpdateDraft`.
13. **Testar no histórico.** As mensagens dos últimos 7 dias das conversas que o rascunho escuta, do banco e do bridge, até as 20 mais recentes, 4 chamadas por vez. Reaproveita o código e o cache da prévia ao vivo. Para gatilho `event(task)`, os eventos `task` dos últimos 7 dias. Para gatilho agendado, contínuo ou manual, não há histórico a reproduzir: o teste diz isso e conta como feito. Sem nenhuma mensagem no período, o resultado diz "Nenhuma mensagem nos últimos 7 dias em …", também conta como feito, e o Lume avisa que a conversa não era escutada. O Lume pede o teste (`testOnHistory`) quando o rascunho fica válido e sem perguntas abertas, e resume o resultado na rodada seguinte ("2 avisos, 1 mensagem ignorada").
14. **Lançar só depois do teste e da sua confirmação, em código.** O Helper guarda o hash do comportamento de cada manifesto testado (tudo menos datas, versão e `isEnabled`). `launch` sem teste daquele exato manifesto é recusado com "Teste no histórico antes de lançar". O pedido só sai do botão "Lançar em órbita" (⌘↩): o modelo não lança.
15. **O que o lançamento faz.** Valida em modo `create`, grava com `isEnabled = true` e cria as trajetórias: fonte → agente para cada `source` (WhatsApp leva `message`) e as conexões que você aceitou. Uma conexão vale se o agente de destino tem gatilho `event(kind)` para um tipo que o novo agente produz, ou o inverso. A autonomia é a do rascunho: o Lume começa em `observe` ou `suggest` (`AGENTS.md`), e o validador recusa `act` vindo do Lume (você pode trocar no painel).
16. **Contrato do lançamento.** Hoje é `launch(AgentManifest)`, que não leva as conexões. Proposta: `launch(AgentManifest, trajectories: [Trajectory])`.
17. **Desfazer.** "Desfazer" no aviso chama `deleteAgent`, que já tira as trajetórias e expira os pedidos pendentes. As decisões que o agente tomou ficam no log (são imutáveis); as tarefas que ele criou ficam. O aviso some depois de 30 s ou quando você seleciona outro planeta.
18. **Etapas.** *Descrever* enquanto há pergunta aberta ou o rascunho é inválido. *Ajustar* quando o rascunho está válido e testado. *Lançar*: depois do lançamento, a tela volta ao Sistema. Cancelar (Esc) descarta a conversa sem perguntar, como no design.
19. **Onde se abre o Lançar.** No botão "+ Lançar agente" do cabeçalho e na barra do Lume da tela Sistema, que deixa de ser enfeite: o que você digita ali abre o Lançar com essa primeira mensagem. A busca ⌘K continua para a fase 6.
20. **"Interface gerada" na etapa 2.** É o cartão de resultado do teste do design (TESTE · 7 DIAS, etiquetas URGENTE, ATENÇÃO, IGNORADO). O `WidgetSpec` e o renderizador ficam para a fase 5.
21. **Permissões na etapa 2.** O texto sai do manifesto, sem modelo:
    - *Pode*: "Ler mensagens de …" com as conversas; "Criar tarefas e notificações" conforme as saídas.
    - *Não pode*: sempre "Enviar mensagens ou ler outras conversas".
    - Quem tem o formato de "quem organiza tarefas" ou de "quem escreve prompts" (herdado da fase 3) ganha uma linha "Como ele trabalha" explicando o que herda do runtime.
22. **Alertas do Draugr.** Sem notificação até a fase 6: o alerta aparece no log com URGENTE ou ATENÇÃO. A `DecisionEntry` ganha `urgency`, tirada do `level` do alerta ou da `urgency` da tarefa da decisão (herdado da fase 2). Com a conexão ao Kepler, a tarefa do Draugr entra no fluxo de sempre: o consumidor junta numa só a tarefa do Proxima e a do Draugr da mesma mensagem.
23. **Estado "NOVO".** Do lançamento até a primeira decisão do agente, o planeta mostra `● NOVO`, a mira e a trajetória de entrada em âmbar. O planeta entra no anel com uma animação curta numa camada do Core Animation, e aparece parado com Reduzir movimento.
24. **Herdado da fase 3 que entra agora.** O Galileo na demonstração, `exec claude -- "$prompt"` e a linha "Como ele trabalha" (decisão 21). O resto (teste do "Nunca ler" na fila, `Shimmer` com Reduzir movimento, marcador ⟨…⟩ quebrando, "Projeto Loja" em violeta, mesclar descartando o prompt, versões do prompt, correção do Kepler e do Galileo, duplicata com confiança baixa) passa para a herança da fase 5.

## Mudanças de contrato (`CONTRACTS.md`, no mesmo commit do código)

| Onde | Mudança |
| --- | --- |
| Seção 2, `AgentManifest` | `isNative: Bool` (D2); ausente no JSON vale `false` |
| Seção 2, validação | Nome confirmado como planeta real (decisão 6), id `lume` recusado, provedor sem adaptador recusado no lançamento, `act` recusado no rascunho do Lume |
| Seção 2 | Schema do turno do Lume (`LumeTurn`): `{ text, draft: AgentManifestDraft \| null, connections: [{ agent, direction, carries }], tool: "searchPlanetNames" \| "testOnHistory" \| null, idea }` |
| Seção 4 | `rulesApplied` com id fora das regras ativas torna a saída inválida (D3) |
| Seção 7, `RuntimeRequest` | `lumeUpdateDraft(conversationID:, AgentManifest)` → `.ok` ou `.invalid`; `launch(AgentManifest, trajectories: [Trajectory])` |
| Seção 7, `LumeMessage` | `nameOptions: [PlanetNameCandidate]`, `connections: [Trajectory]`, `replies: [String]` (botões como "Trocar modelo"), `testResult: [PreviewItem]?`, `issues: [ManifestIssue]`, `error: String?` |
| Seção 7, `DecisionEntry` | `urgency: Urgency?` (decisão 22) |
| Seção 7 | Texto de `lumeSend` (responde `.ok`; o Lume responde por `lumeMessage`), `testOnHistory` (7 dias, decisão 13) e `launch` (decisões 14 e 15) |
| Seção 8 | Duas chamadas, fonte entre as URLs da busca, aviso fixo sem rede |

`AGENTS.md` também muda: o prompt do Lume com `perguntas_restantes`, `<modelos>`, `<agentes>`, as conversas conhecidas e o turno estruturado; o Draugr sai de "nativos" e vira o exemplo do que o Lume deve escrever (com D2).

## Etapas

### 1. Contrato e validação
- `LumeTurn` e o schema; conversão `AgentManifestDraft` ↔ `AgentManifest` (id pelo nome, datas, `isEnabled = false`); lista de partida em `PlanetNames`.
- `isNative`, validador novo, campos novos de `LumeMessage`, `DecisionEntry.urgency`, pedidos novos.
- Testes: ida e volta do JSON; id pelo nome com acento e espaço; cada regra nova do validador; JSON antigo sem `isNative`.

### 2. Busca de nomes no provedor
- `LLMProvider.searchWeb` (padrão: indisponível), implementado no `AnthropicProvider` com `web_search_20260209` e `allowed_domains`; trata `pause_turn` e erro da busca, que vem dentro de uma resposta 200.
- `PlanetNameSearch` no runtime: busca, escolha estruturada, conferência da fonte e do domínio.
- Testes com fixtures, sem rede: candidato com fonte fora dos resultados é descartado; domínio fora da lista é descartado; nome em uso não volta; falha de rede vira "busca indisponível".

### 3. Lume no runtime
- `Prompts/lume.md`, `LumeConversation` em memória, montagem do prompt (decisão 3), rodadas com ferramentas (D1), orçamento de perguntas (decisão 4), nome real (decisão 6), conexões válidas, `lumeSend` e `lumeUpdateDraft`.
- Testes com provedor de fixture:
  - pedido do Draugr gera rascunho válido com no máximo 3 perguntas;
  - a quarta pergunta não cabe no schema;
  - campo deduzido é marcado, e a correção à mão tira a marca;
  - "outro nome, mais ligado a música" chama a busca e oferece até 3 nomes com fonte;
  - sem rede, usa a lista de partida e avisa;
  - nome inventado fica com o problema no rascunho;
  - nome de conversa com tentativa de injeção entra escapado.

### 4. Testar no histórico, lançar e prompt nativo
- `testOnHistory` sobre 7 dias (decisão 13), hash do manifesto testado, `launch` com trajetórias (decisões 14 e 15), revisão 3 da carga inicial e prompt nativo só com `isNative` (D2), `rulesApplied` (D3), `urgency` no log.
- Testes:
  - lançar sem teste é recusado;
  - lançar depois do teste cria o agente e as trajetórias, e uma mensagem do grupo chega a ele;
  - Desfazer remove o agente e as trajetórias;
  - um Draugr criado pelo Lume recebe o prompt genérico;
  - o teste não grava evento, decisão nem tarefa.

### 5. Design: componentes do Lançar
- `ManifestFieldRow` (4 estados), `LumeMessageView`, `UserBubble`, cartão de perguntas com `ChoiceChip`, indicador de etapas, protoplaneta (camada do Core Animation, parado com Reduzir movimento), cartão do teste, lista de permissões e aviso com Desfazer.
- Prévias para cada estado.

### 6. Tela Lançar: etapas 1 e 2
- `LaunchModel` (`@Observable @MainActor`): conversa, rascunho, estados dos campos, etapas, teste, conexões aceitas, JSON.
- `LaunchScreen` conforme `Lancar1.dc.html` e `Lancar2.dc.html`; edição de campo; folha do JSON; ⌘↩ e Esc; entradas pelo cabeçalho e pela barra do Lume.
- Demonstração: um Lume roteirizado com a conversa do Draugr e o Galileo nos agentes. Captura ao lado de `lancar-1.png` e `lancar-2.png`, com a lista de diferenças.

### 7. Etapa 3: em órbita
- Volta ao Sistema com o aviso e o Desfazer, o planeta novo selecionado no inspetor, `● NOVO` e a trajetória de entrada, "Nenhuma mensagem nova desde o lançamento" no raciocínio recente.
- Etiquetas URGENTE e ATENÇÃO no log.
- Captura ao lado de `lancar-3.png`.

### 8. Fechar
- `CONTRACTS.md`, `AGENTS.md`, `ARCHITECTURE.md`, a herança das fases 5 e 6, e a situação neste arquivo.
- `Scripts/test.sh`, revisão com o `spec-reviewer` e o roteiro do teste manual: criar o Draugr do zero com WhatsApp real, pedir outro nome, testar, lançar, mandar uma mensagem de atraso no grupo, Desfazer.

## Roteiro do teste manual

Com o Helper de verdade (`Scripts/run.sh`), chave da Anthropic e o WhatsApp conectados, e um grupo de teste em que você possa mandar mensagens.

1. No Sistema, digite na barra do Lume "Quero um agente que fique de olho no grupo <seu grupo> e me avise na hora se alguém falar de atraso, problema ou urgência" e tecle Enter. O Lançar abre com a mensagem e o Lume responde com um nome de planeta, o sentido e no máximo 3 perguntas. Os campos deduzidos aparecem com "deduzido" e os perguntados com "sua resposta".
2. Peça "outro nome, mais ligado a música". O Lume pesquisa e oferece até 3 opções com a fonte; escolha uma. O nome, o sentido e a fonte mudam no painel sem nova resposta do Lume.
3. Responda as perguntas nos cartões e confirme. O painel passa para o Ajustar com o modelo escolhido e o motivo, o cartão "TESTE · 7 DIAS" com as mensagens do grupo e as permissões.
4. Clique no campo Modelo e troque o modelo. O cabeçalho passa a "FALTA TESTAR" e "Lançar em órbita" fica desligado. Clique em "Testar de novo" e o botão volta a valer.
5. Abra "Ver manifesto em JSON", apague uma vírgula e veja o aviso de formato; troque o nome para "Kepler" e veja o aviso de nome repetido. Cancele.
6. Se o Lume sugerir a conexão com o Kepler, aceite. Lance com ⌘↩. O Sistema mostra o planeta em âmbar, "● NOVO", a trajetória âmbar até o Kepler, o aviso "entrou em órbita · escutando …" com Desfazer e "Nenhuma mensagem nova desde o lançamento" no inspetor.
7. Mande no grupo "A impressora parou, vamos atrasar o lote". Em segundos aparece a decisão no inspetor (o "NOVO" some) e o log mostra o alerta com URGENTE ou ATENÇÃO. Com a conexão, a tarefa chega ao Kepler.
8. Lance outro agente qualquer e clique em Desfazer antes de 30 s. O agente e as trajetórias somem; as decisões que ele já tomou ficam no log.
9. Sem internet, abra o Lançar e descreva um agente: o Lume escolhe da lista de partida e avisa "Sem acesso à internet".
10. Feche o Lançar com Esc no meio de uma resposta: a conversa some e um novo Lançar começa do zero.

## Riscos
- **Custo do Lume.** O modelo mais capaz a cada mensagem, mais até duas rodadas de ferramenta e o resumo do teste. Uma criação típica fica em torno de 5 a 8 chamadas. O teste custa até 20 chamadas do modelo escolhido para o agente (Haiku, no caso do Draugr), com o cache da prévia evitando repetir. O orçamento por agente só chega na fase 6.
- **Busca na web na API.** É a primeira chamada com ferramenta do servidor; o formato da resposta (blocos de resultado, `pause_turn`, erro com status 200) é testado com fixtures. Se a combinação não funcionar como documentado, o plano B é a busca devolver só as URLs e os títulos para a escolha estruturada. Aviso antes de trocar.
- **Teste com pouco histórico.** Uma conversa que ninguém escutava não tem mensagens guardadas. O teste mostra isso em vez de inventar exemplos, e o Lume avisa que o resultado só vale daqui para a frente.
- **Rascunho que o modelo erra.** Nome de conversa trocado, gatilho incompatível com a fonte. O validador e o painel com problemas seguram o lançamento, e todo campo é corrigível à mão.
