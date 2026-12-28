# Contratos

Fonte da verdade para nomes, campos e protocolos. Se algo aqui conflitar com `ARCHITECTURE.md`, vale este arquivo. Mudou um contrato? Atualize este arquivo no mesmo commit.

Os tipos de domínio ficam em `OrbitaCore` (`Sources/OrbitaCore/Company/`), são `Codable`, `Sendable` e `Hashable`. Datas em JSON: ISO 8601 com fuso. Enums simples codificam como string em `camelCase`.

## 1. Identificadores e referências

```swift
struct AgentID: RawRepresentable, Hashable, Codable, Sendable { let rawValue: String }   // "io", "proxima-b"
typealias ContactID = String   // JID do WhatsApp: "5511999999999@s.whatsapp.net" (pessoa) ou "...@g.us" (grupo)
```

- `AgentID(planet:)` deriva o id do nome: minúsculas, sem acento, o que não é letra nem número vira hífen ("Próxima B" → `proxima-b`). É único na equipe. `AgentID.lume` (`"lume"`) é a conta do Lume no consumo.
- Conversas, demandas e propostas têm `id: UUID`.
- **Referências curtas**, só para o modelo: `c3` (a conversa de `number` 3), `d12` (a demanda de `number` 12), `m4` (a quarta mensagem do WhatsApp mostrada naquele turno) e `ap7` (o aprendizado de `number` 7). O código troca pelo id e recusa a que não é do turno.

```swift
enum Author: Hashable, Sendable {      // JSON: "user", "lume", "agent:<id>", "system"
    case user
    case lume
    case agent(AgentID)
    case system                         // aviso escrito em código pelo Órbita
}
```

## 2. Agente e manual

```swift
enum Skill: String, Codable, Sendable, CaseIterable {
    case coordinate      // Coordenar
    case readWhatsApp    // Ler WhatsApp
    case web             // Web
    case code            // Código
    case review          // Revisar: confere o código de um colega antes de o PR chegar ao usuário
    case database        // Banco de dados
    case api             // Rotas de API
    case connectors      // Conectores: servidores MCP, como o do Supabase
    case prompts         // Prompts
}

enum PlanetColor: String, Codable, Sendable, CaseIterable { case cyan, violet, green, amber }

struct AgentRepository: Codable, Sendable, Hashable {
    var name: String                    // o nome curto, único na ficha
    var path: String                    // caminho absoluto da raiz de um repositório git
}

struct AgentDatabase: Codable, Sendable, Hashable {
    var name: String                    // o nome curto, único na ficha; é como o agente cita o banco
    var envFile: String                 // caminho absoluto do .env que o usuário apontou
    var host: String                    // o DB_HOST do bloco que vale nesse arquivo
    static let maxDatabases = 4         // por agente
}

struct ListenedChat: Codable, Sendable, Hashable, Identifiable {
    let id: ContactID
    var name: String                    // o nome que a tela mostrava ao escolher
    var isGroup: Bool
    static let maxListened = 30         // por agente
    static let maxNeverRead = 200       // "Nunca ler", da empresa inteira
}

struct Agent: Codable, Sendable, Hashable, Identifiable {
    let id: AgentID
    var planet: String                  // 2 a 24 caracteres
    var role: String                    // até 80
    var context: String                 // até 8.000
    var skills: Set<Skill>
    var packs: [String]                 // os nomes das skills do skills.sh que ele leva, até 4 (Agent.maxPacks)
    var model: ModelRef                 // um do ModelCatalog
    var memory: String                  // até 4.000; o agente reescreve
    var listen: [ListenedChat]          // só com readWhatsApp
    var triageModel: String?            // só com readWhatsApp: o modelo do turno que só traz mensagens novas do WhatsApp; nil é o da ficha
    var repositories: [AgentRepository] // só com code
    var databases: [AgentDatabase]      // só com database; a ficha gravada antes abre com a lista vazia
    var apis: [String]                  // só com api: os nomes das APIs que ele chama, em ordem; a ficha gravada antes abre com a lista vazia
    var connectors: [AgentConnector]    // só com connectors, em ordem de nome; a ficha gravada antes abre com a lista vazia
    var routine: String?                // cron de 5 campos, no fuso do Mac
    var color: PlanetColor
    let createdAt: Date
    var updatedAt: Date
    var version: Int                    // sobe quando o usuário decide (tela ou proposta aprovada)
}

/// O que uma proposta de agente leva. `nil` em modelo, cor, rotina e skills: o padrão (ou o de agora).
/// Escuta, repositórios, bancos, APIs e conectores não vêm em proposta: são da ficha, na tela. A proposta
/// que tira a habilidade tira junto o que dependia dela.
struct AgentDraft: Codable, Sendable, Hashable {
    var planet: String
    var role: String
    var context: String
    var skills: Set<Skill>
    var model: ModelRef?
    var color: PlanetColor?
    var routine: String?
    var packs: [String]?                // nil: as de agora (nenhuma, no agente novo); [] tira todas
}

struct CompanyManual: Codable, Sendable, Hashable {
    var text: String                    // até 8.000
    var updatedAt: Date?
}
```

`packs` não existe nas fichas gravadas antes das skills, nem `apis` nas de antes das Rotas de API, nem `connectors` nas de antes dos Conectores: a ficha sem o campo é lida com a lista vazia (`decodeIfPresent`), sem migração.

### Rotas de API

```swift
enum ApiMethod: String { case get = "GET", post = "POST", put = "PUT", patch = "PATCH", delete = "DELETE" }

/// Uma API que o usuário cadastrou nos Ajustes. Quem a tem na ficha chama qualquer rota dela. A
/// chave não está aqui: fica no Keychain, na conta `api.<nome>` (`keychainAccount`), e só o Helper a lê.
struct ApiService: Codable, Sendable, Hashable, Identifiable {
    var name: String                    // 1 a 32 letras minúsculas, dígitos e traços, começando por letra ou dígito
    var url: String                     // https://, ou http:// só em localhost; sem usuário, senha, ? nem #; sem a / do fim
    var keyHeader: String               // "Authorization"; vazio: a API não pede chave
    var keyPrefix: String               // "Bearer "; até 32 caracteres
    var hasKey: Bool                    // há chave no Keychain
    var notes: String                   // para os agentes, até 4.000; pode ficar vazio; entra em <apis>
    var createdAt: Date
    static let maxServices = 10
    static let maxKey = 4_096
    static let maxNotes = 4_000
}

/// A API como o usuário a escreve. A chave: nil mantém a guardada; "" tira.
struct ApiServiceDraft: Codable, Sendable, Hashable {
    var name: String
    var url: String
    var keyHeader: String
    var keyPrefix: String
    var key: String?                    // até 4.096, sem caractere de controle
    var notes: String
}

struct ApiState: Codable, Sendable, Hashable {
    var services: [ApiService]          // em ordem de nome
}
```

A API gravada pelo primeiro build das Rotas de API tinha a lista de rotas (`routes`) e não tinha notas: ela abre com as rotas nas notas, uma por linha. Do mesmo jeito, a ficha que marcava rotas (`apiRoutes`) abre com as APIs delas em `apis`. Sem migração.

| Regra | Onde |
| --- | --- |
| O caminho da chamada (`ApiPath.isValid`): começa por `/`, até 500 caracteres; cada trecho é texto de URL (letras, dígitos e `-._~!$&'()*+,;=:@%`), sem ser `.` nem `..`; sem trecho vazio, a não ser a barra do fim; sem `?` nem `#` | `Company.runCalls`, antes de cada chamada |
| O endereço montado (o da API, o caminho e a consulta) fica no esquema, no host e na porta da API | `Company.runCalls` |
| Limites de uma chamada (`ApiLimits`): 20 s, corpo até 8.000 caracteres, consulta até 1.000, resposta lida até 1 MB, e até 8.000 caracteres dela no prompt | `Company.runCalls` e `ApiHTTPClient` |

### Skills do skills.sh

```swift
/// Uma skill instalada. Não é uma habilidade (`Skill`): é texto, e não dá ferramenta nem permissão.
struct SkillPack: Codable, Sendable, Hashable, Identifiable {
    var name: String                    // o nome da pasta: é o id, e o que vai em `packs`
    var title: String                   // o nome que o CLI conhece (pode ter espaço e maiúscula)
    var summary: String                 // a `description` do cabeçalho do SKILL.md, até 600
    var source: String                  // dono/repo do GitHub
    var commit: String?                 // o commit instalado, do skills-lock.json
    var audit: SkillAudit?              // nil: o skills.sh não auditou
    var characters: Int                 // o tamanho do texto que os turnos usam
    var isCut: Bool                     // o SKILL.md passa de 16.000 (maxText): fica o começo
    var isInline: Bool                  // até 2.500 (inlineText): vai inteira no SYSTEM; a maior, só a descrição
    var files: [String]                 // os arquivos de apoio, pelo caminho na pasta (até 40)
    var installedAt: Date
    static let maxInstalled = 30
}

struct SkillAudit: Codable, Sendable, Hashable {
    var isFlagged: Bool                 // o skills.sh marcou como arriscada
    var summary: String                 // "Gen: safe · Socket: 0 alerts · Snyk: low"
    var details: String?                // a página no skills.sh
}

/// Uma skill achada na busca.
struct SkillListing: Codable, Sendable, Hashable, Identifiable {
    var source: String                  // dono/repo
    var name: String
    var installs: String                // "244.8K", como o skills.sh conta
    var url: String?
}

struct SkillsState: Codable, Sendable, Hashable {
    var packs: [SkillPack]              // em ordem de nome
    var unavailable: String?            // por que não dá para buscar nem instalar (sem o Node); nil quando dá
}
```

| Regra | Onde |
| --- | --- |
| Origem: só `dono/repo` do GitHub (`SkillPack.isSource`) | `SkillsCLI.install`, antes de rodar o CLI |
| Nome pedido ao CLI: letras, dígitos, espaço, `.`, `_` e `-`, sem começar por traço (`isTitle`) | `SkillsCLI.install` e a leitura da busca |
| Nome guardado: o da pasta, em minúsculas, sem espaço nem barra (`isName`) | `SkillsCLI.install`, depois do CLI |
| O texto guardado é o `SKILL.md` sem o cabeçalho YAML, cortado em 16.000 caracteres (`SkillDocument`) | `SkillsCLI.read` |

### Modelos

```swift
struct ModelRef: Codable, Sendable, Hashable {
    var provider: ProviderID            // sempre .anthropic: o Claude Code
    var model: String                   // "claude-sonnet-5-5"
    var effort: Effort?                 // low, medium, high, xhigh, max
}
```

O esforço é escolhido na ficha (menu Esforço, ao lado de Modelo) e vai ao `claude` como `--effort`, no turno, no Lume e no trabalho de código. `nil` ("Padrão") roda sem `--effort`, e vale o padrão do Claude Code. Só o usuário muda o esforço: trocar o modelo, na ficha ou por proposta, mantém o que estava, e as saídas do modelo não têm campo de esforço.

O catálogo (`ModelCatalog.entries`): Haiku 5.5 (`claude-haiku-5-5`), Sonnet 5.5 (`claude-sonnet-5-5`), Opus 5.5 (`claude-opus-5-5`) e Fable 5.2 (`claude-fable-5-2`). O Lume usa o Fable 5.2 (`ModelCatalog.lume`). Nas saídas do modelo, o agente é escolhido pelo apelido (`haiku`, `sonnet`, `opus`, `fable`), e `""` deixa o padrão.

`ProviderID` ainda tem `openai`, `local` e `agentSDK`, sem provedor por trás: servem aos testes que provam a recusa.

### Conectores

