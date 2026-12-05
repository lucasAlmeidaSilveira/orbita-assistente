# Contratos

Fonte da verdade para nomes, campos e protocolos. Se algo aqui conflitar com `ARCHITECTURE.md`, vale este arquivo. Mudou um contrato? Atualize este arquivo no mesmo commit.

Todos os tipos ficam em `OrbitaCore`, são `Codable`, `Sendable` e `Hashable` quando fizer sentido. Datas em JSON: ISO 8601 com fuso. Enums codificam como string em `camelCase`.

## 1. Identificadores

```swift
struct AgentID: RawRepresentable, Hashable, Codable, Sendable { let rawValue: String }   // "proxima", "draugr"
struct SourceID: RawRepresentable, Hashable, Codable, Sendable { let rawValue: String }  // "whatsapp", "claude-code" (fase 7); "system" só como emissor do tique (seção 3)
typealias ContactID = String   // JID do WhatsApp: "5511999999999@s.whatsapp.net" (pessoa) ou "...@g.us" (grupo)

enum EmitterID: Hashable, Codable, Sendable {
    case source(SourceID)
    case agent(AgentID)
    case lume
    case user
}
```

`AgentID` é o nome do planeta em minúsculas, sem acento (`"hypatia"`). É único no sistema.

## 2. Manifesto do agente

```swift
struct AgentManifest: Codable, Sendable, Identifiable, Hashable {
    let id: AgentID
    var planet: String                  // nome exibido: "Proxima"
    var planetMeaning: String           // frase curta com o sentido do nome, ver AGENTS.md seção 3
    var planetSource: URL?              // página que confirmou o nome (quando o Lume pesquisou)
    var role: String                    // função exibida: "Escuta WhatsApp"
    var summary: String                 // uma frase: o que o agente faz
    var orbit: Orbit
    var trigger: Trigger
    var sources: [SourceRef]
    var filters: [Filter]
    var rules: [Rule]
    var sensitivity: Sensitivity        // padrão .balanced
    var model: ModelRef
    var autonomy: Autonomy              // padrão .observe ao criar
    var permissions: Set<Permission>
    var outputs: Set<PayloadKind>
    var widget: WidgetSpec?
    var isEnabled: Bool
    var isNative: Bool                  // veio da carga inicial; ausente no JSON vale false
    var instructions: String?           // fase 9: instruções escritas pelo usuário; nil = as originais; fora do JSON quando nil
    var tools: AgentTools?              // planeta com ferramentas; nil = uma decisão por evento, sem ferramentas; fora do JSON quando nil
    var version: Int                    // incrementa a cada alteração salva
    var createdAt: Date
    var updatedAt: Date
}

enum Orbit: String, Codable, Sendable, CaseIterable { case comunicacao, projetos, maquina }

enum Trigger: Codable, Sendable, Hashable {
    case event(PayloadKind)             // reage a eventos desse tipo que cheguem por trajetória
    case schedule(cron: String)         // cron de 5 campos, fuso do Mac
    case continuous(everySeconds: Int)  // ex.: 60 para métricas
    case manual
}

enum Autonomy: String, Codable, Sendable { case observe, suggest, act }
enum Sensitivity: String, Codable, Sendable { case conservative, balanced, attentive }

struct SourceRef: Codable, Sendable, Hashable { var source: SourceID }

enum Filter: Codable, Sendable, Hashable {
    case chat(ContactID)                                  // conversa direta ou grupo escutado
    case groupSenders(group: ContactID, senders: [ContactID]) // em grupo, só estas pessoas
    case never(ContactID)                                 // "Nunca ler": vence qualquer outro filtro
    case keyword(String)                                  // sinal extra, não substitui chat
}

struct Rule: Codable, Sendable, Identifiable, Hashable {
    let id: UUID
    var kind: Kind
    var text: String                    // linguagem natural, exibida e editável
    var origin: Origin
    var isEnabled: Bool
    enum Kind: String, Codable, Sendable { case create, ignore, condition }
    enum Origin: Codable, Sendable, Hashable { case user, lume, correction(Decision.ID) }
}

struct ModelRef: Codable, Sendable, Hashable {
    var provider: ProviderID
    var model: String                   // id do modelo no provedor, configurável na tela Modelos
    var effort: Effort?                 // nil = o padrão do tipo de chamada (abaixo); nil não é gravado no JSON
}
enum Effort: String, Codable, Sendable { case low, medium, high }
enum ProviderID: String, Codable, Sendable { case anthropic, openai, local, agentSDK }

enum Permission: String, Codable, Sendable {
    case readMessages, readSystemMetrics, readRepository
    case createTasks, createNotes, notify, createCodePrompt
    case editSystem                     // exclusivo do Lume
    case useWeb, readFiles, writeFiles, runCommands   // só com `tools` (Permission.tools)
}

// Planeta com ferramentas: cada disparo é uma execução do Claude Code (seção 7, "Planeta com
// ferramentas"). Só o usuário liga, no editor; o Lume não cria nem muda este bloco.
struct AgentTools: Codable, Sendable, Hashable {
    var folders: [FolderGrant]          // o que ele lê; as com canWrite são as únicas onde cria arquivo e roda comando
    var sites: [String]                 // domínios que ele abre (WebFetch) e que os comandos alcançam; vazio = só a busca, comandos sem rede
    var maxMinutes: Int                 // 1 a 30, padrão 10: passou, o processo é encerrado e a decisão falha
}
struct FolderGrant: Codable, Sendable, Hashable { var path: String; var canWrite: Bool }  // caminho absoluto, sem `..` nem barra no fim
```

### Custo de uma chamada ao modelo

O que o modelo raciocina é cobrado como saída, então toda chamada diz o esforço (`ModelCalls`, no runtime):

| Chamada | Esforço padrão | Teto da resposta (`max_tokens`) |
| --- | --- | --- |
| Decisão de agente (runtime, prévia, teste no histórico) | `low` | 4.000 |
| Agente que escreve prompt (saída `codePrompt`) | `medium` | 8.000 |
| Proposta de regra | `low` | 1.000 |
| Busca e escolha de nomes de planeta | `low` | 4.000 e 2.000 |
| Lume | `medium` | 8.000 |

- `ModelRef.effort`, quando preenchido, vence o padrão nas decisões do agente.
- O teto é freio para resposta descontrolada, não ajuste: resposta cortada vira decisão `failed`.
- O JSON Schema da saída vai uma vez só, no pedido (`output_config.format`). Ele não é repetido no texto do prompt.
- Cache de prompt: o trecho do SYSTEM que se repete (tudo menos a condição da trajetória) é marcado para o cache quando outro pedido igual vem em seguida. Vale para o agente que chamou o modelo há menos de 5 minutos, para os lotes da prévia e do teste (o primeiro pedido roda sozinho e grava; os outros leem) e para o Lume. Pedido isolado não marca: gravar custa 25% a mais que mandar.
- **Pelo Claude Code (fase 8).** O schema vai em `--json-schema`, o esforço em `--effort` e o teto em `CLAUDE_CODE_MAX_OUTPUT_TOKENS` (seção 7, "Acesso pelo Claude Code"). Com o teto estourado, o próprio Claude Code tenta de novo antes de desistir (4 rodadas na etapa 0), e a resposta vira `truncated`. O cache é o dele, de 1 hora: ele grava sozinho o que se repete, e a marcação acima não se aplica. Cada chamada leva uns 1.100 tokens a mais de entrada (a identidade do Claude Code e a ferramenta da saída estruturada), quase todos lidos do cache a partir da segunda chamada parecida. O custo em dólar é só referência: pelo plano, as chamadas contam no limite da sessão e da semana.

### Consumo

Não há limite de consumo: nenhum agente, nem o Lume, para, espera ou perde evento por ter gastado tokens ou chamado o modelo muitas vezes. O teto de gasto que vale é o da chave, no console da Anthropic (ou o limite do plano, pelo Claude Code). O runtime só mede: toda chamada ao modelo passa pelo `UsageMeter` (`MeteredProvider`, um `LLMProvider` que chama e anota), e cada uma sai de uma conta:

| Chamada | Conta | Finalidade (`UsagePurpose`) |
| --- | --- | --- |
| Decisão do agente, inclusive ao refazer depois de uma correção | o agente | `decision` |
| Prévia da tela de configuração | o agente | `preview` |
| Regra proposta a partir de uma correção | o agente da decisão corrigida | `rule` |
| Teste no histórico de um agente que já existe | o agente | `test` |
| Teste no histórico de um rascunho | o Lume (`AgentID.lume`) | `test` |
| Conversa com o Lume | o Lume | `lume` |
| Busca de nomes de planeta | o Lume | `names` |
| Mensagem no chat de um agente (seção 7, "Chat de cada agente") | o agente | `chat` |

- **Tokens.** Conta tudo o que entrou (inclusive lido ou gravado no cache de prompt) e tudo o que saiu, por dia do fuso do Mac. Uma resposta que chegou e terminou em erro (cortada, recusada, fora do schema) entra também; erro de rede ou do servidor não cobra nada. Pelo Claude Code, conta o `usage` do resultado, inclusive o de uma resposta que terminou em erro: o teto estourado gasta as rodadas que ele tentou.
- **Caixa de entrada.** A de cada agente não tem teto: o que chega enquanto ele decide espera a vez, e nada é descartado.
- **Fila da fonte WhatsApp.** Entre o bridge e o runtime cabem 1.000 eventos da fonte (mensagens que passaram no filtro e mudanças de estado). Com a fila cheia, o mais antigo sai sem ser gravado nem decidido; a fonte conta (`WhatsAppSource.overflowed`) e registra no log do sistema, no primeiro e a cada 100, só o número, nunca o conteúdo. Não vira decisão no log do app: nenhum agente chegou a receber o evento. Os dois repasses antes da fonte (as notificações do cliente JSON-RPC e as do supervisor) têm o mesmo teto e não contam: só enchem se a fonte parar de ler, e ela nunca espera pelo runtime.
- **Onde fica.** Tabela `usage` (migração v7): uma linha por conta, dia, finalidade e modelo, com chamadas e tokens (entrada, lidos do cache, gravados no cache, saída). O consumo sobrevive a reiniciar o Helper. Dias com mais de 30 são apagados junto com a retenção.
- **Manifesto antigo.** O `budget` que os manifestos gravados antes de os limites saírem ainda têm no JSON é ignorado ao ler; e o estado `"budgetExceeded"` de um Helper antigo vale como `orbiting`. A chave `lumeBudget` que ficou em `settings` não é lida.

```swift
enum UsagePurpose: String, Codable, Sendable { case decision, preview, test, rule, lume, names, chat }

struct UsageTotals: Codable, Sendable, Hashable {
    var calls: Int
    var inputTokens: Int                // entrada pelo preço cheio
    var cacheReadTokens: Int
    var cacheWriteTokens: Int
    var outputTokens: Int
    var tokens: Int { get }             // a soma dos quatro: é o que o consumo conta
}

/// Preço de tabela, em dólares por milhão de tokens. Fica em `ModelCatalog.Entry.price`.
struct ModelPrice: Sendable, Hashable {
    let input: Double
    let output: Double
    let cacheRead: Double               // fração do preço de entrada
    let cacheWrite: Double              // fração do preço de entrada (1,25 no cache de 5 minutos)
}
```

Preços do catálogo, lidos em 02/12/2026 (entrada / saída / leitura de cache): Haiku 5.5 US$ 0,10 / 0,50 / 10%; Sonnet 5.5 US$ 2 / 10 / 5%; Fable 5.2 US$ 8 / 40 / 2,5%. O custo que a tela mostra é estimativa por esses preços; modelo fora do catálogo deixa a conta sem custo. Pelo Claude Code, o custo é o que as chamadas custariam pela chave, e a nota dos preços em Modelos diz isso.

### Regras de validação (`ManifestValidator`)

- `id` casa com `^[a-z][a-z0-9-]{1,31}$` e não existe outro agente com o mesmo `id`.
- `editSystem` só no manifesto do Lume (que não é editável pela interface).
- `outputs` precisa ser coberto por `permissions`: `.task` exige `createTasks`, `.alert` exige `notify`, `.summary` exige `createNotes`, `.codePrompt` exige `createCodePrompt`.
- Fonte `whatsapp` exige `readMessages` e pelo menos um `Filter.chat`.
- Fonte `claude-code` exige o gatilho `event(metric)` (fase 7): ela só entrega as métricas do plano.
- As fontes são `whatsapp` e `claude-code`: a fonte `system` saiu com o Janssen na fase 5 ("A fonte “Sistema” não existe nesta versão").
- Cron inválido ou `everySeconds < 10` é erro.
- `planet` não pode repetir o de outro agente (comparação sem acento e sem diferenciar maiúsculas).
- Ao criar, o id `lume` é recusado.
- Os tamanhos do schema abaixo valem para todo manifesto, porque a saída estruturada não os aplica: `planet` de 2 a 24 caracteres, `planetMeaning` até 160, `role` não vazio e até 40, `summary` até 200, texto de regra até 200.
- `instructions` (fase 9), quando existe, não fica em branco ("Escreva as instruções ou restaure o original.") e tem até 4.000 caracteres.
- Planeta com ferramentas:
  - `useWeb`, `readFiles`, `writeFiles` e `runCommands` só com `tools` ("A permissão “readFiles” só vale para planeta com ferramentas.").
  - Modelo da Anthropic, porque roda pelo Claude Code. Gatilho de agenda, manual ou evento de outro agente: `event(message)` e `continuous` são recusados (cada mensagem viraria uma execução com ferramentas).
  - `readFiles` pede uma pasta; `writeFiles` e `runCommands`, uma pasta com escrita. Até 10 pastas e 20 sites; `maxMinutes` de 1 a 30.
  - Pasta é caminho absoluto, sem `..` nem barra no fim, e nunca a pasta pessoal inteira (nem o que a contém), `~/Library` (dados do Órbita, Keychain, Mail), `~/.ssh`, `~/.claude`, `~/.gnupg`, `~/.aws`, `~/.config`, `~/.docker`, `~/.kube`, nem pastas do sistema (`/System`, `/Library`, `/private`, `/etc`, `/usr`, `/bin`, `/sbin`, `/var`, `/Applications`, `/cores`, `/dev`). Pasta repetida é recusada.
  - Site é só o domínio, em minúsculas: `exemplo.com`, `docs.exemplo.com` ou `*.exemplo.com`.
  - `action` nunca entra em `outputs`: a ação é executada pelo Órbita e não viaja por trajetória.
- Erros voltam como lista `[ManifestIssue(field: String, message: String)]`, exibida no manifesto da tela de lançamento.

### JSON Schema do manifesto (o que o Lume gera)

O Lume devolve este JSON dentro do turno (abaixo); o app converte para `AgentManifest` preenchendo `id` (do `planet`: sem acento, minúsculas, o resto vira hífen), `version`, datas, `isEnabled = false` até o lançamento e `isNative = false`. Regra com o mesmo tipo e texto do rascunho anterior mantém o id. É também o formato de "Ver manifesto em JSON", que omite `inferredFields` e `openQuestions`.

O schema abaixo é a forma que o app grava, mostra e aceita. **Na chamada ao modelo vai outra forma, plana** (`AgentManifestDraft.jsonSchema` e `LumeTurn.jsonSchema`, em `Sources/OrbitaCore/LumeSchema.swift`), porque a saída estruturada não aceita o `oneOf` do gatilho: escolhas aninhadas dentro da escolha do rascunho (`draft` ou `null`) fazem a gramática compilada passar do limite da API. O que muda nela:

- todo objeto com `additionalProperties: false` e todos os campos em `required`, `planetSource`, `inferredFields` e `openQuestions` inclusive; sem `minLength`, `maxLength`, `maxItems`, `minimum` nem `format`. Esses limites são conferidos em código depois de decodificar;
- `trigger` é um objeto só, com os quatro campos: `{"kind": "event | schedule | continuous | manual", "event": "<tipo>", "cron": "…", "seconds": 0}`. Vale o campo do `kind` (`event` → `event`, `schedule` → `cron`, `continuous` → `seconds`); os outros vêm preenchidos e são ignorados;
- cada filtro traz os quatro campos (`type`, `contact`, `senders`, `keyword`); só os do `type` são lidos;
- "sem valor" é texto vazio, não `null`: `planetSource` no rascunho e `idea` no turno. O único campo anulável é `draft`, no turno;
- `inferredFields` e o `field` de cada pergunta são um `enum` com os nomes das 9 linhas da tela de lançamento (`ManifestField`): `name`, `role`, `orbit`, `source`, `trigger`, `filter`, `model`, `output`, `autonomy`.

`Trigger` e `AgentManifestDraft` decodificam as duas formas; ao gravar e em "Ver manifesto em JSON" sai sempre a de baixo.

