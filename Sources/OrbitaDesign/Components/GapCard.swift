import SwiftUI
import OrbitaCore

/// Cartão das lacunas do prompt (`Tarefa.dc.html`): fundo âmbar escuro, uma pergunta por bloco,
/// opções em pílulas e um campo para outra resposta. Lacuna respondida mostra a resposta marcada.
public struct GapCard: View {
    private let gaps: [Gap]
    private let isEnabled: Bool
    private let answer: (Gap, String) -> Void

    /// - Parameters:
    ///   - isEnabled: falso enquanto o prompt está sendo gerado de novo.
    ///   - answer: a lacuna e a resposta escolhida ou escrita.
    public init(gaps: [Gap], isEnabled: Bool = true, answer: @escaping (Gap, String) -> Void) {
        self.gaps = gaps
        self.isEnabled = isEnabled
        self.answer = answer
    }

    private var resolved: Int { gaps.filter { $0.answer != nil }.count }

    /// "LACUNAS · 1 DE 2 RESOLVIDA"
    var title: String {
        let word = resolved == 1 ? "RESOLVIDA" : "RESOLVIDAS"
        return "LACUNAS · \(resolved) DE \(gaps.count) \(word)"
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s10) {
            HUDLabel(title, color: Tokens.Colors.attention).accessibilityAddTraits(.isHeader)
            ForEach(Array(gaps.enumerated()), id: \.element.id) { index, gap in
                if index > 0 {
                    Rectangle().fill(Tokens.Colors.gapMarkerBg).frame(height: Tokens.Stroke.hairline)
                }
                GapBlock(gap: gap, isEnabled: isEnabled) { answer(gap, $0) }
            }
        }
        .padding(Tokens.Space.s14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colors.attentionCard, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.attentionBorder, lineWidth: Tokens.Stroke.hairline))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Lacunas do prompt, \(resolved) de \(gaps.count) resolvidas")
    }
}

private struct GapBlock: View {
    let gap: Gap
    let isEnabled: Bool
    let send: (String) -> Void
    @State private var other = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s8) {
            Text(gap.question)
                .font(Tokens.Fonts.body)
                .lineSpacing(Tokens.Space.s2)
                .foregroundStyle(gap.answer == nil ? Tokens.Colors.textPrimary : Tokens.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            FlowLayout(spacing: Tokens.Space.s6) {
                ForEach(chips, id: \.self) { option in
                    ChoiceChip(option, isSelected: option == gap.answer, showsCheck: true) {
                        if gap.answer == nil { send(option) }
                    }
                    .disabled(!isEnabled || (gap.answer != nil && option != gap.answer))
                }
            }
            if gap.answer == nil {
                PromptField("Outra resposta para “\(gap.question)”", text: $other, prompt: "Outra resposta…", font: Tokens.Fonts.caption)
                    .onSubmit(submit)
                    .padding(.horizontal, Tokens.Space.s10)
                    .frame(height: Tokens.Size.chip)
                    .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.small))
                    .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.small).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
                    .disabled(!isEnabled)
            }
        }
    }

    /// As opções; respondida por escrito, a resposta aparece como mais uma pílula marcada.
    private var chips: [String] {
        guard let answer = gap.answer, !gap.options.contains(answer) else { return gap.options }
        return gap.options + [answer]
    }

    private func submit() {
        let text = other.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        send(text)
        other = ""
    }
}

#if DEBUG
struct GapCard_Previews: PreviewProvider {
    static let open = Gap(question: "Onde está a arte nova do banner?", options: ["na pasta public/", "no Drive do cliente", "adiciono depois"], placeholder: "⟨local da arte: aguardando você⟩")
    static let answered = Gap(question: "O frete grátis vale para todo o Brasil?", options: ["todo o Brasil", "só algumas regiões"], placeholder: "⟨abrangência: aguardando você⟩", answer: "todo o Brasil")
    static let written = Gap(question: "Qual o valor mínimo?", options: ["R$ 199", "R$ 299"], placeholder: "⟨valor: aguardando você⟩", answer: "R$ 249")

    static var previews: some View {
        Group {
            GapCard(gaps: [open, answered]) { _, _ in }.previewDisplayName("1 de 2 resolvida")
            GapCard(gaps: [answered, written]) { _, _ in }.previewDisplayName("Todas resolvidas, uma por escrito")
            GapCard(gaps: [open], isEnabled: false) { _, _ in }.previewDisplayName("Gerando de novo")
        }
        .frame(width: Tokens.Size.gapAside)
        .padding()
        .background(Tokens.Colors.bg)
        .preferredColorScheme(.dark)
    }
}
#endif
