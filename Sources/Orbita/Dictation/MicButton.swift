import SwiftUI
import OrbitaDesign

/// O microfone ao lado de um campo: o que você fala vira texto nele, no próprio Mac.
/// Fica no campo de escrever das conversas e no painel de comando.
struct MicButton: View {
    @Binding var text: String
    var dictation = Dictation.shared
    /// `false` onde um balão fecharia a janela (o painel ⌥Espaço): lá o motivo vai no rodapé.
    var showsFailure = true
    /// O campo deste microfone para o ditado, quando quem o usa precisa saber qual é (para mostrar
    /// a falha em outro lugar). Sem isto, o botão cria o seu.
    var id: UUID?
    /// Cada microfone é um campo para o ditado, e só um ouve por vez.
    @State private var ownField = UUID()

    private var field: UUID { id ?? ownField }

    var body: some View {
        let isListening = dictation.isListening(field)
        let problem = dictation.message(for: field)
        HStack(spacing: Tokens.Space.s8) {
            if isListening {
                HUDLabel("● ouvindo", color: Tokens.Colors.accent, tracking: Tokens.Tracking.legend)
                    .accessibilityHidden(true)
            }
            Button {
                dictation.toggle(field, into: $text)
            } label: {
                Image(systemName: isListening ? "mic.fill" : problem == nil ? "mic" : "mic.slash")
                    .font(Tokens.Fonts.iconBar)
                    .foregroundStyle(isListening ? Tokens.Colors.accent : problem == nil ? Tokens.Colors.textSecondary : Tokens.Colors.attention)
                    .frame(width: Tokens.Size.button, height: Tokens.Size.button)
                    .overlay(
                        Circle().strokeBorder(isListening ? Tokens.Colors.accent : Tokens.Colors.borderStrong, lineWidth: Tokens.Stroke.hairline)
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .orbitaTip(isListening ? "Parar o ditado" : "Ditar: o que você falar vira texto aqui, sem sair do Mac")
            .accessibilityLabel(isListening ? "Parar o ditado" : "Ditar")
            .accessibilityValue(isListening ? "ouvindo" : problem ?? "")
            .popover(isPresented: failureShown, arrowEdge: .top) {
                DictationNotice(text: problem ?? "")
            }
        }
        .onDisappear { dictation.stop(field) }
    }

    private var failureShown: Binding<Bool> {
        Binding(
            get: { showsFailure && dictation.message(for: field) != nil },
            set: { if !$0 { dictation.dismissFailure(field) } }
        )
    }
}

/// Por que o ditado não começou, com o caminho para resolver.
struct DictationNotice: View {
    let text: String

    var body: some View {
        Text("✕ \(text)")
            .font(Tokens.Fonts.caption)
            .foregroundStyle(Tokens.Colors.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: Tokens.Size.popoverList, alignment: .leading)
            .padding(Tokens.Space.s12)
    }
}

struct MicButton_Previews: PreviewProvider {
    /// Ouvinte das prévias: fica ouvindo sem nunca dizer nada, ou falha de saída.
    private struct Still: SpeechListening {
        var error: DictationError?

        func listen() -> AsyncThrowingStream<String, any Error> {
            AsyncThrowingStream { continuation in
                if let error { continuation.finish(throwing: error) }
            }
        }
    }

    private struct Sample: View {
        let title: String
        let dictation: Dictation
        var startsListening = false
        @State private var text = ""

        var body: some View {
            HStack(spacing: Tokens.Space.s12) {
                Text(title).font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textMuted)
                Spacer(minLength: 0)
                MicButton(text: $text, dictation: dictation)
            }
            .frame(width: Tokens.Size.popover)
        }
    }

    static var previews: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s12) {
            Sample(title: "Parado", dictation: Dictation(listener: Still()))
            Sample(title: "Ouvindo (clique)", dictation: Dictation(listener: Still()))
            Sample(title: "Sem permissão (clique)", dictation: Dictation(listener: Still(error: .microphoneDenied)))
            DictationNotice(text: DictationError.microphoneDenied.errorDescription ?? "")
                .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
        }
        .padding(Tokens.Space.s24)
        .background(Tokens.Colors.bg)
        .previewDisplayName("Microfone · parado, ouvindo e sem permissão")
    }
}