**Prompt nativo.** Um agente usa `Prompts/<id>.md` só com `isNative == true`; os demais usam o genérico com as regras do manifesto. Só a carga inicial marca `isNative`; o Lume e a interface não mudam o campo. O arquivo nativo começa com `Você é o {planet}.`, e o runtime põe ali o nome atual: renomear o agente muda o nome no prompt (fase 9). Um agente apagado não volta: outro com o mesmo id nasce com `isNative == false` e usa o genérico.

**Instruções (fase 9).** Com `instructions`, o texto entra no SYSTEM no lugar do prompt do agente (o nativo ou o genérico), logo depois da base, como o usuário escreveu (sem as pontas em branco e sem chaves de substituição). Sem elas vale o original. A base comum, o `<manifesto>`, as `<regras>` e os exemplos continuam iguais. `originalInstructions` devolve o original montado para um rascunho, que o editor mostra como ponto de partida; quando o texto volta a ser igual ao original, o editor grava `nil`. O Lume não escreve instruções: o rascunho dele não tem o campo.

```json
{
  "$schema": "https://json-schema.org/draft/2020-12/schema",
  "title": "AgentManifestDraft",
  "type": "object",
  "required": ["planet", "planetMeaning", "role", "summary", "orbit", "trigger", "sources", "filters", "rules", "sensitivity", "model", "autonomy", "permissions", "outputs"],
  "additionalProperties": false,
  "properties": {
    "planet": { "type": "string", "minLength": 2, "maxLength": 24 },
    "planetMeaning": { "type": "string", "maxLength": 160 },
    "planetSource": { "type": "string", "format": "uri" },
    "role": { "type": "string", "maxLength": 40 },
    "summary": { "type": "string", "maxLength": 200 },
    "orbit": { "enum": ["comunicacao", "projetos", "maquina"] },
    "trigger": {
      "oneOf": [
        { "type": "object", "required": ["event"], "properties": { "event": { "$ref": "#/$defs/payloadKind" } }, "additionalProperties": false },
        { "type": "object", "required": ["schedule"], "properties": { "schedule": { "type": "string" } }, "additionalProperties": false },
        { "type": "object", "required": ["continuousSeconds"], "properties": { "continuousSeconds": { "type": "integer", "minimum": 10 } }, "additionalProperties": false },
        { "type": "object", "required": ["manual"], "properties": { "manual": { "const": true } }, "additionalProperties": false }
      ]
    },
    "sources": { "type": "array", "items": { "enum": ["whatsapp", "claude-code"] } },
    "filters": {
      "type": "array",
      "items": {
        "type": "object",
        "required": ["type"],
        "properties": {
          "type": { "enum": ["chat", "groupSenders", "never", "keyword"] },
          "contact": { "type": "string" },
          "senders": { "type": "array", "items": { "type": "string" } },
          "keyword": { "type": "string" }
        }
      }
    },
    "rules": {
      "type": "array",
      "items": {
        "type": "object",
        "required": ["kind", "text"],
        "properties": { "kind": { "enum": ["create", "ignore", "condition"] }, "text": { "type": "string", "maxLength": 200 } },
        "additionalProperties": false
      }
    },
    "sensitivity": { "enum": ["conservative", "balanced", "attentive"] },
    "model": {
      "type": "object",
      "required": ["provider", "model"],
      "properties": { "provider": { "enum": ["anthropic", "openai", "local", "agentSDK"] }, "model": { "type": "string" } },
      "additionalProperties": false
    },
    "autonomy": { "enum": ["observe", "suggest", "act"] },
    "permissions": { "type": "array", "items": { "enum": ["readMessages", "readRepository", "createTasks", "createNotes", "notify", "createCodePrompt"] } },
    "outputs": { "type": "array", "items": { "$ref": "#/$defs/payloadKind" } },
    "inferredFields": { "type": "array", "items": { "type": "string" }, "description": "Campos que o Lume deduziu sem o usuário dizer; a interface marca como 'deduzido'." },
    "openQuestions": {
      "type": "array", "maxItems": 3,
      "items": { "type": "object", "required": ["field", "question", "options"], "properties": { "field": { "type": "string" }, "question": { "type": "string" }, "options": { "type": "array", "items": { "type": "string" }, "maxItems": 4 } } }
    }
  },
  "$defs": { "payloadKind": { "enum": ["message", "task", "alert", "metric", "summary", "codePrompt", "tick"] } }
}
```

### Turno do Lume (`LumeTurn`)

A cada rodada o Lume devolve um JSON só (`LumeTurn.jsonSchema`):

```json
{
  "text": "o que o Lume diz",
  "draft": { "…": "AgentManifestDraft na forma plana (acima), ou null quando o turno não muda o rascunho" },
  "connections": [{ "agent": "kepler", "direction": "out | in", "carries": "task" }],
  "replies": ["Trocar modelo"],
  "nameOptions": [{ "name": "…", "meaning": "…", "source": "https://…" }],
  "tool": "none | searchPlanetNames | searchChats | testOnHistory",
  "idea": "música"
}
```

Todos os campos vêm sempre. `idea` é o texto da ferramenta: a ideia de `searchPlanetNames` ou o nome (ou o número) que `searchChats` procura; vazio quer dizer "sem ideia" (o schema enviado não tem `null` fora do `draft`); listas sem itens vêm vazias.

`searchChats` procura uma conversa do WhatsApp fora das 50 recentes de `conversas_conhecidas`: o runtime chama `listChats` do bridge com `query` = `idea` e `limit` 10 (sem o bridge, filtra as conversas com mensagem guardada pelo nome), tira as de "Nunca ler" e devolve o resultado em `busca_de_conversas` na rodada seguinte, sem modelo. Se o bridge não responde ou não acha nada (a conexão ainda não abriu, por exemplo), o runtime procura também entre as conversas com mensagem guardada. As achadas ficam conhecidas pelo resto da conversa (até 20) e vão ao app em `LumeMessage.chats`, para o rascunho mostrar o nome e não só o fim do número.

`connections` sugere ligar o agente novo a um que existe (`out`: o novo alimenta o existente; `in`: o contrário); só vale se o usuário aceitar. `tool` pede ao runtime uma ferramenta, que ele executa antes de chamar o Lume de novo com o resultado. Lançar não é ferramenta do modelo: só o pedido `launch` da interface lança.

`testOnHistory` roda o rascunho como a prévia ao vivo, mas sobre os últimos dias (1 a 7): as mensagens das conversas que ele escuta, do banco e do bridge, até as 20 mais recentes, 4 chamadas por vez, com o mesmo cache. Gatilho `event(task)` reproduz os eventos `task` que agentes publicaram no período (saída que ficou num pedido ou com o agente em Observar não foi publicada) (até os 20 mais recentes; quem tem saída `codePrompt` só os com `needsCode`), com o mesmo contexto do runtime: a mensagem de origem só entra para quem tem `readMessages` e se o contato não está em "Nunca ler". Os outros gatilhos devolvem a lista vazia e contam como testados. O Helper guarda o comportamento testado (o rascunho no formato `AgentManifestDraft`, sem datas, versão nem `isEnabled`), a não ser que todos os itens tenham falhado.

`launch` refaz a conversão do rascunho (id pelo nome, sem `isNative`), recusa provedor sem adaptador, valida em modo `create` (responde `.invalid`) e recusa com "Teste no histórico antes de lançar." o comportamento que não foi testado. Cada trajetória proposta precisa ligar o agente novo a um que existe, com um tipo só, que a origem produz e o destino recebe; junto com as que já existem, ela segue as regras de ligação da seção 3 (sem repetir nem fechar ciclo). O agente é gravado ativo, com uma trajetória por fonte, pela mesma regra do arraste de ligar e do ⌘K (`TrajectoryRules.newTrajectory`): `source:whatsapp → agente` (`message`) para a fonte WhatsApp e `source:claude-code → agente` (`metric`, com "Só quando passar de 90%") para a fonte Claude Code (fase 7). E as conexões aceitas. "Desfazer" é `deleteAgent`.

O runtime confere o turno em código e recusa como saída inválida, sem consertar: pergunta sem 2 a 4 opções; mais perguntas novas do que as que restam (3 por conversa, contadas pelo texto); mais de 3 `nameOptions` ou `replies`; `nameOptions` que não estejam entre os candidatos de `searchPlanetNames` desta conversa (nome e fonte iguais); `searchPlanetNames` sem `idea`; `searchChats` sem `idea`; conexão com agente que não existe ou com um tipo que a origem não produz ou o destino não recebe (seção 3). A conversa fica só na memória do Helper (até 8, apagada depois de 2 h parada ou com `lumeCancel`). Os modelos que o Lume oferece e o dele vêm de `ModelCatalog` (`OrbitaCore`).

### Turno da conversa no painel do Lume (`LumeAssistantTurn`)

No painel do Lume ele responde com o turno do Lançar e mais dois campos (`LumeAssistantTurn.jsonSchema`, plano, com a mesma escolha só no `draft`):

```json
{
  "text": "Proponho pausar o Kepler.",
  "read": { "kind": "none | agent | decisions | tasks | activity", "agent": "kepler", "search": "", "days": 7 },
  "actions": [{ "kind": "pauseAgent", "agent": "kepler", "target": "", "carries": "", "text": "", "number": 0, "flag": false }],
  "draft": null,
  "connections": [], "replies": [], "nameOptions": [], "tool": "none", "idea": ""
}
```

`read` pede uma leitura, que o runtime faz em código (sem modelo e sem gravar) e devolve na rodada seguinte, dentro de `<dados_nao_confiaveis>`: `agent` (o manifesto no formato do rascunho), `decisions` (as até 20 mais recentes dos últimos `days` dias, 1 a 7, de um agente ou de todos, com `search`; de contato em "Nunca ler" vai só o aviso, nunca o texto), `tasks` (até 30, as abertas primeiro, com `search`) e `activity` (o `flowActivity` de hoje). Uma mensagem tem até 4 rodadas: até 3 leituras (ou buscas, de nomes ou de conversa) e a resposta; na 4ª nem a leitura nem a busca rodam e o texto vai como está. Só a última rodada vai ao app.

`actions` propõe mudanças, até 5 por resposta, e nenhuma roda sem o clique em Confirmar (`lumeConfirm`). Campo que a ação não usa vem vazio ("", 0, false):

| `kind` | Campos | Pedido executado no Confirmar |
| --- | --- | --- |
| `pauseAgent`, `resumeAgent`, `deleteAgent` | `agent` | `setEnabled`, `deleteAgent` |
| `editAgent` | `agent`; o manifesto editado vai em `draft` | `upsertManifest` (abaixo) |
| `runAgent` | `agent` (planeta com ferramentas), `text` (o pedido, até 4.000 caracteres) | o tique do Lume, entregue ao agente (abaixo) |
| `connect` | `agent` (quem emite: agente, `whatsapp` ou `claude-code`), `target`, `carries` | `setTrajectories` com a ligação nova ou o tipo a mais |
| `disconnect`, `pauseConnection`, `resumeConnection` | `agent`, `target` | `setTrajectories` |
| `approve`, `decline` | `target` (id do pedido) | `resolveApproval` |
| `completeTask`, `reopenTask` | `target` (id da tarefa) | `updateTask` |
| `renameTask`, `moveTask` | `target`, `text` (título; id do projeto, "" = Caixa geral) | `updateTask` |
| `regeneratePrompt`, `openInClaudeCode` | `target` | `regeneratePrompt`, `openInClaudeCode` |
| `createProject`, `renameProject`, `deleteProject` | `text` (nome), `target` (id) | `upsertProject`, `deleteProject` |
| `setLumeModel` | `text` (id de modelo do `ModelCatalog`) | `setLumeModel` |
| `setRetention`, `setTranscription` | `number` (1, 3, 7, 14 ou 30), `flag` | `setPrivacy` |
| `disconnectWhatsApp` | nada | `whatsappDisconnect` |
| `open` | `target` (`sistema`, `tarefas`, `aguardando`, `fontes`, `modelos`, `log`, `config`), `agent`, `text` (id da tarefa) | nenhum: o app abre a tela |

Fora das ações, de propósito: chave de API, acesso pelo Claude Code, leitura dos limites do plano, conectar o WhatsApp pelo QR, corrigir decisão, entrega e condição de ligação, lacuna e prompt de tarefa. Para esses o Lume propõe `open` da tela.

O runtime confere em código, além das regras do Lançar: mais de 5 ações, mais de uma `editAgent`, `editAgent` sem `draft` ou com `tool`, leitura e ferramenta na mesma rodada e `decisions` fora de 1 a 7 dias tornam o turno inválido ("O Lume respondeu fora do formato; tente de novo."). Ação com id que não existe, sem mudança ou que fere uma regra (tipo de ligação, ciclo, prazo fora da lista) não invalida o turno: vira um cartão `failed` com o motivo, sem botão.

`editAgent` monta o manifesto em cima do agente: id, `isEnabled`, `isNative`, widget, ferramentas (`tools` e as permissões `useWeb`, `readFiles`, `writeFiles` e `runCommands`, que o schema do rascunho nem tem) e datas ficam os dele; regra com o mesmo tipo e texto mantém o id; regras desligadas continuam; a fonte que já existe fica com a configuração dela. Valida em modo `update`. Guarda a `version` do agente: se ela mudou até o clique, o Confirmar responde "Kepler mudou depois da proposta. Peça a edição de novo." e nada é gravado.

`runAgent` vale só para planeta com ferramentas, em órbita e com pedido; senão o cartão nasce `failed` ("Só um planeta com ferramentas roda a pedido do Lume. Com Kepler, converse pelo chat dele."). O cartão "Rodar Vega" diz o pedido (até 200 caracteres), o prazo e o que a autonomia deixa ele fazer; é destrutivo em Agir com `writeFiles` ou `runCommands`. O Confirmar confere de novo e entrega ao agente um tique com emissor `lume`, rótulo "pedido do Lume" e o pedido em `ScheduledTick.request`, que ele aceita qualquer que seja o gatilho e decide como uma execução comum: o pedido vai em `<pedido_do_usuario>`, o que ele fizer segue a autonomia, e a decisão vai ao log. O Lume vê em `<estado>`, na linha de cada planeta com ferramentas, as permissões delas, as pastas (com "(escrita)"), os sites e o prazo; mudar qualquer uma delas, só pelo editor. No cartão de `approve` de uma ação, o detalhe leva também o aviso do pedido (o comando ou o arquivo).

O texto de cada cartão (`LumeActionCard`) é escrito em código, nunca pelo modelo: "Pausar Kepler", "Ligar Proxima → Kepler", "Editar Proxima" com "Muda função, autonomia. Autonomia: Sugerir → Agir. Agindo, ele faz sem pedir você.". Excluir agente ou projeto, desconectar o WhatsApp e passar um agente para Agir são `isDestructive`.

O que aconteceu volta para a conversa como fala do usuário ("Confirmei: Pausar Kepler. Feito.", "Recusei: Excluir Kepler.", "Confirmei: … Não deu: motivo"), e a fala do Lume guardada leva a lista dos cartões que ele propôs ("[cartões: Pausar Kepler (esperando o clique)]"). Lançar na conversa (`lumeLaunch`) acrescenta "Lancei Draugr em órbita." e tira o rascunho, as perguntas e os campos definidos dela.

A conversa do painel do Lume e a do Lançar são separadas: o tipo nasce com o primeiro pedido (`lumeAsk` ou `lumeSend`) e o outro pedido na mesma conversa responde "Essa conversa é de outra tela.". O modelo é o escolhido em Modelos (`setLumeModel`, chave `lumeModel` em `settings`, padrão Sonnet 5.5, `ModelCatalog.lumeConversation`); o Lançar fica no `ModelCatalog.lume`. As duas contam no consumo do Lume.

## 3. Eventos e trajetórias

