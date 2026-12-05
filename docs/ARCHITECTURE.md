# Órbita — Arquitetura em Swift

Exportado do documento de arquitetura em 02/12/2026. Os tipos completos estão em `CONTRACTS.md`, que prevalece em caso de conflito.

## Visão geral

O Órbita roda em dois processos Swift e dois sidecars Node: a janela pode fechar que os agentes continuam trabalhando no `OrbitaHelper`.

```
┌──────────────────┐        ┌─────────────────────────┐  JSON-RPC  ┌──────────────────┐
│ Órbita.app       │  XPC   │ OrbitaHelper            │◄──────────►│ Sidecars Node    │
│ Interface SwiftUI│◄──────►│ Runtime em 2º plano     │   stdio    │  whatsapp-bridge │
│  Sistema · grafo │        │  Lume · orquestrador    │            │  agent-bridge    │
│  Lançar agente   │        │  EventBus · trajetórias │            └──────────────────┘
│  Tarefas · Log   │        │  Agentes · um actor cada│   HTTPS    ┌──────────────────┐
│  Configurações   │        │  Store · SQLite (GRDB)  ├──────────►│ Fora do Helper   │
│  Painel ⌥Espaço  │        └─────────────────────────┘            │  Anthropic·OpenAI│
│  Menu bar        │                                               │  Ollama local    │
└──────────────────┘                                               │  Keychain·Termin.│
                                                                   └──────────────────┘
```

A interface só fala com o Helper (XPC). O Helper concentra o runtime e conversa com os sidecars (JSON-RPC) e com os provedores (HTTPS).

Quatro princípios guiam o resto do documento:

- **Agente é dado, não código:** todo agente é um manifesto JSON; o Lume cria agentes gerando manifestos.
- **Tudo é evento:** fontes, agentes e saídas se ligam por trajetórias no barramento; o grafo da tela é esse barramento.
- **Confiança antes de autonomia:** toda decisão é registrada com raciocínio, e ações com impacto passam por você.
- **Local primeiro:** filtro, histórico e chaves ficam no Mac; só o necessário vai para o modelo.

## Módulos

O código fica num pacote SwiftPM com vários targets. O `OrbitaCore` não depende de nada, e a interface nunca fala direto com provedores ou conectores: tudo passa pelo runtime.

| Módulo | Responsabilidade | Depende de |
| --- | --- | --- |
| `OrbitaCore` | Modelos de domínio (manifesto, eventos, decisões, tarefas, projetos) e protocolos | — |
| `OrbitaRuntime` | Barramento de eventos, scheduler, execução dos agentes, Lume (orquestrador), fila de aprovação | Core, Store, Providers, Connectors |
| `OrbitaProviders` | Protocolo `LLMProvider` e adaptadores (Anthropic, Claude Code, OpenAI, Ollama/MLX, Agent SDK) | Core |
| `OrbitaConnectors` | Fontes de eventos: WhatsApp, arquivos, limites do Claude Code (fase 7) | Core |
| `OrbitaStore` | Persistência: manifestos, tarefas, log de decisões, retenção | Core |
| `OrbitaDesign` | Tokens, componentes (planeta, órbitas, linhas de manifesto) e renderizador de widgets | Core |
| `Orbita` (app) | Interface SwiftUI, painel ⌥Espaço, menu bar | Design, cliente XPC |
| `OrbitaHelper` | Processo em segundo plano que roda o runtime com a janela fechada | Runtime |
| `whatsapp-bridge` | Sidecar Node (Baileys), somente leitura | — |
| `agent-bridge` | Sidecar Node com o Claude Agent SDK, para tarefas agênticas | — |

## Modelo de domínio

Todo agente é um `AgentManifest` declarativo: criar um agente novo é gerar um manifesto válido, nunca escrever código novo. Todos os tipos são `Codable` e `Sendable` (Swift 6, concorrência estrita). Definições completas em `CONTRACTS.md`.

```swift
struct AgentManifest: Codable, Sendable, Identifiable {
    let id: AgentID
    var planet: String              // "Proxima"
    var role: String                // "Escuta WhatsApp"
    var orbit: Orbit                // .comunicacao, .projetos, .maquina
    var trigger: Trigger
    var sources: [SourceRef]
    var filters: [Filter]           // contatos, grupos, remetentes
    var rules: [Rule]               // texto em linguagem natural
    var model: ModelRef             // provedor + modelo
    var autonomy: Autonomy
    var permissions: Set<Permission>
    var outputs: Set<PayloadKind>
    var widget: WidgetSpec?
    var isEnabled: Bool
    var version: Int
}
```

Eventos são o que viaja entre fontes, agentes e saídas. A `Trajectory` é a aresta do grafo: uma assinatura com condição. Cada decisão é um registro imutável; as correções ficam ao lado e alimentam regras e exemplos. Tarefas podem carregar um `CodePrompt` gerado pelo Galileo, e projetos podem ter um repositório vinculado. Numa cadeia de agentes (quem escuta → Kepler → Galileo), a tarefa leva adiante os `details` de quem a propôs, e cada agente disparado por tarefa vê o que os anteriores concluíram (`decisoes_anteriores`), com o contexto do projeto medido pelo papel de cada um (`AGENTS.md`, seção 1).

## Runtime

O runtime roda no `OrbitaHelper`, com um `actor` por agente: cada agente processa seus eventos em série e nunca bloqueia os outros.

**Mudanças no sistema.** Pedidos que alteram agentes, trajetórias ou aprovações entram numa fila e rodam um por vez. Editar um agente ativo troca o manifesto sem fechar a caixa de entrada: o evento em andamento termina com o manifesto antigo e os da fila usam o novo. Pausar deixa o evento em andamento terminar (ele vira decisão) e descarta a fila, porque um agente em eclipse não escuta.

**Barramento de eventos.** Um `actor` guarda as trajetórias e entrega cada evento só aos agentes que o assinam.

```swift
actor EventBus {
    private var inboxes: [AgentID: AsyncStream<OrbitEvent>.Continuation] = [:]
    private var routes: [Trajectory] = []

    func subscribe(_ agent: AgentID) -> AsyncStream<OrbitEvent> {
        let (stream, inbox) = AsyncStream.makeStream(
            of: OrbitEvent.self,
            bufferingPolicy: .bufferingNewest(200)
        )
        inboxes[agent] = inbox
        return stream
    }

    func publish(_ event: OrbitEvent) {
        for route in routes where route.accepts(event) {
            inboxes[route.to]?.yield(event)
        }
    }

    func setRoutes(_ routes: [Trajectory]) { self.routes = routes }
}
```

