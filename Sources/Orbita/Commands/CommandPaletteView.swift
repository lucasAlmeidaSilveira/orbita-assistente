import SwiftUI
import OrbitaCore
import OrbitaDesign

/// O que a view do painel de comando pede ao modelo dele: o texto, os resultados, a linha escolhida
/// e a execução.
@MainActor
protocol CommandPalette: AnyObject, Observable {
    var query: String { get set }
    var results: [Command] { get }
    var selected: Command? { get }
    /// Por que o último comando não deu certo. O painel fica aberto para você ler.
    var problem: String? { get }
    /// Um comando em andamento: Enter não dispara outro.
    var isRunning: Bool { get }
    /// Sobe a cada abertura: a view põe o foco no campo.
    var openings: Int { get }
    var isOnline: Bool { get }
    /// Fecha o painel.
    var close: @MainActor () -> Void { get set }
    func opened() async
    func move(_ delta: Int)
    func run(_ command: Command?) async
}

/// O painel de comando: campo com a estrela do Lume, até 8 linhas e a linha de atalhos.
/// É a mesma view no painel ⌥Espaço e no ⌘K da janela.
struct CommandPaletteView<Model: CommandPalette>: View {
    @Bindable var model: Model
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
        case .approval, .proposal: Tokens.Colors.attention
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
    private static func palette(_ query: String = "", sample: DemoSystem = .design, helperProblem: String? = nil) -> some View {
        let system = SystemModel(client: DemoRuntimeClient(sample: sample), registerHelper: { helperProblem })
        system.start()
        let model = CommandPaletteModel(system: system, links: TrajectoryModel(system: system))
        model.query = query
        return CommandPaletteView(model: model).padding(Tokens.Space.s24).background(Tokens.Colors.bg)
    }

    @MainActor
    private static func company(_ query: String = "") -> some View {
        let company = CompanyModel(client: DemoCompanyClient())
        let model = CompanyCommandModel(company: company)
        model.query = query
        return CommandPaletteView(model: model)
            .padding(Tokens.Space.s24)
            .background(Tokens.Colors.bg)
            .task { company.start() }
    }

    static var previews: some View {
        company().previewDisplayName("Empresa · comandos sem texto")
        company("io").previewDisplayName("Empresa · busca com resultados")
        company("crie um agente que cuide das notas fiscais").previewDisplayName("Empresa · pedir ao Lume")
        palette().previewDisplayName("Comandos · sem texto")
        palette("kepler").previewDisplayName("Comandos · busca com resultados")
        palette("ligar", sample: .linked).previewDisplayName("Comandos · ligar")
        palette("resuma as mensagens da Ana toda sexta").previewDisplayName("Comandos · pedir ao Lume")
        palette(helperProblem: "O Helper do Órbita não respondeu.").previewDisplayName("Comandos · Helper fora do ar")
    }
}
#endif