```swift
enum ConnectorAuth: String { case login, key, none }   // com a conta (OAuth), com chave (Bearer), sem login

/// Uma ferramenta, como o servidor a descreve: o nome e os textos são dado não confiável.
struct ConnectorTool: Codable, Sendable, Hashable, Identifiable {
    struct Header { var name: String; var path: [String] }  // o argumento que vai também em Mcp-Param-<nome>
    var name: String                    // A-Z a-z 0-9 _ . / -, até 128; a de outro nome fica de fora
    var summary: String                 // até 400
    var isRead: Bool                    // o servidor diz readOnlyHint; sem a marca, false
    var arguments: String               // um por linha, em texto, até 1.500
    var headers: [Header]
}

/// Um servidor MCP cadastrado nos Ajustes. O login e a chave não estão aqui: ficam no Keychain, na
/// conta `mcp.<nome>` (`keychainAccount`), e só o Helper os lê.
struct Connector: Codable, Sendable, Hashable, Identifiable {
    var name: String                    // as regras de ApiService.name
    var url: String                     // https://, ou http:// só em localhost; sem usuário, senha nem #; a consulta vale
    var auth: ConnectorAuth
    var isConnected: Bool               // o Órbita entrou e leu as ferramentas
    var problem: String?                // por que não, para os Ajustes
    var tools: [ConnectorTool]          // até 200
    var notes: String                   // para os agentes, até 2.000
    var createdAt: Date
    static let maxConnectors = 10
}

/// O conector como o usuário o escreve. A chave só conta com auth == .key; nil mantém a guardada.
struct ConnectorDraft: Codable, Sendable, Hashable { var name, url: String; var auth: ConnectorAuth; var key: String?; var notes: String }

/// Um conector na ficha. false: só as ferramentas com isRead; true: todas.
struct AgentConnector: Codable, Sendable, Hashable { var name: String; var canChange: Bool }

struct ConnectorState: Codable, Sendable, Hashable {
    var connectors: [Connector]         // em ordem de nome
    var waiting: [String]               // os que esperam o usuário no navegador
}
```

Numa órbita que não é a original, as contas do Keychain (`api.<nome>` e `mcp.<nome>`) levam `orbita.<id>.` na frente: a mesma API em duas órbitas são duas chaves.

No Keychain, `mcp.<nome>` guarda um `ConnectorSecret` em JSON: `key(String)` ou `login(ConnectorCredential)` (o token, o de renovação, a hora em que vence, o cadastro do Órbita no servidor e o endereço de renovar). O login vale para o endereço inteiro em que foi feito; a chave, para o servidor (`Connector.server(of:)`). Os limites de cada uso estão em `ConnectorLimits`.

### Regras de validação (`AgentValidator`)

A ficha é conferida no Helper ao criar (proposta aprovada) e ao gravar (tela ou proposta). Cada falha é um `AgentIssue` (`field`, `message`).

| Campo | Regra |
| --- | --- |
| `planet` | 2 a 24 caracteres; o id que sai dele começa com letra; não repete o de outro agente; não é um nome reservado (de quem já fala nas conversas, como o Lume) |
| `role` | Obrigatório, até 80 caracteres |
| `context` | Obrigatório, até 8.000 |
| `memory` | Até 4.000 |
| `model` | Um do catálogo |
| `listen` | Só com `readWhatsApp`; até 30; sem conversa repetida |
| `triageModel` | Só com `readWhatsApp`; um modelo do `ModelCatalog` (o id). Sai da ficha com a habilidade. `Agent.model(for:)` o escolhe quando todas as pendências do turno são `whatsapp` (mensagens novas de uma conversa escutada); `whatsappContext`, que completa uma demanda, e qualquer outra pendência junto mantêm o modelo da ficha. O turno da triagem roda sem `--effort` e fica registrado com o modelo dela (`AgentTurn.model`) |
| `repositories` | Só com `code`; nome obrigatório e único; caminho absoluto. Ao gravar, o Helper confere que cada pasta nova é a raiz de um repositório git |
| `databases` | Só com `database`; até 4; nome obrigatório e único (sem diferenciar maiúscula); caminho absoluto; host escolhido. Ao gravar, o Helper confere que cada banco novo tem a conexão no arquivo (`EnvDatabases.endpoint`) |
| `routine` | Um cron válido (`CronExpression.isValid`) |
| `packs` | Até 4; sem repetir; no Helper, cada uma precisa estar instalada. Os nomes são gravados sem espaço nas pontas e em minúsculas |
| `apis` | Só com `api`; até 10; sem repetir. No Helper, cada API nova precisa estar cadastrada. A API removida sai das fichas |
| `connectors` | Só com `connectors`; até 10; sem repetir. No Helper, cada conector novo precisa estar cadastrado. O removido sai das fichas |

**A conexão de um banco (`EnvDatabases`).** A ficha não guarda usuário nem senha. O `.env` é lido no formato do Laravel: cada `DB_HOST` abre um bloco, e `DB_PORT` (padrão 3306), `DB_DATABASE`, `DB_USERNAME` e `DB_PASSWORD` que vêm depois dele, até o próximo `DB_HOST`, são desse bloco; linha comentada não conta. Vale o bloco cujo `DB_HOST` é o `host` da ficha. O arquivo é lido pelo Helper na hora de cada consulta, e a conexão (`DatabaseEndpoint`, que não é `Codable`) só existe em memória durante ela. Não dá conexão: o arquivo que não abre, o host que saiu do arquivo ou aparece em dois blocos, o bloco sem `DB_DATABASE` ou `DB_USERNAME`, a porta inválida e o `DB_CONNECTION` que não é `mysql` nem `mariadb`. O motivo nunca traz usuário nem senha.

### Aprendizados

```swift
struct Lesson: Codable, Sendable, Hashable, Identifiable {
    var id: UUID
    var number: Int            // dado pelo banco; a referência é "ap<number>"
    var title: String          // o pedido, como ele costuma chegar; numa linha, até 120
    var text: String           // como se resolve; até 1.500
    var author: Author         // quem escreveu por último: .agent(id) ou .user
    var demand: Int?           // o número da demanda em que nasceu
    var createdAt: Date
    var updatedAt: Date
    var uses: Int              // a quantos turnos ele foi com o texto; o gravado antes disso lê 0
    var lastUsedAt: Date?      // o último desses turnos
}

struct LessonDraft: Codable, Sendable, Hashable {   // o que a tela manda; sem id, é novo
    var id: UUID?
    var title: String
    var text: String
}
```

- São da equipe, não de um agente: até 3.000 (`Lesson.maxLessons`). Não ficam na ficha nem contam na memória. O teto é do que o Helper mantém em memória, não do turno: o bloco do prompt tem o mesmo tamanho máximo com 10 ou com 3.000.
- **Quem grava.** Um agente, em `TurnOutput.lessons`, ou o usuário, na tela Aprendizados (`saveLesson`). Só o usuário apaga.
- **Quais entram num turno (`LessonIndex.matches`).** Só por palavras, em memória, sem chamar o modelo. As palavras são comparadas em minúsculas, sem acento, sem as de ligação, sem número puro e com o plural desfeito. O Helper guarda um `LessonIndex` (cada palavra vira um número, e cada aprendizado guarda os números das suas) e o atualiza quando um aprendizado entra, muda ou sai: a busca de um turno não relê o texto de ninguém.
  - **O peso de uma palavra** é o do BM25 dividido pelo da palavra mais rara: `ln(1 + (N − n + 0,5)/(n + 0,5))`, com `N` aprendizados e `n` que a têm, sobre o mesmo valor com `n = 1`. Vale 1 a que só um aprendizado tem e perto de 0 a que quase todos têm; o que conta é a parte da base que tem a palavra, então a régua é a mesma com 5 e com 3.000.
  - **A nota** soma os pesos das palavras do turno que estão no título e, no máximo 0,5, um quarto dos das que só estão no texto.
  - **Com o texto** (até 3 por turno) entra o que tem ao menos uma palavra do título no turno e nota de 1,3 ou mais, ou duas palavras do título que somam 1 ou mais.
  - **Só pelo título** (até 12) entram os seguintes com nota de 0,5 ou mais. Enquanto a equipe tem até 12 aprendizados, os títulos vão todos, combinem ou não: custa pouco e deixa o agente reconhecer o pedido que veio com outras palavras.
  - **O resto fica de fora**, com a contagem. Quando nada combina, o bloco é uma linha só.
- **Parecido (`LessonIndex.twin`).** Dois títulos são o mesmo pedido quando dividem pelo menos duas palavras e o peso do que dividem é 60% ou mais do peso das palavras dos dois ("Recriar pedido na AllPost como V2" e "Recriar pedidos como V2 na AllPost (volume errado)" são; "Relatório de vendas da semana" e "do mês", não).
- **Uso.** Cada turno que termina soma 1 em `uses` de cada aprendizado que foi com o texto, e grava a hora em `lastUsedAt`. Não muda `updatedAt` nem sai por aviso: a tela lê quando abre.
- **Com o que a busca compara.** O tema, as 6 últimas falas (menos os avisos do Órbita) e a demanda de cada conversa das pendências, as demandas das pendências e as mensagens de `<whatsapp>`.

## 3. Conversas, demandas e propostas

```swift
struct Conversation: Codable, Sendable, Hashable, Identifiable {
    enum Kind { case lume, direct(AgentID), team(topic: String) }   // tema até 80 caracteres
    enum State: String { case open, paused }                         // paused: a trava segurou
    let id: UUID
    var number: Int                     // a referência é "c<number>"
    var kind: Kind
    var state: State
    var participants: [AgentID]         // quem já foi chamado
    var demandID: UUID?                 // a conversa de uma demanda
    var openedBy: Author
    var agentStreak: Int                // falas seguidas de agentes; pausa em 20 (streakLimit)
    let createdAt: Date
    var updatedAt: Date
    var title: String?                  // na direta de assunto: até 60, numa linha; nil até alguém dar
    var isGeneral: Bool                 // a direta Geral do agente; sem a chave no JSON, a direta é a Geral
    var digest: ConversationDigest?     // o resumo do que saiu da janela dos turnos; nil enquanto ela cabe
}

/// O resumo de uma conversa longa, escrito por quem responde quando as mensagens vão sair da janela.
struct ConversationDigest: Codable, Sendable, Hashable {
    var text: String                    // até 2.000 (maxText)
    var covered: Int                    // quantas mensagens, do começo da conversa, ele cobre
    var by: Author                      // um agente ou o Lume
    var updatedAt: Date
}

struct ConversationMessage: Codable, Sendable, Hashable, Identifiable {
    let id: UUID
    let conversationID: UUID
    let author: Author
    let text: String                    // até 8.000
    let mentions: [AgentID]
    let proposalID: UUID?               // a mensagem que carrega o cartão de uma proposta
    let turnID: UUID?
    let isError: Bool                   // aviso de falha
    let createdAt: Date
    let images: [UUID]                  // as imagens anexadas (ImageStore), pelo id; vazio na maioria
    let files: [MessageFile]            // os arquivos .md anexados, com o texto inteiro; vazio na maioria
}

struct MessageFile: Codable, Sendable, Hashable {
    let name: String                    // sem pasta, numa linha, até 120, terminado em .md ou .markdown
    let text: String                    // UTF-8, quebras em \n, sem a marca de ordem de bytes; até 100.000 caracteres
}
```

Há uma conversa `lume` e, por agente, uma `direct` Geral (`isGeneral`, índice único no banco) e quantas `direct` de assunto o usuário abrir. A Geral é a de antes das conversas de assunto, e é para ela que vão os pedidos do Lume (`lumeRequest`), as pendências do WhatsApp e a rotina; `open(.direct)` e o pedido `directConversation` falam dela. A de assunto nasce com a primeira mensagem do usuário (`openDirectConversation`) e ganha o título que o agente dá na primeira resposta (`TurnOutput.titles`); o usuário troca o título quando quiser (`renameConversation`), e o dele vale sobre o do agente. As mensagens são só de inserção.

**A revisão por outro agente (`DemandReview`).**

```swift
struct DemandReview: Codable, Sendable, Hashable {
    enum State: String { case waiting, approved, changes, skipped }
    var reviewer: AgentID
    var state: State
    var rounds: Int                     // quantas vezes o trabalho já foi para a revisão; até 2 (maxRounds)
    var note: String                    // o que o revisor disse, ou por que a revisão não saiu
    var updatedAt: Date
}
```

Quando cada liberação ativa da demanda tem o seu PR, a demanda não vai direto a "pede você" se há quem revise: um agente com `review` que não é o responsável nem tem liberação nela (o primeiro, pela ordem do nome), com o expediente ligado e menos de 2 revisões feitas. O Helper grava `review` como `waiting`, dá ao revisor a pendência `review` e avisa na conversa. Sem quem revise, tudo segue como antes.

| O que acontece | Como fica |
| --- | --- |
| O revisor aprova (`reviews`, `approved`) | `approved`; aviso "✓ Revisão de …"; a demanda passa a "pede você" |
| O revisor pede mudanças (`changes`) | `changes`; a fala dele vai para a conversa da demanda chamando quem tem liberação nela (ou o responsável) |
| Quem fez sobe commits depois do pedido de mudança | Volta para a revisão (`waiting`, `rounds` + 1); na terceira vez, aviso e "pede você" |
| Quem fez responde sem subir nada | Aviso, e "pede você": a decisão é do usuário |
| O PR não pôde ser lido, o turno do revisor falhou ou terminou sem veredito, o revisor perdeu a habilidade ou saiu da equipe | `skipped`, com o motivo num aviso; "pede você" |