**Execução de um agente.** O `AgentRunner` consome a caixa de entrada e, para cada evento:

1. monta o contexto (regras do manifesto, correções recentes como exemplos, dados do projeto);
2. chama o provedor pedindo saída estruturada (`verdict`, `confidence`, `steps`, `outputs`);
3. grava a `Decision` no log;
4. passa as saídas pelo portão de autonomia: em `.observe` só registra, em `.suggest` vai para "Aguardando você", em `.act` publica no barramento;
5. publica os eventos aprovados para os próximos agentes.

```swift
actor AgentRunner {
    let manifest: AgentManifest
    let provider: any LLMProvider
    let bus: EventBus
    let store: DecisionStore
    let gate: AutonomyGate

    func run() async {
        for await event in await bus.subscribe(manifest.id) {
            guard !Task.isCancelled else { return }
            do {
                let decision = try await decide(on: event)
                try await store.append(decision)
                for output in try await gate.release(decision, autonomy: manifest.autonomy) {
                    await bus.publish(output)
                }
            } catch {
                await store.recordFailure(error, event: event, agent: manifest.id)
            }
        }
    }
}
```

**Gatilhos e limites.**

- **Scheduler:** gatilhos `schedule` e `continuous` viram `Task`s com `ContinuousClock` e publicam um evento sintético, como "sexta 18:00".
- **Consumo, sem limite:** toda chamada ao modelo é medida em código (`UsageMeter`), na conta do agente ou do Lume, e a tela Modelos mostra os tokens, as chamadas e o custo estimado de hoje. Nada para, espera ou é descartado por consumo: nem os agentes, nem o Lume, nem a caixa de entrada de cada agente. O teto de gasto é o da chave no console da Anthropic. Regras em `CONTRACTS.md`, seção 2.
- **Retentativa:** backoff exponencial só em erros transitórios (rede, 429, 5xx).
- **Permissões checadas em código:** o runtime recusa saídas fora de `permissions` mesmo que o modelo as peça. O prompt nunca é a única barreira.

**Lume (orquestrador)** é um agente especial que conversa para criar agentes. A cada mensagem ele devolve um turno estruturado (`LumeTurn`, `CONTRACTS.md` seção 8) com o rascunho do manifesto, as perguntas, as conexões sugeridas e, se quiser, uma ferramenta: `searchPlanetNames` (pesquisa na web nomes de planetas reais quando a lista de partida não serve), `searchChats` (procura no bridge, sem modelo, uma conversa do WhatsApp fora das 50 recentes que o prompt leva) ou `testOnHistory`. O runtime executa a ferramenta e devolve o resultado na rodada seguinte: no Lançar, uma por mensagem (2 rodadas); no painel do Lume, até 3 leituras ou buscas (4 rodadas). Todo rascunho passa pelo `ManifestValidator` e pela conferência do nome antes de aparecer na tela. Lançar não é ferramenta do Lume: só o botão "Lançar em órbita" manda `launch`, e o Helper recusa um rascunho que não foi testado no histórico do jeito que está.

**Lume na conversa (painel do Lume).** A outra conversa com o Lume, aberta pela estrela, responde sobre o sistema e muda o que as telas mudam. Cada resposta é um `LumeAssistantTurn` (`CONTRACTS.md`, seção 2): o turno do Lançar (criar agente na própria conversa) mais uma leitura (`read`) e as ações propostas (`actions`). O estado do sistema vai em texto no prompt, montado em código a cada rodada; o detalhe (manifesto de um agente, decisões, tarefas, atividade de hoje) o runtime lê quando o Lume pede, sem modelo, e devolve na rodada seguinte como dado não confiável. As ações viram cartões com o texto escrito em código e ficam guardadas na conversa, no Helper: o modelo não executa nada. Só `lumeConfirm`, o clique no cartão, monta o pedido com o estado de agora e o manda pelo mesmo `handle` das telas, com as mesmas regras (validação do manifesto, ligações, permissões, aprovações). Os arquivos: `RuntimeService+LumeAssistant` (rodadas, leituras, modelo, lançar na conversa), `RuntimeService+LumeActions` (conferir, descrever e executar cada ação) e `PromptAssembler+LumeAssistant`.

## Provedores de LLM e sidecars

Cada agente escolhe seu modelo pelo `ModelRef`; o runtime só conhece o protocolo `LLMProvider`. Trocar de modelo é mudar um campo do manifesto.

```swift
protocol LLMProvider: Sendable {
    var id: ProviderID { get }
    func complete<Output: Decodable & Sendable>(
        _ request: CompletionRequest,
        returning: Output.Type
    ) async throws -> Completion<Output>
    func stream(_ request: CompletionRequest) -> AsyncThrowingStream<String, Error>
    func searchWeb(_ request: WebSearchRequest) async throws -> WebSearchResult  // busca de nomes do Lume
    var pause: ProviderPause? { get }   // parada em curso: o plano do Claude Code esgotado (fase 8)
    func shutdown() async               // o Helper está parando: encerra o que tem em andamento
    func runTools<Output: Decodable & Sendable>(  // planeta com ferramentas: só o Claude Code
        _ request: ToolRunRequest,
        returning: Output.Type
    ) async throws -> ToolRun<Output>
}
```

`searchWeb`, `pause`, `shutdown` e `runTools` têm padrão vazio: sem busca, nunca para, nada a encerrar, sem ferramentas (`unavailable`).

| Adaptador | Uso típico | Como fala |
| --- | --- | --- |
| `AnthropicProvider` | Proxima, Draugr, Kepler, Galileo, Lume | API Messages via `URLSession`, saída estruturada por ferramenta/JSON |
| `ClaudeCodeProvider` | Os mesmos agentes, pelo plano do Claude Code (fase 8), e o planeta com ferramentas | `claude -p` como processo filho (no máximo 2, 120 s cada), saída por JSON Schema, sem ferramentas e sem sessão; o planeta com ferramentas roda à parte, um por vez, com as ferramentas liberadas e os comandos no sandbox |
| `OpenAIProvider` | Agentes que você quiser testar com GPT (sem fase marcada) | API via `URLSession` |
| `LocalProvider` | Tarefas simples, sem custo (sem fase marcada) | Ollama (HTTP local) ou MLX |
| `AgentSDKProvider` | Tarefas agênticas com ferramentas e MCP | Sidecar `agent-bridge` (Node) |