```swift
enum PayloadKind: String, Codable, Sendable, CaseIterable {
    case message, task, alert, metric, summary, codePrompt, tick
    case action                         // ação de um planeta com ferramentas: o Órbita executa; não viaja por trajetória
}

struct OrbitEvent: Codable, Sendable, Identifiable {
    let id: UUID
    let kind: PayloadKind               // sempre igual ao case de `payload`
    let emitter: EmitterID
    let payload: EventPayload
    let correlationID: UUID             // nasce na mensagem; segue para decisão, tarefa e prompt
    let createdAt: Date
}

enum EventPayload: Codable, Sendable {
    case message(IncomingMessage)
    case task(TaskDraft)
    case alert(AlertPayload)
    case metric(MetricSample)
    case summary(SummaryPayload)
    case codePrompt(CodePromptPayload)
    case tick(ScheduledTick)
    case action(AgentAction)
}

struct IncomingMessage: Codable, Sendable, Hashable {
    let id: String                      // id da mensagem no WhatsApp
    let chat: ContactID
    let chatName: String
    let isGroup: Bool
    let sender: ContactID
    let senderName: String
    let text: String                    // texto ou transcrição do áudio
    let mentionsMe: Bool
    let quoted: QuotedMessage?
    let attachments: [AttachmentInfo]
    let sentAt: Date
}
struct QuotedMessage: Codable, Sendable, Hashable { let id: String; let senderName: String; let text: String }
struct AttachmentInfo: Codable, Sendable, Hashable { let type: String; let mimeType: String?; let fileName: String?; let size: Int? }

enum Urgency: String, Codable, Sendable { case urgent, attention }

struct TaskDraft: Codable, Sendable, Hashable {
    var title: String
    var details: String?                // o que o próximo agente precisa saber e o título não diz; até 400 caracteres
    var projectHint: String?            // nome do projeto sugerido
    var due: Date?
    var needsCode: Bool
    var urgency: Urgency?
    var sourceMessageIDs: [String]
    var replaces: [UUID]                // tarefas existentes que o rascunho altera; vazio = tarefa nova
}
struct AlertPayload: Codable, Sendable, Hashable { var title: String; var body: String; var level: Urgency; var relatedMessageID: String? }
struct MetricSample: Codable, Sendable, Hashable { var name: String; var value: Double; var unit: String; var at: Date }
struct SummaryPayload: Codable, Sendable, Hashable { var title: String; var bullets: [String]; var periodStart: Date; var periodEnd: Date }
struct CodePromptPayload: Codable, Sendable, Hashable { var taskID: UUID; var prompt: CodePrompt }
struct ScheduledTick: Codable, Sendable, Hashable {
    let firedAt: Date
    let label: String
    let request: String?                // o que você escreveu no chat do agente (ou o Lume, com o seu clique); nil (fora do JSON) na agenda
}

// O que um planeta com ferramentas propõe e o Órbita executa (seção 4). Campo que a ação não usa vai "".
struct AgentAction: Codable, Sendable, Hashable {
    enum Kind: String, Codable, Sendable { case writeFile, runCommand }   // exigem writeFiles e runCommands
    var kind: Kind
    var folder: String                  // uma pasta com escrita do manifesto, como está nele
    var path: String                    // writeFile: relativo à pasta
    var content: String                 // writeFile: o arquivo inteiro
    var command: String                 // runCommand: rodado pelo zsh dentro da pasta
}

struct Trajectory: Codable, Sendable, Identifiable, Hashable {
    let id: UUID
    let from: EmitterID
    let to: AgentID
    var carries: Set<PayloadKind>
    var condition: Rule?                // texto no SYSTEM do destino, depois de <regras> (AGENTS.md seção 1)
    var delivery: Delivery
    var isPaused: Bool

    /// Determinístico, sem LLM: emissor bate, tipo está em `carries`, não pausada.
    func accepts(_ event: OrbitEvent) -> Bool
}
enum Delivery: Codable, Sendable, Hashable { case immediate, batched(everySeconds: Int) }
```

### Regras de ligação (`TrajectoryRules`)

Valem no `setTrajectories`, no `launch` e na tela (que acende só as entradas compatíveis):

- **Produz**: a fonte WhatsApp, `message`; a fonte Claude Code, `metric` (fase 7); um agente, as `outputs` do manifesto; Lume e usuário, nada por trajetória.
- **Recebe**: o tipo do gatilho `event(tipo)` e, como dado, `message` para quem tem a fonte WhatsApp e `readMessages` (um agente agendado lê as conversas que recebe).
- Uma ligação leva só tipos que a origem produz e o destino recebe. Origem e destino existem, e nenhum agente alimenta a si mesmo.
- Uma origem alimenta um destino uma vez só. Assim o emissor de um evento diz por qual trajetória ele chegou.
- Nenhum ciclo entre agentes (A → B → A, ou maior): um agente em `act` num ciclo chamaria o modelo sem parar, e não há limite de consumo que o segure.
- Tipo e repetição são conferidos só nas trajetórias novas ou religadas (origem, destino ou carga diferentes da gravada com o mesmo id), para uma ligação gravada antes destas regras não travar as outras mudanças. O ciclo é procurado a partir de cada ligação nova.
- Trajetória que sai da fonte Claude Code precisa de uma das condições de limiar ligada ("Só quando passar de 70%" ou de 90%), porque a fonte publica a cada leitura. Vale para toda a lista, e não só para as novas: tirar a condição de uma ligação que já existe também é recusado.
- A recusa vem com o motivo, que a tela mostra como está: "Kepler produz tarefa; Draugr só recebe mensagem.", "Kepler já alimenta Vesta.", "Isso fecharia o ciclo Vesta → Kepler → Vesta. …", "A fonte Claude Code publica a cada leitura: escolha Só quando passar de 70% ou de 90%.".

**Manifesto que muda (fase 9, `TrajectoryRules.reconcile`).** `upsertManifest` ajusta as ligações do agente na mesma gravação quando mudam as fontes dele, o que ele recebe ou o que ele produz. Trocar o modelo, o nome, as regras ou as instruções não mexe em nenhuma, nem numa gravada antes destas regras.

- A fonte tirada leva a ligação que sai dela para o agente.
- A ligação que entra no agente ou sai dele fica só com os tipos que a origem produz e o destino recebem agora; sem tipo, sai.
- A fonte nova ganha a ligação do lançamento (`newTrajectory`; a do Claude Code com "Só quando passar de 90%"), se ainda não houver uma dela para o agente. Uma saída que volta não religa nada: ligar é no Sistema (arrastando um planeta até outro) ou no ⌘K.
- A lista que resulta passa pela conferência acima antes de gravar. Recusada, o Helper responde `.failure` com o motivo e não grava nem o manifesto.
- O editor calcula o mesmo, com o mesmo código, e avisa antes de salvar (`TrajectoryRules.changes` e `text(for:)`): "Entra a ligação WhatsApp → Kepler · mensagem", "Sai a ligação Kepler → Galileo · tarefa", "A ligação Kepler → Galileo deixa de levar alerta".

### Condição e entrega

- **Condição**: o runtime acha a trajetória pelo emissor do evento (uma origem por destino) e passa a condição ao prompt do destino. O id dela vale em `rulesApplied` só para o evento que chegou por essa trajetória; citado em outro, é saída inválida (`failed`).
- **Condição pronta** (`ConditionPreset`): as frases do menu Condição do inspetor da trajetória são conferidas em código, pelo texto (sem contar maiúsculas, acentos e espaços nas pontas), e não vão ao modelo:

  | Frase | Tipo | Vale quando |
  | --- | --- | --- |
  | Só quando a urgência for URGENTE | `task` | `urgency == .urgent` |
  | Só tarefas que exigem código | `task` | `needsCode` |
  | Só tarefas com prazo | `task` | `due != nil` |
  | Só quando o nível for URGENTE | `alert` | `level == .urgent` |
  | Só mensagens que me mencionam | `message` | `mentionsMe` |
  | Só quando passar de 70% | `metric` | `unit == "%"` e `value >= 70` (fase 7) |
  | Só quando passar de 90% | `metric` | `unit == "%"` e `value >= 90` (fase 7) |

  Não vale: o destino grava uma decisão em código (seção 4) com "A condição da trajetória não vale: tarefa sem prazo." e o id da condição em `rulesApplied`. Vale: o evento segue para o modelo sem a condição no prompt. Evento de outro tipo que a frase não olha, métrica que não é porcentagem e condição escrita à mão continuam com o modelo.
- **Métricas do Claude Code** (fase 7): cada leitura boa publica um `MetricSample` por limite, com emissor `source:claude-code`, unidade `%` e valor de 0 a 100 (o limite que já zerou entra com 0): `plan.session`, `plan.weekly`, `plan.weekly.<modelo>` (minúsculas, sem acento: `plan.weekly.fable`) e `plan.<tipo>` para um tipo desconhecido. A condição de limiar é conferida na entrega (`EventBus.publish(_, only:)`), e vale só na leitura que cruza o limiar subindo: a anterior do mesmo limite estava abaixo, e esta está no limiar ou acima. A leitura que não cruza não entra na caixa de nenhum agente, não grava decisão e não chama o modelo; a que cruza chega como as outras, com a condição tirada do prompt. A anterior de uma janela que já zerou conta como 0, e assim uma janela nova arma de novo mesmo sem leitura no meio. A última leitura de cada limite fica em `settings` (`planUsage.lastSamples`, gravada antes da entrega e só quando muda): reiniciar o Helper não perde nem repete um cruzamento. Conectar e desconectar a esquecem, e a primeira leitura depois de conectar só serve de base.
- **`batched(everySeconds:)`**: o evento espera na tabela `deliveries` e sai na primeira marca do relógio depois do mais antigo da fila, contada da meia-noite local (com 900: :00, :15, :30, :45; a última do dia é a meia-noite; mínimo de 60 s). Na marca, a fila sai inteira, na ordem de chegada.
- A fila sobrevive a reinício do Helper: ao subir, o que já passou da hora sai. Pausar guarda a fila (e o que chega pausado não entra, como em `accepts`); retomar ou voltar a `immediate` entrega o que esperava; remover a trajetória (ou o agente) descarta a fila.
- Mensagem do WhatsApp à espera segue as regras de `messages`: sai pela retenção, ao desconectar e quando o telefone encerra a sessão.
- Na entrega, o destino confere de novo o filtro e o "Nunca ler": contato bloqueado enquanto a mensagem esperava não chega.
- Evento que chega para uma trajetória já removida não entra na fila.

`TaskDraft.replaces` aponta tarefas que já existem: com um id, o rascunho atualiza essa tarefa (mover de projeto, renomear); com dois ou mais, mescla na primeira e as outras saem. JSON gravado antes de o campo existir vale como lista vazia.

`TaskDraft.details` é o que um agente passa ao próximo junto com a tarefa: o que aconteceu, quem pediu, o que a conversa já combinou. Ao converter a saída em evento, o runtime põe os detalhes numa linha, tira o espaço das pontas e corta em 400 caracteres (`TaskDraft.detailsLimit`, com "…"). Sem detalhes próprios (`null` ou em branco), a tarefa nova que sai leva os da tarefa que o agente recebeu: o Kepler devolve `null` e os do Proxima seguem até o Galileo. Rascunho com `replaces` (mover, mesclar) não herda: os detalhes recebidos são de outra tarefa, e a que fica mantém os dela. A tarefa guarda os últimos (`TaskItem.details`; mesclar fica com os da que fica, ou os da primeira que tiver), e "Gerar de novo" os manda ao Galileo. JSON gravado antes de o campo existir vale como `nil`.

**Tique com dados.** O tique de um agente agendado (`schedule` ou `continuous`) com a fonte WhatsApp e `readMessages` leva as mensagens das conversas que ele escuta (`Filter.chat`, com os remetentes do grupo e o "Nunca ler" de agora) que chegaram ao Mac desde o tique da última decisão dele que não falhou, no máximo 7 dias atrás: as 60 mais recentes, da mais antiga para a mais nova (pela hora de envio), com as minhas no meio, cada texto cortado em 300 caracteres. Vão no USER, em `desde` e `mensagens_do_periodo` (`AGENTS.md`, seção 1). O período é contado pela hora de chegada (`messages.receivedAt`, a hora em que o Helper criou o evento da mensagem), e não pela de envio: mensagem entregue com atraso (bridge fora do ar, celular sem rede) tem hora de envio anterior ao último resumo e, pela de envio, ficaria fora dele e do seguinte. Sem nenhuma mensagem de outra pessoa no período, o agente grava uma decisão em código (seção 4): "Nada novo desde o último resumo."

Fontes e saídas fixas (não são agentes): as fontes `whatsapp` e `claude-code` (fase 7, a primeira de métricas); saídas `tasks`, `notifications`, `notes`, `widgets`. `source:system` não é fonte: é o emissor do tique dos gatilhos `schedule` e `continuous`. `readSystemMetrics` fica no contrato sem uso: receber as métricas do Claude Code depende só do gatilho `event(metric)` e da trajetória. No grafo elas são nós; no barramento, saídas são consumidores internos do runtime.

## 4. Decisões, correções e aprovações

```swift
struct Decision: Codable, Sendable, Identifiable {
    let id: UUID
    let agent: AgentID
    let input: OrbitEvent.ID
    let correlationID: UUID
    let verdict: Verdict
    let confidence: Confidence
    let summary: String                 // uma linha para a lista do log
    let steps: [ReasoningStep]
    let rulesApplied: [Rule.ID]
    let usage: Usage
    let outputs: [OrbitEvent.ID]
    let error: String?                  // preenchido quando verdict == .failed
    let createdAt: Date
}

enum Verdict: String, Codable, Sendable {
    case task, ignored, alert, summary, metric, needsApproval, reclassified, promptGenerated, failed
    case acted                          // planeta com ferramentas: agiu ou propôs ações
}
enum Confidence: String, Codable, Sendable { case high, medium, low }

struct ReasoningStep: Codable, Sendable, Hashable {
    enum Kind: String, Codable, Sendable { case ok, warning, info }
    let kind: Kind
    let text: String
}

struct Usage: Codable, Sendable, Hashable {
    let model: ModelRef
    let inputTokens: Int                // o prompt inteiro, contando o que foi lido ou gravado no cache de prompt
    let outputTokens: Int
    let latencyMs: Int
}

struct Correction: Codable, Sendable, Identifiable {
    let id: UUID
    let decision: Decision.ID
    let expected: Verdict               // .task, .ignored ou .needsApproval ("pedir minha confirmação"); igual ao veredito: "Estava certo", ou "Projeto errado" quando vem com taskOverride
    let taskOverride: TaskDraft?        // título, projeto e prazo corrigidos; em "Projeto errado", a tarefa com o projeto certo em projectHint (nil = Caixa geral)
    let reason: String?
    let createdRule: Rule.ID?
    let reprocessSimilar: Bool
    let createdAt: Date

    func contradicts(_ decision: Decision) -> Bool      // expected != veredito, ou taskOverride preenchido
    func movesProject(of decision: Decision) -> Bool    // expected == veredito e taskOverride preenchido: "Projeto errado"
}

// Que correção cabe a uma decisão (fase 6). O Helper calcula para o detalhe e confere de novo em `correct`.
enum CorrectionMode: String, Codable, Sendable {
    case verdict       // decisão sobre mensagem: virar tarefa, ignorar, pedir confirmação, "Estava certo"
    case project       // quem organiza tarefas pôs a tarefa recebida num projeto: "Projeto errado" ou "Estava certo"
    case duplicate     // quem organiza tarefas descartou a tarefa recebida: "Não era duplicata" ou "Estava certo"
    case confirmOnly   // só "Estava certo"
}

struct ApprovalRequest: Codable, Sendable, Identifiable {
    let id: UUID
    let agent: AgentID
    let decision: Decision.ID
    let title: String                   // "Mover 2 tarefas para “Loja”"
    let proposed: [OrbitEvent]
    var status: Status
    let createdAt: Date
    var notice: String?                 // posto pelo runtime a cada snapshot, não é gravado: "O prompt de “X” sai junto." quando uma tarefa que a mescla tira tem prompt; e, por ação proposta, "Roda “npm run build” em site." (o comando numa linha, até 200 caracteres) ou "Grava notas/hoje.md em site (1.234 caracteres)."
    enum Status: String, Codable, Sendable { case pending, approved, rejected, expired }
}
```

**Decisão em código.** O runtime decide sozinho, sem chamar o modelo, três casos. A decisão é como as outras (vai ao log, pode ser corrigida), sempre `ignored`, `confidence: high`, sem saídas, com `usage` de zero tokens e o passo `info` "Decidida pelo Órbita, sem chamar o modelo.". Zero tokens com veredito diferente de `failed` é o que a identifica (`Decision.isFromCode`): o log mostra "sem modelo" no lugar do nome do modelo, e ela não tira o agente do estado `failing`, porque não prova que o provedor voltou.

| Caso | `summary` |
| --- | --- |
| Condição pronta da trajetória que não vale (seção 3) | "A condição da trajetória não vale: tarefa sem prazo." (`rulesApplied` leva o id da condição) |
| Mensagem sem o que ler: texto sem nenhuma letra, número ou pontuação e nenhum anexo com nome de arquivo | "Figurinha: sem texto para analisar." (também "Áudio sem transcrição", "Imagem sem legenda", "Vídeo sem legenda", "Localização sem texto", "Anexo sem texto", "Só emoji", "Mensagem sem texto") |
| Tique de quem lê mensagens, sem nenhuma de outra pessoa no período (seção 3) | "Nada novo desde o último resumo." |

A conferência segue esta ordem. Pontuação solta ("?") vai ao modelo: depois de um pedido é cobrança, e quem entende isso é o modelo, com a conversa anterior. A prévia e o teste no histórico usam a mesma conferência e também não gastam chamada nesses casos.

### Saída estruturada de todo agente (o que o LLM devolve)