Toda saída termina em "pede você". O revisor só escreve o veredito: não muda a demanda, não aprova nada no GitHub e não faz merge, que segue só no clique do usuário (`mergePullRequest`).

**O resumo (`digest`).** Um turno leva as últimas 30 mensagens de cada conversa (40 na do Lume). Quando há 10 ou mais (`Company.digestStep`) fora dessa janela que o resumo ainda não cobre, o turno as mostra também (até 30, `digestBatch`: as mais próximas da janela), acima de uma linha que pede o resumo novo, e quem responde o escreve (`TurnOutput.digests`, ou `ReceptionTurn.digest`). O Helper grava com `covered` igual a quantas mensagens ficaram fora da janela naquela leitura (`ConversationStore.setDigest`, na mesma transação da leitura, e só se cobre mais do que o de agora). Nos turnos seguintes, a conversa abre com ele, em `<resumo_do_que_veio_antes>`. A conversa gravada antes do resumo não tem a chave e abre sem ele; limpar a conversa (a Geral, ou a do Lume) apaga o resumo com as mensagens.

Imagem só entra numa mensagem por dois caminhos: o usuário anexa (até 4 por mensagem; o texto pode ir vazio) e o Lume passa as do pedido dele no `askAgent` (seção 4). Agente nenhum anexa imagem. A mensagem gravada antes das imagens não tem a chave `images` no JSON e abre com a lista vazia.

Arquivo `.md` entra pelos mesmos dois caminhos: o usuário anexa (até 4 por mensagem, além das imagens; o texto pode ir vazio) e o Lume passa os do pedido dele no `askAgent`. O texto fica na própria mensagem, no JSON de `conversation_messages`: não há arquivo em disco nem faxina, e ele sai com a mensagem. `MessageFile.read` é quem confere: a extensão (`.md` ou `.markdown`), o tamanho (até 1 MB lido, até 100.000 caracteres), texto em UTF-8 sem byte nulo e não vazio. A tela confere ao anexar e o Helper confere de novo (`checked`) antes de gravar. A mensagem gravada antes dos arquivos não tem a chave `files` e abre com a lista vazia.

```swift
struct Demand: Codable, Sendable, Hashable, Identifiable {
    enum Priority: String, CaseIterable { case urgent, high, normal, low }
    enum State: String, CaseIterable {
        case new            // sem responsável
        case queued         // na fila
        case inProgress
        case needsYou       // pede você
        case done
        case discarded
    }
    let id: UUID
    var number: Int                     // a referência é "d<number>"
    var title: String                   // até 120
    var details: String                 // até 4.000
    let origin: Author                  // quem criou
    var priority: Priority
    var assignee: AgentID?
    var state: State
    let conversationID: UUID            // uma conversa por demanda: a que nasce com ela, ou a de equipe que ela adota
    var pullRequests: [PullRequestRef]  // um por repositório liberado; a gravada antes, com `pullRequest`, abre com ele na lista
    var quote: DemandQuote?             // o pedido do WhatsApp de onde ela veio
    var review: DemandReview?           // a revisão do código por outro agente; nil enquanto não houve
    let createdAt: Date
    var updatedAt: Date
}

struct DemandDraft: Codable, Sendable, Hashable {   // a Nova demanda da tela
    var title: String
    var details: String
    var priority: Demand.Priority
    var assignee: AgentID?
}

struct DemandChange: Codable, Sendable, Hashable {
    enum Assignment { case keep, none, agent(AgentID) }
    var title: String?
    var details: String?
    var priority: Demand.Priority?
    var assignee: Assignment
    var state: Demand.State?
}

struct DemandQuote: Codable, Sendable, Hashable {
    var messageID: String
    var chat: ContactID
    var chatName: String
    var isGroup: Bool
    var senderName: String
    var text: String                    // até 1.000
    var sentAt: Date
    var fromUser: Bool                  // a mensagem é do próprio usuário; a gravada antes do campo lê false
}
```

```swift
struct Proposal: Codable, Sendable, Hashable, Identifiable {
    enum Kind {
        case createAgent(AgentDraft)
        case editAgent(AgentID, AgentDraft)                       // só o Lume
        case editManual(String)                                   // só o Lume
        case editContext(AgentID, before: String, after: String)  // agente com Prompts
        case decision(String)                                     // até 1.000 caracteres
        case code(CodeChange)                                     // o responsável da demanda, com Código: um cartão só, uma parte por repositório
    }
    enum State: String {
        case pending
        case approved
        case rejected
        case expired        // outra proposta com o mesmo alvo, ou o alvo mudou por outro caminho
        case failed         // "não deu": nasceu sem poder valer, ou o Aprovar falhou; o motivo em `note`
        case commented      // o comentário em `note`
    }
    let id: UUID
    let conversationID: UUID
    let demandID: UUID?
    let author: Author
    let kind: Kind
    let title: String
    let detail: String
    var state: State
    var note: String?
    let baseVersion: Int?               // a versão da ficha (ou do manual) quando foi proposta
    let createdAt: Date
    var resolvedAt: Date?
    var recommendation: String?         // por que quem propôs recomenda aprovar, em uma linha (até 300); nil, não recomenda
    var isAutomatic: Bool               // quem respondeu foi o Órbita, com a aprovação das recomendadas ligada
    var fromOutside: Bool               // saiu de um turno com mensagens do WhatsApp: o texto dela não vai ao celular; sem o campo, false
}

enum ProposalAnswer: Codable, Sendable, Hashable { case approve, reject, comment(String) }
```

### Código

```swift
/// A alteração de código de uma demanda: todas as partes valem juntas (um Aprovar, um Recusar).
struct CodeChange: Codable, Sendable, Hashable {
    static let maxParts = 6
    var parts: [CodePart]               // pelo menos uma; um repositório aparece numa parte só
}

struct CodePart: Codable, Sendable, Hashable {
    var agent: AgentID                  // quem altera: Código e o repositório na ficha dele
    var repository: String              // o nome na ficha desse agente
    var summary: String                 // até 600
    var plan: String                    // até 4.000
    var testing: String                 // até 1.000
    var sites: [String]                 // até 8, reduzidos ao domínio ("api.exemplo.com"); os registros de pacotes
                                        // (PackageRegistries.hosts) já são liberados e não precisam entrar
    var type: ChangeType                // abre o nome da branch; a parte gravada sem ele abre como .feat
}
/// O tipo de uma alteração: lista fechada, o modelo escolhe um.
enum ChangeType: String, Codable, Sendable, CaseIterable { case feat, fix, refactor, perf, docs, test, chore }
// A proposta gravada antes das partes ({repository, summary, …} direto) abre com uma parte só, de quem propôs.

/// A liberação: o que o Aprovar de uma proposta de código dá. Uma por repositório da demanda, com
/// o agente da parte; termina quando a demanda fecha ou o agente sai da equipe (não com a troca de responsável).
struct CodeGrant: Codable, Sendable, Hashable, Identifiable {
    let id: UUID
    let demandID: UUID
    let agentID: AgentID
    let repository: String
    let repositoryPath: String
    let folder: String                  // a pasta de trabalho: "<repo>-<planeta>-<demanda>", um clone
    let branch: String                  // "<tipo>/<descrição>" ("fix/corrige-o-login"); nas de antes, "orbita/<planeta>/<demanda>"
    let baseBranch: String              // a branch padrão do origin
    let sites: [String]
    let createdAt: Date
    var endedAt: Date?                  // vazia: ativa
}

struct PullRequestRef: Codable, Sendable, Hashable {
    enum State: String { case open, merged, closed }
    var url: String
    var number: Int?
    var state: State
    var branch: String
    var repository: String              // o da liberação; vazio no PR gravado antes (casa pela branch)
    var checkedAt: Date                 // a última leitura com `gh pr view`
    var deploy: Deploy?                 // só depois do merge pelo Órbita; o PR gravado antes abre sem ele

    /// O que roda no GitHub no commit do merge: os workflows do Actions, os checks de outros apps e
    /// os status do commit (a Vercel). O Helper só lê: não dispara, não refaz e não cancela deploy.
    struct Deploy: Codable, Sendable, Hashable {
        enum State: String { case waiting, running, passed, failed, cancelled, nothing, stopped }
        // waiting: nada apareceu ainda · nothing: nada rodou em 3 min · stopped: passou de 1 h ou o GitHub não respondeu
        struct Run: Codable, Sendable, Hashable {
            enum Kind: String { case workflow, check, status }
            enum State: String { case queued, running, passed, failed, cancelled, skipped }
            var name: String            // o workflow, o app ou o contexto ("Deploy", "Vercel"); `label`: "Deploy (Actions)"
            var kind: Kind
            var state: State
            var url: String?            // só https
        }
        var commit: String              // o commit do merge na base
        var startedAt: Date             // a hora do merge
        var state: State
        var runs: [Run]
        var finishedAt: Date?           // a leitura em que tudo apareceu terminado (ou a hora em que o Órbita parou)
        var problem: String?            // por que parou, em `stopped`
        // summary: "Deploy (Actions) falhou; Vercel passou" · link: o que falhou, senão o que roda
    }
}
```

**O nome da branch.** `CodeGrant.branch(type:title:fallback:)` monta `<tipo>/<descrição>`: o tipo da parte e o título da demanda em minúsculas, sem acento, só com letras, números e hífen, até `maxBranchDescription` (48) caracteres, cortado numa palavra inteira; sem nada no título, a referência da demanda (`feat/d12`). O Helper cria a branch no Aprovar, sempre nova: com o nome já tomado no repositório ou no `origin`, ela ganha um número no fim (`-2` a `-20`).

Só sobe a branch de uma liberação, nunca a padrão. O nome não diz de quem a branch é: quem diz é a liberação gravada (`code_grants`), que só o Aprovar cria. `CodeGrant.isWorkBranch` confere o formato (`<tipo>/<descrição>` com o tipo da lista, ou `orbita/<planeta>/<demanda>`, das liberações de antes) antes de cada operação do git e do `gh`, e o merge e o apagar da branch pedem ainda que o PR seja de uma liberação da demanda (`PullRequestRef.belongs(to:)`).

**Revisar PR e o merge.** O merge só sai do clique do usuário no painel Revisar PR (`mergePullRequest`); a saída de um turno não tem campo de merge. O painel mostra o PR como o GitHub o leu na hora (`pullRequestReview`):

```swift
enum MergeMethod: String { case merge, squash, rebase }   // "Merge commit", "Squash", "Rebase"

struct PullRequestReview: Codable, Sendable, Hashable {
    struct File { var path: String; var additions, deletions: Int
                  var patch: String                // do primeiro `@@` em diante; vazio: binário, só renomeado ou fora do que coube
                  var isBinary, isCut: Bool }
    struct Checks { var passed, pending: Int; var failed: [String] }   // os nomes dos que falharam
    enum Mergeable: String { case clean, conflicting, unknown }       // unknown: o GitHub ainda calcula
    var demandID: UUID
    var request: PullRequestRef         // com o estado lido agora
    var title: String                   // o do GitHub
    var agent: AgentID?                 // quem abriu, pela liberação da branch
    var baseBranch: String
    var headCommit: String              // o último commit da branch nesta leitura: o merge fica amarrado a ele
    var commits, additions, deletions, changedFiles: Int
    var isDraft: Bool
    var mergeable: Mergeable
    var isBlocked: Bool                 // a proteção da base pede algo que falta (mergeStateStatus BLOCKED ou BEHIND)
    var checks: Checks
    var methods: [MergeMethod]          // os que o repositório aceita
    var preferredMethod: MergeMethod    // o padrão do GitHub para o usuário, se o repositório aceita
    var deletesBranchOnMerge: Bool      // o repositório apaga a branch sozinho
    var files: [File]
    var isDiffCut: Bool                 // o diff passou de `diffLimit` (150.000 bytes; `fileDiffLimit`, 40.000 por arquivo)
    var readAt: Date
    var blocker: String?                // por que o merge não pode sair: não aberto, rascunho, conflito, proteção, nenhum jeito aceito
}

struct PullRequestMerge: Codable, Sendable, Hashable {
    var url: String                     // um dos PRs da demanda
    var method: MergeMethod
    var headCommit: String              // o que o painel mostrou: vai em `--match-head-commit`
    var deletesBranch: Bool             // apagar a branch do PR no GitHub depois
}
```

Checks falhando ou rodando não impedem o merge: o painel avisa e o botão diz "Fazer merge assim mesmo". Cada comando do `gh` tem até 60 s (`PullRequestTimeouts.command`).

## 4. Pendências e turnos