**Sidecars.** O Claude Agent SDK e o Baileys são TypeScript, então rodam como processos filhos do `OrbitaHelper`:

- **Comunicação:** JSON-RPC por `stdin`/`stdout` (uma linha por mensagem).
- **Ciclo de vida:** o Helper inicia, monitora e reinicia o sidecar se ele cair (com backoff).
- **Distribuição:** os pacotes vão dentro do bundle (`Contents/Resources/Sidecars/<nome>`: código compilado e só as dependências de produção, copiadas). Por ora o Node é o instalado na máquina (22.18 ou mais novo): o `Scripts/build-app.sh` grava o caminho dele em `Contents/Resources/Sidecars/node-path` e o Helper chama esse caminho. Embutir o binário do Node, para não depender da instalação, não tem fase marcada: são cerca de 100 MB num app de uso pessoal (fase 6, decisão 14). Sem Node ou pnpm na montagem, o app sai sem o conector e a tela do agente avisa.
- **App ↔ Helper:** usam XPC (`NSXPCConnection`), com o Helper registrado como LaunchAgent via `SMAppService` (`RunAtLoad`: sobe no login, sem precisar abrir o app, para os agentes agendados não perderem o horário).

**Chaves e acesso.** As chaves ficam no Keychain, uma por provedor. Para a Anthropic, a fase 8 deixa escolher em Modelos entre a chave de API (padrão) e o Claude Code já logado no Mac: aí o Helper roda o `claude` em modo não interativo, sem ferramentas, e nunca lê nem guarda a credencial dele. Os manifestos não mudam (`provider: anthropic`). Detalhes em "Acesso pelo Claude Code (fase 8)", abaixo.

**Abrir no Claude Code.** O botão da tarefa pede ao Helper, que grava o prompt num arquivo só do usuário e um script `.command` ao lado, e abre o script no Terminal (`open -a Terminal`). O script entra na pasta do repositório, lê o prompt para uma variável, apaga os dois arquivos e roda `claude` com ela (e `--permission-mode plan` se "modo plano" estiver ligado). O texto do prompt veio de mensagens: nunca é escrito dentro do script, só lido do arquivo. Detalhes em `CONTRACTS.md` seção 7.

## Conector WhatsApp e privacidade

O `whatsapp-bridge` é somente leitura por construção: a interface RPC dele não tem nenhum método de envio.

O caminho de uma mensagem, em ordem:

1. O sidecar recebe a mensagem pelo protocolo de dispositivo vinculado.
2. O `ListenFilter` aplica, em Swift e no Mac: bloqueados ("Nunca ler"), lista de conversas escutadas e filtro de remetentes por grupo.
3. Mensagem que não passa é descartada em memória: não é gravada nem enviada a nenhum modelo. O filtro roda de novo na hora de o agente decidir (a mensagem pode ter esperado na fila, ou estar sendo refeita por uma correção, depois de o filtro mudar) e sobre as mensagens anteriores que iriam como contexto.
4. Mensagem que passa vira `OrbitEvent` e é gravada com a retenção configurada (1, 3, 7, 14 ou 30 dias; padrão 7). Ela é entregue só aos agentes cujo filtro a aceita; "Nunca ler" de qualquer agente vale para todos.
5. Áudios, se a transcrição estiver ligada, viram texto no próprio Mac (framework Speech, só com reconhecimento local) antes da análise. O áudio só é pedido ao bridge depois de a mensagem passar no filtro, e o arquivo é apagado ao fim da transcrição.

**Pendente.** O que chega com o bridge fora do ar (Mac dormindo, app fechado, reinício) o WhatsApp guarda e entrega ao conectar, em lotes de 100 que o cliente pede, e avisa o fim com `<ib><offline/></ib>`. As mensagens novas só chegam depois desse fim. O Baileys pede só o primeiro lote; com mais de 100 pendentes a entrega não terminava, e toda mensagem nova ficava presa até a próxima reconexão, que de novo só trazia 100. Por isso o bridge pede os lotes seguintes (a cada 3 s, até o fim, ou reconecta se ele não vier), e o Baileys fica no 7.0.2, que confirma os avisos de status (`<status>`): sem a confirmação, o servidor também segurava a fila. Do pendente, o que foi enviado nas últimas 24 horas passa pelo mesmo caminho da mensagem ao vivo; o mais antigo fica só na memória do bridge, como contexto e prévia, para uma volta depois de dias não virar uma rajada de decisões.

**Retenção.** As mensagens ficam numa tabela à parte (`messages`), apagável, e não no log de eventos, que é só de inserção. A limpeza roda quando o Helper sobe e a cada 6 horas; além do prazo há um teto de 20.000 mensagens (as mais antigas saem primeiro) e o texto é cortado em 4.000 caracteres. A decisão continua no log depois que a mensagem sai: o detalhe só perde a citação. O bridge guarda em memória, sem disco, no máximo 8 dias, 300 mensagens por conversa e 10.000 no total, para atender a lista de conversas e a prévia.

**Agenda.** Os nomes salvos no telefone chegam ao bridge uma vez só, logo depois do QR (e depois só o que muda); os grupos, ao contrário, ele pede de novo a cada conexão. Por isso o bridge grava a agenda (id, nome salvo, nome do perfil e se já houve conversa direta; mensagem nenhuma) cifrada na pasta da sessão, com a mesma chave, em lote alguns segundos depois da última mudança, com teto de 10.000 pessoas; quem só tem nome de perfil (gente de grupo) sai primeiro. A lista de conversas junta a agenda ao que está em memória, então um contato salvo aparece mesmo sem mensagem recente, e a busca acha pelo nome salvo, pelo do perfil, pelo assunto do grupo (sem acento, palavras em qualquer ordem) ou, numa busca sem letras, pelos dígitos do número. Uma sessão que já passou da primeira sincronização e está sem nenhum nome salvo (a de antes da agenda, ou uma que a perdeu) pede ao WhatsApp, depois de conectar, a cópia inteira da coleção dos contatos, uma vez por subida do bridge: é leitura, o mesmo pedido de depois do QR, sem precisar ler o QR de novo.