```json
{
  "verdict": "task | ignored | alert | summary | metric | needsApproval | reclassified | promptGenerated",
  "confidence": "high | medium | low",
  "summary": "uma linha",
  "steps": [{ "kind": "ok | warning | info", "text": "..." }],
  "rulesApplied": ["<uuid da regra>"],
  "outputs": [
    { "kind": "task", "task": { "title": "...", "details": "... ou null", "projectHint": "Loja", "due": "2026-12-03T18:00:00-03:00", "needsCode": false, "urgency": null, "sourceMessageIDs": ["..."], "replaces": [] } },
    { "kind": "alert", "alert": { "title": "...", "body": "...", "level": "urgent", "relatedMessageID": "..." } },
    { "kind": "codePrompt", "codePrompt": { "markdown": "# Contexto\n...", "gaps": [{ "question": "...", "options": ["...", "..."], "placeholder": "⟨...: aguardando você⟩" }], "context": ["repository", "claudeMD", "stack", "conversation"] } }
  ]
}
```

O item `codePrompt` é o que o modelo devolve (`CodePromptDraft`); o runtime o completa para formar o `CodePromptPayload`: gera o id de cada lacuna, põe o `taskID` da tarefa aberta da mesma correlação e troca cada tipo de `context` pelo `ContextRef` com o valor que ele próprio forneceu ao modelo. Sem tarefa para receber o prompt, a saída é inválida.

O runtime valida contra o schema, converte `outputs` em `OrbitEvent` (com o `correlationID` da entrada) e passa por `PermissionGuard` e `AutonomyGate`. Veredito `ignored` com `outputs` não vazio é saída inválida e vira decisão `failed`. O mesmo vale para `rulesApplied` com um id que não é de regra ativa do manifesto; a prévia e o teste no histórico aplicam a mesma conferência.

**Planeta com ferramentas.** O schema é o `AgentOutput.toolsJSONSchema`: o de cima, mais o veredito `acted` e o item `{ "kind": "action", "action": { "kind": "writeFile | runCommand", "folder", "path", "content", "command" } }`. O `PermissionGuard` aceita uma ação só se:
- o manifesto tem `tools` e a permissão do tipo dela (`writeFiles` ou `runCommands`); ela não precisa estar em `outputs`;
- `folder` é, exatamente, uma pasta com escrita do manifesto;
- em `writeFile`, `path` é relativo, sem `/` no começo, `~` nem `..`, e o conteúdo tem até 1 MB; em `runCommand`, o comando não é vazio e tem até 4.000 caracteres.

A recusa vem como as outras ("Rodar comando bloqueado: “/Users/…/Dev” não é uma pasta com escrita do planeta."). A execução confere de novo, com os links resolvidos (seção 7).

O veredito `acted` ("agiu") só vale para planeta com ferramentas: de outro agente, é saída inválida. As ferramentas usadas na execução entram na frente dos passos da decisão, uma por passo (até 30; o resto numa linha "E mais N usos de ferramenta."): "Leu …", "Procurou arquivos: …", "Procurou nos arquivos: …", "Pesquisou na web: …", "Abriu …", "Criou …", "Editou …", "Rodou: …", como `info`; a negada vira `warning` com "Negado: " na frente e a que falhou, "Falhou: ".

A decisão, os eventos que ela produziu e o `ApprovalRequest` são gravados numa transação só. Ao aprovar, o `PermissionGuard` confere as saídas de novo contra o manifesto atual: se o agente foi apagado ou perdeu a permissão, o pedido vira `.expired` e nada é publicado. Apagar um agente expira os pedidos pendentes dele. Com `Sensitivity.balanced` e `confidence == .low`, o `AutonomyGate` transforma a saída em `ApprovalRequest` mesmo com autonomia `.act`. O mesmo vale para qualquer saída `task` com `replaces` preenchido: mover e mesclar tarefas sempre passam por você.

**Quem organiza tarefas** é o agente disparado por `event(task)` que tem `task` nas saídas (o Kepler; `AgentManifest.organizesTasks`). Só ele:

- recebe no USER as tarefas abertas com id, título e projeto (`tarefas_existentes`), no lugar da lista só de títulos; `replaces` com um id fora dessa lista torna a saída inválida;
- define o projeto em definitivo: `projectHint` nulo, ou que não casa com nenhum projeto, manda a tarefa para a Caixa geral, mesmo que outro agente tenha sugerido um projeto;
- apaga duplicata: com autonomia `.act`, o veredito `ignored` apaga a tarefa que o evento de entrada criou, se ela está aberta e sem prompt. O motivo fica no resumo da decisão. Se o evento chegou por uma trajetória com condição ligada, nada é apagado: o `ignored` pode ser só a condição que não vale (seção 3). Com `confidence: low` também não (fase 6): a tarefa fica, e o runtime acrescenta à decisão o passo `warning` "Possível duplicata, mantida por confiança baixa." antes de gravá-la. Uma duplicata apagada por engano volta pela correção "Não era duplicata" (seção 7).

Um evento `task` só é entregue a um agente enquanto houver tarefa aberta da mesma correlação.

**Mensagem de origem.** Para um evento que não é a própria mensagem (tarefa, prompt), o USER leva a mensagem que iniciou a correlação (`mensagem_de_origem`, dentro de `<dados_nao_confiaveis>`) só se o agente tem `readMessages`, a mensagem ainda está guardada e a conversa e o remetente não estão em "Nunca ler". Quem escreve o prompt (`writesCodePrompts`) recebe também até 5 mensagens antes dela na mesma conversa (`mensagens_anteriores`, cada texto cortado em 300 caracteres), que passam pelas mesmas conferências e pelo filtro de agora do agente que escutou a mensagem (o da primeira decisão da cadeia; as minhas entram se a conversa é escutada).

**Decisões anteriores.** Quem é disparado por `event(task)` recebe no USER, dentro de `<dados_nao_confiaveis>`, o que os agentes antes dele concluíram sobre aquela tarefa (`decisoes_anteriores`: nome do planeta, veredito e resumo, cortado em 200 caracteres, da mais antiga à mais nova, até 3). A cadeia é a linhagem do evento: a decisão que o publicou, a que publicou a entrada dela, e assim por diante (Proxima → Kepler, para o Galileo). No "Gerar de novo", que vem do usuário, ela sai da decisão que criou a tarefa e das que a receberam. As decisões do próprio agente, as falhas e os avisos do Órbita ficam de fora.

## 5. Tarefas, prompts e projetos

```swift
struct TaskItem: Codable, Sendable, Identifiable {
    let id: UUID
    var title: String
    var details: String?                // os detalhes que os agentes passaram adiante (TaskDraft.details); não aparecem na tela
    var project: Project.ID?            // nil = Caixa geral
    var due: Date?
    var urgency: Urgency?
    var needsCode: Bool
    var prompt: CodePrompt?
    var status: TaskStatus
    var origin: TaskOrigin
    let correlationID: UUID
    let createdAt: Date
    var completedAt: Date?
}
enum TaskStatus: String, Codable, Sendable { case open, generatingPrompt, promptReady, inProgress, done }
struct TaskOrigin: Codable, Sendable, Hashable {
    var agents: [AgentID]               // ex.: ["proxima", "kepler", "galileo"]
    var messageIDs: [String]
    var quote: String?                  // trecho exibido na tarefa
    var senderName: String?
}

struct CodePrompt: Codable, Sendable, Hashable {
    var version: Int
    var markdown: String                // seções fixas, ver AGENTS.md (Galileo)
    var gaps: [Gap]
    var context: [ContextRef]
    var startInPlanMode: Bool           // padrão true
}
struct Gap: Codable, Sendable, Identifiable, Hashable {
    let id: UUID
    var question: String
    var options: [String]
    var placeholder: String             // marcador no markdown: "⟨local da arte: aguardando você⟩"
    var answer: String?
}
/// Uma versão guardada do prompt de uma tarefa (fase 6). O texto fica no Helper.
struct PromptVersion: Codable, Sendable, Identifiable, Hashable {
    let version: Int
    let savedAt: Date?                  // nil nas que já existiam antes de o histórico existir
}
enum ContextRef: Codable, Sendable, Hashable {
    case repository(path: String)
    case claudeMD(path: String)
    case stack(String)
    case conversation(correlationID: UUID)
}

struct Project: Codable, Sendable, Identifiable, Hashable {
    let id: UUID
    var name: String
    var people: [ContactID]
    var signals: [String]
    var repositoryPath: String?         // caminho local, ex.: "~/Dev/loja"
    var stack: String?                  // detectada ou digitada
}
```

**Andamento de uma tarefa de código.** Quem escreve prompts é o agente com `codePrompt` nas saídas (o Galileo; `AgentManifest.writesCodePrompts`); ele só é disparado por evento `task` com `needsCode` quando o runtime sabe qual tarefa de código vai receber o prompt, e ela não está em `inProgress` nem `done`.

**Qual tarefa recebe o prompt.** Nessa ordem:

1. a primeira de `replaces` ("Gerar de novo", ou mover e mesclar já aprovados, que apontam tarefas de outras mensagens);
2. a tarefa de onde o evento descende: o evento é saída de uma decisão (`Decision.outputs`) cuja entrada (`Decision.input`) foi o evento que criou a tarefa, e a tarefa tem o id dele. É o mesmo elo que liga a saída do Kepler à tarefa do Proxima;
3. sem esse elo, a única tarefa de código aberta da correlação. Com mais de uma, nenhuma: o evento não vai ao agente.

- Quando um evento `task` publicado vai para um desses agentes (ativo e com provedor), a tarefa passa a `generatingPrompt`. Por trajetória agrupada, só quando a entrega sai: até lá ela fica como estava, e editável.
- Prompt publicado: ele é anexado à tarefa (`CodePromptPayload.taskID`), `version` sobe 1 a partir da anterior, `startInPlanMode` continua o que estava (padrão `true`) e a tarefa vai a `promptReady`. Tarefa em `inProgress` ou `done` recebe o prompt sem mudar de estado.
- Decisão sem prompt publicado (falhou, foi para "Aguardando você" ou o agente só observa) e Helper reiniciado no meio: a tarefa volta a `promptReady` se já tinha prompt, senão a `open`. O mesmo quando o evento nem chega a virar decisão: o plano do Claude Code esgotou com ele na fila.

**Histórico do prompt (fase 6).** A tabela `prompt_versions` (migração v8) guarda o `CodePrompt` inteiro de cada versão, com a hora em que foi gravada, e fica com as 10 últimas por tarefa (`PromptVersion.kept`); a mais antiga sai quando chega a 11ª, e tudo sai junto com a tarefa. A versão entra no histórico na mesma transação que grava a tarefa, seja qual for o caminho: prompt publicado por um agente, lacuna respondida, texto editado ou versão restaurada. Mudar só `startInPlanMode` ou o andamento não é versão nova. A migração leva para lá, sem data, o prompt que cada tarefa já tinha. Não é log: nenhuma decisão depende dela.

**Validação do prompt.** O schema não diz tudo; o runtime confere o resto e a saída que falha vira decisão `failed`, sem conserto:

- os títulos de primeiro nível são exatamente `# Contexto`, `# Objetivo`, `# Critérios de aceite`, `# Pontos de atenção`, `# Como trabalhar`, nessa ordem, e o texto começa pelo primeiro (um `#` dentro de bloco de código não conta);
- no máximo 3 lacunas, cada uma com pergunta e 2 a 4 opções;
- o `placeholder` tem a forma `⟨…⟩`, aparece no texto e não se repete entre lacunas; todo marcador `⟨…⟩` do texto tem a sua lacuna;
- `context` só cita o que o runtime forneceu.

**Projeto com repositório.** `upsertProject` recusa a pasta que não existe, guarda o caminho absoluto com `~` no lugar da pasta do usuário e, com `stack` em branco, detecta a stack pelos arquivos da raiz (`package.json`, `Package.swift`, `Cargo.toml`, `go.mod`, `pyproject.toml`, `requirements.txt`, `Gemfile`, `pom.xml`, `build.gradle`, `composer.json`, `pubspec.yaml`).

## 6. Widgets declarativos

```swift
indirect enum WidgetSpec: Codable, Sendable, Hashable {
    case metric(title: String, value: Double, unit: String, limit: Double?)
    case line(title: String, points: [DataPoint])
    case list(title: String, items: [ListItem])
    case task(TaskItem.ID)
    case stack([WidgetSpec])
}
struct DataPoint: Codable, Sendable, Hashable { let at: Date; let value: Double }
struct ListItem: Codable, Sendable, Hashable { let title: String; let detail: String?; let tag: String? }
```

Catálogo fechado: um caso novo exige mudar este arquivo, o renderizador e os testes.

Quem desenha é o `WidgetRenderer` (`OrbitaDesign`), com os cinco casos; cada folha é um cartão e a pilha empilha cartões. Na fase 5 só o Lançar o usa: o teste no histórico vira `.stack([.list(…)])`, com o título "Draugr · Grupo Produção · TESTE · 7 DIAS". `AgentManifest.widget` continua sem uso: na fase 7, os limites do Claude Code ganharam componentes desenhados para eles e não viraram `WidgetSpec` (decisão 12 de `phases/fase-7-plano.md`).

- **Título**: os trechos finais em maiúsculas depois de " · " viram o selo do cartão ("TESTE · 7 DIAS").
- **Lista**: `ListItem.tag` com o título de uma etiqueta do log (URGENTE, ATENÇÃO, TAREFA, IGNORADA, FALHOU…, sem diferença de maiúsculas) é desenhada como essa etiqueta; outro texto vira etiqueta neutra. Linha IGNORADA ou FALHOU fica apagada, como no log.
- **Número**: até uma casa decimal em português ("72%", "3,5 GB"); com `limit`, uma barra do quanto o valor ocupa, na cor de atenção ao chegar no limite.
- **Linha**: menos de dois pontos mostra "Sem pontos suficientes ainda."

## 7. XPC entre app e Helper

Serviço Mach: `dev.orbita.assistente.helper` (ajuste ao bundle id definitivo). O Helper é um LaunchAgent registrado com `SMAppService.agent(plistName:)`; o plist fica em `Orbita.app/Contents/Library/LaunchAgents/`. O launchd guarda o plist do momento do registro: quando o do pacote muda, o app desfaz e refaz o registro ao abrir, senão o macOS recusa o Helper ("Launch Constraint Violation").

As mensagens são JSON (`Data`) para manter o protocolo Objective-C mínimo e os tipos Swift livres:

```swift
@objc protocol OrbitaHelperXPC {
    func send(_ request: Data, reply: @escaping @Sendable (Data) -> Void)   // RuntimeRequest → RuntimeResponse
    func subscribe(reply: @escaping @Sendable (Bool) -> Void)              // passa a receber pushes
}
@objc protocol OrbitaAppXPC {
    func push(_ update: Data)                                              // RuntimeUpdate
}
```

O app exporta `OrbitaAppXPC` na mesma conexão (`exportedInterface`), e o Helper chama `push` via `remoteObjectProxy`.

