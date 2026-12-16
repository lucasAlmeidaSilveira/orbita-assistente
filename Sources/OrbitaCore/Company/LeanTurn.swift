import Foundation

// O turno enxuto: o que muda quando quem responde é o modelo do Kaggle, menor que o Claude e com
// uma janela de 32 mil tokens. A saída é a mesma (`TurnOutput`, `ReceptionTurn`); o que muda é o
// JSON Schema. O Ollama o transforma numa gramática, e o modelo só consegue escrever o que ela
// deixa: por isso o schema traz só os campos que o turno pode usar, na ordem em que se pensa, e as
// referências e os nomes que existem, em vez de texto livre.

/// O que um turno enxuto pode fazer. O mesmo conjunto escolhe os campos do schema e os trechos do
/// prompt (`[[se codigo]]…[[fim]]` em `agente-enxuto.md`).
public enum LeanPart: String, Sendable, CaseIterable {
    case coordinate = "coordenar"
    case lessons = "aprendizados"
    /// Lê repositórios e propõe alteração.
    case code = "codigo"
    /// Há liberação: edita, roda comandos e pede PR.
    case work = "trabalho"
    case logs
    /// Abre páginas.
    case web
    case database = "banco"
    case api
    case connectors = "conectores"
    case whatsapp
    case review = "revisao"
    case prompts
    case skills
    /// Há algo que só chega pedindo em `open`.
    case open = "abrir"
    /// Há conversa de assunto sem título.
    case title = "titulo"
}

/// Os nomes e as referências que existem num turno de agente.
public struct LeanTurn: Sendable, Hashable {
    public var parts: Set<LeanPart> = []
    /// As conversas em que ele pode falar (`c3`), as sem título e as demandas (`d12`).
    public var conversations: [String] = []
    public var untitled: [String] = []
    public var demands: [String] = []
    public var colleagues: [String] = []
    /// Os colegas cujo contexto o turno mostra inteiro: só o deles pode ser reescrito, porque a
    /// proposta troca o texto todo.
    public var rewritable: [String] = []
    /// As mensagens do WhatsApp que uma demanda pode citar (`m3`).
    public var quotes: [String] = []
    public var repositories: [String] = []
    /// As demandas das liberações em que o turno trabalha, e as que ele revisa.
    public var working: [String] = []
    public var reviewing: [String] = []
    public var databases: [String] = []
    public var apis: [String] = []
    public var connectors: [String] = []
    /// As ferramentas que os conectores deixam usar.
    public var connectorTools: [String] = []
    /// O que dá para abrir: as skills e os arquivos (`a2`).
    public var openSkills: [String] = []
    public var openFiles: [String] = []
    /// As skills instaladas, para quem tem Prompts.
    public var installed: [String] = []

    public init() {}
}