**Sessão.** As credenciais do dispositivo vinculado ficam cifradas em disco (AES-256-GCM, em `~/Library/Application Support/Orbita/whatsapp-session/`). A chave de 32 bytes nasce no Helper, mora no Keychain e chega ao bridge por variável de ambiente a cada subida. "Desconectar" apaga a sessão, a agenda e as mensagens guardadas; o mesmo acontece quando o telefone remove o dispositivo.

**Mensagens minhas.** O que eu envio numa conversa escutada é gravado com a marca `mine` e serve só de contexto: nunca dispara decisão nem aparece como item da prévia.

**Prévia ao vivo.** `previewRules` roda o rascunho do manifesto sobre as mensagens de hoje das conversas que o rascunho escuta (banco + histórico do bridge, no máximo 20, 4 chamadas ao modelo por vez). Nada é gravado; o resultado fica num cache em memória por (prompt, modelo, mensagem, dia), então mudar só o filtro não gasta chamada. Desde a fase 6 a prévia só chama o modelo pelo botão "Atualizar prévia" (`refresh: true`): abrir a tela ou editar uma regra devolve o que está no cache e quantas mensagens ficaram sem prévia. Antes, cada pausa na digitação de uma regra custava até 20 chamadas.

**Correção.** Corrigir uma decisão no log grava uma `Correction` e nunca altera a decisão. O efeito (criar, apagar ou pedir confirmação de uma tarefa) vira evento, pedido ou decisão novos. Com o toggle ligado, a regra proposta entra no manifesto do agente com origem na correção, e as decisões parecidas de hoje são reprocessadas depois da resposta (o que a decisão antiga criou só sai quando a nova é gravada sem falha). Uma decisão já contrariada não aceita outra correção. As correções recentes entram no prompt do agente como `<exemplos>`. Decisão sobre tarefa tem correção própria (fase 6): de quem organiza tarefas, "Projeto errado" muda o projeto da tarefa na hora e "Não era duplicata" traz de volta a tarefa apagada, as duas sem chamar o modelo e sem passar pelo barramento; as demais (prompt gerado, pedido de mover ou mesclar) só aceitam "Estava certo". Quem diz qual cabe é o Helper, no detalhe da decisão, e ele confere de novo ao aplicar.

**Risco.** Cliente não oficial pode levar a restrição do número, mesmo só lendo. Testar primeiro com um número secundário. O conector fica isolado atrás de `Source`, então dá para trocá-lo sem mexer nos agentes.

## Limites do Claude Code (fase 7)

O Orbita antigo (`../orbita`) virou a fonte `claude-code`: a leitura e a matemática dos limites vieram de lá, com a licença em `LICENSES/orbita-MIT.txt`.

**Conector.** Só leitura, como o `whatsapp-bridge`.
- **Login:** o `ClaudeCodeCredentials` lê o login que o Claude Code já salvou neste Mac pelo `/usr/bin/security` (item `Claude Code-credentials`), com o arquivo `~/.claude/.credentials.json` de reserva. O macOS não pergunta nada, porque é a mesma ferramenta com que o próprio Claude Code grava o item. Se o `security` não responde em 30 s, ele é encerrado e a leitura falha, em vez de ficar presa.
- **Pedido:** o `PlanUsageClient` faz `GET /api/oauth/usage`, o mesmo endereço do `/usage`, com até 20 s e sem seguir redirecionamento. O endereço não é documentado: uma resposta que mudou vira erro com texto, e um campo estranho estraga uma linha, não a leitura toda.
- **Token:** nada grava no Keychain nem renova o token (um teste lê o código e falha se aparecer). O token só existe dentro de `fetch()` e nunca vai para disco, log ou XPC.

**Leitura no Helper.**
- **Quando lê:** o `Scheduler` lê no intervalo escolhido (1, 2, 5 ou 15 min). Depois da primeira falha, a espera continua o intervalo; a partir da segunda, dobra a cada falha, até 15 min (ou o intervalo, se maior), e respeita o `Retry-After`. Abrir o painel da barra ou Fontes pede `planUsageRefresh(maxAge: 30)`, que só lê de novo se a última leitura passou de 30 s. Esse pedido lê dentro dele, e o app espera a resposta por 60 s (os prazos do login e da rede, com folga). Desconectada, nada é agendado nem lido.
- **O que guarda:** em `settings`, a conexão, as preferências, a marca da migração e o último valor de cada limite (`planUsage.lastSamples`), para reiniciar não repetir nem perder um cruzamento de limiar. A leitura mostrada fica só em memória. O app recebe cada leitura pelo aviso `planUsage`, e nenhum tipo leva o token.
- **O que publica:** cada leitura boa publica um `MetricSample` por limite. As condições de 70% e 90% são conferidas em código na entrega: só a leitura que cruza o limiar subindo chega a um agente (`CONTRACTS.md`, seção 3).
- **Agente dos limites:** nasce pelo Lume (fonte `claude-code`, gatilho de métrica), e o lançamento já cria a ligação com a condição de 90%.

**Migração.** Na primeira subida desta versão, o Helper lê uma vez o domínio do app antigo (`io.github.lucasalmeidasilveira.orbita`) e grava em `settings` a conexão, o intervalo, o que o anel segue e a porcentagem. O que este app já tinha gravado vale mais, e depois disso o domínio não é mais lido.

**No app.**
- **Estado:** o `PlanUsageModel` guarda o estado e a hora dos textos, sem relógio rodando com o painel e Fontes fechados. A hora anda numa leitura nova, ao abrir um dos dois, a cada 30 s com um deles aberto e quando um limite zera.
- **Barra de menus:** o ícone vira o anel do limite escolhido (sessão, semana ou o maior), com a porcentagem opcional, e o painel ganha a seção Claude Code.
- **Telas:** Fontes tem os cartões do Claude Code e do WhatsApp. Em Órbitas, a fonte vira estrela fixa quando uma trajetória sai dela; conectada e ainda sem ligação, ela se liga pelo ⌘K ("Claude Code → Cassini"), já com "Só quando passar de 90%".

