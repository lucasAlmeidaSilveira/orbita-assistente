import SwiftUI
import OrbitaCore

/// Como o consumo do modelo aparece em texto: tokens, chamadas e custo estimado. Sem limite.
public enum UsagePresentation {
    static let locale = Locale(identifier: "pt_BR")

    /// "200.000": milhar com ponto.
    public static func number(_ value: Int) -> String {
        value.formatted(.number.locale(locale).grouping(.automatic))
    }

    /// "34.200 tokens hoje"
    public static func consumption(tokens: Int) -> String {
        "\(number(tokens)) tokens hoje"
    }

    /// "12 chamadas", "1 chamada" ou "nenhuma chamada".
    public static func calls(_ count: Int) -> String {
        switch count {
        case 0: "nenhuma chamada"
        case 1: "1 chamada"
        default: "\(number(count)) chamadas"
        }
    }

    /// "≈ US$ 0,09". `nil` sem gasto ou sem preço de tabela para o modelo.
    public static func cost(_ dollars: Double?) -> String? {
        guard let dollars, dollars > 0 else { return nil }
        if dollars < 0.01 { return "menos de US$ 0,01" }
        return "≈ US$ " + dollars.formatted(.number.locale(locale).precision(.fractionLength(2)))
    }

    /// "42.300 tokens hoje · ≈ US$ 0,84 · 6 chamadas": o que saiu pela reserva, com o custo estimado.
    public static func summary(_ reserve: UsageReport.Reserve) -> String {
        var parts = [consumption(tokens: reserve.tokens)]
        if let cost = cost(reserve.costUSD) { parts.append(cost) }
        parts.append(calls(reserve.calls))
        return parts.joined(separator: " · ")
    }

    /// "34.200 tokens hoje · ≈ US$ 0,09 · 12 chamadas"
    public static func summary(_ line: UsageReport.Line) -> String {
        var parts = [consumption(tokens: line.tokens)]
        if let cost = cost(line.costUSD) { parts.append(cost) }
        parts.append(calls(line.calls))
        return parts.joined(separator: " · ")
    }

    /// "184.000 tokens · 9 turnos": o que os turnos gastaram com uma demanda.
    public static func summary(_ line: UsageReport.DemandLine) -> String {
        "\(number(line.tokens)) tokens · " + (line.turns == 1 ? "1 turno" : "\(number(line.turns)) turnos")
    }

    /// "1.240.000 tokens · 96 turnos": o que os turnos de um agente gastaram no período. Sem turno, "nenhum turno".
    public static func summary(_ line: UsageReport.AgentLine) -> String {
        guard line.turns > 0 else { return "nenhum turno" }
        return "\(number(line.tokens)) tokens · " + (line.turns == 1 ? "1 turno" : "\(number(line.turns)) turnos")
    }

    /// "12 revisões · 3 pediram mudança": como as revisões de um agente terminaram no período.
    /// `nil` para quem não revisou nada.
    public static func reviews(_ line: UsageReport.AgentLine) -> String? {
        guard line.reviews > 0 else { return nil }
        let reviews = line.reviews == 1 ? "1 revisão" : "\(number(line.reviews)) revisões"
        let changes = switch line.changes {
        case 0: line.reviews == 1 ? "não pediu mudança" : "nenhuma pediu mudança"
        case 1: line.reviews == 1 ? "pediu mudança" : "1 pediu mudança"
        default: "\(number(line.changes)) pediram mudança"
        }
        return "\(reviews) · \(changes)"
    }

    /// "#12 Relatório de vendas": a demanda na lista do consumo.
    public static func title(_ line: UsageReport.DemandLine) -> String {
        "#\(line.number) \(line.title)"
    }

    /// "US$ 0,10 / 0,50 por milhão": entrada e saída. Sem `unit`, só "US$ 0,10 / 0,50".
    public static func price(_ price: ModelPrice, unit: Bool = true) -> String {
        // Centavos com duas casas ("0,10"); valor redondo sem casas ("2").
        func money(_ value: Double) -> String {
            value.formatted(.number.locale(locale).precision(.fractionLength(value == value.rounded() ? 0 : 2)))
        }
        return "US$ \(money(price.input)) / \(money(price.output))" + (unit ? " por milhão" : "")
    }
}

extension Effort {
    public var displayName: String {
        switch self {
        case .low: "Baixo"
        case .medium: "Médio"
        case .high: "Alto"
        case .xhigh: "Muito alto"
        case .max: "Máximo"
        }
    }

    /// O que muda ao escolher, em poucas palavras, para o menu.
    public var hint: String {
        switch self {
        case .low: "mais rápido, raciocina pouco"
        case .medium: "equilíbrio entre rapidez e cuidado"
        case .high: "raciocina mais antes de responder"
        case .xhigh: "para trabalho difícil, mais lento"
        case .max: "o máximo que o modelo pensa, o mais lento"
        }
    }
}