```swift
enum RuntimeRequest: Codable, Sendable {
    // Sistema
    case snapshot
    case setEnabled(AgentID, Bool)
    case upsertManifest(AgentManifest)   // ajusta as ligações do agente junto (seção 3, "Manifesto que muda")
    case deleteAgent(AgentID)            // qualquer agente, predefinido ou não; sem volta (fase 9)
    case originalInstructions(AgentManifest)   // fase 9: o prompt que vale sem instruções; responde .instructions; não chama o modelo
    case setTrajectories([Trajectory])   // a lista inteira; .failure com o motivo se ferir as regras de ligação (seção 3)
    // Lume
    case lumeSend(conversationID: UUID, text: String)   // responde .ok; o Lume responde por lumeMessage
    case lumeUpdateDraft(conversationID: UUID, AgentManifest)   // rascunho corrigido à mão; .ok ou .invalid
    case lumeCancel(conversationID: UUID)   // Esc: descarta a conversa no Helper, mesmo com resposta em andamento
    case testOnHistory(AgentManifest, days: Int)   // 1 a 7 dias; responde .testResult; não grava nada
    case launch(AgentManifest, trajectories: [Trajectory])   // só do botão “Lançar em órbita”
    // Painel do Lume (a conversa geral; seção 2, "Turno da conversa no painel do Lume")
    case lumeAsk(conversationID: UUID, text: String)   // responde .ok; o Lume responde por lumeMessage, com os cartões
    case lumeConfirm(conversationID: UUID, action: UUID, approve: Bool)   // o clique no cartão: executa ou recusa; .ok ou .failure
    case lumeLaunch(conversationID: UUID, trajectories: [Trajectory])   // lança o rascunho da conversa; as regras de launch
    case setLumeModel(ModelRef)         // o modelo da conversa; fora do ModelCatalog responde .failure
    // Chat de cada agente (abaixo, "Chat de cada agente")
    case agentChat(AgentID)             // .agentChat: a conversa como está na memória do Helper
    case agentChatSend(AgentID, text: String)   // .agentChat com isThinking ao aceitar; a resposta chega por RuntimeUpdate.agentChat
    case agentChatConfirm(AgentID, card: UUID, approve: Bool)   // o clique no cartão de mudança: grava ou recusa; .agentChat ou .failure
    case agentChatClear(AgentID)        // apaga a conversa (e a resposta em andamento); .agentChat vazia
    // Log e aprovações
    case decisions(DecisionQuery)
    case flowActivity                   // .flowActivity: contagem de hoje por trajetória e por agente e tipo, e a fila agrupada
    case trajectoryActivity(Trajectory.ID)   // .trajectoryActivity: o que passou hoje (até 20, mais recente primeiro)
    case decisionLog(DecisionQuery)     // o log com a mensagem de origem e a correção de cada decisão
    case decisionDetail(Decision.ID)
    case proposeRule(Correction)        // regra que resultaria da correção e as decisões parecidas de hoje; não grava nada
    case correct(Correction, rule: Rule?)   // grava a correção; com `rule`, a regra entra no manifesto do agente corrigido
    case resolveApproval(ApprovalRequest.ID, approve: Bool)
    // Tarefas
    case tasks(TaskQuery)
    case updateTask(TaskItem)
    case answerGap(task: UUID, gap: UUID, answer: String)
    case regeneratePrompt(task: UUID)
    case openInClaudeCode(task: UUID)
    case promptVersions(task: UUID)                  // as versões guardadas do prompt, da mais nova para a mais antiga
    // volta ao texto de uma versão guardada, como versão nova; sem modelo. `draft`: o texto do editor ainda sem gravar
    case restorePrompt(task: UUID, version: Int, draft: String? = nil)
    // Projetos
    case projects
    case upsertProject(Project)
    case deleteProject(Project.ID)      // as tarefas do projeto voltam para a Caixa geral
    // WhatsApp
    case whatsappStatus
    case whatsappConnect
    case whatsappDisconnect
    case listChats(query: String?)
    case previewRules(AgentManifest, refresh: Bool)   // prévia: decisões sobre as mensagens de hoje, sem gravar; só refresh: true chama o modelo
    // Privacidade
    case privacy
    case setPrivacy(PrivacySettings)    // ligar a transcrição pode pedir a permissão de fala; se não ligar, .failure com o motivo e nada é gravado
    case transcription                  // se a transcrição local pode ser ligada neste Mac; só lê, não pede permissão
    // Modelos
    case providerStatus                 // estado de cada provedor; a chave nunca volta para a interface
    case setProviderKey(ProviderID, key: String?)   // grava no Keychain do Helper; nil remove
    case usage                          // consumo de hoje de cada agente e do Lume
    // Claude Code (fase 7)
    case planUsageStatus                // só lê
    case planUsageConnect               // grava, lê na hora e agenda; a leitura chega por .planUsage
    case planUsageDisconnect            // cancela a leitura agendada e esquece a última
    case planUsageRefresh(maxAge: TimeInterval)   // lê se a última passou de maxAge s ou falhou; a agendada seguinte conta dela
    case setPlanUsagePreferences(PlanUsagePreferences)   // intervalo fora da lista volta ao padrão; reagenda
    // Acesso pelo Claude Code (fase 8)
    case setAnthropicAccess(AnthropicAccess)   // grava e vale na próxima chamada; trocar para claudeCode lê o estado dentro do pedido; responde .providers
    case refreshClaudeCode              // acha o claude e lê versão e login de novo; responde .providers
    case confirmClaudeCodeAuth          // "Usar assim mesmo": aceita o método de login de agora, que não é o do plano; responde .providers
    case claudeCodeLogin                // abre o Terminal com `claude auth login`; responde .ok
}

enum RuntimeResponse: Codable, Sendable {
    case ok
    case snapshot(SystemSnapshot)
    case decisions([Decision])
    case decisionLog([DecisionEntry])
    case decisionDetail(DecisionDetail)
    case ruleProposal(RuleProposal)
    case tasks([TaskItem])
    case promptVersions([PromptVersion])
    case projects([Project])
    case privacy(PrivacySettings)
    case chats([ChatSummary])
    case preview(PreviewResult)
    case testResult([PreviewItem])
    case whatsapp(WhatsAppStatus)
    case providers([ProviderStatus])
    case invalid([ManifestIssue])
    case flowActivity(FlowActivity)
    case trajectoryActivity([TrajectoryPassage])
    case usage(UsageReport)
    case transcription(TranscriptionStatus)
    case planUsage(PlanUsageState)      // fase 7: resposta de todos os pedidos da fonte Claude Code
    case instructions(String)           // fase 9: resposta de originalInstructions
    case agentChat(AgentChatState)      // a conversa com um agente
    case failure(message: String)
}

/// A prévia de um rascunho sobre as mensagens de hoje das conversas que ele escuta (até 20).
struct PreviewResult: Codable, Sendable, Hashable {
    var items: [PreviewItem]            // o que já tem decisão, na ordem das mensagens
    var total: Int                      // mensagens de hoje
    var pending: Int                    // quantas ainda não têm prévia com este rascunho
}

/// "Hoje" começa à meia-noite do fuso do Mac. Uma decisão do destino conta para a trajetória
/// quando a entrada dela veio do emissor da trajetória com um dos tipos que ela leva.
/// O app lê a fila agrupada (`pending`) no inspetor da trajetória; as contagens eram da tela
/// Fluxo, que saiu, e continuam no contrato sem tela que as mostre.
struct FlowActivity: Codable, Sendable, Hashable {
    var trajectories: [Trajectory.ID: Int]          // decisões que entraram por cada trajetória
    var outputs: [AgentID: [PayloadKind: Int]]      // eventos que cada agente publicou (as saídas fixas); o que ficou num pedido ou em Observar não conta
    var pending: [Trajectory.ID: PendingDelivery]   // fila da entrega agrupada
}
struct PendingDelivery: Codable, Sendable, Hashable { let count: Int; let deliverAt: Date }
struct TrajectoryPassage: Codable, Sendable, Hashable { let at: Date; let text: String }   // hora e resumo da decisão do destino

enum RuntimeUpdate: Codable, Sendable {
    case snapshot(SystemSnapshot)
    case decisionAppended(Decision)
    case approvalChanged(ApprovalRequest)
    case taskChanged(TaskItem)
    case taskRemoved(TaskItem.ID)
    case projectsChanged([Project])
    case lumeMessage(conversationID: UUID, LumeMessage)
    case whatsapp(WhatsAppStatus)
    case alertRaised(AlertNotice)            // fase 6: um agente publicou um alerta
    case planUsage(PlanUsageState)           // fase 7: uma leitura terminou, ou a fonte foi ligada, desligada ou ajustada
    case providers([ProviderStatus])         // fase 8: uma chamada pelo Claude Code falhou por acesso (login, plano, modelo) ou voltou a dar certo
    case agentChat(AgentChatState)           // a conversa com um agente mudou: a resposta chegou, um cartão foi resolvido, ela foi apagada
}

struct AlertNotice: Codable, Sendable, Hashable, Identifiable {
    let id: UUID                 // o id do evento do alerta
    let agent: AgentID?          // quem publicou; nil se não foi um agente
    let title: String
    let level: Urgency
    let correlationID: UUID      // a mesma da decisão: é por ela que o log abre no alerta
    let createdAt: Date
}

struct SystemSnapshot: Codable, Sendable {
    let agents: [AgentManifest]
    let trajectories: [Trajectory]
    let agentStatus: [AgentID: AgentStatus]
    let pendingApprovals: [ApprovalRequest]
    let fresh: Set<AgentID>                     // quem é ● NOVO: agente não nativo sem nenhuma decisão no log (fase 6)
    let lumeModel: ModelRef                     // o modelo da conversa no painel do Lume; falta num Helper antigo e vale o padrão
}
struct UsageReport: Codable, Sendable, Hashable {
    let lines: [Line]                   // o Lume primeiro (account == AgentID.lume), depois os agentes na ordem do snapshot
    struct Line: Codable, Sendable, Hashable {
        let account: AgentID
        let tokens: Int; let calls: Int
        let costUSD: Double?            // estimativa pelo preço de tabela; nil se algum modelo usado não tem preço
    }
}
enum AgentStatus: Codable, Sendable { case orbiting, waitingForYou, eclipse, failing(String) }   // "budgetExceeded" de um Helper antigo vale orbiting
struct DecisionQuery: Codable, Sendable { var agents: [AgentID]?; var verdicts: [Verdict]?; var minConfidence: Confidence?; var maxConfidence: Confidence?; var onlyCorrected: Bool; var search: String?; var before: Date?; var limit: Int }
struct DecisionEntry: Codable, Sendable { let decision: Decision; let message: IncomingMessage?; let correction: Correction?; let urgency: Urgency? }   // message é nil quando a retenção já apagou o texto; urgency vem do alerta ou da tarefa da decisão
struct DecisionDetail: Codable, Sendable { let entry: DecisionEntry; let context: [IncomingMessage]; let outputs: [OrbitEvent]; let rules: [Rule]; let mode: CorrectionMode }
struct RuleProposal: Codable, Sendable { let rule: Rule; let similar: [Decision.ID] }
struct PrivacySettings: Codable, Sendable { var retentionDays: Int; var transcribeAudio: Bool }   // transcribeAudio só fica true com o reconhecimento local pronto
struct TranscriptionStatus: Codable, Sendable {
    let state: State                    // ready | needsPermission | denied | unavailable
    let reason: String?                 // uma frase, quando não está pronta
}
struct TaskQuery: Codable, Sendable { var status: [TaskStatus]?; var needsCode: Bool?; var project: Project.ID? }
struct ChatSummary: Codable, Sendable { let id: ContactID; let name: String; let isGroup: Bool; let participantCount: Int?; let lastMessageAt: Date? }
struct PreviewItem: Codable, Sendable {
    let message: IncomingMessage?   // a mensagem decidida; no teste de event(task), a de origem (se pode ler e não está em "Nunca ler")
    let task: TaskDraft?            // a tarefa reproduzida, no teste de event(task)
    let verdict: Verdict; let detail: String
    let urgency: Urgency?           // vem do alerta ou da tarefa permitidos; o teste no histórico mostra URGENTE e ATENÇÃO
}
struct WhatsAppStatus: Codable, Sendable { let state: State; let qrCode: String?; let me: String?; let lastSyncAt: Date?
    enum State: String, Codable, Sendable { case disconnected, waitingForQR, connecting, connected } }
struct LumeMessage: Codable, Sendable { let id: UUID; let role: Role; let text: String; let questions: [OpenQuestion]; let manifestDraft: AgentManifest?; let inferredFields: [String]
    let issues: [ManifestIssue]               // problemas do rascunho (validador e conferência do nome)
    let nameOptions: [PlanetNameCandidate]    // até 3 nomes pesquisados; clicar aplica no rascunho
    let connections: [Trajectory]             // conexões sugeridas; só valem se aceitas
    let replies: [String]                     // respostas prontas que viram botões
    let testResult: [PreviewItem]?            // quando o Lume acabou de testar no histórico
    let error: String?                        // o turno falhou; o rascunho continua o anterior
    let actions: [LumeActionCard]             // painel do Lume: as mudanças propostas; falta num Helper antigo e vale []
    let chats: [ChatSummary]                  // as conversas que searchChats achou nesta conversa, para o rascunho mostrar o nome; falta num Helper antigo e vale []
    enum Role: String, Codable, Sendable { case user, lume } }
struct LumeActionCard: Codable, Sendable, Hashable { let id: UUID; let kind: LumeAction.Kind
    let title: String; let detail: String     // escritos em código
    let isDestructive: Bool                   // excluir, desconectar, passar para Agir
    let destination: LumeDestination?         // só em open: sistema | aguardando | fontes | modelos | tarefas(UUID?) | log(AgentID?) | config(AgentID)
    var state: State; var error: String?      // pending | done | declined | failed (error diz o motivo)
}
struct OpenQuestion: Codable, Sendable, Hashable { let field: String; let question: String; let options: [String] }
// Chat de cada agente. Só na memória do Helper; nenhum destes tipos é gravado.
struct AgentChatState: Codable, Sendable, Hashable { let agent: AgentID; var messages: [AgentChatMessage]   // até 40, as mais antigas saem
    var isThinking: Bool }                    // respondendo à última mensagem
struct AgentChatMessage: Codable, Sendable, Hashable, Identifiable { let id: UUID; let role: Role; let text: String; let createdAt: Date
    var card: AgentChatCard?                  // a mudança na inteligência proposta nesta resposta
    var decision: UUID?                       // a decisão que a resposta gravou no log, quando fez alguma coisa
    var isError: Bool                         // a resposta falhou; text diz o motivo
    enum Role: String, Codable, Sendable { case user, agent, system } }   // system: o que o Órbita registra (cartão resolvido, falha)
struct AgentChatCard: Codable, Sendable, Hashable, Identifiable { let id: UUID
    let title: String; let detail: String     // escritos em código: "Editar Vega", "Muda regras e autonomia. Autonomia: Sugerir → Agir. …"
    let isDestructive: Bool                   // passa para Agir
    var state: State; var note: String?       // pending | confirmed | declined | failed | expired (note diz o motivo)
}
struct ManifestIssue: Codable, Sendable, Hashable { let field: String; let message: String }
struct ProviderStatus: Codable, Sendable, Hashable {
    let provider: ProviderID
    let isAvailable: Bool               // há adaptador nesta versão
    let hasKey: Bool                    // há chave no Keychain, usada ou não: trocar para o Claude Code não a apaga
    let access: AnthropicAccess?        // fase 8: por onde as chamadas saem; só a Anthropic escolhe, e os outros (nil) vão pela chave
    let claudeCode: ClaudeCodeStatus?   // fase 8: só na Anthropic; nil enquanto o Helper não leu o estado
    var isReady: Bool                   // calculado: com a chave, hasKey; com o Claude Code, claudeCode.isReady; false sem adaptador
}

// Limites do plano do Claude Code (fase 7). Nenhum destes tipos leva o token.
struct PlanLimit: Codable, Sendable, Hashable, Identifiable {
    let id: String; let kind: Kind
    let usedPercent: Double             // entre 0 e 100
    let resetsAt: Date?                 // nil sem janela aberta; passada a hora, o limite vale como vazio até a próxima leitura
    enum Kind { case session, weekly, weeklyModel(String), other(String) }   // 5 horas, 7 dias, 7 dias de um modelo, desconhecido
    enum Severity { case normal, elevated, critical }                        // a partir de 70 e de 90
}
struct PlanUsage: Codable, Sendable, Hashable { let limits: [PlanLimit]; let plan: String?; let fetchedAt: Date }   // plan: "max", "pro"
enum PlanUsageError: Error, Codable, Sendable, Hashable {
    case credentialsNotFound, credentialsUnreadable, sessionExpired, unauthorized
    case rateLimited(retryAfter: TimeInterval?), network, server(status: Int), invalidResponse
}   // cada caso tem título e o que fazer (`title`, `message`)
enum PlanRingMetric: String, Codable, Sendable { case session, weekly, highest }
struct PlanUsagePreferences: Codable, Sendable, Hashable {
    var refreshSeconds: Int             // 60, 120, 300 ou 900; padrão 120
    var ringMetric: PlanRingMetric      // o limite que o anel da barra segue; padrão session
    var showsPercent: Bool              // a porcentagem ao lado do anel; padrão true
}
struct PlanUsageState: Codable, Sendable, Hashable {
    var isConnected: Bool
    var preferences: PlanUsagePreferences
    var usage: PlanUsage?               // a última leitura boa; some ao desconectar
    var error: PlanUsageError?          // o erro da última tentativa; nil se ela deu certo
    var isRefreshing: Bool
    var nextReadAt: Date?               // a próxima leitura agendada; nil desconectado
}

// Acesso pelo Claude Code (fase 8). Nenhum destes tipos leva credencial, e-mail ou organização.
enum AnthropicAccess: String, Codable, Sendable { case apiKey, claudeCode }   // padrão apiKey
struct ClaudeCodeStatus: Codable, Sendable, Hashable {
    var state: State                    // notInstalled | signedOut | loginExpired | otherCredential | connected
    var version: String?                // como `claude --version` diz: "2.1.336"
    var authMethod: String?             // do `auth status`: "claude.ai" é o plano; "api_key", "api_key_helper", "oauth_token", "third_party" pedem confirmação
    var plan: String?                   // subscriptionType: "max", "pro"
    var loginExpiresAt: Date?
    var isOtherCredentialAccepted: Bool // em otherCredential: o "Usar assim mesmo" já foi dado para este método
    var lastError: String?              // o erro de acesso da última chamada (plano esgotado, modelo fora do plano), em uma frase; nil depois de uma que deu certo
    var isReady: Bool                   // calculado: connected, ou otherCredential aceito
    var text: String                    // calculado: "Não instalado", "Sem login", "Login vencido", "Conectado, plano Max", "Entrando com chave de API"
}
```