```swift
struct Pending: Codable, Sendable, Hashable, Identifiable {
    enum Reason {
        case directMessage(conversation: UUID, message: UUID)
        case mention(conversation: UUID, message: UUID)
        case userMessage(conversation: UUID, message: UUID)      // o usuário, sem @, numa conversa dele
        case demandAssigned(demand: UUID, conversation: UUID)
        case demandChanged(demand: UUID, conversation: UUID)
        case newDemand(demand: UUID, conversation: UUID)         // para quem tem Coordenar
        case proposalAnswered(proposal: UUID, conversation: UUID, inDirect: Bool)
        case whatsapp(conversation: UUID, chat: ContactID, messages: [String])   // até 60 ids, as do usuário também
        case whatsappContext(demand: UUID, conversation: UUID, message: UUID)    // um turno do WhatsApp escreveu na conversa da demanda aberta dele
        case routine(conversation: UUID, at: Date)
        case review(demand: UUID, conversation: UUID)            // para quem tem Revisar: o código da demanda ficou pronto
        case lumeRequest(conversation: UUID, message: UUID)      // o Lume, pelo usuário; a conversa é a Geral do agente
        case resume(demand: UUID, conversation: UUID)            // a demanda dele está aberta e parada, sem ninguém chamado
    }
    let id: UUID
    let agent: AgentID
    let reason: Reason
    let createdAt: Date
    var turnID: UUID?                   // o turno que consumiu
}
```

`isDirect` (roda com o expediente desligado): `directMessage`, `lumeRequest`, e `proposalAnswered` com `inDirect`.

`resume`: gravada pela ronda do Helper (`Company.resumeIdleDemands`), nunca por um turno. As já consumidas contam as retomadas seguidas da demanda (`PendingStore.resumes(of:)`).

`outlivesClearing`: `whatsapp` e `routine`, que não citam nada da conversa e continuam quando a Geral é limpa.

`lumeRequest`: `message` é a fala do Lume com o pedido, gravada na conversa direta Geral do agente. Quando o turno que a consome termina, o que o agente escreveu nessa conversa é copiado para a conversa com o Lume (ver `ARCHITECTURE.md`, "Lume").

```swift
struct AgentTurn: Codable, Sendable, Hashable, Identifiable {
    enum Outcome { case ok, failed(String) }
    let id: UUID
    let agent: AgentID
    let pendings: [UUID]
    let model: String
    let startedAt: Date
    let endedAt: Date
    let outcome: Outcome
    let rejections: [String]            // o que o Helper recusou da saída, com o motivo
    let usage: UsageTotals
    let demands: [UUID]                 // as demandas de que o turno tratou; sem a chave no JSON, nenhuma
}
```

### Saída de um turno de agente (`TurnOutput`)

O que o modelo devolve, por `--json-schema` (`TurnOutput.jsonSchema`). Tudo plano e sem `null`: todo campo existe sempre, e o que não se usa vem vazio (`""` ou `[]`).

```json
{
  "messages": [{ "conversation": "c3", "text": "…", "mentions": ["Titã"] }],
  "newConversations": [{ "topic": "…", "with": ["Io"], "text": "…" }],
  "demandUpdates": [{ "demand": "d12", "priority": "", "assignee": "", "state": "inProgress", "comment": "…" }],
  "newDemands": [{ "title": "…", "details": "…", "priority": "normal", "assignee": "", "quote": "m2", "conversation": "c1", "with": ["Titã"] }],
  "proposals": [{
    "kind": "code", "conversation": "", "agent": "", "planet": "", "role": "", "context": "", "skills": [],
    "model": "", "text": "", "packs": [], "demand": "d12",
    "parts": [
      { "agent": "", "repository": "api", "type": "fix", "summary": "…", "plan": "…", "testing": "…", "sites": [] },
      { "agent": "Titã", "repository": "site", "type": "docs", "summary": "…", "plan": "…", "testing": "…", "sites": [] }
    ]
  }],
  "queries": [{ "database": "loja", "sql": "SELECT id, nome FROM clientes LIMIT 5" }],
  "calls": [{ "api": "painel", "method": "PATCH", "path": "/api/tasks/42", "query": "", "body": "{\"estado\":\"feito\"}" }],
  "connectorCalls": [{ "connector": "supabase", "tool": "execute_sql", "arguments": "{\"query\":\"select count(*) from pedidos\"}" }],
  "logs": [{ "repository": "api", "run": "49854802805", "job": "" }],
  "pullRequests": [{ "demand": "d12", "repository": "api", "title": "…", "body": "…" }],
  "titles": [{ "conversation": "c5", "title": "Férias de janeiro" }],
  "open": { "skills": [], "files": [], "lessons": [] },
  "digests": [{ "conversation": "c3", "text": "…" }],
  "reviews": [{ "demand": "d12", "verdict": "approved", "comment": "…" }],
  "lessons": [{ "ref": "", "title": "…", "text": "…", "demand": "d12" }],
  "memory": { "update": false, "text": "" }
}
```

| Campo | Regras conferidas pelo Helper |
| --- | --- |
| `messages` | `conversation` é uma referência deste turno (em `<conversa>` ou em `<demandas>`). `mentions` são nomes de colegas; na conversa direta, menção é recusada. Conversa pausada recusa a fala |
| `newConversations` | `topic` até 80; `with` tem pelo menos um colega. Não leva demanda: para falar de uma demanda, escreve-se na conversa dela |
| `demandUpdates` | `priority` e `state`: `""` mantém. `assignee`: `""` mantém, `"-"` tira, ou o nome. Prioridade, responsável e estado de demanda alheia pedem Coordenar; o responsável muda o estado da própria. `comment` vira fala do agente na conversa da demanda. Num turno com mensagens do WhatsApp, a fala (o `comment` ou um item de `messages`) na conversa de uma demanda aberta com responsável dá a ele a pendência `whatsappContext`, mesmo quando é o próprio agente; quem a fala chamou com `@` fica só com a `mention` |
| `newDemands` | `assignee` (`""` deixa sem) pede Coordenar. `quote` é a referência de uma mensagem do WhatsApp deste turno (a do usuário também, gravada com `fromUser`); a que não é do turno deixa a demanda sem citação, com aviso. `conversation` (`""`: a demanda nasce com a dela) é a referência de uma conversa de equipe deste turno sem demanda, que passa a ser a da demanda, na mesma transação; a que não serve cria a conversa nova, com aviso. `with` são os colegas chamados na conversa da demanda (menos o responsável, que já é avisado), num aviso com menção |
| `proposals` | `recommendation`: por que o agente recomenda aprovar (`""`: não recomenda); com `approvesRecommended`, é o que deixa a proposta valer sem o usuário, menos no turno com mensagens do WhatsApp. `kind`: `decision` (`text`), `editContext` (`agent`, `context`; pede Prompts), `createAgent` (`planet`, `role`, `context`, `skills`, `model`, `packs`; pede Prompts), `editPacks` (`agent` e `packs`, a lista inteira de skills do skills.sh que fica; pede Prompts e vira uma proposta de ficha, `editAgent`) ou `code` (`demand` e `parts`, de 1 a 6, cada uma com `agent`, `repository`, `type`, `summary`, `plan`, `testing`, `sites`; pede Código). `type` é o tipo da alteração (`feat`, `fix`, `refactor`, `perf`, `docs`, `test` ou `chore`) e abre o nome da branch; sem ele, ou com um valor de fora da lista, vale `feat`. Na de código, `"demand": "nova"` aponta a primeira demanda criada neste turno em `newDemands`, e o cartão vai sempre para a conversa da demanda. Só o responsável manda (ou quem a pega sem responsável): o colega manda a parte dele na conversa da demanda. `agent` vazio é quem propõe; cada agente de parte precisa de Código e do repositório na ficha; repositório repetido, ou que já tem liberação na demanda, recusa o cartão inteiro |
| `queries` | Pede Banco de dados. `database` é o nome de um banco da ficha; `sql` é uma instrução de leitura (até 4.000 caracteres), conferida pelo `ReadOnlySQL`. Com alguma consulta, a rodada só consulta: o resto da saída dela é descartado, e o agente é chamado de novo, no mesmo turno, com o resultado em `<consultas>`. Até 5 por rodada e 3 rodadas por turno. Sem a habilidade, sem banco na ficha ou depois da terceira rodada, as consultas são recusadas com aviso |
| `calls` | Pede Rotas de API. `api` é o nome de uma API da ficha; `method` é qualquer um dos cinco; `path` é qualquer caminho que passe no `ApiPath.isValid`; `query` vai depois do `?` (`""`: nada); `body` é JSON (`""`: nada; o GET não leva). Até 5 por rodada. Com alguma chamada, a rodada só chama: o resto da saída não vale, e a resposta vai na rodada seguinte, em `<chamadas>`. As rodadas são as mesmas das consultas (até 3 por turno). No turno com mensagens do WhatsApp, toda chamada volta recusada |
| `connectorCalls` | Pede Conectores. `connector` é o nome de um conector da ficha, `tool` é uma ferramenta dele e `arguments` é um objeto JSON em texto (`""`: nenhum; até 20.000 caracteres). A ferramenta sem `isRead` pede `canChange` na ficha. Até 5 por rodada, nas mesmas rodadas das consultas e das chamadas, e o resto da saída não vale: o resultado vem em `<usos_de_conectores>`. No turno com mensagens do WhatsApp ou de revisão, todo uso volta recusado |
| `logs` | Pede Código com algum repositório achado. `repository` é o nome de um repositório da ficha (`""` vale quando ele tem um só, ou quando `run` é um endereço); `run` é o número de um run, o endereço no github.com de um run, de um job ou de um PR de um repositório da ficha, `PR 12` (ou `#12`), que traz os runs do último commit do PR e lê o que falhou por último, ou `latest`, a lista dos 15 últimos runs; vazio é ignorado. `job` é o nome de um job (ou parte dele; `""`: os que falharam, até 3). Até 3 por rodada, nas mesmas rodadas das consultas, das chamadas e dos conectores, e o resto da saída não vale: o resultado vem em `<logs>`. Só leitura: cada uma vira chamadas `GET` na API do GitHub, pelo `gh` |
| `pullRequests` | Um por repositório (até 6); `demand` vazia é ignorada. Só vale com liberação ativa do agente nesse repositório da demanda; `repository` vazio vale quando ele tem uma só. `title` até 120, `body` até 8.000. A demanda passa a "pede você" quando cada liberação ativa tem o seu PR |
| `titles` | O título de uma conversa direta de assunto do próprio agente, deste turno, que ainda não tem um (`sem_titulo="sim"` em `<conversa>`). Fica numa linha; o que passa de 60 é cortado. Na Geral, em conversa de outro tipo ou de outro agente, é recusado; na que já tem título (o usuário pode ter dado durante o turno), é deixado de lado sem aviso |
| `open` | O que o agente pede para abrir antes de responder. `skills`: os nomes das skills da ficha que vieram só pela descrição e que o turno abre assim (o turno sem ferramentas; com elas, a skill é lida com o `Read`). `files`: as referências dos arquivos `.md` marcados "texto fora deste turno". Com algum item que vale, a rodada só abre: o resto da saída dela é descartado, e o agente é chamado de novo, no mesmo turno, com o texto (`<skills_abertas>` e `<arquivos>`, no USER; o SYSTEM não muda). Uma rodada só por turno, fora da conta das consultas, chamadas e usos de conectores. O que não vale (skill que não é da ficha, que já veio inteira ou que se lê com o `Read`, referência que não é do turno, segundo pedido) é recusado com aviso. `lessons`: as referências de aprendizados que `<aprendizados>` trouxe só pelo título (até 3; a que não existe ou já veio com o texto não conta), que voltam com o texto no bloco, na mesma rodada única |
| `reviews` | O veredito de uma revisão: `verdict` é `approved` ou `changes`; `comment` até 2.000 (o resto é cortado), obrigatório em `changes`. Pede Revisar, e só vale para a demanda que este turno pediu para revisar (`<revisao>`) e que ainda espera por ele. O Helper é quem muda a demanda (ver "A revisão por outro agente"). Até 3 por turno |
| `digests` | O resumo novo de uma conversa longa (`ConversationDigest`), que troca o de antes. Só vale o da conversa em que este turno mostrou as mensagens que saem da janela (a linha "As mensagens acima desta linha não vêm mais a partir do próximo turno"); o de outra fica só em `AgentTurn.rejections`, sem aviso. `text` até 2.000 (o resto é cortado); vazio é ignorado. Se outro turno já resumiu até o mesmo ponto, vale o que chegou primeiro. Até 6 por turno |
| `lessons` | Os aprendizados que o turno grava para a equipe (`Lesson`). `ref` vazio cria: `title` numa linha, até 120, e `text` até 1.500 (o que passa é recusado, não cortado); título igual ao de um que existe (sem contar maiúscula, acento e espaço) é recusado, com a referência dele; o que parece o mesmo pedido de um que existe (`LessonIndex.twin`) só entra se este turno mostrou o texto desse, e senão é recusado com a referência e o pedido de abri-lo; `demand` é a referência de uma demanda deste turno (`""`, ou uma que não é do turno: fica sem). `ref` com a referência de um aprendizado cujo texto este turno mostrou (em `<aprendizados>`, pela busca ou por `open.lessons`) troca o título e o texto dele; a de outro é recusada. Até 2 por turno. Num turno com mensagens do WhatsApp, todos são recusados. Cada um que vale vira uma linha de aviso na conversa da primeira pendência ("Io anotou um aprendizado para a equipe: ap3 · …") e o aviso `lessons` para o app |
| `memory` | `update: true` troca a memória inteira por `text` (até 4.000) |