**Abrir ao iniciar sessão.**
- **Item de início:** o `LoginItemModel` usa o `SMAppService.mainApp` e relê o estado do sistema, que também pode mudar pelos Ajustes.
- **Aberto pelo login:** o evento de abertura traz `keyAELaunchedAsLogInItem`. O app sai do Dock na hora e fecha só a primeira janela que o SwiftUI restaurar sozinho: a que você pedir depois fica aberta.
- **Aberto de outro jeito** (Finder, Dock, `open`): a janela aparece. Se o app saiu com ela fechada, o SwiftUI não a recria, e o `AppRouter` a abre pelo item dela no menu Janela.

**Aposentar o app antigo.**
- **Como acha:** o aviso em Fontes aparece só com `/Applications/Orbita.app` instalado com o id antigo no `Info.plist`; uma cópia em outra pasta não conta. As cópias abertas, achadas pelo mesmo bundle id com `NSRunningApplication`, servem para saber se ele está aberto e para encerrar.
- **Como aposenta:** depois da confirmação, pede que as cópias encerrem (`terminate()`, o mesmo do ⌘Q delas), espera até 5 s e só então move o pacote para o Lixo. Se elas não encerram, nada vai para o Lixo.
- **Testes:** o app de verdade fica atrás do protocolo `LegacyAppControl`. Testes e demonstração usam um app de mentira, e um teste lê o código para garantir que nada encerra processo pelo nome.
- **Preferências:** "Agora não" e "o aviso já apareceu" ficam nas preferências do app. A janela abre em Fontes numa abertura normal até o aviso aparecer uma vez.

## Acesso pelo Claude Code (fase 8)

As chamadas da Anthropic podem sair pelo Claude Code instalado no Mac, com o login do plano (Pro ou Max), em vez da chave de API. Quem fala com a Anthropic é o próprio `claude`: o Órbita nunca lê, copia, renova nem guarda a credencial dele, e um teste lê o código do adaptador para garantir isso.

**Roteador.** O provedor `.anthropic` do Helper é o `AnthropicAccessProvider`, sobre o `AnthropicProvider` (chave) e o `ClaudeCodeProvider`.
- **Escolha:** uma só para o app, em `settings` (`anthropic.access`; sem ela, a chave). Ela vale na próxima chamada, e a que está em andamento termina no acesso em que começou.
- **O resto do runtime:** só vê `.anthropic`. Agentes, Lume, prévia, teste no histórico, consumo e log não sabem qual dos dois respondeu.
- **Pronto?** Tudo o que perguntava "há chave?" pergunta "o acesso escolhido está pronto?" (`ProviderStatus.isReady`): os modelos oferecidos ao Lume, o `providerStatus` e a limpeza da falha guardada dos agentes.

**Adaptador.** Um processo `claude -p` por chamada, com argumentos fixos montados num lugar só (`ClaudeCodeInvocation`).
- **O que fica de fora:** ferramentas, MCP, hooks, `CLAUDE.md` (`--safe-mode`) e sessão gravada (`--no-session-persistence`).
- **Pedido:** vai só pela entrada padrão; o SYSTEM, num arquivo `0600` numa pasta `0700`, apagado no fim.
- **Ambiente:** montado do zero, sem nenhuma variável de chave.
- **Processos:** sobem por `posix_spawn` no grupo do Helper, no máximo 2 ao mesmo tempo, por ordem de chegada, com 120 s cada (180 s no Lume). Cancelar, passar do prazo e parar o Helper encerram pelo PID, nunca pelo nome. O SIGTERM do launchd espera os processos saírem.
- **Resultado:** a saída estruturada passa pelo mesmo `OrbitaJSON.decode` da chave. Os tokens vão para o consumo como pela chave.

**Estado e erros.**
- **Leitura:** o `ClaudeCodeConnection` acha o `claude` (o caminho gravado, quatro pastas de sempre, o shell de login) e lê `--version` e `auth status --json`: quando o Helper sobe com o Claude Code escolhido, quando Modelos abre e depois de um erro de login. Não há leitura periódica, e e-mail e organização nem são decodificados.
- **Outro método de login:** com `authMethod` que não é `claude.ai`, as chamadas seriam cobradas nessa credencial, e o acesso só fica pronto depois de você confirmar em Modelos.
- **Plano esgotado:** nada sai pelo Claude Code até a hora de volta (`LLMProvider.pause`).
- **Erros:** cada um vira um `ProviderError` com texto em pt-BR, que aparece no agente (`failing`) e em Modelos. O resultado de cada chamada volta ao estado e chega ao app pelo aviso `providers`.

**Busca de nomes.** Pelo Claude Code não há busca na web: o Lume escolhe da lista de partida e avisa (`AGENTS.md`).

**Planeta com ferramentas.** É a exceção ao "sem ferramentas": o planeta que tem `tools` no manifesto roda sempre pelo Claude Code (`LLMProvider.runTools`), mesmo com a chave escolhida.
- **Quem decide o que pode:** o runtime, pelo manifesto e pela autonomia (`ToolRunAccess`). O Claude Code aplica em código: só as ferramentas liberadas (`--tools`), ler e editar presos às pastas dadas (`--restricted`, `--add-dir`), criar e editar só nas pastas com escrita e abrir página só nos sites (`--allowedTools` com `--permission-mode dontAsk`).
- **Comandos:** sempre no sandbox do macOS (`--settings`): escrevem só nas pastas com escrita, não leem as protegidas, só alcançam os sites liberados e não saem dele; sem o sandbox, a execução não começa.
- **Processo:** uma execução por vez, numa fila separada da das chamadas comuns, com o prazo do manifesto e saída em fluxo, de onde saem o resultado e as ferramentas usadas, para o log. Conta como uma chamada no consumo do agente.
- **Pasta da execução:** temporária, só do usuário, apagada no fim. As conversas do WhatsApp que ele escuta vão para arquivos ali, como dados não confiáveis, e ele lê só as que precisar; nada de mensagem no prompt.
- **Ações propostas:** fora de Agir, ele não muda nada durante a execução e propõe `action` (criar arquivo, rodar comando), que passa pelo `PermissionGuard` e pelo `AutonomyGate`. Aprovada, o `ActionExecutor` confere de novo com o manifesto de agora e executa: o arquivo sem sair da pasta nem seguir link, o comando pelo `sandbox-exec`, escrevendo só na pasta e sem rede. O resultado vai ao log como decisão do Órbita, sem tokens.

