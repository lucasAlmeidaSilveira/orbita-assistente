import Foundation
import OrbitaCore

/// O turno enxuto, para o modelo do Kaggle (`docs/AGENTS.md`, "Kaggle"). Ele é menor que o Claude e
/// tem 32 mil tokens de janela, com a resposta e o que as ferramentas devolvem dentro dela: o prompt
/// fixo é outro, mais curto e só com os trechos que servem ao turno, e cada bloco tem um teto menor.
/// O que é dado não confiável, o que é recusado e o que o agente pode não mudam.
extension TurnAssembler {
    /// Quanto de cada coisa entra num turno. `nil`: sem corte além do que quem montou já fez.
    struct Limits: Sendable {
        var isLean = false
        /// As últimas mensagens de cada conversa.
        var history: Int?
        var fullMessages = TurnAssembler.fullMessages
        var recentMessage: Int?
        var oldMessage = TurnAssembler.oldMessageLimit
        var demandDetails = TurnAssembler.demandDetails
        /// Quantas demandas, além das do turno.
        var board: Int?
        var outsideText = TurnAssembler.outsideText
        var outsideEarlierText = TurnAssembler.outsideEarlierText
        var queryCell = TurnAssembler.queryCell
        var queryResult = TurnAssembler.queryResult
        /// A resposta de uma API e o resultado de um conector.
        var reply: Int?
        /// O trecho do log de um job: fica o fim, onde está o erro.
        var logText: Int?
        var images = TurnAssembler.imageLimit
        var fileBudget = TurnAssembler.fileBudget
        var reviewDiff = TurnAssembler.reviewDiff
        var reviewFile = TurnAssembler.reviewFile
        var lessonsAttached = TurnAssembler.lessonsAttached
        var lessonsListed = TurnAssembler.lessonsListed
        var instructions: Int?
        var apiNotes: Int?
        var connectorCatalog = ConnectorLimits.maxCatalog
        var openedPack: Int?
        /// O contexto de cada colega, para quem tem Prompts; com ele, a memória fica de fora.
        var colleagueContext: Int?

        static let full = Limits()

        static let lean = Limits(
            isLean: true, history: 12, fullMessages: 3, recentMessage: 6_000, oldMessage: 500, demandDetails: 300, board: 12,
            outsideText: 800, outsideEarlierText: 200, queryCell: 200, queryResult: 6_000, reply: 6_000, logText: 5_000, images: 0,
            fileBudget: 20_000, reviewDiff: 24_000, reviewFile: 6_000, lessonsAttached: 1, lessonsListed: 0, instructions: 4_000,
            apiNotes: 3_000, connectorCatalog: 6_000, openedPack: 8_000, colleagueContext: 2_000
        )
    }

    /// O montador do motor que vai responder.
    func fitting(_ engine: ModelEngine) -> TurnAssembler {
        var assembler = self
        assembler.limits = engine.isKaggle ? .lean : .full
        return assembler
    }

    // MARK: Cortes

    /// A conversa como cabe no turno. No enxuto, só as últimas mensagens, e ninguém pede resumo: o
    /// de um modelo menor ficaria valendo para os turnos do Claude.
    func fitted(_ context: ConversationContext) -> ConversationContext {
        guard let history = limits.history else { return context }
        var context = context
        context.messages = context.messages.suffix(history)
        context.leaving = []
        context.digestCovers = nil
        return context
    }

    /// As skills como chegam ao turno. No enxuto nenhuma vai inteira no SYSTEM: com as ferramentas
    /// de arquivo, o agente a lê no disco; sem elas, pede em `open`.
    func fitted(_ packs: [PackContext], hasTools: Bool) -> [PackContext] {
        guard limits.isLean else { return packs }
        return packs.map { item in
            guard item.delivery == .inline else { return item }
            var item = item
            if !hasTools {
                item.delivery = .open
            } else if let document = item.document {
                item.delivery = .read(document)
                item.folder = (document as NSString).deletingLastPathComponent
            }
            return item
        }
    }

    /// As demandas que o turno mostra, e quantas ficaram de fora: as de que ele trata ficam sempre.
    func fitted(_ demands: [Demand], keeping needed: Set<UUID>) -> (shown: [Demand], hidden: Int) {
        guard let board = limits.board else { return (demands, 0) }
        var left = board
        let shown = demands.filter { demand in
            if needed.contains(demand.id) { return true }
            guard left > 0 else { return false }
            left -= 1
            return true
        }
        return (shown, demands.count - shown.count)
    }

    static func cut(_ text: String, to limit: Int?) -> String {
        guard let limit, text.count > limit else { return text }
        return String(text.prefix(limit)) + "\n[… cortado]"
    }

    static func tail(_ text: String, to limit: Int?) -> String {
        guard let limit, text.count > limit else { return text }
        return "[começo cortado …]\n" + text.suffix(limit)
    }

    // MARK: O prompt fixo

    /// O texto enxuto com os trechos das partes deste turno. `[[se codigo]]` e `[[fim]]` ocupam uma
    /// linha inteira, e um trecho não fica dentro de outro.
    static func sections(_ text: String, for parts: Set<LeanPart>) -> String {
        var lines: [Substring] = []
        var keeps = true
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("[[se "), line.hasSuffix("]]") {
                guard let part = LeanPart(rawValue: String(line.dropFirst(5).dropLast(2))) else {
                    preconditionFailure("parte desconhecida no prompt enxuto: \(line)")
                }
                keeps = parts.contains(part)
            } else if line == "[[fim]]" {
                keeps = true
            } else if keeps {
                lines.append(line)
            }
        }
        return lines.joined(separator: "\n")
    }
}