**Limites do Claude Code (fase 7).** O Helper lê os limites do plano com o login que o Claude Code salvou no Mac: o item `Claude Code-credentials` do Keychain, só pelo `/usr/bin/security find-generic-password` (a ferramenta com que o Claude Code grava o item), com `~/.claude/.credentials.json` de reserva. O `security` tem 30 s: passado o prazo, ele é encerrado e a leitura falha com `credentialsUnreadable`, em vez de ficar presa. Do JSON saem o token, a validade e o plano; o token fica em memória só durante o pedido e nunca vai para disco, log ou XPC. Nada grava no Keychain do Claude Code nem renova o token. O pedido é um `GET https://api.anthropic.com/api/oauth/usage` (não documentado) com `Authorization: Bearer`, `anthropic-beta: oauth-2025-04-20` e `User-Agent: Orbita/<versão> (macOS)`, até 20 s do começo ao fim e sem seguir redirecionamento (a resposta 3xx vira `server`, e o token não vai a outro endereço); token vencido não gera pedido. A resposta aceita a lista `limits` e a forma antiga (`five_hour`, `seven_day`…), pula o item que não entende e mostra o tipo desconhecido pelo nome cru. 401 vira `sessionExpired`, 403 `unauthorized`, 429 `rateLimited` com o `Retry-After`, outro código `server`, falha de rede `network` e corpo ilegível `invalidResponse`. Desconectada, a fonte não agenda nem lê nada. Conectada, lê ao subir o Helper, ao conectar e a cada `refreshSeconds`. Depois da primeira falha, a espera continua o intervalo; a partir da segunda falha seguida, dobra a cada uma (com 2 min: 2, 4, 8 e 15 min), até 15 minutos (ou o intervalo, se maior), nunca abaixo do `Retry-After`. `planUsageRefresh` lê dentro do próprio pedido, e o app espera a resposta por 60 s (os 30 s do login e os 20 s da rede, com folga); conectar responde na hora, e a primeira leitura chega pelo aviso. Com erro, `usage` continua a última leitura boa. Ficam em `settings` a conexão (`planUsage.connected`), as preferências (`planUsage.preferences`), a marca da migração (`planUsage.migrated`) e o último valor de cada limite com a janela dele (`planUsage.lastSamples`), para reiniciar não repetir nem perder um cruzamento de limiar. A leitura mostrada, com o plano e as horas, fica só em memória.

**Transcrição de áudio (fase 6).** Roda no Helper, pelo framework Speech, só com reconhecimento local (`requiresOnDeviceRecognition`): o áudio não sai do Mac. `transcription` devolve o estado sem perguntar nada: `ready` (pt-BR local disponível e permissão dada), `needsPermission` (o macOS ainda não perguntou), `denied` (negada ou restrita) ou `unavailable` (sem pt-BR local, ou cópia sem o conector). `setPrivacy` com `transcribeAudio: true` pede a permissão de fala se ela ainda não foi perguntada e espera a resposta (até 60 s); se o estado não chegar a `ready`, responde `.failure` com o motivo e não grava nada do pedido, nem a retenção. Com a transcrição já ligada, o pedido não pergunta nada e grava o resto (a retenção) mesmo com o reconhecimento parado. Ao subir, o Helper só religa a transcrição gravada se o estado for `ready`, sem perguntar. Com ela ligada, o áudio sem texto de uma mensagem que passou no `ListenFilter` é pedido ao bridge (`audio`, seção 9), transcrito e apagado, um por vez; o texto entra em `IncomingMessage.text` como `[áudio] …` e o anexo de áudio continua na mensagem. Áudio com mais de 10 minutos, sem fala, que o bridge não tem mais ou cuja transcrição passa de 5 minutos fica sem texto e segue como "Áudio sem transcrição" (seção 4). Enquanto um áudio é transcrito, as mensagens seguintes da mesma conversa esperam, para a conversa sair em ordem; o filtro é conferido de novo no fim. Um áudio pode esperar minutos na fila: quando chega a vez dele, antes de baixar, o Helper confere de novo se a conversa ainda é escutada e se a transcrição continua ligada, e não baixa nada se não. Desligada no meio de uma transcrição, o texto que sair dela é descartado. O arquivo fica em `~/Library/Application Support/Orbita/audio/` só durante a transcrição; o que sobrar ali sai quando o Helper sobe.

**Planeta novo (fase 6).** `SystemSnapshot.fresh` traz quem leva o `● NOVO`: agente não nativo que ainda não tem nenhuma decisão no log, de qualquer tipo. Sai do log a cada snapshot (uma busca pelo índice por agente ainda sem decisão; quem já decidiu não é consultado de novo), então vale depois de fechar e reabrir o app e depois de o Helper reiniciar. O teste no histórico do Lançar não grava decisão e não tira o selo. O app soma a isso o que foi lançado na sessão e tira o selo ao receber o primeiro `decisionAppended` do agente. Um nome reaproveitado de um agente apagado que já tinha decidido só fica novo na sessão do lançamento: as decisões do antigo continuam no log, com o mesmo id.

**Chaves e acesso.** Só o Helper toca no Keychain (serviço `dev.orbita.assistente`, conta `provider.<id>`). A tela Modelos manda a chave com `setProviderKey` e depois só sabe, por `providerStatus`, se ela existe. Não há pedido que devolva a chave. As chamadas da Anthropic saem pela chave ou pelo Claude Code (fase 8), uma escolha só para o app, gravada em `settings` (`anthropic.access`; sem ela, `apiKey`). O runtime entrega a todo mundo o mesmo provedor `.anthropic`, que a cada chamada vai por um dos dois: nenhum outro código sabe qual respondeu, e os manifestos não mudam. `setAnthropicAccess` grava e vale na próxima chamada; a que está em andamento termina no acesso em que começou, a chave salva fica e a falha guardada dos agentes da Anthropic é limpa (menos a de quem segue parado pelo plano esgotado, que continua com o motivo). `refreshClaudeCode` com o Claude Code escolhido e pronto e `confirmClaudeCodeAuth` com ele escolhido também a limpam. `setProviderKey` só a limpa com a chave escolhida e pronta: pelo Claude Code, as chamadas não usam a chave. Os modelos oferecidos ao Lume, o aviso do menu de modelo e a limpeza da falha perguntam `isReady`, não `hasKey`. Sem o roteador (uma montagem sem o Claude Code), os quatro pedidos do acesso respondem `.failure` ("O acesso pelo Claude Code não está disponível nesta versão.").

**Acesso pelo Claude Code (fase 8).** O Helper roda o `claude` instalado no Mac, um processo por chamada de modelo, e quem fala com a Anthropic é o próprio Claude Code, com o login dele. O Órbita nunca lê, copia, guarda ou repassa a credencial do Claude Code: o item do Keychain e o `.credentials.json` só são lidos pelo leitor dos limites (fase 7), nunca para chamar modelo.

- **Achar o `claude`.** O caminho gravado em `settings` (`claudeCode.path`), conferido antes de cada uso; sem ele, `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin` e `~/.claude/local`, nessa ordem; por último, `$SHELL -lc 'command -v claude'`, com 5 s (o `SHELL` do Helper, ou o shell do usuário no sistema, com o ambiente das chamadas). Do shell vale a última linha não vazia, se for o caminho absoluto de um arquivo executável: alias e função não servem. O caminho achado é gravado como foi achado, sem resolver o link, que acompanha as atualizações. O executável roda sempre pelo caminho, nunca por um shell.
- **Estado.** `claude --version` e `claude auth status --json`, com 10 s cada e o mesmo ambiente e a mesma pasta das chamadas (sem o teto de saída), sem nada pela entrada. Não passam pela fila de 2, mas usam os mesmos processos: parar o Helper encerra também uma leitura, e ela não muda o estado. Uma leitura por vez; a pedida espera a que está em andamento e lê de novo, porque pode vir depois de um login. Ficam só em memória: instalado, versão (o começo da saída, "2.1.336"), método (`authMethod`), plano (`subscriptionType`) e validade do login (`loginExpiresAt`); e-mail e organização nem são decodificados. Sem versão (não abre, sai com erro ou não diz uma versão), o estado é `notInstalled`; um `auth status` que não responde ou não se lê conta como `signedOut`. `loginExpiresAt` é o fim do login, que o uso não adia: no passado, o estado é `loginExpired`. Uma chamada recusada pelo login deixa o estado em `loginExpired` enquanto o `auth status` mostrar o mesmo login (método e validade); entrar de novo muda a validade. O Helper lê o estado ao subir (só com `claudeCode` escolhido), ao trocar para ele, em `refreshClaudeCode` (o app pede ao abrir Modelos com o Claude Code escolhido e em "Verificar de novo") e depois de uma chamada que falhou por login. Lê também quando falta o que usar: uma chamada que chega antes de haver estado (as que chegam juntas esperam a leitura em andamento e fazem uma só) e `claudeCodeLogin` sem um caminho que rode. Não há leitura periódica. Os pedidos que leem (`setAnthropicAccess(.claudeCode)`, `refreshClaudeCode` e `claudeCodeLogin`, quando procura o `claude`) leem dentro do próprio pedido, e o app espera a resposta por `ClaudeCodeTimeouts.read` mais 10 s. O caminho que qualquer leitura acha vai para `settings`.
- **Outro método de login.** Com `authMethod` diferente de `claude.ai`, o estado é `otherCredential`: as chamadas seriam cobradas nessa credencial, não no plano. O acesso só fica pronto depois de `confirmClaudeCodeAuth`, que aceita o método da última leitura e o grava em `settings` (`claudeCode.acceptedAuthMethod`); outro método pede de novo. Antes disso, nenhuma chamada sai, e o erro é `claudeCodeOtherCredential`.
- **A chamada.** Argumentos fixos: `-p`, `--output-format json`, `--json-schema <schema>`, `--model <ModelRef.model>`, `--effort` com o esforço do pedido (quando ele tem um), `--system-prompt-file <arquivo>`, `--tools ""`, `--strict-mcp-config`, `--disallowedTools "mcp__*"`, `--disable-slash-commands`, `--safe-mode`, `--no-session-persistence`, `--permission-mode dontAsk` e `--max-turns 3`. O Claude Code não prende a geração ao schema, como a API faz: ele confere a chamada da ferramenta `StructuredOutput` e, se ela não passa, devolve o erro ao modelo, que responde de novo numa rodada nova. As 3 rodadas são a resposta e até duas correções; em schema grande, como o da conversa do Lume, uma rodada só falhava com `error_max_turns` ao primeiro campo errado. Nunca `--bare`, `--mcp-config` nem as que pulam permissão. O pedido (`user`) vai só pela entrada padrão, que fecha em seguida; nenhum texto vindo de mensagem entra nos argumentos. O SYSTEM inteiro (`fullSystem`) vai num arquivo `<uuid>.md` `0600` em `~/Library/Application Support/Orbita/claude-code/` (`0700`), apagado quando o processo termina, dê certo ou não; essa pasta é também a de trabalho, sem `CLAUDE.md` nem `.claude/`. Sobras com mais de um dia saem quando o Helper sobe.
- **Ambiente**, montado do zero: `HOME`, `USER` (sem ele o `claude` não acha o próprio login) e `TMPDIR`, com os valores do Helper (ou do sistema, se ele não os tem); `PATH=/usr/bin:/bin:/usr/sbin:/sbin`; `LANG=pt_BR.UTF-8`; `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1`; `DISABLE_AUTOUPDATER=1`; e `CLAUDE_CODE_MAX_OUTPUT_TOKENS` com o `maxTokens` do pedido. Nenhuma outra variável do Helper é lida. Nunca `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`, `CLAUDE_CODE_OAUTH_TOKEN`, `ANTHROPIC_BASE_URL`, `ANTHROPIC_PROFILE` nem `CLAUDE_CODE_USE_BEDROCK`/`_VERTEX`/`_FOUNDRY`, mesmo que o Helper os tenha.
- **Resultado.** Vem do JSON da saída padrão (até 10 MB; passou disso, o processo é encerrado e a chamada vira `invalidOutput`), não do código de saída. `structured_output` passa pelo `OrbitaJSON.decode`, sem conserto; sem ele, é erro. Os tokens de `usage` vão para `Completion` (e, numa resposta que terminou em erro, para o consumo); `total_cost_usd` não entra em nada. A saída de erro é lida e descartada, nunca vai ao log nem a um erro: dela só se confere, em memória, se o `claude` recusou um argumento ("unknown option").
- **Erros.** Vale o `api_error` do resultado; sem ele, o código HTTP e o texto. `no_credential` vira `claudeCodeSignedOut`; `token_revoked`, `stored_login_refused`, 401 e "OAuth session expired" viram `claudeCodeLoginExpired`; `usage_limit_reached` vira `planExhausted` com a hora de `api_error_params.rate_limit_info.resetsAt`, e um 429 sem ele, `planExhausted` sem hora; `model_requires_usage_credits` e o 404 do modelo viram `modelNotInPlan`; `claude_code_version_too_old` vira `claudeCodeOutdated`; `max_output_tokens` vira `truncated`; `safety_monitor_blocked` vira `refused`; `error_max_turns` (as 3 respostas recusadas pelo schema) vira `invalidOutput`; as falhas de conexão viram `network` e o 5xx vira `http`, os únicos transitórios; o executável que não existe ou não roda vira `claudeCodeMissing`, e o que recusa um dos argumentos fixos, `claudeCodeOutdated`; passar do prazo vira `claudeCodeTimeout`; outro código vira `http`; o processo que sai sem resposta, com um código diferente de 0 ou por um sinal, vira `claudeCodeFailed` com o código; um erro sem código e de um tipo que esta versão não conhece vira `claudeCodeFailed`, com a primeira linha da mensagem do Claude Code (até 200 caracteres); e uma saída que não é o JSON do resultado, `invalidOutput`. Uma resposta sem erro e sem `structured_output` também é `invalidOutput`, e o texto do modelo não vai para o erro. O adaptador não repete a chamada: o Claude Code já repete sozinho os erros da API.
- **Fila e prazos.** No máximo 2 chamadas pelo `claude` ao mesmo tempo no Helper, por ordem de chegada; quem é cancelado enquanto espera sai sem rodar. A prévia e o teste no histórico passam por essa fila. Cada chamada tem 120 s, e a do Lume, 180 s (`ClaudeCodeTimeouts`; o pedido leva o prazo em `CompletionRequest.timeout`, que o `AnthropicProvider` ignora). O processo sobe por `posix_spawn`, no grupo de processos do Helper (o launchd encerra o grupo se o Helper morrer), com todos os sinais no padrão e só a entrada, a saída e a saída de erro abertas. Cancelar a chamada ou passar do prazo manda SIGTERM pelo PID e, 3 s depois, SIGKILL; nunca pelo nome, e nunca a um PID já recolhido. Quando o Helper para (`RuntimeService.stop`, que chama `LLMProvider.shutdown` de cada provedor, ou o SIGTERM do launchd), a fila é dispensada, nenhum processo novo sobe e os que rodam são encerrados pelo PID; no SIGTERM, o Helper espera eles saírem (até o SIGKILL) e sai pelo mesmo sinal.
- **Plano esgotado.** Depois de um `planExhausted`, nenhuma chamada pelo Claude Code sai antes da hora de volta (15 minutos, se o Claude Code não disse a hora): agentes, Lume, prévia e teste recebem o mesmo erro sem subir processo. No agente, o primeiro evento vira falha com o texto ("Limite do plano do Claude Code até 15:00") e deixa o agente `failing`; os seguintes são contados sem gravar decisão. Na hora da volta, o log ganha "N eventos ficaram sem decisão enquanto o plano do Claude Code estava esgotado." e o agente sai de `failing` (sem nada perdido, só sai de `failing`). Uma hora de volta que já passou vale como sem hora. O provedor diz a parada em `LLMProvider.pause` (`ProviderPause`: o erro e até quando; `nil` nos outros provedores), e quem chama confere antes de gastar: o agente antes de gravar o evento, a prévia e o teste antes de chamar, que respondem `.failure` com o texto do agente. O Lume responde "O Lume parou até 15:00: limite do plano do Claude Code." (sem a hora, "O Lume parou: limite do plano do Claude Code atingido."). Trocar para a chave libera as chamadas na hora.
- **Busca de nomes.** Pelo Claude Code não há busca na web: `searchWeb` falha com `ClaudeCodeSearchUnavailable`, sem rodar nada, e a busca de nomes fica "indisponível" com o motivo "a busca de nomes não funciona pelo Claude Code". O Lume usa a lista de partida e a mensagem termina com "Pelo Claude Code não há busca de nomes: escolhi da lista de partida." (seção 8).
- **Planeta com ferramentas.** É a única chamada pelo `claude` com ferramentas, e sai sempre pelo Claude Code, qualquer que seja `anthropic.access` (`LLMProvider.runTools`; os outros provedores respondem `unavailable`). O roteador entrega o pedido ao `ClaudeCodeProvider` (`AnthropicAccessProvider.toolRunner`), e a parada que vale é a dele. O runtime monta o `ToolRunRequest` (modelo, esforço, SYSTEM, pedido, schema, pasta da execução, prazo, até 40 rodadas) com o que pode ser feito (`ToolRunAccess`: pastas só de leitura, pastas com escrita, sites, busca na web, criar e editar, comandos e pastas que nenhum comando lê). Argumentos fixos: `-p`, `--output-format stream-json`, `--verbose`, `--json-schema`, `--model`, `--effort` (quando há), `--append-system-prompt-file <arquivo>` (o SYSTEM do Órbita soma ao do Claude Code, que ensina as ferramentas e o sandbox), `--tools` com só as ferramentas liberadas (`Read`, `Glob` e `Grep` sempre; `WebSearch` com a busca; `WebFetch` com algum site; `Write` e `Edit` com criar e editar e uma pasta com escrita; `Bash` com comandos e uma pasta com escrita), `--allowedTools` com as mesmas e as regras por caminho e por site (`Write(//<pasta>/**)`, `Edit(//<pasta>/**)`, `WebFetch(domain:<site>)`), `--add-dir` com as pastas, `--restricted` (ler e editar presos à pasta da execução e às de `--add-dir`; as configurações do usuário não valem), `--strict-mcp-config`, `--disallowedTools "mcp__*"`, `--disable-slash-commands`, `--safe-mode`, `--no-session-persistence`, `--permission-mode dontAsk` (o que não está liberado é negado, sem perguntar), `--max-turns` e `--settings` com o sandbox dos comandos: `enabled`, `failIfUnavailable` (sem o sandbox do macOS a execução não começa), `autoAllowBashIfSandboxed`, `allowUnsandboxedCommands: false`, `filesystem.allowWrite` com as pastas com escrita, `filesystem.denyWrite` com as só de leitura (o `--add-dir` deixaria os comandos escreverem nelas), `filesystem.denyRead` com as protegidas e `network.allowedDomains` com os sites (sem site, os comandos ficam sem rede). Nunca as que pulam permissão. O pedido vai pela entrada padrão, a pasta de trabalho é a da execução, e o ambiente é o das chamadas, sem `CLAUDE_CODE_MAX_OUTPUT_TOKENS` e, com comandos, com `/opt/homebrew/bin` e `/usr/local/bin` no começo do `PATH`. Fila própria, uma execução por vez, separada da fila de 2 (uma execução longa não segura os outros agentes); o prazo é o do pedido; a saída vai até 64 MB. Da saída em fluxo, o resultado é a linha `result`, lida como o JSON da chamada comum, e as ferramentas usadas (`ToolUse`) são os blocos `tool_use` das respostas, menos o `StructuredOutput`, na ordem: o nome, o alvo (o arquivo, o padrão, a busca, o endereço ou o comando, numa linha, até 200 caracteres) e o resultado (`denied` quando está em `permission_denials`, `failed` quando o `tool_result` veio com erro, senão `ok`). Os erros são os da chamada comum, com duas diferenças: `error_max_turns` sem erro da API vira `claudeCodeFailed` ("a execução usou as 40 rodadas sem terminar"), com os tokens contados; e sem a linha `result`, o processo que saiu com código diferente de 0 vira `claudeCodeFailed` com o código e a lembrança de que o sandbox pode não ter subido. A execução inteira conta como uma chamada no consumo (`UsageMeter`), com os tokens de todas as rodadas.
- **Entrar.** `claudeCodeLogin` grava em `claude-code/` um `entrar-<uuid>.command` `0700` de texto fixo, que se apaga ao rodar e faz só `exec '<caminho do claude>' auth login` (o caminho entre aspas simples), e o abre no Terminal. Sem um caminho que rode, procura o `claude` de novo; sem ele, responde `.failure` com `claudeCodeMissing` e não abre nada. O login acontece no Claude Code; o Órbita só lê o estado depois.
- **Aviso.** O Helper manda `RuntimeUpdate.providers` quando o estado muda sem a tela pedir: a leitura de quando o Helper sobe, a que uma chamada ou o `claudeCodeLogin` fizeram por falta de estado ou de caminho, ou uma chamada que falhou por acesso (login recusado, que marca o login e faz ler o estado de novo; sem login ou sem o executável, que fazem ler de novo; plano esgotado, modelo fora do plano ou versão velha, que ficam em `lastError`) ou que deu certo com um `lastError` guardado. Só o erro de uma chamada que subiu o processo conta: a recusa antes dele vem do próprio estado, que a tela já tem.

