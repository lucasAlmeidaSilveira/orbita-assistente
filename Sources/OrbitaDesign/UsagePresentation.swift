import SwiftUI
import OrbitaCore

/// Como o consumo do modelo aparece em texto: tokens, limite, custo estimado e a pausa do orçamento.
public enum UsagePresentation {
    static let locale = Locale(identifier: "pt_BR")

    /// "200.000": milhar com ponto.
    public static func number(_ value: Int) -> String {
        value.formatted(.number.locale(locale).grouping(.automatic))
    }

    /// "34.200 de 200.000 tokens hoje"
    public static func consumption(tokens: Int, limit: Int) -> String {
        "\(number(tokens)) de \(number(limit)) tokens hoje"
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

    /// "34.200 de 200.000 tokens hoje · ≈ US$ 0,09 · 12 chamadas"
    public static func summary(_ line: UsageReport.Line) -> String {
        var parts = [consumption(tokens: line.tokens, limit: line.budget.maxTokensPerDay)]
        if let cost = cost(line.costUSD) { parts.append(cost) }
        parts.append(calls(line.calls))
        return parts.joined(separator: " · ")
    }

    /// Quanto do orçamento do dia já foi, de 0 a 1.
    public static func fraction(_ line: UsageReport.Line) -> Double {
        guard line.budget.maxTokensPerDay > 0 else { return 1 }
        return min(1, max(0, Double(line.tokens) / Double(line.budget.maxTokensPerDay)))
    }

    /// "US$ 0,10 / 0,50 por milhão": entrada e saída. Sem `unit`, só "US$ 0,10 / 0,50".
    public static func price(_ price: ModelPrice, unit: Bool = true) -> String {
        // Centavos com duas casas ("0,10"); valor redondo sem casas ("2").
        func money(_ value: Double) -> String {
            value.formatted(.number.locale(locale).precision(.fractionLength(value == value.rounded() ? 0 : 2)))
        }
        return "US$ \(money(price.input)) / \(money(price.output))" + (unit ? " por milhão" : "")
    }

    /// O número digitado num campo de limite: "200.000", "200 000" e "200000" valem o mesmo.
    /// `nil` para qualquer coisa que não seja só algarismos.
    public static func parseNumber(_ text: String) -> Int? {
        let digits = text.filter { !$0.isWhitespace && $0 != "." }
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(digits)
    }

    /// "volta 00:00 · 37 sem decisão"; sem eventos perdidos, só "volta 00:00".
    public static func pause(_ pause: BudgetPause, timeZone: TimeZone = .current) -> String {
        // Sempre com dois dígitos: "00:00", não "0:00".
        var style = Date.FormatStyle(locale: locale).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        style.timeZone = timeZone
        var text = "volta \(pause.resumesAt.formatted(style))"
        if pause.missed > 0 { text += " · \(number(pause.missed)) sem decisão" }
        return text
    }

    /// Para o VoiceOver: "orçamento esgotado, volta à meia-noite, 37 eventos sem decisão".
    public static func spokenPause(_ pause: BudgetPause) -> String {
        var text = "orçamento esgotado, volta à meia-noite"
        if pause.missed == 1 { text += ", 1 evento sem decisão" }
        if pause.missed > 1 { text += ", \(number(pause.missed)) eventos sem decisão" }
        return text
    }
}

extension Effort {
    public var displayName: String {
        switch self {
        case .low: "Baixo"
        case .medium: "Médio"
        case .high: "Alto"
        }
    }

    /// O que muda ao escolher, em poucas palavras, para o menu.
    public var hint: String {
        switch self {
        case .low: "mais barato e mais rápido"
        case .medium: "equilíbrio entre custo e cuidado"
        case .high: "raciocina mais, custa mais"
        }
    }
}

/// Barra do consumo do dia. A cor acompanha o texto ao lado, que é quem diz o estado.
public struct UsageBar: View {
    let fraction: Double
    let isExhausted: Bool

    public init(fraction: Double, isExhausted: Bool = false) {
        self.fraction = fraction
        self.isExhausted = isExhausted
    }

    /// A partir daqui o dia está perto de acabar.
    public static let warningAt = 0.8

    private var tint: Color {
        if isExhausted { return Tokens.Colors.danger }
        return fraction >= Self.warningAt ? Tokens.Colors.attention : Tokens.Colors.accent
    }

    public var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Tokens.Colors.border)
                Capsule().fill(tint).frame(width: proxy.size.width * min(1, max(0, isExhausted ? 1 : fraction)))
            }
        }
        .frame(height: Tokens.Size.widgetBar)
        // O texto ao lado já diz os números: a barra é só reforço visual.
        .accessibilityHidden(true)
    }
}

#if DEBUG
struct UsageBar_Previews: PreviewProvider {
    static var previews: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s16) {
            ForEach([(0.05, false), (0.45, false), (0.86, false), (1.0, true)], id: \.0) { fraction, exhausted in
                HStack(spacing: Tokens.Space.s12) {
                    UsageBar(fraction: fraction, isExhausted: exhausted).frame(width: Tokens.Size.usageBar)
                    Text(exhausted ? "✕ ESGOTADO" : "\(Int(fraction * 100))% do dia")
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                }
            }
        }
        .padding(Tokens.Space.s24)
        .background(Tokens.Colors.bg)
        .previewDisplayName("Barra de consumo")
    }
}
#endif
