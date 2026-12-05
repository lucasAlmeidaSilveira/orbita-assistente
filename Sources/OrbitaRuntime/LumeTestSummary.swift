import Foundation
import OrbitaCore

/// O que o teste no histórico pedido pelo Lume deu.
enum LumeTestOutcome: Sendable, Hashable {
    case tested([PreviewItem], trigger: Trigger, days: Int)
    /// O rascunho não podia ser testado, ou o teste não rodou (provedor, plano esgotado).
    case unavailable(String)
}

/// O resumo do teste, escrito pelo runtime depois da fala do Lume (fase 6, economia de tokens,
/// item 11). Contar vereditos não precisa do modelo: antes, o resultado voltava ao Lume só para
/// ele escrever esta frase, e isso custava uma rodada inteira do modelo mais caro.
enum LumeTestSummary {
    static let confirm = "Se estiver bom, é só confirmar para lançar."
    static let retry = "Teste de novo antes de lançar."

    /// A ordem em que os vereditos aparecem: primeiro o que o agente faria, por último o que deixaria passar.
    private static let order: [(Verdict, one: String, many: String)] = [
        (.alert, "aviso", "avisos"),
        (.task, "tarefa", "tarefas"),
        (.promptGenerated, "prompt", "prompts"),
        (.summary, "resumo", "resumos"),
        (.metric, "métrica", "métricas"),
        (.needsApproval, "para confirmar", "para confirmar"),
        (.reclassified, "reclassificada", "reclassificadas"),
        (.ignored, "ignorada", "ignoradas"),
        (.failed, "falha", "falhas"),
    ]

    static func text(_ outcome: LumeTestOutcome) -> String {
        switch outcome {
        case .unavailable(let reason):
            return "Não testei no histórico: \(reason)."
        case .tested(let items, let trigger, let days):
            let period = days == 1 ? "no último dia" : "nos últimos \(days) dias"
            guard !items.isEmpty else {
                switch trigger {
                case .event(.message): return "Testei \(period): nenhuma mensagem para testar. \(confirm)"
                case .event(.task): return "Testei \(period): nenhuma tarefa para testar. \(confirm)"
                default: return "Este gatilho não tem histórico para testar. \(confirm)"
                }
            }
            // Teste em que tudo falhou não vale como teste (`testOnHistory`): não dá para lançar com ele.
            guard items.contains(where: { $0.verdict != .failed }) else {
                let reason = items.first.map { ": \(sentence($0.detail))" } ?? ""
                let count = items.count == 1 ? "a decisão falhou" : "as \(items.count) decisões falharam"
                return "Testei \(period) e \(count)\(reason). \(retry)"
            }
            return "Testei \(period): \(counts(items)). \(confirm)"
        }
    }

    /// "2 avisos, 1 tarefa, 9 ignoradas"
    static func counts(_ items: [PreviewItem]) -> String {
        order.compactMap { verdict, one, many -> String? in
            let count = items.filter { $0.verdict == verdict }.count
            return count == 0 ? nil : "\(count) \(count == 1 ? one : many)"
        }.joined(separator: ", ")
    }

    /// O motivo numa linha, sem o ponto final (a frase que o recebe já tem o dela).
    private static func sentence(_ text: String) -> String {
        var line = PromptAssembler.oneLine(text, limit: 160)
        while let last = line.last, last == "." || last == " " { line.removeLast() }
        return line
    }
}