Tetos por turno: 12 mensagens, 3 conversas novas, 10 demandas novas, 20 mudanças de demanda, 3 propostas, 3 títulos e 2 aprendizados. O que passa, ou não vale, é recusado com o motivo: fica em `AgentTurn.rejections` e num aviso na conversa. Saída que não decodifica é falha do turno.

### Saída do Lume (`ReceptionTurn`)

```json
{
  "reply": "…",
  "digest": "",
  "read": { "kind": "none", "agent": "", "demand": "", "file": "" },
  "actions": [{
    "kind": "createAgent", "agent": "", "planet": "Io", "role": "…", "context": "…", "skills": ["code"],
    "model": "", "manual": "", "routine": "", "packs": [], "demand": "", "title": "", "details": "", "priority": "",
    "state": "", "request": "", "deliver": "", "limits": "", "images": [], "files": [], "recommendation": ""
  }]
}
```

- `read.kind`: `none`, `agent` (a ficha inteira, com contexto e memória), `demand` (a demanda com as últimas mensagens da conversa dela) ou `file` (o texto de um arquivo `.md` da conversa marcado "texto fora deste turno", pela referência em `file`). A ficha e a demanda voltam na rodada seguinte, em `<leituras>`; o arquivo, em `<arquivos>`. Até 3 rodadas por resposta; a última não lê.
- `digest`: `""` quase sempre. Quando a rodada mostrou as mensagens que saem da janela da conversa com o Lume, é o resumo novo dela (até 2.000), gravado antes de a resposta entrar.
- `actions` (até 3): `createAgent`, `editAgent` (`agent` é o nome de agora; leva a ficha inteira), `editManual` (`manual`), `createDemand` (`title`, `details`, `priority`, `agent`), `updateDemand` (`demand`, `priority`, `agent`, `state`) e `askAgent` (`agent` é o nome de quem atende; `request` é o que fazer e para quê, `deliver`, o que devolver, e `limits`, o que fica de fora; `images` são as referências das imagens que vão junto, como `["i1"]`, e `files`, as dos arquivos `.md`, como `["a1"]`).
- `askAgent` tem formato fixo: o Helper junta os três campos no texto que o agente lê (`ReceptionTurn.brief`), cada parte no seu parágrafo: o `request`, "O que devolver: …" e "Limites: …"; a parte vazia não entra, e sem `request` não há pedido. O texto junto tem até 8.000 caracteres.
- `routine`: `""` mantém, `"-"` tira, um cron põe.
- `packs`: os nomes das skills do skills.sh da ficha. No `editAgent` é a lista inteira que fica (`[]` tira todas). A que não está instalada faz a proposta não valer.
- As três primeiras viram `Proposal` de autoria do Lume e só valem com o Aprovar, ou sem ele quando levam `recommendation` e a aprovação das recomendadas está ligada. As de demanda e o `askAgent` valem na hora.
- `askAgent.images`: as referências que o turno do Lume mostrou (`i1`, `i2`…, sem diferenciar maiúscula). O Helper troca cada uma pelo id da imagem e grava a mensagem do Lume na conversa direta Geral do agente com elas. A referência que não é deste turno fica de fora e vira aviso na conversa com o Lume; o pedido sai mesmo assim.
- `askAgent.files`: o mesmo com os arquivos (`a1`, `a2`…), inclusive os que o turno mostrou só pelo nome. A mensagem do Lume leva uma cópia de cada arquivo, com o texto; a referência que não é deste turno vira aviso.
- `askAgent` com agente que não existe, ou sem texto, não sai: a conversa com o Lume ganha um aviso com o motivo. Sem o usuário escrever, até 6 respostas seguidas do Lume podem levar `askAgent`; depois disso os pedidos são descartados, com aviso.

## 5. Consumo

Não há limite de consumo: nenhum agente, nem o Lume, para ou espera por ter gastado tokens. O runtime só mede: toda chamada passa pelo `UsageMeter` (`MeteredProvider`, um `LLMProvider` que chama e anota).

```swift
enum UsagePurpose: String, Codable, Sendable, CaseIterable {
    case lume       // a conversa com o Lume, na conta AgentID.lume
    case chat       // o turno de um agente, na conta dele
}

struct UsageTotals: Codable, Sendable, Hashable {
    var calls: Int
    var inputTokens: Int                // entrada pelo preço cheio
    var cacheReadTokens: Int
    var cacheWriteTokens: Int
    var outputTokens: Int
    var tokens: Int { get }             // a soma dos quatro
}

struct UsageReport: Codable, Sendable, Hashable {     // o consumo de hoje, para os Ajustes
    struct Line { let account: AgentID; let tokens: Int; let calls: Int; let costUSD: Double? }
    struct Reserve { let tokens: Int; let calls: Int; let costUSD: Double? }
    struct DemandLine { let demand: UUID; let number: Int; let title: String; let state: Demand.State
                        let tokens: Int; let calls: Int; let turns: Int }
    struct AgentLine { let account: AgentID; let tokens: Int; let calls: Int; let turns: Int
                       let reviews: Int; let changes: Int }
    let lines: [Line]
    let reserve: Reserve?               // o que saiu pela reserva hoje; nil sem chamada por ela
    let demands: [DemandLine]           // as 12 demandas que mais gastaram (maxDemands), da maior para a menor
    let week: [AgentLine]               // cada agente da equipe, na ordem dela, nos últimos 7 dias (weekDays)
}
```

- **Por agente.** `TurnStore.spending(since:)` soma o `usage` e conta os turnos de cada agente desde 7 dias atrás (`UsageReport.weekDays`). Entram os agentes da equipe, na ordem dela, também o que não teve turno; quem saiu da equipe fica de fora. `reviews` são as demandas cuja revisão (`Demand.review`) é dele, tem veredito (`approved` ou `changes`) e mudou no período; `changes`, as que voltaram a quem fez ao menos uma vez (`changes`, ou `approved` com `rounds` maior que 1, porque a segunda rodada só existe depois de um pedido de mudança). A que ainda espera (`waiting`) e a que não saiu (`skipped`) não contam. É medida: nada lê esse número para segurar um turno. Um relatório sem `week` (de um Helper anterior) abre com a lista vazia.

- **Por demanda.** Cada `AgentTurn` guarda em `demands` as demandas de que tratou: as das pendências e as das conversas delas ou, sem nenhuma, as que o turno criou. `TurnStore.spending` soma o `usage` dos turnos registrados (30 dias) por demanda; o turno de mais de uma divide os tokens por igual entre elas. A conversa com o Lume não tem turno registrado e não entra, e a demanda apagada fica de fora. É medida: nada lê esse número para segurar um turno.

- **Tokens.** Conta o `usage` do resultado do Claude Code, por dia do fuso do Mac, inclusive o de uma resposta que terminou em erro. A falha sem resposta não conta. Um turno com ferramentas conta como uma chamada.
- **Onde fica.** Tabela `usage`: uma linha por conta, dia, finalidade e modelo. Dias com mais de 30 são apagados. Linhas com finalidade que o app não conhece mais são puladas ao ler. O que saiu pela reserva (o provedor marca a chamada em `BilledUsage.markReserve`) também vai para `usage_reserve`, uma linha por dia e modelo, apagada junto.
- **Custo.** Estimativa pelo preço de tabela (`ModelCatalog.Entry.price`, lido em 02/12/2026), do que as chamadas custariam pela API: Haiku 5.5 US$ 0,10 / 0,50; Sonnet 5.5 US$ 2 / 10; Opus 5.5 US$ 4 / 20 (lido em 05/12/2026); Fable 5.2 US$ 8 / 40 por milhão (entrada / saída). Pelo plano, nada disso é cobrado: o que conta é o limite do plano. Pela reserva, é cobrado no crédito do Console, e a estimativa é a mesma.

## 6. XPC entre app e Helper

Serviço Mach `dev.orbita.assistente.helper` (LaunchAgent em `Orbita.app/Contents/Library/LaunchAgents/`). O protocolo Objective-C é mínimo, com as mensagens em JSON:

```swift
@objc protocol OrbitaHelperXPC {
    func send(_ request: Data, reply: @escaping @Sendable (Data) -> Void)   // HelperRequest → HelperResponse
    func subscribe(reply: @escaping @Sendable (Bool) -> Void)               // passa a receber os avisos
}
@objc protocol OrbitaAppXPC {
    func push(_ update: Data)                                               // HelperUpdate
}
```

No app, as telas de uma empresa só conhecem o `CompanyClient`; quem fala com o Helper é o `HelperClient` (`XPCHelperClient` sobre o `XPCTransport`; `DemoHelperClient` na demonstração), e o `HelperFeed` dá a cada órbita o `CompanyClient` dela, sobre uma conexão só. No Helper, o `RuntimeXPCServer` atende qualquer `XPCPort`, e o `OrbitHub` é a porta. O Helper só aceita o executável do app do mesmo pacote.

### Órbitas (`HelperRequest`)

```swift
struct OrbitID                               // "origem" na original; nas outras, um UUID em minúsculas
struct Orbit: Codable, Sendable, Hashable, Identifiable {
    let id: OrbitID
    var name: String                         // até 40, sem repetir (maiúscula e acento não contam)
    var purpose: String                      // até 300; pode ser vazia
    var color: PlanetColor
    var symbol: OrbitSymbol                  // star, work, home, store, code, design, study, health, money, music, travel, lab
    var createdAt: Date
}

enum HelperRequest: Codable, Sendable {
    case orbits
    case createOrbit(OrbitDraft)             // devolve `created`; até 12 órbitas
    case updateOrbit(OrbitID, OrbitDraft)
    case deleteOrbit(OrbitID)                // a original é recusada
    case company(OrbitID, CompanyRequest)    // o pedido de uma empresa
    case phone(PhoneRequest)                 // o celular do usuário: é do Mac, e não de uma órbita
}
enum HelperResponse: Codable, Sendable {
    case orbits(OrbitsState)
    case created(OrbitID, OrbitsState)
    case company(CompanyResponse)
    case phone(PhoneState)
    case failure(message: String)
}
enum HelperUpdate: Codable, Sendable {
    case orbits(OrbitsState)
    case company(OrbitID, CompanyUpdate)
    case phone(PhoneState)                   // o estado do celular mudou
}
struct OrbitsState: Codable, Sendable, Hashable {
    var orbits: [Orbit]                      // a original e depois as outras, por criação
    var problems: [OrbitID: String]          // as que não abriram, com o motivo
    var revision: Int                        // sobe a cada mudança; o app ignora uma lista mais velha que a dele
}
```

- O `OrbitDraft` (nome, descrição, cor e símbolo) é conferido no app e de novo no Helper (`OrbitDraft.problem`). O id nasce no Helper e é o nome da pasta.
- Criar, editar e apagar é um de cada vez: o segundo, com outro em andamento, responde `failure`.
- Os pedidos do Claude Code e dos limites do plano vão sempre à original, de qualquer órbita que venham. `setNeverRead` e `setPrivacy` valem para todas: as outras recebem `neverRead` e `privacy` como aviso.
- Pedido a uma órbita que não existe ou não abriu responde `failure` com o motivo.

### Celular (`PhoneRequest`)

```swift
struct PhoneState: Codable, Sendable, Hashable {
    enum Stage {
        case off                                  // sem bot: nada sai do Mac
        case unpaired                             // com o token do bot, sem celular
        case pairing(code: String, until: Date)   // esperando o código chegar ao bot
        case on                                   // pareado
    }
    var stage: Stage
    var bot: String?                              // "@orbita_bot"; nil sem bot
    var problem: String?                          // por que o canal não funciona agora, em frase
}
enum PhoneRequest: Codable, Sendable, Hashable {
    case status
    case connect(token: String)                   // confere com o Telegram e guarda no Keychain; não pareia
    case pair                                     // gera um código novo
    case disconnect                               // tira o token do Keychain e esquece o celular
}
```