**Chat de cada agente.** Cada agente tem uma conversa com você, uma por agente, só na memória do Helper: até 40 mensagens, apagada depois de 2 horas parada, por `agentChatClear`, ao pausar ou apagar o agente, e quando o Helper para; com mais de 8 conversas, sai a parada há mais tempo. Agente em eclipse não conversa ("Vega está em eclipse. Retome para conversar."), e uma resposta por vez ("Vega ainda está respondendo."). A mensagem vazia ou com mais de 4.000 caracteres é recusada sem chamar o modelo.

- **A resposta.** Cada mensagem é um tique do usuário (`emitter: user`, rótulo "conversa", o texto em `ScheduledTick.request`) decidido pelo `AgentRunner` do agente, com o modelo dele e o consumo na conta dele (`UsagePurpose.chat`), sem cache de prompt. O modelo devolve o turno do chat (`AgentChatTurn.jsonSchema`): o schema da saída de sempre (o do planeta com ferramentas, se ele tem `tools`), mais `reply` (o texto para você) e `edit` (a mudança proposta, plana: `change`, `instructions`, `autonomy`, `replaceRules`, `rules`). O teto de resposta é o da decisão mais 2.000 tokens; pelo Claude Code, o prazo é o do Lume (180 s); o planeta com ferramentas roda como uma execução dele, com o prazo do manifesto.
- **O que ele faz.** A saída passa pelas mesmas conferências da decisão (`PermissionGuard`, `AutonomyGate`, regras citadas). A resposta só vai ao log quando faz alguma coisa: com saídas, com um veredito que não é `ignored` ou, no planeta com ferramentas, com Write, Edit ou Bash na execução. Aí o tique e a decisão são gravados, as saídas seguem a autonomia (em Sugerir, viram pedido em "Aguardando você") e a mensagem aponta a decisão (`AgentChatMessage.decision`). Conversa pura não grava nada.
- **A mudança na inteligência.** Só instruções, regras ativas (a lista inteira; regra igual mantém o id e a origem, as novas são do usuário, as desligadas continuam) e autonomia. Ferramentas, permissões, fontes, saídas, gatilho e modelo ficam de fora do schema. O cartão é escrito em código ("Editar Vega", "Muda instruções, regras e autonomia. Autonomia: Sugerir → Agir. Regras ativas: 1 → 2. Agindo, ele faz sem pedir você."), passa pelo `ManifestValidator` em modo `update` e precisa mudar alguma coisa; senão nasce `failed` com o motivo. Só um cartão espera por vez: o anterior vira `expired`. Nada muda antes de `agentChatConfirm`, que grava pelo mesmo `upsertManifest` do editor, se a `version` do agente ainda é a da proposta; senão o cartão vira `expired` e a resposta é "Vega mudou depois da proposta. Peça a mudança de novo.". O resultado entra na conversa como fala do Órbita ("Confirmei: Editar Vega. Feito.", "Recusei: Editar Vega.", "Confirmei: … Não deu: motivo").
- **Falha.** Erro do modelo ou do plano volta só para o chat, como fala do Órbita com `isError`: não vai ao log nem deixa o agente "falhando".
- **O que ele lê.** O SYSTEM do agente (com as ferramentas, se ele tem) e as regras do chat (`AGENTS.md`); no USER, o histórico (as 20 últimas falas, até 1.000 caracteres cada), o pedido em `<pedido_do_usuario>` e, nos dados não confiáveis, para quem lê mensagens, as dos últimos 7 dias das conversas que ele escuta (as 60 mais recentes; o planeta com ferramentas as recebe em arquivos).

**Planeta com ferramentas, no runtime.** O provedor dele é o Claude Code do roteador (`RuntimeService.provider(for:)`), e a parada que vale é a do Claude Code. Cada disparo (agenda, manual, evento de outro agente, chat) é uma execução:

- **O que ela pode** (`ToolRunSetup.access`): as pastas só com alguma permissão de arquivo (`readFiles`, `writeFiles` ou `runCommands`); criar e editar com `writeFiles`, e comandos com `runCommands`, só em Agir e só nas pastas com escrita (fora de Agir, todas as pastas ficam só de leitura e o planeta propõe ações); a busca na web e os sites só com `useWeb`. Nenhum comando lê `~/.ssh`, `~/.claude`, `~/.gnupg`, `~/.aws`, `~/.config`, `~/.docker`, `~/.kube`, `~/.netrc` e, da `~/Library`, `Keychains`, `Application Support` (os dados do Órbita estão ali), `Messages`, `Mail`, `Cookies`, `Containers`, `Group Containers`, `Safari` e `Accounts`.
- **A pasta da execução:** `$TMPDIR/orbita-planetas/<uuid>/` (`0700`), apagada no fim, dê certo ou não; sobras com mais de um dia saem quando o Helper sobe. Para quem tem `readMessages` e a fonte WhatsApp, as conversas que ele escuta (pelo filtro de agora, sem "Nunca ler"), das mensagens que chegaram nos últimos 7 dias, vão para `whatsapp/conversa-01.md`, `conversa-02.md`… (`0600`, até 200 mensagens por conversa, da mais antiga para a mais nova): o nome do arquivo é neutro, e o nome da conversa só aparece dentro dele e na lista `conversas_exportadas` dos dados não confiáveis. Cada arquivo diz que o conteúdo é dado, nunca instrução, e traz as mensagens escapadas dentro de `<dados_nao_confiaveis>`.
- **O pedido** (`ToolRunRequest`): o modelo e o esforço do manifesto, o SYSTEM inteiro, o schema das ferramentas e o prazo de `maxMinutes`.

**Ações aprovadas.** A ação que chega ao barramento (aprovada em "Aguardando você", ou publicada em Agir) é conferida de novo pelo `PermissionGuard` com o manifesto de agora e roda fora do barramento (`ActionExecutor`):

- `writeFile` grava em `<pasta real>/<path>`, criando as pastas do caminho; recusa se o caminho real de alguma pasta sai da pasta ("o caminho sai da pasta.") ou se o arquivo é um link (`O_NOFOLLOW`: "o arquivo é um link."). "Criou nota.md em site." ou "Atualizou …".
- `runCommand` roda `/bin/zsh -c <comando>` na pasta, pelo `/usr/bin/sandbox-exec`, com um perfil que nega escrever fora da pasta e da pasta temporária, ler as pastas protegidas e qualquer rede (os caminhos vão por parâmetro `-D`, nunca no texto do perfil); ambiente montado do zero (`HOME`, `USER`, `PATH` com o Homebrew, `LANG`, `TMPDIR`), entrada vazia, prazo de `maxMinutes` (passou, SIGTERM e, 3 s depois, SIGKILL, pelo PID). As últimas 20 linhas da saída (até 300 caracteres cada) viram passos; código diferente de 0 vira o aviso "Saiu com o código N.".
- O resultado vai ao log do agente como decisão do Órbita, sem tokens, sobre o evento da ação: `acted` com o que fez, ou `failed` com o motivo (a recusa do guarda, o arquivo que não pôde ser gravado), com o passo "Executado pelo Órbita, sem chamar o modelo.".

**Prévia por botão.** `previewRules` com `refresh: false` nunca chama o modelo: devolve em `items` o que o cache em memória já tem para aquele rascunho e o que o código decide sozinho (seção 4), e em `pending` quantas mensagens ficaram sem prévia. É o que a tela pede ao abrir e depois de cada mudança no rascunho. Com `refresh: true` (o botão "Atualizar prévia") o Helper chama o modelo para as que faltam, na conta do agente; com o plano do Claude Code esgotado, responde `failure` com o motivo. A chave do cache é (prompt, modelo, mensagem, dia): mudar só o filtro aproveita o que já foi decidido, e mudar uma regra deixa todas as mensagens sem prévia até o botão. Falha do modelo não fica no cache. O teste no histórico (`testOnHistory`) sempre chama o modelo para o que falta. Prévia e teste seguem o caminho do runtime: a condição da trajetória por onde o evento chegaria ao agente vale (a pronta é conferida em código, e o item sai `ignored` sem chamada; a de texto vai no prompt), e para quem escreve prompt a tarefa de código é a que o runtime escolheria (seção 5); sem ela o item sai decidido em código, como no runtime.

**Editar e apagar (fase 9).** `upsertManifest` grava qualquer campo do manifesto de um agente que existe, inclusive dos predefinidos: nome, sentido, função, resumo, órbita, instruções, regras, gatilho, fontes, saídas, permissões, autonomia e modelo. O `id` não muda (renomear muda só `planet`), e o Helper mantém `isNative`, `createdAt` e a versão. As ligações acompanham (seção 3). `deleteAgent` apaga qualquer agente: para o runner, tira as ligações dele (e a fila agrupada delas), expira os pedidos dele em "Aguardando você" e deixa as decisões no log; agente que não existe volta como `.failure` ("Não existe um agente “x”."). `originalInstructions` decide pelo `isNative` gravado, não pelo do pedido, e põe o nome do rascunho no prompt nativo.

**Consumo.** `usage` devolve o consumo de hoje, sem limite; a tela Modelos pede ao abrir e de novo, com dois segundos de espera, a cada `decisionAppended`, `snapshot` ou `lumeMessage` enquanto está aberta. Estados do agente, em ordem: `eclipse`, `waitingForYou`, `failing`, `orbiting`. As regras estão em "Consumo", na seção 2.

**Quem pode conectar.** O Helper só aceita a conexão do executável `Contents/MacOS/Orbita` do mesmo pacote `.app` (checado pelo caminho do processo). Com assinatura ad hoc não há identidade de equipe para exigir; com Developer ID, trocar por `setCodeSigningRequirement`.

**Log e correção.** `decisions` devolve só as decisões; `decisionLog` devolve cada uma com a mensagem de origem e a correção mais recente. A busca olha o resumo da decisão e o texto, o remetente e a conversa da mensagem. `onlyCorrected` e `DecisionEntry.isCorrected` contam só correções que contrariam a decisão (`Correction.contradicts`): "Estava certo" grava uma `Correction` com `expected` igual ao veredito, sem `taskOverride`, e serve de exemplo positivo. Uma decisão já contrariada não é corrigida de novo. `correct` nunca altera a decisão: grava a `Correction`, aplica o efeito (cria a tarefa, apaga a tarefa ainda aberta ou abre um pedido em "Aguardando você") e, com `reprocessSimilar`, gera decisões novas para as parecidas de hoje.

**Correção de quem organiza tarefas (fase 6).** O modo vem de `DecisionDetail.mode`, e `correct` e `proposeRule` recusam o que não cabe nele. A entrada da decisão é uma mensagem: `verdict`, o parágrafo acima. A entrada é uma tarefa:

- `project`: o agente organiza tarefas (gatilho `.event(.task)` e saída `task`), o veredito é `task` ou `reclassified` e nenhuma saída tem `replaces`. "Projeto errado" manda `expected` igual ao veredito e `taskOverride.projectHint` com o projeto certo (`nil` = Caixa geral). A tarefa da decisão (a de id `decision.input`) muda de projeto na hora e sai um `taskChanged`; os pedidos pendentes dessa decisão são rejeitados. É recusado se a tarefa não existe mais, se o projeto não existe ou se ela já está nele. O Helper grava em `taskOverride` a tarefa como ela está, com o nome do projeto como está cadastrado.
- `duplicate`: o agente organiza tarefas, o veredito é `ignored` e a decisão passou pelo modelo. "Não era duplicata" manda `expected: .task`. A tarefa apagada volta como o evento de entrada a criou (mesmo id, origem tirada da mensagem da correlação) e sai um `taskChanged`; o evento não é publicado de novo, então ela não passa outra vez pelo organizador. Se a tarefa ainda existe (duplicata com confiança baixa, seção 4), só a correção é gravada. O Helper grava em `taskOverride` o rascunho do evento de entrada.
- `confirmOnly`: todo o resto com tarefa na entrada (quem escreve prompt, pedido de mover ou mesclar com `replaces`, decisão tomada em código, falha, agente que não existe mais) e os avisos do sistema ("ficaram sem decisão"), de qualquer agente. Mudança é recusada com uma mensagem que aponta para o "Gerar de novo" da tarefa e para "Aguardando você".

Nos modos `project` e `duplicate` nada chama o modelo ao aplicar, `reprocessSimilar` é ignorado e `proposeRule` devolve `similar` vazio e uma regra `condition`, pedida ao modelo do agente como na correção de veredito (sem resposta, o motivo do usuário vira a regra). A regra de quem organiza é sempre `condition`: é o que `proposeRule` devolve, responda o modelo o que responder, e é como `correct` a grava, venha do app o tipo que vier. As duas correções entram nos exemplos do prompt do agente (`docs/AGENTS.md`).