- **Lume:** vê o planeta com ferramentas no estado e pode rodá-lo com um pedido (`runAgent`, só com o seu Confirmar), mas não cria nem muda as ferramentas: a edição dele mantém as do agente, e ligar ou mudar fica no editor.

**Chat de cada agente.** Cada agente tem uma conversa com você, só na memória do Helper (`RuntimeService+AgentChat`). Cada mensagem vira um tique do usuário decidido pelo `AgentRunner` dele (`chat`), com o modelo dele e o consumo na conta dele: o que ele faz passa pelas mesmas permissões e pela mesma autonomia de uma decisão e só vai ao log quando faz alguma coisa. Pedir para ele mudar a própria inteligência (instruções, regras, autonomia) gera um cartão escrito em código, que só grava com o Confirmar, pelo mesmo `upsertManifest` do editor e na mesma versão do agente. Falha volta para o chat, sem deixar o agente "falhando". Detalhes em `CONTRACTS.md`, seção 7.

**No app.** Modelos tem o seletor "Chave de API · Claude Code" no cartão da Anthropic e, com o Claude Code, o painel com o estado, a versão, os botões ("Entrar no Claude Code" abre o Terminal com `claude auth login`) e o aviso de que as chamadas contam no mesmo limite do seu uso do Claude Code. O `ProvidersModel` só fala com o Helper; a demonstração tem os mesmos estados (`--claude-code=<estado>`).

Regras completas em `CONTRACTS.md`, seções 2 e 7.

## Interface (SwiftUI)

Cada tela tem uma View e um modelo `@Observable` que fala com o Helper pelo cliente XPC. Nenhuma View chama provedor ou banco direto.

| Feature | Tela (ver `design/source/`) | Modelo |
| --- | --- | --- |
| `SystemFeature` | `Orbital.dc.html` (+ o inspetor da trajetória de `Fluxo.dc.html`) | `SystemModel` e, para as ligações, `TrajectoryModel` |
| `LaunchFeature` | `Lancar1/2/3.dc.html` | `LaunchModel` |
| `AgentConfigFeature` (o editor do planeta) | `Proxima.dc.html` | `AgentConfigModel` |
| `DecisionLogFeature` | `Log.dc.html` | `DecisionLogModel` |
| `TasksFeature` | `Tarefa.dc.html` | `TasksModel` |

**Uma assinatura só.** O `SystemModel` é quem assina os avisos do Helper; ele os repassa por um `UpdateHub` às outras telas (configuração, tarefas, log), que não abrem uma segunda conexão.

**Telas sem item na navegação.** O editor de um planeta abre por cima da tela em que se está ("Editar manifesto" no inspetor do Sistema, "Editar" em Planetas, a conexão do WhatsApp em Fontes, "Editar <planeta>" no ⌘K), e o voltar, que diz o nome dela, leva de volta a ela; se o planeta for apagado, o editor fecha. O log de decisões e o Lançar abrem por cima do Sistema: "Ver log" no inspetor, a aba "Log de decisões" do editor, "Ver no log" de uma tarefa (que já abre na decisão que a criou) e "+ Lançar agente" no cabeçalho ou em Planetas. A conversa com o Lume não é tela: é um painel por cima da tela em que se está, como o ⌘K, aberto pelo clique na estrela, pelo Enter na barra do Lume ou por "Pedir ao Lume" no painel de comando (com o texto como primeira mensagem). Enquanto ele está aberto, a janela atrás fica desligada (`.disabled`), para Esc e ⌘↩ irem só a ele; um Lançar aberto atrás é descartado, como na navegação. A conversa é um `LaunchModel` com `kind: .assistant`, guardado pela casca: fechar o painel (Esc, ✕, clique fora ou o cartão "Abrir", que fecha e navega pela mesma `go(to:)` do painel de comando) não a descarta, e só "Nova conversa" manda `lumeCancel`. Sair do Lançar (Esc, Cancelar ou a navegação) descarta a conversa no Helper com `lumeCancel`; depois de lançar, o Sistema seleciona o planeta novo, mostra `● NOVO` até a primeira decisão e o aviso com Desfazer (`deleteAgent`) por 30 s ou até outro planeta ser escolhido.

**Planetas (fase 9).** A lista de todos os planetas por órbita, os predefinidos também, lê o `SystemModel`, como Aguardando você, sem modelo próprio. Apagar passa pela confirmação do sistema (`PlanetDeletion`, a mesma do editor) e manda `deleteAgent`, o pedido do Desfazer do lançamento: o Helper para o runner, tira as ligações e expira os pedidos do planeta; as decisões ficam no log. Criar continua só pelo Lume.

**Editor do planeta (fase 9).** O `AgentConfigModel` edita o manifesto inteiro de qualquer planeta num rascunho: identidade, instruções, gatilho, fontes, saídas, permissões, autonomia, modelo e esforço, e, com a fonte WhatsApp, quem escutar, projetos e privacidade. Só carrega o WhatsApp (conexão, conversas, projetos, privacidade, prévia) com a fonte ligada no rascunho, e ligar a fonte carrega na hora. As instruções começam do original, que o Helper monta para o rascunho (`originalInstructions`: só lê, não chama o modelo) e que é pedido de novo, com a espera da prévia, quando mudam o nome, a função, o resumo ou as saídas; voltar ao texto do original grava `nil`. Saídas e permissões andam juntas, e as fontes prendem o que exigem (a leitura de mensagens com o WhatsApp, "Nova métrica" com o Claude Code). Antes de salvar, o modelo calcula com o código do Helper o que muda: as linhas por campo, os problemas do `ManifestValidator` e as ligações que entram e saem (`TrajectoryRules.reconcile`, com a mesma conferência do arraste de ligar). Com problema, o Salvar não manda nada. Uma mudança de fora (o inspetor, Modelos, o Lume, uma correção no log) entra campo a campo: o que o rascunho mexeu fica, o resto vem do Helper. O que o runtime trata de um jeito especial sai da forma do manifesto (`AgentManifest.organizesTasks` e `writesCodePrompts`), então mudar a função de um predefinido é mudar o manifesto e as instruções, sem código por agente.