- Todos respondem `HelperResponse.phone` ou `failure` com o motivo. `status` só lê; `connect` fala com o Telegram dentro do pedido (até 20 s). Um de cada vez: o segundo, com outro em andamento, responde `failure`.
- O token só aparece em `connect`, do app para o Helper. Nenhuma resposta nem aviso o traz, e a tela não o lê de volta.
- `PhoneLimits`: o código vale 600 s e cai depois de 5 errados; a mensagem tem até 3.800 caracteres e cada trecho escrito pelo modelo, até 1.500; depois de uma resposta do usuário seguem até 5 falas por até 3.600 s, e na conversa do Lume até 8 por até 1.800 s; o canal lembra das últimas 300 mensagens mandadas.
- O canal não tem pedido próprio para a empresa. O toque e a resposta do celular viram `answerProposal`, `send` e `resumeConversation` da órbita da mensagem, e ele lê com `snapshot`, `proposals` e `conversation`. O texto que não responde a nada abre a conversa do Lume (`lumeConversation`) e o `/agente` a Geral do agente (`directConversation`), na órbita escolhida com `/orbita`, e a fala entra por `send`. Nenhum outro `CompanyRequest` sai dele (um teste lê o código).
- No Keychain, a conta `telegram.bot` guarda o token do bot, uma só para o Mac (sem o `orbita.<id>.` na frente).

### Pedidos (`CompanyRequest`)

| Pedido | Resposta | O que faz |
| --- | --- | --- |
| `snapshot` | `snapshot` | O retrato da empresa |
| `setShift(Bool)` | `snapshot` | Liga ou desliga o expediente |
| `setShiftStart(String?)` | `snapshot` | O horário em que o expediente liga sozinho, como `Routine.cron`; `nil` tira. Falha com um cron que não cabe em `Routine`. Não mexe no expediente de agora: uma hora que já passou hoje só vale na próxima vez |
| `lumeConversation` | `conversation` | A conversa com o Lume, criada na primeira vez |
| `directConversation(AgentID)` | `conversation` | A conversa direta Geral do agente, criada na primeira vez |
| `openDirectConversation(AgentID, text:images:files:)` | `conversation` | Abre uma conversa direta de assunto com a primeira mensagem do usuário (as regras são as de `send`) e acorda o agente nela. Sem mensagem, não há conversa |
| `renameConversation(UUID, title:)` | `conversation` | Troca o título de uma conversa direta, a Geral inclusive: numa linha, até 60; vazio tira (a de assunto volta a esperar o do agente) |
| `deleteConversation(UUID)` | `snapshot` | Exclui uma conversa direta de assunto com as mensagens, as propostas e as pendências que esperavam por ela. A Geral só esvazia, e o WhatsApp e a rotina guardados continuam. Com o agente num turno por ela, falha (espera a resposta). Pedido do Lume que esperava na Geral vira aviso na conversa com ele, e o Lume conclui |
| `conversation(UUID)` | `conversation` | Uma conversa com as últimas 200 mensagens |
| `send(conversation:text:images:files:)` | `conversation` | Uma mensagem do usuário, com até 4 imagens (`[Data]`) e até 4 arquivos `.md` (`[MessageFile]`); sem nenhum dos dois, o texto não pode ir vazio. O Helper reduz cada imagem de novo (`ImageNormalizer`) e confere cada arquivo de novo (`MessageFile.checked`) antes de gravar. A resposta do agente ou do Lume chega depois, por aviso |
| `image(UUID)` | `image` | Os bytes (JPEG) de uma imagem de mensagem, para a tela mostrar |
| `openConversation(topic:text:)` | `conversation` | Abre uma conversa de equipe; o texto precisa chamar alguém com `@` |
| `resumeConversation(UUID)` | `conversation` | Destrava uma conversa pausada ("Continuar") |
| `stopConversation(UUID)` | `conversation` | "Parar": interrompe quem pensa ou escreve na conversa. Na do Lume, a resposta dele e os pedidos dele à equipe que esperam; nas outras, quem está num turno com pendência dela. As pendências dela são consumidas sem `AgentTurn`, a conversa ganha o aviso ("Você parou Io."), e o que o agente tinha para outras conversas roda num turno novo. Sem ninguém respondendo, não muda nada |
| `clearLumeConversation` | `conversation` | Apaga as mensagens da conversa com o Lume e cancela a resposta em andamento |
| `demands` | `demands` | Todas, abertas e fechadas, da mais nova para a mais antiga (até 200) |
| `createDemand(DemandDraft)` | `conversation` | Cria e devolve a conversa da demanda |
| `updateDemand(UUID, DemandChange)` | `snapshot` | Muda a demanda, como usuário |
| `refreshPullRequest(UUID)` | `conversation` | Lê no GitHub como estão os PRs abertos da demanda ("Conferir") |
| `pullRequestReview(demand:url:)` | `pullRequestReview` | Lê no GitHub um PR da demanda para o painel Revisar PR: o PR, o diff e os jeitos de merge. Só lê; o PR aceito ou fechado lá desde a última conferência é gravado como no "Conferir" |
| `mergePullRequest(demand:PullRequestMerge)` | `conversation` | O merge pelo clique no painel, amarrado ao commit que ele mostrou. Falha se o PR não é da demanda, não está aberto, o commit não é um hash ou o GitHub recusa (com o motivo dele). Feito, o PR fica aceito, a conversa ganha o aviso e, sem PR aberto, o responsável acorda. Com o commit do merge lido, o PR ganha o `deploy` (`waiting`) e o Helper passa a lê-lo |
| `proposals` | `proposals` | As últimas 100, respondidas ou não |
| `setApprovesRecommended(Bool)` | `snapshot` | Liga ou desliga a aprovação, sem o usuário, das propostas com `recommendation`. Vale para as que nascem dali em diante: as que já esperam continuam com o usuário |
| `answerProposal(UUID, ProposalAnswer)` | `conversation` | Aprovar, Recusar ou Comentar. O Aprovar executa em código |
| `updateAgent(Agent)` | `snapshot` ou `invalid` | Grava a ficha editada na tela. Criar é só por proposta |
| `deleteAgent(AgentID)` | `snapshot` | Tira o agente: cancela o turno dele, expira as propostas dele e sobre ele, encerra as liberações de código e devolve as demandas ao quadro |
| `manual` / `updateManual(String)` | `manual` | O manual da empresa |
| `usage` | `usage` | O consumo de hoje |
| `claudeCodeStatus` / `refreshClaudeCode` | `claudeCode` | O estado do Claude Code; o segundo lê de novo ("Verificar de novo") |
| `confirmClaudeCodeAuth` | `claudeCode` | Aceita o método de login que não é o do plano ("Usar assim mesmo") |
| `claudeCodeLogin` | `ok` | Abre o Terminal com `claude auth login`; o estado se lê depois |
| `setClaudeCodeReserve(profile: String?)` | `claudeCode` ou `failure` | Liga a reserva no perfil do `ant` (`nil` desliga), grava o nome e lê o estado de novo, com o `auth status` do perfil. Nome com algo além de letras sem acento, dígitos, `_`, `.` e `-`, ou com mais de 64, é recusado |
| `planUsageStatus` / `planUsageConnect` / `planUsageDisconnect` | `planUsage` | Os limites do plano |
| `planUsageRefresh(maxAge:)` | `planUsage` | Lê de novo se a última leitura passou de `maxAge` segundos |
| `setPlanUsagePreferences(PlanUsagePreferences)` | `planUsage` | De quanto em quanto lê, o que o anel segue, a porcentagem na barra |
| `whatsappStatus` / `whatsappConnect` | `whatsapp` | A conexão (o QR chega por aviso) |
| `whatsappDisconnect` | `whatsapp` | Encerra a sessão e apaga as mensagens lidas |
| `listChats(query:)` | `chats` | As conversas do WhatsApp, por nome ou número; sem texto, as mais recentes. Pergunta ao bridge, nunca a um modelo |
| `neverRead` / `setNeverRead([ListenedChat])` | `neverRead` | "Nunca ler". O que já tinha sido lido dessas conversas é apagado |
| `privacy` / `setPrivacy(PrivacySettings)` | `privacy` | O prazo de retenção e a transcrição de áudios |
| `transcription` | `transcription` | Se a transcrição local está pronta |
| `skills` | `skills` | As skills do skills.sh instaladas e se dá para buscar e instalar |
| `searchSkills(query:)` | `skillListings` | Procura no skills.sh pelo CLI (até 20). Não chama modelo |
| `installSkill(source:name:)` | `skills` | Instala a skill `name` do repositório `source` (`dono/repo`) e guarda o texto no banco |
| `updateSkill(String)` | `skills` | Instala de novo, do mesmo repositório, no commit mais novo |
| `removeSkill(String)` | `skills` | Tira do banco, das fichas que a levavam (a versão sobe) e do disco |
| `skillText(String)` | `skillText` | O texto como entra no prompt ("Ver o texto") |
| `apis` | `apis` | As APIs cadastradas |
| `saveApi(ApiServiceDraft)` | `apis` | Cadastra ou muda uma API: a chave vai para o Keychain. Não fala com a API |
| `removeApi(String)` | `apis` | Tira do banco, das fichas que a marcavam (a versão sobe) e a chave do Keychain |
| `connectors` | `connectors` | Os conectores cadastrados e os que esperam o navegador |
| `saveConnector(ConnectorDraft)` | `connectors` | Cadastra ou muda um conector: a chave vai para o Keychain. Se já dá para entrar, lê as ferramentas; a falha fica em `problem`. Um nome que já existe é edição |
| `connectConnector(String)` | `connectorLogin(url:)` | Começa o login com a conta: o app abre o endereço no navegador, e o fim chega no aviso `connectors`. No conector com chave ou sem login, o mesmo que `refreshConnector` |
| `refreshConnector(String)` | `connectors` | Lê as ferramentas de novo |
| `cancelConnectorLogin(String)` | `connectors` | Desiste do login que espera o navegador |
| `removeConnector(String)` | `connectors` | Tira do banco, das fichas que o marcavam (a versão sobe) e o login do Keychain |
| `lessons` | `lessons` | Os aprendizados da equipe, do mais novo para o mais antigo, com o uso de cada um como está agora |
| `saveLesson(LessonDraft)` | `lessons` | Grava um aprendizado escrito pelo usuário: sem `id`, um novo; com `id`, troca o título e o texto e o autor passa a ser o usuário. As regras de tamanho são as de `Lesson`. Não chama o modelo |
| `removeLesson(UUID)` | `lessons` | Apaga o aprendizado |

Qualquer pedido pode responder `failure(message:)`, com texto em pt-BR para a tela.

O app espera pouco por cada resposta. Só alguns pedidos esperam a rede ou o `claude` dentro do próprio pedido, com prazo maior (`XPCHelperClient.patience`): `planUsageRefresh`, `refreshClaudeCode`, `claudeCodeLogin`, os do CLI das skills (`searchSkills` e `removeSkill`, 70 s; `installSkill` e `updateSkill`, 190 s: os prazos do CLI em `SkillsTimeouts`, mais 10 s) e os do painel Revisar PR (`pullRequestReview`, 70 s; `mergePullRequest`, 190 s: três comandos do `gh` em fila, mais 10 s). Criar uma órbita espera 30 s, e apagar, 120 s.

Um pedido de skill por vez: o segundo, enquanto o CLI roda, responde `failure`.

### Respostas e avisos

