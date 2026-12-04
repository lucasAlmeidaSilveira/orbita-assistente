import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Sistema: o grafo de órbitas e, à direita, o inspetor do planeta selecionado.
struct SystemScreen: View {
    let model: SystemModel
    let flow: FlowModel
    var onConfigure: (AgentID) -> Void = { _ in }
    var onLog: (AgentID) -> Void = { _ in }
    /// O que você digitou na barra do Lume: abre Lançar com essa mensagem.
    var onLume: (String) -> Void = { _ in }

    /// Grafo ou inspetor: o Enter do grafo leva ao inspetor, e o Esc do inspetor volta.
    @FocusState private var focus: SystemFocus?
    /// A última parada que a pessoa escolheu, para devolver o foco a ela depois de trocar de modo.
    @State private var lastFocus = SystemFocus.lume
    /// O modo em que o foco já assentou; `nil` enquanto a janela abre.
    @State private var settledMode: SystemMode?

    var body: some View {
        HStack(spacing: 0) {
            switch model.mode {
            case .orbitas:
                OrbitsView(model: model, focus: $focus, onLume: onLume)
            case .fluxo:
                FlowView(model: flow, focus: $focus, onLume: onLume)
                    .onDisappear { flow.selectedTrajectory = nil }
            }
            Group {
                if model.mode == .fluxo, let trajectory = flow.selected {
                    TrajectoryInspector(model: flow, trajectory: trajectory, focus: $focus)
                } else if let agent = model.selectedAgent {
                    InspectorView(model: model, agent: agent, focus: $focus, onConfigure: onConfigure, onLog: onLog)
                } else {
                    VStack(alignment: .leading, spacing: Tokens.Space.s8) {
                        HUDLabel("Inspetor").accessibilityAddTraits(.isHeader)
                        Text("Selecione um planeta para ver o que ele escuta, decide e produz.")
                            .font(Tokens.Fonts.body)
                            .foregroundStyle(Tokens.Colors.textTertiary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(Tokens.Space.s20)
                }
            }
            .frame(width: Tokens.Size.inspector)
            .background(Tokens.Colors.bgChrome)
            .overlay(alignment: .leading) { Hairline(axis: .vertical) }
        }
        // A chave e o acesso mudam em Modelos, e o Helper não avisa a outra tela: o aviso do menu
        // de modelo do inspetor lê o estado de novo ao abrir o Sistema. Só lê, não chama o modelo.
        .task { await model.loadProviders() }
        // Com o modo recém-trocado, quem mexeu no foco foi a troca de tela, não a pessoa: não conta.
        .onChange(of: focus) { if let focus, model.mode == settledMode { lastFocus = focus } }
        // Ao abrir: o grafo é a primeira parada da tela e o macOS dá o foco a ele. O foco começa
        // na barra do Lume, como sempre: quem abre o app e digita continua falando com o Lume, e
        // um espaço ou um L digitado sem querer não pausa nem liga ninguém. A escolha do macOS
        // pode vir depois da primeira tentativa: confere por meio segundo. Foco fora daqui (o ⌘K
        // aberto) não é tirado.
        // Ao trocar de modo: a tela é outra, e o foco iria sozinho para a parada seguinte (o
        // inspetor, onde uma seta e um Espaço mudariam a autonomia). Volta para onde estava: o
        // seletor, para quem trocou pelo teclado.
        .task(id: model.mode) {
            let isOpening = settledMode == nil
            let target = isOpening ? SystemFocus.lume : lastFocus
            for _ in 0..<5 {
                if isOpening {
                    if focus == .graph { focus = target }
                } else if focus == target {
                    break
                } else {
                    focus = target
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            settledMode = model.mode
        }
    }
}

/// Inspetor do agente: estado, o que escuta, autonomia, modelo, gatilho, saídas e decisões recentes.
struct InspectorView: View {
    let model: SystemModel
    let agent: AgentManifest
    /// O Enter do grafo põe o foco em "Autonomia", o primeiro controle que o teclado alcança.
    let focus: FocusState<SystemFocus?>.Binding
    var onConfigure: (AgentID) -> Void = { _ in }
    var onLog: (AgentID) -> Void = { _ in }

    /// A tela de configuração desta fase é a de quem escuta o WhatsApp.
    private var isConfigurable: Bool {
        agent.sources.contains { $0.source == .whatsapp }
    }

    private var status: AgentStatus { model.status(of: agent.id) }
    /// Recém-lançado e ainda sem decisão: esfera âmbar e "● NOVO" (Lançar · 3).
    private var isNew: Bool { model.isNew(agent.id) && status == .orbiting }
    private var isBusy: Bool { model.busy.contains(agent.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s18) {
            header
            Text(isNew ? "\(agent.summary) Lançado agora." : agent.summary)
                .font(Tokens.Fonts.body)
                .lineSpacing(Tokens.Space.s3)
                .foregroundStyle(Tokens.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            if let problem {
                Text(problem)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(Tokens.Space.s10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.dangerBorder, lineWidth: Tokens.Stroke.hairline))
            }

            section("Escutando") {
                FlowLayout {
                    ForEach(listening, id: \.self) { Chip($0) }
                    Chip("+ Adicionar", isAction: true)
                        .opacity(Tokens.Opacity.disabled)
                        .help("Editar o que o agente escuta chega numa próxima fase")
                        .accessibilityHidden(true)
                }
            }

            section("Autonomia") {
                SegmentedControl(
                    "Autonomia",
                    options: Autonomy.allCases.map { .init($0, $0.displayName) },
                    selection: Binding(
                        get: { agent.autonomy },
                        set: { autonomy in Task { await model.setAutonomy(agent.id, autonomy) } }
                    )
                )
                // Não desliga durante o pedido: desligado, perderia o foco do teclado de quem acabou
                // de confirmar com Espaço. O modelo já recusa a segunda mudança até a primeira voltar.
                .focused(focus, equals: .inspector)
            }

            HStack(spacing: Tokens.Space.s10) {
                modelMenu
                FieldCard("Gatilho", value: agent.trigger.displayName, fillsHeight: true)
            }
            // Os dois cartões com a mesma altura, como na grade do design.
            .fixedSize(horizontal: false, vertical: true)

            section("Luas · saídas") {
                ForEach(agent.outputs.sorted { $0.rawValue < $1.rawValue }, id: \.self) { output in
                    row {
                        Circle().fill(Tokens.Colors.moon).frame(width: Tokens.Size.moon, height: Tokens.Size.moon)
                        Text(output.outputName)
                    }
                }
                ForEach(model.feeds(of: agent.id)) { target in
                    row {
                        Image(systemName: "arrow.right")
                            .font(Tokens.Fonts.iconArrow)
                            .foregroundStyle(Tokens.Colors.accent)
                        Text("Alimenta \(target.planet)")
                    }
                }
            }

            section("Raciocínio recente") {
                if model.recentDecisions.isEmpty {
                    Text(isNew
                        ? "Nenhuma mensagem nova desde o lançamento. A primeira decisão aparece aqui."
                        : "Nenhuma decisão registrada ainda.")
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textMuted)
                } else {
                    ForEach(model.recentDecisions) { DecisionRow(decision: $0) }
                }
            }

            Spacer(minLength: 0)

            HStack(spacing: Tokens.Space.s8) {
                Button("Editar manifesto") { onConfigure(agent.id) }
                    .buttonStyle(.orbita(.secondary, fillsWidth: true))
                    .disabled(!isConfigurable)
                    .help(isConfigurable
                        ? "Conexão, quem escutar, projetos e regras do \(agent.planet)"
                        : "A edição deste tipo de agente chega numa próxima fase")
                Button("Ver log") { onLog(agent.id) }
                    .buttonStyle(.orbita(.secondary, fillsWidth: true))
                    .help("Decisões do \(agent.planet), com correção")
            }
        }
        .padding(Tokens.Space.s20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        // Esc devolve o foco ao grafo.
        .onExitCommand { focus.wrappedValue = .graph }
    }

    /// O cartão "Modelo" abre o menu do modelo e do esforço, o mesmo de Modelos (fase 9). Vale na
    /// próxima decisão, como a autonomia: não precisa abrir outra tela.
    private var modelMenu: some View {
        let warning = model.accessWarning(for: agent.model.provider)
        return Menu {
            Section("Modelo") {
                ModelChoices(current: agent.model, choices: model.modelChoices, warning: warning) { picked in
                    Task { await model.setModel(agent.id, picked) }
                }
            }
            Section("Esforço") {
                EffortChoices(agent: agent) { level in Task { await model.setEffort(agent.id, level) } }
            }
        } label: {
            FieldCard("Modelo", value: agent.model.displayName, detail: agent.effortLine, showsMenuIndicator: true, fillsHeight: true)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .disabled(isBusy || model.connection != .connected)
        .help("Modelo e esforço de raciocínio. Vale na próxima decisão.")
        .accessibilityLabel("Modelo de \(agent.planet)")
        .accessibilityValue(
            [agent.model.displayName, "esforço \(agent.spokenEffort.lowercased())", warning?.lowercased()]
                .compactMap { $0 }.joined(separator: ", ")
        )
    }

    private var header: some View {
        HStack(spacing: Tokens.Space.s14) {
            if isNew {
                NewPlanetSphere(size: Tokens.Size.planetHeader, glows: true)
            } else {
                PlanetSphere(orbit: agent.orbit, status: status == .waitingForYou ? .orbiting : status, size: Tokens.Size.planetHeader)
            }
            VStack(alignment: .leading, spacing: Tokens.Space.s4) {
                HUDLabel("\(agent.role) · Órbita \(agent.orbit.displayName)", color: Tokens.Colors.accent)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(agent.planet)
                    .font(Tokens.Fonts.inspectorName)
                    .accessibilityAddTraits(.isHeader)
                if isNew {
                    HUDLabel("\(status.symbol) Novo", color: Tokens.Colors.accent, tracking: Tokens.Tracking.planet)
                } else {
                    StateLabel(status: status, orbit: agent.orbit)
                    // "VOLTA 00:00 · 37 SEM DECISÃO": o orçamento esgotado diz quando acaba e o que ficou de fora.
                    if status == .budgetExceeded, let pause = model.budgetPause(of: agent.id) {
                        HUDLabel(UsagePresentation.pause(pause), color: Tokens.Colors.danger, tracking: Tokens.Tracking.planet)
                            .accessibilityLabel(UsagePresentation.spokenPause(pause))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            OrbitaToggle(
                isOn: Binding(
                    get: { agent.isEnabled },
                    // O interruptor só muda quando o Helper confirma e o estado novo volta por aviso.
                    set: { isEnabled in Task { await model.setEnabled(agent.id, isEnabled) } }
                ),
                label: agent.isEnabled ? "Agente em órbita (ativo)" : "Agente em eclipse (pausado)"
            )
            .disabled(isBusy)
        }
    }

    /// O que impede o agente de trabalhar, em palavras: falha, orçamento, provedor sem adaptador
    /// ou erro da última ação.
    private var problem: String? {
        if let notice = model.notice { return notice }
        if case .failing(let reason) = status { return reason }
        if status == .budgetExceeded {
            return "Gastou os \(UsagePresentation.number(agent.budget.maxTokensPerDay)) tokens de hoje e parou de decidir. "
                + "Volta sozinho à meia-noite; para voltar antes, suba o limite em Modelos."
        }
        if !model.isProviderAvailable(agent.model.provider) {
            return "O provedor \(agent.model.provider.screenName) ainda não está disponível nesta versão: este agente não decide nada por enquanto."
        }
        return nil
    }

    private var listening: [String] {
        agent.sources.map(\.source.displayName) + agent.filters.map(\.chipTitle)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s8) {
            HUDLabel(title).accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func row(@ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: Tokens.Space.s10) { content() }
            .font(Tokens.Fonts.body)
            .padding(.horizontal, Tokens.Space.s12)
            .frame(maxWidth: .infinity, minHeight: Tokens.Size.navItem, alignment: .leading)
            .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
            .accessibilityElement(children: .combine)
    }
}

private struct DecisionRow: View {
    let decision: Decision

    private static let clock = Date.VerbatimFormatStyle(
        format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
        timeZone: .current, calendar: .current
    )

    var body: some View {
        let isQuiet = decision.verdict == .ignored
        let tone: Color = switch decision.verdict {
        case .failed: Tokens.Colors.danger
        case .needsApproval: Tokens.Colors.attention
        case .ignored: Tokens.Colors.textTertiary
        default: Tokens.Colors.accent
        }
        HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s10) {
            Text(decision.createdAt.formatted(Self.clock))
                .font(Tokens.Fonts.mono12)
                .foregroundStyle(Tokens.Colors.textMuted)
            Text("\(Text(decision.verdict.title).fontWeight(.medium).foregroundStyle(tone)) · \(decision.error ?? decision.summary)")
                .font(Tokens.Fonts.caption)
                .lineSpacing(Tokens.Space.s2)
                .foregroundStyle(isQuiet ? Tokens.Colors.textTertiary : Tokens.Colors.textSecondary)
                .lineLimit(3)
        }
        .accessibilityElement(children: .combine)
    }
}

#if DEBUG
struct InspectorView_Previews: PreviewProvider {
    @MainActor
    private static func screen(select id: String, sample: DemoSystem = .design) -> some View {
        let model = SystemModel(client: DemoRuntimeClient(sample: sample))
        model.start()
        model.selection = AgentID(id)
        return SystemScreen(model: model, flow: FlowModel(system: model))
            .frame(width: Tokens.Size.windowDefault.width - Tokens.Size.sidebar, height: Tokens.Size.windowDefault.height - Tokens.Size.header)
    }

    static var previews: some View {
        screen(select: "proxima").previewDisplayName("Inspetor · em órbita")
        screen(select: "kepler").previewDisplayName("Inspetor · pede você")
        screen(select: "hypatia").previewDisplayName("Inspetor · eclipse")
        screen(select: "proxima", sample: .budgetExhausted).previewDisplayName("Inspetor · orçamento esgotado")
        screen(select: "hypatia", sample: {
            // Um provedor sem adaptador nesta versão: o inspetor avisa em vez de deixar ligar.
            var sample = DemoSystem.design
            if let index = sample.agents.firstIndex(where: { $0.id == AgentID("hypatia") }) {
                sample.agents[index].model = ModelRef(provider: .openai, model: "gpt")
            }
            return sample
        }()).previewDisplayName("Inspetor · provedor indisponível")
        launched().previewDisplayName("Sistema · Draugr recém-lançado, com Desfazer")
        fluxo(select: nil).previewDisplayName("Fluxo · agente selecionado")
        fluxo(select: "draugr").previewDisplayName("Fluxo · trajetória Draugr → Kepler")
    }

    /// O Fluxo do design, com o inspetor do agente ou o da trajetória que sai de `origin` para o Kepler.
    @MainActor
    private static func fluxo(select origin: String?) -> some View {
        let model = SystemModel(client: DemoRuntimeClient(sample: .flow))
        model.mode = .fluxo
        model.start()
        let flow = FlowModel(system: model, defaults: UserDefaults(suiteName: "orbita-assistente.preview") ?? .standard)
        return SystemScreen(model: model, flow: flow)
            .frame(width: Tokens.Size.windowDefault.width - Tokens.Size.sidebar, height: Tokens.Size.windowDefault.height - Tokens.Size.header)
            .task {
                guard let origin else { return }
                while model.snapshot.trajectories.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
                flow.selectedTrajectory = model.snapshot.trajectories.first { $0.from == .agent(AgentID(origin)) && $0.to == AgentID("kepler") }?.id
            }
    }

    /// Lançar · 3: o Draugr entra em órbita ligado ao Kepler.
    @MainActor
    private static func launched() -> some View {
        let client = DemoRuntimeClient()
        let model = SystemModel(client: client)
        model.start()
        return SystemScreen(model: model, flow: FlowModel(system: model))
            .frame(width: Tokens.Size.windowDefault.width - Tokens.Size.sidebar, height: Tokens.Size.windowDefault.height - Tokens.Size.header)
            .task {
                var draugr = DemoLume.draugr(answered: true)
                draugr.isEnabled = true
                let kepler = Trajectory(from: .agent(draugr.id), to: AgentID("kepler"), carries: [.task])
                _ = await client.send(.launch(draugr, trajectories: [kepler]))
                await model.didLaunch(draugr, detail: "entrou em órbita · escutando Grupo Produção")
            }
    }
}
#endif