extension TurnOutput {
    /// O schema de um turno enxuto. Só `messages` e `memory` são sempre pedidos.
    public static func leanSchema(_ turn: LeanTurn) -> String {
        typealias S = OrderedSchema
        let colleagues = S.names(turn.colleagues)
        var fields: [S.Field] = [
            .init("messages", S.list(S.object([
                .init("conversation", S.choice(turn.conversations)), .init("text", S.text), .init("mentions", S.list(colleagues)),
            ]))),
        ]
        func optional(_ name: String, _ schema: String) { fields.append(.init(name, schema, isRequired: false)) }
        let coordinates = turn.parts.contains(.coordinate)

        // O que pede uma rodada antes da resposta vem logo depois das mensagens.
        if turn.parts.contains(.open), !(turn.openSkills.isEmpty && turn.openFiles.isEmpty) {
            var open: [S.Field] = []
            if !turn.openSkills.isEmpty { open.append(.init("skills", S.list(S.choice(turn.openSkills)))) }
            if !turn.openFiles.isEmpty { open.append(.init("files", S.list(S.choice(turn.openFiles)))) }
            optional("open", S.object(open))
        }
        if turn.parts.contains(.database), !turn.databases.isEmpty {
            optional("queries", S.list(S.object([.init("database", S.choice(turn.databases)), .init("sql", S.text)])))
        }
        if turn.parts.contains(.api), !turn.apis.isEmpty {
            optional("calls", S.list(S.object([
                .init("api", S.choice(turn.apis)), .init("method", S.choice(ApiMethod.allCases.map(\.rawValue))), .init("path", S.text),
                .init("query", S.text), .init("body", S.text),
            ])))
        }
        if turn.parts.contains(.connectors), !turn.connectors.isEmpty, !turn.connectorTools.isEmpty {
            optional("connectorCalls", S.list(S.object([
                .init("connector", S.choice(turn.connectors)), .init("tool", S.choice(turn.connectorTools)), .init("arguments", S.text),
            ])))
        }
        if turn.parts.contains(.logs), !turn.repositories.isEmpty {
            optional("logs", S.list(S.object([
                .init("repository", S.choice([""] + turn.repositories)), .init("run", S.text), .init("job", S.text),
            ])))
        }
        if turn.parts.contains(.review), !turn.reviewing.isEmpty {
            // O comentário antes do veredito: o modelo diz o que conferiu e só então decide.
            optional("reviews", S.list(S.object([
                .init("demand", S.choice(turn.reviewing)), .init("comment", S.text), .init("verdict", S.choice(["approved", "changes"])),
            ])))
        }
        if !turn.demands.isEmpty {
            var update: [S.Field] = [.init("demand", S.choice(turn.demands))]
            let states: [Demand.State] = coordinates ? Demand.State.allCases : [.queued, .inProgress, .needsYou, .done]
            update.append(.init("state", S.choice([""] + states.map(\.rawValue))))
            if coordinates {
                update.append(.init("priority", S.choice([""] + priorities)))
                update.append(.init("assignee", S.choice(["", nobody] + turn.colleagues)))
            }
            update.append(.init("comment", S.text))
            optional("demandUpdates", S.list(S.object(update)))
        }
        var demand: [S.Field] = [.init("title", S.text), .init("details", S.text), .init("priority", S.choice(priorities))]
        if coordinates { demand.append(.init("assignee", S.choice([""] + turn.colleagues))) }
        if turn.parts.contains(.whatsapp), !turn.quotes.isEmpty { demand.append(.init("quote", S.choice([""] + turn.quotes))) }
        optional("newDemands", S.list(S.object(demand)))
        if !turn.colleagues.isEmpty {
            optional("newConversations", S.list(S.object([.init("topic", S.text), .init("with", S.list(colleagues)), .init("text", S.text)])))
        }
        optional("proposals", S.list(S.one(of: leanProposals(turn))))
        if turn.parts.contains(.work), !turn.working.isEmpty {
            optional("pullRequests", S.list(S.object([
                .init("demand", S.choice(turn.working)), .init("repository", S.choice([""] + turn.repositories)),
                .init("title", S.text), .init("body", S.text),
            ])))
        }
        if turn.parts.contains(.title), !turn.untitled.isEmpty {
            optional("titles", S.list(S.object([.init("conversation", S.choice(turn.untitled)), .init("title", S.text)])))
        }
        fields.append(.init("memory", S.object([.init("update", S.flag), .init("text", S.text)])))
        return S.object(fields)
    }

    private static func leanProposals(_ turn: LeanTurn) -> [String] {
        typealias S = OrderedSchema
        func proposal(_ kind: String, _ fields: [S.Field]) -> String {
            S.object([.init("kind", S.constant(kind))] + fields + [.init("recommendation", S.text)])
        }
        let conversation = S.Field("conversation", S.choice(turn.conversations))
        var kinds = [proposal("decision", [conversation, .init("text", S.text)])]
        if turn.parts.contains(.code) {
            // O repositório da parte de um colega vem da ficha dele, que o turno não mostra: é texto.
            let part = S.object([
                .init("agent", S.choice([""] + turn.colleagues)), .init("repository", turn.colleagues.isEmpty ? S.choice(turn.repositories) : S.text),
                .init("type", S.choice(ChangeType.allCases.map(\.rawValue))), .init("summary", S.text), .init("plan", S.text),
                .init("testing", S.text), .init("sites", S.list(S.text)),
            ])
            kinds.append(proposal("code", [.init("demand", S.choice(turn.demands + [newDemand])), .init("parts", S.list(part))]))
        }
        if turn.parts.contains(.prompts) {
            if !turn.rewritable.isEmpty {
                kinds.append(proposal("editContext", [conversation, .init("agent", S.choice(turn.rewritable)), .init("context", S.text)]))
            }
            kinds.append(proposal("createAgent", [
                conversation, .init("planet", S.text), .init("role", S.text), .init("context", S.text),
                .init("skills", S.list(S.choice(Skill.allCases.map(\.rawValue)))), .init("model", S.choice([""] + S.aliases)),
            ]))
            if !turn.colleagues.isEmpty, !turn.installed.isEmpty {
                kinds.append(proposal("editPacks", [
                    conversation, .init("agent", S.choice(turn.colleagues)), .init("packs", S.list(S.choice(turn.installed))),
                ]))
            }
        }
        return kinds
    }
}