```swift
enum CompanyResponse: Codable, Sendable {
    case ok
    case failure(message: String)
    case snapshot(CompanySnapshot)
    case conversation(ConversationDetail)
    case invalid([AgentIssue])
    case demands([Demand])
    case proposals([Proposal])
    case manual(CompanyManual)
    case usage(UsageReport)
    case claudeCode(ClaudeCodeStatus?)       // nil enquanto o Helper não leu o estado
    case planUsage(PlanUsageState)
    case whatsapp(WhatsAppStatus)
    case chats([ChatSummary])
    case neverRead([ListenedChat])
    case privacy(PrivacySettings)
    case transcription(TranscriptionStatus)
    case skills(SkillsState)
    case skillListings([SkillListing])
    case skillText(String)
    case image(Data)                         // JPEG, no formato do Órbita
    case apis(ApiState)
    case connectors(ConnectorState)
    case connectorLogin(url: String)         // a página do login, para o app abrir: só https (ou localhost)
    case pullRequestReview(PullRequestReview)
    case lessons([Lesson])                  // do mais novo para o mais antigo
}

/// Helper → app: o que mudou sem o app pedir.
enum CompanyUpdate: Codable, Sendable {
    case snapshot(CompanySnapshot)
    case conversation(ConversationDetail)
    case proposalAdded(Proposal)             // para a notificação
    case conversationPaused(Conversation)    // para a notificação
    case deployFinished(DeployReport)        // o deploy depois do merge terminou ou o Órbita parou: para a notificação
    case claudeCode(ClaudeCodeStatus?)
    case planUsage(PlanUsageState)
    case whatsapp(WhatsAppStatus)
    case neverRead([ListenedChat])           // mudou em outra órbita
    case privacy(PrivacySettings)            // idem
    case skills(SkillsState)                 // instalou, atualizou ou removeu
    case apis(ApiState)                      // cadastrou, mudou ou removeu uma API
    case connectors(ConnectorState)          // mudou um conector, o login terminou ou venceu
    case lessons([Lesson])                   // um agente gravou ou corrigiu, ou o usuário mexeu
}

struct DeployReport: Codable, Sendable, Hashable {
    var demandID: UUID
    var conversationID: UUID
    var demandRef: String                    // "d6"
    var demandTitle: String
    var request: PullRequestRef              // com o deploy como terminou
}
```

As skills, as APIs, os conectores e os aprendizados não vêm no retrato (`CompanySnapshot`): o app pede `skills`, `apis`, `connectors` e `lessons` ao conectar e segue pelos avisos.

```swift
enum AgentActivity: Codable, Sendable, Hashable {
    case idle
    case working            // num turno
    case queued             // com turno para rodar, esperando a vez das execuções com ferramentas
    case holding(Int)       // pendências guardadas, com o expediente desligado
    case failing(String)    // o último turno falhou, com o motivo
}

struct CompanySnapshot: Codable, Sendable, Hashable {
    var agents: [Agent]
    var activity: [AgentID: AgentActivity]
    var shiftIsOn: Bool
    var shiftStart: String?     // Routine.cron em que o expediente liga sozinho; nil, só pela mão do usuário
    var approvesRecommended: Bool   // o Órbita aprova sozinho o que quem propôs recomenda
    var conversations: [ConversationSummary]   // com o começo da última mensagem e o número da demanda dela (`demandNumber`), aberta ou não
    var proposals: [Proposal]                  // as que esperam
    var demands: [Demand]                      // as abertas
    var lumeIsThinking: Bool
    var planPausedUntil: Date?                 // o plano esgotou: a equipe espera até aqui
    var calls: [AgentCall]                     // quem responde ao chamado de quem, agora
}

/// `to` está num turno porque `from` o chamou com `@` nesta conversa: o sinal da tela Céu.
struct AgentCall: Codable, Sendable, Hashable {
    let from: AgentID
    let to: AgentID
    let conversation: UUID
}

// Uma chamada entra em `calls` enquanto quem foi chamado tem trabalhador e a pendência `mention`
// dela ainda espera (ela só é consumida depois de o turno gravar tudo), e só se quem chamou é um
// agente que continua na equipe: o `@` do usuário não é sinal. Com o expediente desligado, ou com
// a conversa pausada, a pendência fica guardada e não conta. As ligações da tela Céu não vêm
// no retrato: o app as tira dos `participants` das conversas de equipe (`CompanySnapshot.relations`).
// O que ocupa um agente também sai do retrato (`CompanySnapshot.work(of:)`): as demandas dele em
// andamento e, depois, as dele na fila, na ordem do quadro. A que está em "pede você" não conta.

struct ConversationDetail: Codable, Sendable, Hashable {
    var conversation: Conversation
    var messages: [ConversationMessage]        // as últimas 200
    var proposals: [Proposal]                  // as da conversa
    var isThinking: Bool
    var working: [AgentID]                     // quem está num turno por causa dela
    var demand: Demand?
}
```

### Tipos do Claude Code, do plano e do WhatsApp

```swift
struct ClaudeCodeStatus: Codable, Sendable, Hashable {
    enum State { case notInstalled, signedOut, loginExpired, otherCredential, connected }
    var state: State
    var version: String?
    var authMethod: String?             // "claude.ai" é o login do plano
    var plan: String?
    var loginExpiresAt: Date?
    var isOtherCredentialAccepted: Bool
    var lastError: String?
    var reserve: ClaudeCodeReserve?     // nil com a reserva desligada
}

struct ClaudeCodeReserve: Codable, Sendable, Hashable {   // a reserva para quando o plano acaba
    var profile: String                 // o perfil do `ant`; "default" por padrão
    var isLoggedIn: Bool?               // o `auth status` com o perfil achou login nele (método que não é claude.ai)
    var inUseUntil: Date?               // as chamadas saem pela reserva até aqui (o fim do bloqueio do plano)
    var planReturnsAt: Date?            // a hora de volta do plano, quando o Claude Code disse
    var refusal: String?                // por que ela parou neste bloqueio (login do perfil, crédito)
}
```

`isReady`: `connected`, ou `otherCredential` aceita. Nenhum tipo leva e-mail, organização nem token. `ProviderError.reserveRefused(String)` é a reserva que não serve agora: o provedor tira a reserva do bloqueio e devolve o erro do plano.

```swift
struct PlanLimit { let id: String; let kind: Kind; let usedPercent: Double; let resetsAt: Date? }
    // Kind: session, weekly, weeklyModel(String), other(String). Severidade: elevada em 70%, crítica em 90%
struct PlanUsage { let limits: [PlanLimit]; let plan: String?; let fetchedAt: Date }
enum PlanUsageError { case credentialsNotFound, credentialsUnreadable, sessionExpired, unauthorized,
                      rateLimited(retryAfter: TimeInterval?), network, server(status: Int), invalidResponse }
enum PlanRingMetric: String { case session, weekly, highest }
struct PlanUsagePreferences { var refreshSeconds: Int; var ringMetric: PlanRingMetric; var showsPercent: Bool }
    // refreshSeconds: 60, 120, 300 ou 900
struct PlanUsageState {
    var isConnected: Bool
    var preferences: PlanUsagePreferences
    var usage: PlanUsage?
    var error: PlanUsageError?
    var isRefreshing: Bool
    var nextReadAt: Date?
}
```

```swift
struct WhatsAppStatus { let state: State; let qrCode: String?; let me: String?; let lastSyncAt: Date? }
    // State: disconnected, waitingForQR, connecting, connected
struct ChatSummary { let id: ContactID; let name: String; let isGroup: Bool; let participantCount: Int?; let lastMessageAt: Date? }
struct PrivacySettings { var retentionDays: Int; var transcribeAudio: Bool }   // 1, 3, 7, 14 ou 30 dias
struct TranscriptionStatus { let state: State; let reason: String? }           // ready, needsPermission, denied, unavailable
struct IncomingMessage {                 // uma mensagem do WhatsApp, como o bridge entrega
    let id: String; let chat: ContactID; let chatName: String; let isGroup: Bool
    let sender: ContactID; let senderName: String; let text: String; let mentionsMe: Bool
    let quoted: QuotedMessage?; let attachments: [AttachmentInfo]; let sentAt: Date
    let images: [UUID]                   // a foto que o Órbita baixou e guardou; vazio em tudo o mais
}
```

### Formas JSON e preferências

`HelperRequest`, `HelperResponse`, `HelperUpdate` e os tipos da empresa dentro deles usam a codificação sintetizada do Swift: só o app e o Helper, sempre da mesma versão, leem isso. O que vai para o banco usa o `OrbitaJSON` (datas em ISO 8601 com fuso, chaves ordenadas); `Author` tem forma fixa, escrita à mão (seção 1).

Chaves em `settings`. As do WhatsApp, da privacidade, do Claude Code e dos limites do plano valem para todas as órbitas e moram só no banco da original:

| Chave | Valor |
| --- | --- |
| `company.manual` | O manual da empresa |
| `company.shift` | O expediente; sem a chave, desligado |
| `company.approvesRecommended` | `1` com a aprovação das recomendadas ligada; sem a chave, desligada |
| `company.shiftStart` | `ShiftStart` em JSON: `cron`, o horário em que o expediente liga sozinho, e `since`, quando ele foi marcado ou ligou o expediente pela última vez (só vale a hora depois de `since`, e só no próprio dia). Vazio ou sem a chave, não liga sozinho |
| `whatsapp.neverRead` | A lista "Nunca ler" (`[ListenedChat]`) |
| `privacy` | `PrivacySettings` |
| `claudeCode.path` | O caminho do executável `claude` |
| `claudeCode.acceptedAuthMethod` | O método de login aceito nos Ajustes, como `api_key` |
| `claudeCode.reserveProfile` | O perfil do `ant` da reserva; vazio, desligada |
| `planUsage.connected` | `"1"` ou `"0"` |
| `planUsage.preferences` | `{"refreshSeconds":120,"ringMetric":"session","showsPercent":true}` |
| `phone.telegram` | O celular, em JSON: `chat` (o chat pareado), `bot` (o nome do bot), `offset` (a próxima novidade a pedir ao Telegram), `orbit` (a órbita do Lume e dos agentes com quem ele fala por iniciativa dele; sem o campo, a original) e `links` (as últimas 300 mensagens mandadas: `message`, `orbit`, `target` e `isOpen`, se os botões ainda valem). Sem o token e sem o texto das mensagens. Vale para todas as órbitas e mora só no banco da original |

## 7. Banco

`~/Library/Application Support/Orbita/orbita.sqlite` (a órbita original) e `orbitas/<id>/orbita.sqlite` (cada uma das outras), `0600`, abertos só pelo Helper e com as mesmas migrações. As migrações `v1` a `v9` são do modelo antigo; as da empresa não seguem o `vN` porque uma branch que não entrou no `main` já usou `v10` em bancos de desenvolvimento.

| Migração | O que faz |
| --- | --- |
| `empresa-1` | `agents`, `conversations`, `conversation_messages`, `proposals`, `pendings`, `turns` |
| `empresa-2` | `demands` |
| `empresa-3` | `code_grants` |
| `empresa-4` | `chat_messages` (as mensagens do WhatsApp das conversas escutadas) |
| `empresa-5` | Apaga as tabelas do modelo antigo: `manifests`, `trajectories`, `tasks`, `approvals`, `events`, `decisions`, `messages`, `projects`, `corrections`, `deliveries`, `published`, `prompt_versions` e, onde existir, `exchanges` (de uma branch que não entrou no `main`). Apaga também as preferências que só ele lia (`anthropic.access`, `lumeBudget`, `planUsage.lastSamples`, `planUsage.migrated`, `seedRevision`, `seeded`) |
| `empresa-6` | `skill_packs` (`name`, `json` com o `SkillPack` e `body`, o texto que os turnos usam) |
| `empresa-7` | `api_services` (`name`, `json` com a `ApiService`, sem a chave) |
| `empresa-8` | `conversations.general`: a direta que já existia vira a Geral, e o índice único passa a valer só para a do Lume e a Geral de cada agente, para caberem as diretas de assunto |
| `empresa-9` | `usage_reserve` (`day`, `model` e os tokens): o que saiu pela reserva, cobrado no crédito do Console |
| `empresa-10` | `lessons` (`id`, `number` único, `updatedAt` e `json` com o `Lesson`): os aprendizados da equipe |
| `empresa-11` | `connectors` (`name`, `json` com o `Connector`, sem o login nem a chave) |
| `empresa-12` | `orbits` (`id`, `createdAt` e `json` com a `Orbit`): usada só no banco da original |
| `empresa-13` | `proposals.automatic`: a proposta que o Órbita respondeu sozinho |