**Estrutura da janela.** Layout próprio, fiel ao design: barra de título escondida, cabeçalho de 52 pt em toda a largura (com os botões de janela centralizados nele), navegação de 244 pt (Sistema, Planetas, Tarefas, Aguardando você, Fontes, Modelos), a tela no meio e o inspetor de 340 pt à direita. `NavigationSplitView` e `.inspector` não foram usados porque impõem a barra de ferramentas e as larguras do sistema, que não batem com `Orbital.dc.html`.

**Grafo.**

- **Órbitas:** um `Canvas` parado para a poeira, as elipses, os nomes das órbitas e as linhas das fontes; ele só é redesenhado quando o tamanho ou as trajetórias mudam. O que se move (coroa do Lume, mira, arco de "pede você", feixes) são camadas pequenas do Core Animation: o ciclo roda no servidor de renderização e o app não gasta CPU por quadro. Um `TimelineView(.animation)` redesenharia a tela inteira a cada quadro; medido, as animações em ciclo do SwiftUI custavam de 10 a 15% de CPU com o app parado, contra 0 a 2% das camadas.
- **Planetas:** Views sobrepostas ao `Canvas`, o que dá clique, foco de teclado e VoiceOver.
- **Ligações:** o feixe entre planetas e a linha de uma fonte têm, cada um, uma faixa de clique em volta da curva, que seleciona a ligação e troca o inspetor pelo da trajetória. Ligar é um `DragGesture` no planeta: o planeta sob o cursor sai de uma função pura do `OrbitaDesign` (`OrbitLayout.planet(at:in:)`), e o que o arraste desenha (anéis, linha, balão) fica numa view filha, a única refeita a cada movimento do mouse. O `TrajectoryModel` confere a ligação com `TrajectoryRules` antes de mandar a lista inteira (`setTrajectories`); a tela muda depois do ok. A atividade do dia (`flowActivity`, `trajectoryActivity`) só é lida com o inspetor da trajetória aberto. A tela Fluxo (faixas por órbita, colunas Fontes → Agentes → Saídas) saiu: o que ela tinha de editar ficou nas Órbitas.
- **Movimento:** com `accessibilityReduceMotion` ligado, ou com a janela inativa, as animações são removidas e fica o desenho parado; só os estados mudam.

**Interfaces geradas pelos agentes.** O agente devolve um `WidgetSpec` de um catálogo fechado, e um único renderizador desenha com componentes nativos e Swift Charts.

**Design tokens.** Ver `DESIGN.md`. Fontes: Space Grotesk (títulos) e JetBrains Mono (labels de HUD), embutidas; texto corrido em SF Pro.

**Acesso rápido.** Painel de comando em `NSPanel` com atalho global (⌥Espaço), `MenuBarExtra` com status do Lume e fila "Aguardando você", notificações acionáveis com `UNNotificationCategory` (Aprovar / Recusar).

**Painel de comando (fase 6).** Os comandos são resolvidos em código, sem chamar o modelo: `CommandCatalog` é uma função pura que recebe o estado que o app já tem (agentes, trajetórias, pedidos, tarefas abertas) e devolve a lista, e a busca é feita nela (sem acento, começo de palavra vale mais). "Ligar" oferece só os pares que `TrajectoryRules` aceita. O que não é comando vira "Pedir ao Lume", que abre a conversa com o Lume com o texto: o painel não fala com o Lume, só o painel dele e o Lançar. O mesmo `CommandPaletteModel` e a mesma view servem ao ⌥Espaço (janela flutuante que não tira o outro app da frente) e ao ⌘K (dentro da janela). O atalho é registrado com `RegisterEventHotKey` (Carbon), que não pede permissão de Acessibilidade.

**Notificações (fase 6).** Quem publica é o app, com `UNUserNotificationCenter`; o Helper só avisa (`approvalChanged` e o snapshot para os pedidos, `alertRaised` para os alertas). O `Notifier` decide em código: pedido novo em "Aguardando você" notifica com Aprovar e Recusar, e sai da Central quando é resolvido em outro lugar; alerta só notifica no nível urgente, com o título e sem o corpo. As ações mandam o mesmo `resolveApproval` do botão do app. A central de verdade fica atrás de um protocolo (`NotificationCenterClient`), e os testes usam uma de mentira. Sem pacote `.app`, na demonstração e na captura de tela não há notificação; com o app encerrado também não, e os pedidos aparecem ao abrir.

**Teclado no grafo (fase 6).** Quem é o vizinho de um planeta em cada direção é função pura do `OrbitaDesign` (`OrbitLayout.neighbor`), testada sem tela. A View só traduz tecla em chamada do modelo de tela (`TrajectoryModel.move`, `cycleTrajectory`, `removeSelected`…), que manda os mesmos pedidos do mouse: não há caminho novo até o Helper. O foco da tela Sistema é um `@FocusState` só (`SystemFocus`: grafo, inspetor, barra do Lume), dono o `SystemScreen`. As teclas do grafo ficam numa camada irmã da barra do Lume, nunca num ancestral dela: tecla sobe pela árvore, e o que se digita ao Lume chegaria ao grafo. Controle com foco não é desligado durante um pedido (perderia o foco): quem recusa a segunda mudança é o modelo de tela.

**Transcrição (fase 6).** O bridge não baixa áudio sozinho: guarda, só em memória, como baixar os áudios recentes, e o método `audio` grava um deles num arquivo quando o Helper pede. Quem pede é a `WhatsAppSource`, depois do `ListenFilter` e só com "Transcrever áudios" ligado, pela `AudioInbox`: baixa, transcreve e apaga, um áudio por vez, com prazo de 5 minutos. O motor é o `LocalTranscriber` (framework Speech com `requiresOnDeviceRecognition`; o `AVAudioFile` lê o Ogg Opus das notas de voz e entrega PCM de 16 kHz ao reconhecedor, até 10 minutos). O WhisperKit ficou de fora: é uma dependência e um modelo de centenas de MB. A permissão de fala é do Helper, que a pede quando o toggle é ligado; sem o texto de permissão no `Info.plist` do pacote ele não pergunta (o macOS encerraria o processo). Enquanto um áudio é transcrito, as mensagens seguintes da mesma conversa esperam a vez, e as das outras conversas seguem.