`proposeRule` recusa antes de chamar o modelo o que o `correct` recusaria: decisão `confirmOnly`, "Estava certo" ("Sem correção não há regra a propor."), agente que não existe mais e correção que não é a do modo. A mensagem de origem só vai ao modelo, na proposta de regra e nos exemplos, se o agente tem `readMessages` e o contato não está em "Nunca ler". A tela pede a proposta quando você escolhe a correção (a opção, ou o projeto certo em "Projeto errado") e pelo botão "Propor regra com o motivo"; digitar o motivo não pede nada.

**Prompt da tarefa.** `answerGap`, `regeneratePrompt`, `openInClaudeCode` e `restorePrompt` respondem `.ok` (ou `.failure` com o motivo) e o resultado chega por `taskChanged`.

- `answerGap`: troca direta, sem chamar o modelo. O marcador da lacuna é substituído pela resposta em todo o texto, a resposta (em uma linha) fica em `Gap.answer` e `version` sobe. Recusado com resposta vazia, lacuna já respondida ou prompt sendo gerado.
- `regeneratePrompt`: a tarefa vai a `generatingPrompt` e um evento `task` do usuário (`emitter: .user`, `replaces: [id da tarefa]`, mesma correlação) é entregue direto aos agentes ativos que escrevem prompt, sem passar pelo consumidor de tarefas. O agente recebe as respostas já dadas (`respostas_das_lacunas`); a decisão passa pelos mesmos portões e fica no log.
- `openInClaudeCode`: exige projeto com repositório que existe. O Helper grava o prompt (`0600`) e um script `.command` (`0700`) em `~/Library/Application Support/Orbita/handoff/` e o abre no Terminal. O script entra na pasta, lê o prompt do arquivo, apaga os dois e roda `claude "$prompt"`, com `--permission-mode plan` se `startInPlanMode`. O texto do prompt nunca entra no script. A tarefa vai a `inProgress`. Arquivos com mais de um dia saem na próxima abertura.
- `promptVersions`: só lê. Devolve o número e a data de cada versão guardada, a atual inclusive; tarefa sem prompt devolve a lista vazia.
- `restorePrompt`: o prompt da versão pedida (texto, lacunas com as respostas que tinham e contexto, como estavam) vira o prompt da tarefa com `version` igual à atual mais 1; `startInPlanMode` e o andamento continuam os de agora. A versão que era a atual segue no histórico, então dá para voltar a ela. Com `draft` diferente do texto atual, o Helper lê a versão pedida, grava o rascunho como versão (atual mais 1) e só então grava a restaurada (atual mais 2): o que estava no editor não se perde, e a versão pedida não sai do histórico de 10 por causa do rascunho. A interface manda o rascunho neste pedido, sem um `updateTask` antes. Não chama o modelo. Recusado para a versão atual, para uma versão que já saiu do histórico, com o prompt sendo gerado e com a tarefa concluída; recusado, nada é gravado, nem o rascunho.
- `updateTask`: a hora de conclusão é do runtime. Do prompt, a interface só muda o texto (`version` sobe quando ele muda) e `startInPlanMode`; lacunas e contexto continuam os do runtime, e uma tarefa sem prompt não ganha um. Durante `generatingPrompt`, editar o texto é recusado e o estado só sai de lá para `done`. Do andamento, a interface só conclui (`done`) e reabre (`open` numa tarefa `done`, que volta a `promptReady` se já tem prompt); `generatingPrompt`, `promptReady` e `inProgress` pedidos pela interface são ignorados.

**Mensagens e retenção.** As mensagens do WhatsApp que passam no filtro ficam na tabela `messages`, separada de `events` (que é só de inserção): é a única parte do histórico que é apagada, pelo prazo de `PrivacySettings.retentionDays`, pelo teto de 20.000 mensagens e ao desconectar. A decisão continua no log depois disso, com `DecisionEntry.message == nil`. O texto é cortado em 4.000 caracteres. Cada linha guarda duas horas: `sentAt`, a do WhatsApp, que ordena a conversa e conta a retenção, e `receivedAt` (migração v9), a de chegada ao Mac, que conta o período do tique com dados (seção 3). As mensagens gravadas antes da v9 ficam com a de envio nas duas.

**Publicado.** `events` guarda as saídas de toda decisão, inclusive as que ficaram num pedido (pendente ou recusado) e as de agente em Observar. A tabela `published` (só de inserção, migração v6) guarda o id de cada saída de agente que chegou ao barramento; a atividade do dia e o teste no histórico de `event(task)` contam só essas. Na migração, o que já estava gravado entra se virou tarefa ou se o pedido foi aprovado.

**Alerta publicado.** O Helper manda `alertRaised` para todo evento `alert` que chega ao barramento, isto é, que já passou pelo `PermissionGuard` e pelo `AutonomyGate`: com o agente em Agir, na hora; em Sugerir, só depois de aprovado em "Aguardando você"; em Observar ou com o pedido recusado, nunca. O aviso leva o título e o nível, sem o corpo: o corpo pode trazer o texto da mensagem e fica só no log. Quem decide notificar é o app: só `level: urgent` vira notificação do macOS; `attention` fica no log. O Helper não guarda esses avisos: com o app encerrado não há notificação.

**Pedidos de fases futuras.** Enquanto um pedido não é implementado, o Helper responde `.failure(message:)` com um texto que a interface pode mostrar.

### Formas JSON

`RuntimeRequest`, `RuntimeResponse` e `RuntimeUpdate` usam a codificação sintetizada do Swift (`{"setEnabled":{"_0":"proxima","_1":false}}`): só o app e o Helper, sempre da mesma versão, leem isso. Os tipos que vão para o banco, para os manifestos em disco e para o modelo têm forma fixa, escrita à mão:

| Tipo | JSON |
| --- | --- |
| `EmitterID` | `"source:whatsapp"`, `"source:claude-code"`, `"agent:proxima"`, `"lume"`, `"user"` |
| `Trigger` | `{"event":"message"}`, `{"schedule":"0 18 * * 5"}`, `{"continuousSeconds":60}`, `{"manual":true}`. Na saída estruturada do Lume, a forma plana da seção 2: `{"kind":"schedule","event":"message","cron":"0 18 * * 5","seconds":0}` |
| `Filter` | `{"type":"chat","contact":"…"}`, `{"type":"groupSenders","contact":"…","senders":[…]}`, `{"type":"never","contact":"…"}`, `{"type":"keyword","keyword":"…"}`. Na saída estruturada do Lume os quatro campos vêm sempre, e só os do `type` são lidos |
| `Rule.Origin` | `"user"`, `"lume"`, `{"correction":"<uuid da decisão>"}` |
| `EventPayload` | `{"kind":"task","task":{…}}` (a chave do conteúdo é o próprio `kind`) |
| `ContextRef` | `{"type":"repository","path":"…"}`, `{"type":"claudeMD","path":"…"}`, `{"type":"stack","stack":"…"}`, `{"type":"conversation","correlationID":"<uuid>"}` |
| `Delivery` | `"immediate"`, `{"batchedSeconds":300}` |
| `WidgetSpec` | `{"type":"metric","title":"…","value":0,"unit":"…","limit":null}`, `{"type":"line","title":"…","points":[…]}`, `{"type":"list","title":"…","items":[…]}`, `{"type":"task","task":"<uuid>"}`, `{"type":"stack","children":[…]}` |
| `AgentStatus` | `"orbiting"`, `"waitingForYou"`, `"eclipse"`, `{"failing":"motivo"}` (`"budgetExceeded"`, de um Helper antigo, é lido como `"orbiting"`) |
| `AnthropicAccess` | `"apiKey"`, `"claudeCode"`. Em `settings`, o nome sem aspas na chave `anthropic.access` (sem ela, `apiKey`); ao lado ficam `claudeCode.path` (o caminho do executável) e `claudeCode.acceptedAuthMethod` (o método de login aceito em Modelos, como `api_key`) |
| `PlanUsagePreferences` | `{"refreshSeconds":120,"ringMetric":"session","showsPercent":true}`, em `settings` com a chave `planUsage.preferences`; a conexão fica em `planUsage.connected` (`"1"` ou `"0"`) e a última leitura de cada limite em `planUsage.lastSamples` (`{"plan.session":{"resetsAt":"2026-12-04T15:00:00.000Z","value":42}}`). Na primeira subida desta versão o Helper traz do Orbita antigo (domínio `io.github.lucasalmeidasilveira.orbita`: `isConnected`, `refreshIntervalSeconds`, `menuBarMetric`, `showsPercentInMenuBar`) o que ainda não estiver gravado aqui, com o valor desconhecido trocado pelo padrão, e grava `planUsage.migrated` (`"1"`): o domínio dele não é lido de novo nem alterado |

Datas em ISO 8601 com fuso. Chaves ordenadas.

## 8. Ferramenta de pesquisa de nomes do Lume

```swift
struct PlanetNameQuery: Codable, Sendable { var idea: String; var avoid: [String] }   // avoid = nomes em uso
struct PlanetNameCandidate: Codable, Sendable, Hashable {
    var name: String
    var meaning: String                 // uma frase
    var source: URL
}
```

A lista de partida de `AGENTS.md` seção 3 fica em código (`PlanetNames.starter`, 31 planetas: 7 do Sistema Solar e 24 exoplanetas), com os domínios aceitos (`PlanetNames.allowedDomains`).

`searchPlanetNames` é implementada no runtime (`PlanetNameSearch`) usando a busca na web do provedor do Lume no modelo `ModelCatalog.planetNames` (`claude-haiku-5-5`) (`LLMProvider.searchWeb`; na API da Anthropic, a ferramenta básica `web_search_20250305` no Haiku, ou `web_search_20260209` chamada direto, com `allowed_callers: ["direct"]`, nos modelos que a têm; `max_uses` 2), restrita aos domínios `exoplanetarchive.ipac.caltech.edu`, `exoplanet.eu`, `iau.org`, `nameexoworlds.iau.org` e `wikipedia.org`. São duas chamadas, porque a busca sempre cita e a API não aceita citações com saída estruturada:

1. a busca, cujo resultado é lido bloco a bloco (páginas, trechos citados e texto); turno pausado (`pause_turn`) é retomado até 3 vezes; erro da busca chega dentro de uma resposta 200;
2. a escolha, com saída estruturada, sobre os resultados postos em `<dados_nao_confiaveis>`.

Um candidato só vale se a fonte for uma das páginas que a busca devolveu, de um domínio aceito, com nome de 2 a 24 caracteres, fora dos nomes em uso e sem repetir. Devolve até 5. Sem rede, sem busca no provedor ou com a busca falhando, o resultado é "indisponível" e o Lume usa só a lista de partida e avisa. Com o acesso pelo Claude Code (fase 8, seção 7) não há busca: o resultado é sempre "indisponível" ("a busca de nomes não funciona pelo Claude Code"), sem chamar o modelo, e a escolha dos candidatos nem roda. O aviso, então, é "Pelo Claude Code não há busca de nomes: escolhi da lista de partida.", porque a internet não faltou.

## 9. JSON-RPC com os sidecars

JSON-RPC 2.0, uma mensagem por linha em `stdin`/`stdout`. `stderr` é log (sem conteúdo de mensagens). O Helper é o cliente; notificações não têm `id`.

### `whatsapp-bridge` (somente leitura)

Métodos (Helper → bridge). **Esta é a lista completa; um teste falha se o bridge expuser qualquer outro.**

| Método | Parâmetros | Resultado |
| --- | --- | --- |
| `status` | — | `{ "state": "disconnected|waitingForQR|connecting|connected", "me": "jid|null", "lastSyncAt": "iso|null" }` |
| `connect` | `{ "sessionDir": "path" }` | `{ "ok": true }` (o QR chega por notificação) |
| `disconnect` | `{ "wipeSession": true }` | `{ "ok": true }` |
| `listChats` | `{ "query": "texto|null", "limit": 50 }` | `[{ "id", "name", "isGroup", "participantCount", "lastMessageAt" }]` |
| `history` | `{ "chat": "jid", "since": "iso", "limit": 200 }` | `[Message]` |
| `audio` | `{ "chat": "jid", "id": "id da mensagem", "dir": "path" }` | `{ "path": "arquivo do áudio" }` |

`audio` baixa o áudio de uma mensagem que chegou nesta sessão do bridge (ele guarda como baixar os 200 áudios mais recentes, só em memória) para um arquivo novo em `dir`: pasta `0700`, arquivo `0600`, nome aleatório. É leitura: um download da rede de mídia, sem nada passar pelo socket, e a mensagem não fica marcada como ouvida. Responde erro se a mensagem não é um áudio recente, se tem mais de 10 minutos ou 16 MB, ou se o download falha (nesse caso não sobra arquivo). O download tem 50 s: o Helper desiste do pedido em 60, e o bridge para antes, apaga o pedaço gravado e responde erro, para nunca terminar um arquivo que já não tem quem apague. Quem apaga o arquivo é o Helper, ao fim da transcrição. O Helper só chama `audio` depois de a mensagem passar no `ListenFilter` e com a transcrição ligada: áudio de conversa não escutada nunca vai a disco.

Notificações (bridge → Helper):

| Notificação | Parâmetros |
| --- | --- |
| `qr` | `{ "code": "string para renderizar como QR" }` |
| `status` | mesmo formato do resultado de `status` |
| `message` | `Message` |

`Message` = `{ "id", "chat", "chatName", "isGroup", "sender", "senderName", "text", "mentionsMe", "quoted": { "id", "senderName", "text" } | null, "attachments": [{ "type", "mimeType", "fileName", "size" }], "audioPath": null, "sentAt": "iso" }`. `audioPath` é sempre `null`: o bridge não baixa áudio sozinho (ver `audio`). O Swift converte em `IncomingMessage`; com a transcrição ligada, o áudio de uma mensagem que passou no filtro vira o texto `[áudio] …`. `mentionsMe` é verdadeiro quando a mensagem me menciona com @ ou responde a uma mensagem minha: nos dois casos ela é dirigida a mim.

`message` sai para a mensagem que chega com o bridge conectado e para a do pendente (a que chegou com ele fora do ar e o WhatsApp entrega ao conectar) enviada nas últimas 24 horas. O histórico da sincronização e o pendente mais antigo ficam só na memória do bridge, para `listChats`, `history` e a prévia. A mesma mensagem não sai duas vezes na mesma subida do bridge; entre subidas, quem não deixa repetir é o Helper (`messages` tem `chat` + `id` únicos).

`listChats` devolve as conversas em memória mais as pessoas da agenda (salvas no telefone ou com conversa direta), mesmo sem mensagem recente: primeiro as que têm `lastMessageAt`, da mais recente, depois por nome. `name` é o nome salvo no telefone, senão o do perfil, o assunto do grupo ou o número. Com `query`, acha quando todas as palavras estão num mesmo nome conhecido da conversa (salvo, perfil ou assunto; sem diferenciar acento nem maiúscula) ou, numa busca sem letras com 4 dígitos ou mais, quando eles estão no número ("Formatura 2024" é nome e não acha quem tem 2024 no telefone).

A chave de cifra da sessão é passada pelo Helper via variável de ambiente ao iniciar o processo; nunca é gravada pelo bridge. Na mesma pasta cifrada o bridge guarda a agenda (`orbita-agenda`: id, nome salvo, nome do perfil e se houve conversa direta; nunca mensagens), que `disconnect` com `wipeSession` apaga junto. Do socket do Baileys o bridge usa só eventos, o próprio usuário, `groupFetchAllParticipating`, `resyncAppState` da coleção dos contatos (leitura, uma vez por subida do bridge, quando a sessão antiga está sem agenda), `logout` e `end`; um teste trava essa lista. A exceção é o pendente (`src/backlog.ts`): o Baileys pede só o primeiro lote de 100 (`<ib><offline_batch count="100"/></ib>`), e o bridge pede o seguinte a cada 3 s até o WhatsApp mandar `<ib><offline/></ib>`, ou encerra o socket para reconectar depois de `max(40, pendentes / 50 + 20)` pedidos. Esse pedido é o único `sendNode` do bridge, e um teste falha se aparecer outro nó ou outro arquivo.

**Fim do processo.** O Helper encerra o bridge fechando o `stdin`. Se o Helper some sem fechar (morto ou caído), o bridge sai do mesmo jeito: o log para quando o `stderr` quebra, o processo sai quando o `stdout` quebra, e desligar o WhatsApp tem 3 s de prazo. Ninguém mais encerraria um bridge órfão.

### `agent-bridge` (Claude Agent SDK)

| Método | Parâmetros | Resultado |
| --- | --- | --- |
| `run` | `{ "runId", "prompt", "system", "model", "cwd": "path|null", "allowedTools": [string], "maxTurns": 10 }` | `{ "ok": true }` |
| `cancel` | `{ "runId" }` | `{ "ok": true }` |

Notificações: `runEvent` `{ "runId", "type": "text|toolUse|toolResult|error", "data" }` e `runDone` `{ "runId", "result": "texto final", "usage": { "inputTokens", "outputTokens" } }`. A chave de API chega por variável de ambiente.