extension ReceptionTurn {
    /// O schema de uma rodada enxuta do Lume. `demands` e `files` são as referências do turno; as
    /// imagens, as que ele pode passar a um agente.
    public static func leanSchema(
        agents: [String], demands: [String], openFiles: [String], files: [String], images: [String], installed: [String]
    ) -> String {
        typealias S = OrderedSchema
        var reads = [S.object([.init("kind", S.constant("none"))])]
        if !agents.isEmpty { reads.append(S.object([.init("kind", S.constant("agent")), .init("agent", S.choice(agents))])) }
        if !demands.isEmpty { reads.append(S.object([.init("kind", S.constant("demand")), .init("demand", S.choice(demands))])) }
        if !openFiles.isEmpty { reads.append(S.object([.init("kind", S.constant("file")), .init("file", S.choice(openFiles))])) }

        func action(_ kind: String, _ fields: [S.Field]) -> String { S.object([.init("kind", S.constant(kind))] + fields) }
        let skills = S.list(S.choice(Skill.allCases.map(\.rawValue)))
        let draft: [S.Field] = [
            .init("planet", S.text), .init("role", S.text), .init("context", S.text), .init("skills", skills),
            .init("model", S.choice([""] + S.aliases)), .init("routine", S.text), .init("packs", S.list(S.names(installed))),
            .init("recommendation", S.text),
        ]
        var actions: [String] = []
        if !agents.isEmpty {
            var ask: [S.Field] = [
                .init("agent", S.choice(agents)), .init("request", S.text), .init("deliver", S.text), .init("limits", S.text),
            ]
            if !images.isEmpty { ask.append(.init("images", S.list(S.choice(images)))) }
            if !files.isEmpty { ask.append(.init("files", S.list(S.choice(files)))) }
            actions.append(action("askAgent", ask))
        }
        actions.append(action("createDemand", [
            .init("title", S.text), .init("details", S.text), .init("priority", S.choice(TurnOutput.priorities)), .init("agent", S.choice([""] + agents)),
        ]))
        if !demands.isEmpty {
            actions.append(action("updateDemand", [
                .init("demand", S.choice(demands)), .init("priority", S.choice([""] + TurnOutput.priorities)),
                .init("agent", S.choice(["", TurnOutput.nobody] + agents)), .init("state", S.choice([""] + TurnOutput.states)),
            ]))
        }
        actions.append(action("createAgent", draft))
        if !agents.isEmpty { actions.append(action("editAgent", [.init("agent", S.choice(agents))] + draft)) }
        actions.append(action("editManual", [.init("manual", S.text), .init("recommendation", S.text)]))
        return S.object([.init("read", S.one(of: reads)), .init("reply", S.text), .init("actions", S.list(S.one(of: actions)))])
    }
}

/// JSON Schema em texto com os campos na ordem em que foram escritos: é a ordem em que a gramática
/// manda o modelo escrever.
enum OrderedSchema {
    struct Field {
        let name: String
        let schema: String
        let isRequired: Bool

        init(_ name: String, _ schema: String, isRequired: Bool = true) {
            self.name = name
            self.schema = schema
            self.isRequired = isRequired
        }
    }

    static let text = #"{"type":"string"}"#
    static let flag = #"{"type":"boolean"}"#
    static var aliases: [String] { ModelCatalog.entries.compactMap { ModelCatalog.alias(of: $0.model.model) } }

    static func constant(_ value: String) -> String { #"{"const":\#(quoted(value))}"# }

    /// Um dos valores, sem repetir. Sem nenhum, só o vazio serve.
    static func choice(_ values: [String]) -> String {
        var unique: [String] = []
        for value in values where !unique.contains(value) { unique.append(value) }
        return #"{"type":"string","enum":[\#((unique.isEmpty ? [""] : unique).map(quoted).joined(separator: ","))]}"#
    }

    /// Nomes que existem; sem nenhum, texto: a lista em que entram fica vazia.
    static func names(_ values: [String]) -> String { values.isEmpty ? text : choice(values) }

    static func list(_ item: String) -> String { #"{"type":"array","items":\#(item)}"# }

    static func one(of schemas: [String]) -> String {
        schemas.count == 1 ? schemas[0] : #"{"anyOf":[\#(schemas.joined(separator: ","))]}"#
    }

    static func object(_ fields: [Field]) -> String {
        let properties = fields.map { "\(quoted($0.name)):\($0.schema)" }.joined(separator: ",")
        let required = fields.filter(\.isRequired).map { quoted($0.name) }.joined(separator: ",")
        return #"{"type":"object","additionalProperties":false,"required":[\#(required)],"properties":{\#(properties)}}"#
    }

    static func quoted(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else { preconditionFailure("texto que não vira JSON") }
        return text
    }
}