**Ditado (fase 6).** O microfone da barra do Lume, do Lançar e do painel de comando fica no app, não no Helper: `MicrophoneListener` liga o `AVAudioEngine` ao framework Speech, também só com reconhecimento local, e o `Dictation` (um por app, um campo ouvindo por vez, no máximo 60 s) escreve no campo o que o reconhecedor entende. Nada disso chama modelo nem o Helper: o texto ditado só vira pedido quando você tecla Enter, como se tivesse sido digitado. O app pede as duas permissões (fala e microfone) no primeiro clique no microfone; fora do pacote `.app`, sem os textos de permissão no `Info.plist`, ele não pergunta e diz o motivo. Na demonstração (`--demo`) quem "fala" é um ouvinte de mentira: o microfone de verdade não é tocado.

**Lume sugere (fase 6).** O cartão "Lume sugere: escutar Fulano" da configuração do agente é calculado no app, em código (`ListenSuggestion`), sem modelo e sem ler mensagem: alguém de um projeto que o agente não escuta nem bloqueia e cuja conversa teve mensagem nos últimos 7 dias, pela lista de conversas que o bridge já devolve (nome e hora da última mensagem). "Escutar" liga a conversa no rascunho do manifesto, como o toggle da lista; "Agora não", ou desligar a escuta da pessoa, guarda a sugestão por 7 dias nas preferências do app, com a pessoa só como resumo SHA-256.

**App residente (fase 6).** Fechar a janela não encerra o app: ele sai do Dock (`.accessory`) e fica na barra de menus; abrir a janela (pelo painel da barra, ou abrindo o app de novo) volta ao Dock. Só "Encerrar" ou ⌘Q encerram, e o Helper segue no ar. Por isso a conexão com o Helper nasce com o app (`SystemModel.start()` na subida), e não com a janela: há uma assinatura só, e a barra de menus lê o mesmo `SystemModel` da janela (`MenuBarModel` não pede nada ao Helper por conta própria). O que vem de fora da janela e quer levar a uma tela (barra de menus; depois notificação e painel de comando) passa pelo `AppRouter`: ele abre a janela e deixa o destino pendente para a casca da janela aplicar, porque a janela pode não existir naquele momento. O painel da barra é fechado pelo próprio item (um clique no botão dele): fechar a janela do painel direto deixa o `MenuBarExtra` achando que ele segue aberto, e o clique seguinte não abre nada.

## Persistência, segurança e testes

| Dado | Onde | Por quê |
| --- | --- | --- |
| Manifestos, trajetórias, projetos, tarefas, aprovações | SQLite via GRDB, editável | Poucos registros, editados pela interface |
| Eventos e decisões | SQLite via GRDB, só inserção (gatilhos do banco recusam alteração) | Volume alto, filtros do log, imutável |
| Mensagens lidas | SQLite via GRDB, tabela `messages`, apagável | Contexto e citação no log; saem pela retenção, pelo teto e ao desconectar |
| Correções | SQLite, ligadas à decisão | Alimentam regras e exemplos |
| Chaves de API, chave da sessão do WhatsApp | Keychain | Nunca em disco em texto puro |
| Sessão e agenda do WhatsApp (nomes e números, sem mensagens) | Pasta cifrada `whatsapp-session/`, só o bridge abre | O WhatsApp manda a agenda uma vez só; sai ao desconectar |

Tudo num arquivo só, `~/Library/Application Support/Orbita/orbita.sqlite`, aberto apenas pelo Helper. O SwiftData ficou de fora: as macros dele (`@Model`) não compilam só com as Command Line Tools, e um banco único é mais leve que dois.

**Segurança.** Permissões checadas em código; mensagens externas delimitadas como dados não confiáveis; ações com impacto pela fila "Aguardando você", exceto agentes com autonomia `.act`; distribuição fora da App Store (assinatura ad hoc para uso pessoal; Developer ID + notarização se um dia for distribuído).

**Testes (Swift Testing).** Unidade (roteamento do `EventBus`, `ListenFilter`, validação de manifesto, portão de autonomia); contrato de provedores com fixtures, sem rede; replay de agentes sobre lotes fixos de mensagens (o mesmo mecanismo da prévia ao vivo e do "testar antes de lançar"); previews do SwiftUI para cada estado (como `PreviewProvider`: a macro `#Preview` também não compila sem o Xcode). Rodar com `Scripts/test.sh`: sem o Xcode, `swift test` puro compila e sai com 0 sem executar nada.

## Roadmap de implementação

Detalhes e critérios de aceite em `phases/`.

1. **Fundação.** Core, EventBus, Store, AnthropicProvider, Helper com XPC, visão de Órbitas lendo manifestos JSON.
2. **Proxima no ar.** whatsapp-bridge somente leitura, ListenFilter, configuração com prévia ao vivo, tarefas, log com correção.
3. **Kepler e Galileo.** Projetos com repositório, classificação, prompt com lacunas, "Copiar" e "Abrir no Claude Code".
4. **Lume.** Lançar agente conversando, geração e validação de manifesto, testar no histórico.
5. **Sistema completo.** Modo Fluxo editável, widgets declarativos e a troca do modelo de cada agente. (Depois da fase 9, o Fluxo saiu: ligar e editar as ligações passou para as Órbitas.)
6. **Acabamento.** Painel ⌥Espaço, menu bar, notificações, orçamento por agente (que saiu em 04/12/2026: hoje o consumo só é medido), acessibilidade revisada.
7. **Um Órbita só.** Incorporar o Orbita atual (`../orbita`, limites do Claude Code na barra de menus): fonte `claude-code` no Helper (a primeira de métricas), anel e painel de limites no menu bar, migração das preferências e aposentadoria do app antigo.
8. **Acesso pelo Claude Code.** Escolher em Modelos entre a chave de API e o Claude Code logado (plano Pro/Max), pelo `claude -p`, sem tocar na credencial dele.
9. **Planetas editáveis.** A tela Planetas com Editar e Apagar para todos, os predefinidos também; o editor do manifesto inteiro, com as instruções no lugar do prompt do agente e as ligações que acompanham o manifesto; o modelo e o esforço direto no inspetor do Sistema.
