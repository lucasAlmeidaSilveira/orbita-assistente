import SwiftUI
import OrbitaCore
import OrbitaDesign

/// O painel de comando: campo com a estrela do Lume, até 8 linhas e a linha de atalhos.
/// É a mesma view no painel ⌥Espaço e no ⌘K da janela.
struct CommandPaletteView: View {
    @Bindable var model: CommandPaletteModel
    var dictation = Dictation.shared
    @FocusState private var isFocused: Bool
    /// O campo do microfone deste painel: o rodapé só mostra a falha dele, não a de outro campo do app.
    @State private var micField = UUID()

    var body: some View {
        let results = model.results
        let selected = model.selected
        VStack(spacing: 0) {
            field
            Hairline(axis: .horizontal)
            VStack(spacing: 0) {
                ForEach(results) { command in
                    CommandRow(command: command, isSelected: command == selected) {
                        Task { await model.run(command) }
                    }
                }
            }
            .disabled(model.isRunning)
            Hairline(axis: .horizontal)
            footer
        }
        .frame(width: Tokens.Size.commandPalette)
        .background(Tokens.Colors.surfaceRaised)
        .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.borderStrong, lineWidth: Tokens.Stroke.hairline))
        .foregroundStyle(Tokens.Colors.textPrimary)
        .preferredColorScheme(.dark)
        // A cada abertura o campo volta a ter o foco: o painel é reaproveitado.
        .onChange(of: model.openings, initial: true) {
            isFocused = true
            // A falha do ditado da abertura anterior não volta com o painel.
            dictation.dismissFailure(micField)
        }
    }

    private var field: some View {
        HStack(spacing: Tokens.Space.s12) {
            LumeStar(size: Tokens.Size.lumeBar)
            TextField("", text: $model.query, prompt: Text("Buscar ou comandar…").foregroundStyle(Tokens.Colors.textMuted))
                .textFieldStyle(.plain)
                .font(Tokens.Fonts.bodyLarge)
                .lineLimit(1)
                .focused($isFocused)
                .onSubmit {
                    dictation.stop()
                    Task { await model.run(nil) }
                }
                .onKeyPress(.downArrow) {
                    model.move(1)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    model.move(-1)
                    return .handled
                }
                .onKeyPress(.escape) {
                    dictation.stop()
                    model.close()
                    return .handled
                }
                // O painel cobre a tela: o Tab não leva o foco para o que está por baixo dele.
                .onKeyPress(.tab) { .handled }
                .accessibilityLabel("Buscar ou comandar")
                .accessibilityHint("Seta para baixo e para cima escolhem; Enter executa; Esc fecha")
            // O motivo de o ditado não começar vai no rodapé: um balão tiraria o foco do painel e o fecharia.
            MicButton(text: $model.query, dictation: dictation, showsFailure: false, id: micField)
        }
        .padding(.leading, Tokens.Space.s16)
        .padding(.trailing, Tokens.Space.s8)
        .frame(height: Tokens.Size.commandBar)
    }

    private var footer: some View {
        HStack(spacing: Tokens.Space.s12) {
            if let problem = model.problem ?? dictation.message(for: micField) {
                Text("✕ \(problem)")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .lineLimit(1)
                    .orbitaTip(problem)
            } else {
                Text("↑↓ escolher  ·  ↵ executar  ·  esc fechar")
                    .font(Tokens.Fonts.mono11)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
            if !model.isOnline {
                HUDLabel("✕ Helper fora do ar", color: Tokens.Colors.attention, tracking: Tokens.Tracking.legend)
            }
        }
        .padding(.horizontal, Tokens.Space.s16)
        .frame(height: Tokens.Size.commandFooter)
        .background(Tokens.Colors.bgChrome)
    }
}

/// Uma linha do painel: o assunto, o título e o detalhe. A escolhida tem fundo e a marca "↵".
private struct CommandRow: View {
    let command: Command
    let isSelected: Bool
    let run: () -> Void

    private var kindColor: Color {
        switch command.kind {
        case .lume: Tokens.Colors.lumeTitle
        case .proposal: Tokens.Colors.attention
        default: Tokens.Colors.textMuted
        }
    }

    var body: some View {
        Button(action: run) {
            HStack(spacing: Tokens.Space.s12) {
                HUDLabel(command.kind.rawValue, color: kindColor, tracking: Tokens.Tracking.legend)
                    .frame(width: Tokens.Size.commandKind, alignment: .leading)
                Text(command.title)
                    .font(isSelected ? Tokens.Fonts.bodyLargeMedium : Tokens.Fonts.bodyLarge)
                    .lineLimit(1)
                    .layoutPriority(1)
                if let detail = command.detail {
                    Text(detail)
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: Tokens.Space.s8)
                if isSelected {
                    Text("↵")
                        .font(Tokens.Fonts.mono11)
                        .foregroundStyle(Tokens.Colors.textSecondary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, Tokens.Space.s16)
            .frame(height: Tokens.Size.commandRow)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Tokens.Colors.surfaceSelected : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(command.spokenLabel)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

#if DEBUG
struct CommandPaletteView_Previews: PreviewProvider {
    @MainActor
    private static func company(_ query: String = "") -> some View {
        let company = CompanyModel(client: DemoCompanyClient())
        let model = CommandPaletteModel(company: company)
        model.query = query
        return CommandPaletteView(model: model)
            .padding(Tokens.Space.s24)
            .background(Tokens.Colors.bg)
            .task { company.start() }
    }

    @MainActor
    private static var offline: some View {
        CommandPaletteView(model: CommandPaletteModel(company: CompanyModel(client: DeadCompanyClient())))
            .padding(Tokens.Space.s24)
            .background(Tokens.Colors.bg)
    }

    static var previews: some View {
        company().previewDisplayName("Comandos · sem texto")
        company("io").previewDisplayName("Comandos · busca com resultados")
        company("crie um agente que cuide das notas fiscais").previewDisplayName("Comandos · pedir ao Lume")
        offline.previewDisplayName("Comandos · Helper fora do ar")
    }
}
#endif