- Cada linha guarda o tipo em `json`. Valem pela coluna, e não pelo JSON: o estado, a hora e a marca de Geral da conversa; o estado, a nota, a resolução da proposta e se foi o Órbita que a respondeu; o turno que consumiu a pendência; o fim da liberação; e `settledAt` de `chat_messages` (vazio: a conversa ainda não parou).
- `conversation_messages` e `turns` são só de inserção: gatilhos recusam `UPDATE`. Apagar só junto com a conversa (o agente saiu, "Nova conversa" com o Lume, a conversa direta excluída ou a Geral limpa) e na limpeza de turnos antigos (30 dias).
- `settings` e `usage` vêm de antes e seguem como estão.
- **Imagens.** Ficam fora do banco, em `images/<id>.jpg` ao lado dele (`0600`, pasta `0700`), já no formato do Órbita (`ImageNormalizer`: JPEG de qualidade 0,85, lado maior até 1.568 px, área até 1,15 MP, sobre branco, sem metadados; o original passa de 40 MB ou 120 MP e nem é aberto). Não há tabela nem migração: quem segura a imagem é a mensagem que cita o id em `images`, no JSON de `conversation_messages` ou de `chat_messages`. A faxina (`ImageStore.sweep`) apaga o arquivo que nenhuma mensagem cita e roda depois de cada limpeza de mensagens (retenção, teto, "Nunca ler", Desconectar, sessão encerrada, "Nova conversa" com o Lume, conversa direta excluída ou limpa, agente apagado). Entre gravar o arquivo e gravar a mensagem, a imagem fica "em trânsito" e a faxina não a toca.
- **A cópia.** Antes da `empresa-5`, um banco em disco que ainda tem `manifests` é copiado uma vez (`VACUUM INTO`) para `orbita-antes-da-empresa.sqlite`, na mesma pasta, `0600`, sem `messages` nem `deliveries` (as mensagens do WhatsApp). Um banco que já nasceu na empresa não ganha cópia.

## 8. JSON-RPC com o `whatsapp-bridge` (somente leitura)

JSON-RPC 2.0, uma mensagem por linha em `stdin`/`stdout`. `stderr` é log (sem conteúdo de mensagens). O Helper é o cliente; notificações não têm `id`.

Métodos (Helper → bridge). **Esta é a lista completa; um teste falha se o bridge expuser qualquer outro.**

| Método | Parâmetros | Resultado |
| --- | --- | --- |
| `status` | — | `{ "state": "disconnected|waitingForQR|connecting|connected", "me": "jid|null", "lastSyncAt": "iso|null" }` |
| `connect` | `{ "sessionDir": "path" }` | `{ "ok": true }` (o QR chega por notificação) |
| `disconnect` | `{ "wipeSession": true }` | `{ "ok": true }` |
| `listChats` | `{ "query": "texto|null", "limit": 50 }` | `[{ "id", "name", "isGroup", "participantCount", "lastMessageAt" }]` |
| `history` | `{ "chat": "jid", "since": "iso", "limit": 200 }` | `[Message]` |
| `audio` | `{ "chat": "jid", "id": "id da mensagem", "dir": "path" }` | `{ "path": "arquivo do áudio" }` |
| `image` | `{ "chat": "jid", "id": "id da mensagem", "dir": "path" }` | `{ "path": "arquivo da imagem" }` |

`audio` baixa o áudio de uma mensagem que chegou nesta sessão do bridge (ele guarda como baixar os 200 áudios mais recentes, só em memória) para um arquivo novo em `dir`: pasta `0700`, arquivo `0600`, nome aleatório. É leitura: um download da rede de mídia, sem nada passar pelo socket, e a mensagem não fica marcada como ouvida. Responde erro se a mensagem não é um áudio recente, se tem mais de 10 minutos ou 16 MB, ou se o download falha (nesse caso não sobra arquivo). O download tem 50 s: o Helper desiste do pedido em 60, e o bridge para antes, apaga o pedaço gravado e responde erro, para nunca terminar um arquivo que já não tem quem apague. Quem apaga o arquivo é o Helper, ao fim da transcrição. O Helper só chama `audio` depois de a mensagem passar no `ListenFilter` e com a transcrição ligada: áudio de conversa não escutada nunca vai a disco.

`image` faz o mesmo com a foto de uma mensagem (`imageMessage`; figurinha, vídeo e documento ficam de fora): o bridge guarda como baixar as 200 imagens mais recentes, só em memória, e grava num arquivo novo em `dir` (`0700`/`0600`, nome aleatório, extensão do tipo). Responde erro se a mensagem não é uma imagem recente, se tem mais de 16 MB ou se o download falha (sem sobrar arquivo), com o mesmo prazo de 50 s. O Helper só chama `image` depois de a mensagem passar no `ListenFilter` (a do próprio usuário passa quando a conversa é escutada); ele apaga o arquivo assim que a reduz e a grava no formato do Órbita (seção 7).

`history` existe no bridge e no `BridgeClient`, mas hoje nada no Helper o chama: o contexto de um turno vem do que já está em `chat_messages`.

Notificações (bridge → Helper):

| Notificação | Parâmetros |
| --- | --- |
| `qr` | `{ "code": "string para renderizar como QR" }` |
| `status` | mesmo formato do resultado de `status` |
| `message` | `Message` |

`Message` = `{ "id", "chat", "chatName", "isGroup", "sender", "senderName", "text", "mentionsMe", "quoted": { "id", "senderName", "text" } | null, "attachments": [{ "type", "mimeType", "fileName", "size" }], "audioPath": null, "sentAt": "iso" }`. `audioPath` é sempre `null`: o bridge não baixa áudio sozinho (ver `audio`). O Swift converte em `IncomingMessage`; com a transcrição ligada, o áudio de uma mensagem que passou no filtro vira o texto `[áudio] …`, e a foto dela é baixada (`image`), reduzida e gravada, e o id entra em `IncomingMessage.images`. `mentionsMe` é verdadeiro quando a mensagem me menciona com @ ou responde a uma mensagem minha: nos dois casos ela é dirigida a mim.

`message` sai para a mensagem que chega com o bridge conectado e para a do pendente (a que chegou com ele fora do ar e o WhatsApp entrega ao conectar) enviada nas últimas 24 horas. O histórico da sincronização e o pendente mais antigo ficam só na memória do bridge, para `listChats` e `history`. A mesma mensagem não sai duas vezes na mesma subida do bridge; entre subidas, quem não deixa repetir é o Helper (o `id` da mensagem é a chave de `chat_messages`).

`listChats` devolve as conversas em memória mais as pessoas da agenda (salvas no telefone ou com conversa direta), mesmo sem mensagem recente: primeiro as que têm `lastMessageAt`, da mais recente, depois por nome. `name` é o nome salvo no telefone, senão o do perfil, o assunto do grupo ou o número. Com `query`, acha quando todas as palavras estão num mesmo nome conhecido da conversa (salvo, perfil ou assunto; sem diferenciar acento nem maiúscula) ou, numa busca sem letras com 4 dígitos ou mais, quando eles estão no número ("Formatura 2024" é nome e não acha quem tem 2024 no telefone).

A chave de cifra da sessão é passada pelo Helper via variável de ambiente ao iniciar o processo; nunca é gravada pelo bridge. Na mesma pasta cifrada o bridge guarda a agenda (`orbita-agenda`: id, nome salvo, nome do perfil e se houve conversa direta; nunca mensagens), que `disconnect` com `wipeSession` apaga junto. Do socket do Baileys o bridge usa só eventos, o próprio usuário, `groupFetchAllParticipating`, `resyncAppState` da coleção dos contatos (leitura, uma vez por subida do bridge, quando a sessão antiga está sem agenda), `logout` e `end`; um teste trava essa lista. A exceção é o pendente (`src/backlog.ts`): o Baileys pede só o primeiro lote de 100 (`<ib><offline_batch count="100"/></ib>`), e o bridge pede o seguinte a cada 3 s até o WhatsApp mandar `<ib><offline/></ib>`, ou encerra o socket para reconectar depois de `max(40, pendentes / 50 + 20)` pedidos. Esse pedido é o único `sendNode` do bridge, e um teste falha se aparecer outro nó ou outro arquivo.

**Fim do processo.** O Helper encerra o bridge fechando o `stdin`. Se o Helper some sem fechar (morto ou caído), o bridge sai do mesmo jeito: o log para quando o `stderr` quebra, o processo sai quando o `stdout` quebra, e desligar o WhatsApp tem 3 s de prazo. Ninguém mais encerraria um bridge órfão.

## 9. O conector `db-query` (somente leitura)

`Sidecars/db-query` é um processo do Node (driver `mysql2`) que vive só durante as consultas de uma rodada: o Helper o sobe, manda um pedido em JSON pela entrada padrão, lê a resposta em JSON na saída e o processo acaba. A conexão vai só pela entrada padrão: nunca por argumento nem por variável de ambiente. O conector não grava em disco, não abre outro processo e não põe a senha em log nem em erro. Só fala MySQL (e MariaDB).

Pedido (Helper → conector). As consultas já passaram pelo `ReadOnlySQL`:

| Campo | Valor |
| --- | --- |
| `host`, `port`, `database`, `user`, `password` | A conexão lida do `.env` |
| `statements` | As consultas, uma instrução cada (1 a 20) |
| `maxRows`, `maxCellChars`, `maxChars` | 200 linhas, 300 caracteres por célula e 12.000 por resultado (`DatabaseQueryLimits`) |
| `statementTimeoutMs`, `connectTimeoutMs` | 30.000 e 10.000 |

Resposta: `{ "results": [...] }`, um item por consulta, na ordem. Cada item é `{ "columns": ["id"], "rows": [["1"], [null]], "truncated": false }` (toda célula em texto, `null` para NULL, binário como `<binário, N bytes>`) ou `{ "error": "o motivo, em uma linha" }`. Pedido fora do formato: o processo sai com o código 2, sem resposta.

Como uma consulta roda. **Um teste falha se o código do conector escrever uma instrução que grave, ligar `multipleStatements` ou abrir a sessão para escrita.**

1. Uma conexão por consulta, com TLS: nos hosts `*.rds.amazonaws.com` o certificado é conferido contra as autoridades da AWS; nos outros o TLS não confere o nome, e o servidor sem TLS é tentado de novo sem ele. `multipleStatements` fica desligado: o protocolo recusa mais de uma instrução por chamada.
2. `SET SESSION TRANSACTION READ ONLY`, depois `SET SESSION max_execution_time` (o único que pode falhar: nem todo servidor tem a variável) e `START TRANSACTION READ ONLY`. Se a sessão não ficar só de leitura, a consulta não roda.
3. A consulta, lida linha a linha. Ao passar das linhas ou do tamanho, a conexão fecha sem ler o resto e o resultado sai com `truncated: true`. Um relógio fecha a conexão 2 s depois do prazo.
4. A conexão fecha sem confirmar nada.

Sem conexão na primeira consulta, as outras do pedido voltam com o mesmo erro, sem tentar de novo.

A conferência do Helper, antes de o pedido sair (`ReadOnlySQL`): uma instrução só, que começa por `SELECT`, `SHOW`, `DESCRIBE`, `DESC`, `EXPLAIN` ou `WITH`; sem ponto e vírgula no meio, comentário, barra invertida, caractere de controle nem aspa aberta; sem `INTO`, `INSERT`, `UPDATE` e `DELETE` fora de texto entre aspas, sem `FOR SHARE` e `LOCK IN SHARE MODE`, e sem as funções `SLEEP`, `BENCHMARK`, `GET_LOCK`, `RELEASE_LOCK`, `RELEASE_ALL_LOCKS` e `LOAD_FILE`.

## 10. O bot do Telegram

O Helper fala com `https://api.telegram.org/bot<token>/<método>` por `POST` com corpo em JSON (`TelegramHTTPClient`), numa sessão efêmera, sem cookie, sem cache e sem seguir redirecionamento. Não há processo nem dependência: é o `URLSession`.

| Método | Para quê |
| --- | --- |
| `getMe` | Conferir o token e ler o nome do bot |
| `getUpdates` | As novidades: `offset`, `timeout` (50 s, ou 0 para jogar fora o que ficou guardado) e `allowed_updates: ["message", "callback_query"]` |
| `sendMessage` | Uma mensagem em texto puro (sem `parse_mode`, sem prévia de link), com `reply_markup.inline_keyboard` nos cartões e `reply_parameters` nas respostas |
| `editMessageText`, `editMessageReplyMarkup` | Trocar o texto e os botões de um cartão; "message is not modified" não é erro |
| `answerCallbackQuery` | Responder a um toque, com um aviso curto (até 190 caracteres) |

- De uma novidade valem a mensagem (o número, o texto, a que ela responde) e o toque (o número dele, a mensagem dos botões e o dado do botão); as outras são ignoradas. O dado de cada botão é uma letra (`a` aprovar, `r` recusar, `y` confirmar, `n` voltar, `g` continuar): do que a mensagem trata o Helper sabe pelo número dela, e não pelo que volta do celular.
- Erros (`TelegramProblem`): `unauthorized` (401 e 404: o token), `conflict` (409: outro programa lendo o mesmo bot), `slowDown(seconds:)` (429, com `retry_after`), `refused(code:text:)` e `offline`. O texto de cada um é escrito em código ou vem do `description` do Telegram, sem o endereço da chamada.
- O `TelegramToken` só nasce de um texto com a forma `<5 a 15 algarismos>:<30 a 60 letras, algarismos, _ ou ->`, não é `Codable` e se escreve como `[token]`.
