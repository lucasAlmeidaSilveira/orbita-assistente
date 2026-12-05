import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Planetas (fase 9): todos os planetas por órbita, os predefinidos também, com Editar e Apagar…,
/// e o Lançar para criar um novo com o Lume. Sem modelo próprio: lê o `SystemModel`, como
/// Aguardando você.
struct PlanetsScreen: View {
    let model: SystemModel
    var onEdit: (AgentID) -> Void = { _ in }
    var onChat: (AgentID) -> Void = { _ in }
    var onLaunch: () -> Void = {}

    /// O planeta da confirmação aberta.
    @State private var deleting: AgentManifest?

    /// Uma órbita da lista e os planetas dela.
    struct Section: Equatable {
        let orbit: Orbit
        let agents: [AgentManifest]
    }

    /// As três órbitas, de dentro para fora, cada uma com os planetas na ordem do Helper (a mesma
    /// de Modelos). A órbita vazia continua na lista, como o anel continua no Órbitas.
    static func sections(_ agents: [AgentManifest]) -> [Section] {
        Orbit.allCases.map { orbit in Section(orbit: orbit, agents: agents.filter { $0.orbit == orbit }) }
    }

    private var isOnline: Bool { model.connection == .connected }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Space.s24) {
                header

                if let notice = model.notice {
                    Text(notice)
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if model.agents.isEmpty {
                    Text(emptyText)
                        .font(Tokens.Fonts.body)
                        .foregroundStyle(Tokens.Colors.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(Self.sections(model.agents), id: \.orbit) { section in
                        orbit(section)
                    }
                }
            }
            .padding(Tokens.Space.s32)
            .frame(maxWidth: Tokens.Size.planetsColumn, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Tokens.Colors.bg)
        .confirmsPlanetDeletion($deleting) { agent in
            Task { await model.deleteAgent(agent.id) }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: Tokens.Space.s16) {
            VStack(alignment: .leading, spacing: Tokens.Space.s8) {
                Text("Planetas")
                    .font(Tokens.Fonts.display())
                    .accessibilityAddTraits(.isHeader)
                Text("Cada planeta, predefinido ou lançado pelo Lume, pode ser editado por inteiro ou apagado. Um planeta novo nasce conversando com o Lume.")
                    .font(Tokens.Fonts.body)
                    .lineSpacing(Tokens.Space.s3)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Tokens.Space.s16)
            Button(action: onLaunch) {
                Label("Lançar agente", systemImage: "plus").labelStyle(.titleAndIcon)
            }
            .buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
            .disabled(!isOnline)
            .orbitaTip(isOnline ? "Criar um planeta conversando com o Lume" : "O Helper precisa estar no ar para criar agentes")
        }
    }

    private func orbit(_ section: Section) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s10) {
            HStack(spacing: Tokens.Space.s8) {
                Circle().fill(section.orbit.color).frame(width: Tokens.Size.dot, height: Tokens.Size.dot)
                HUDLabel("\(section.orbit.displayName) · \(section.agents.count)", tracking: Tokens.Tracking.legend)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isHeader)
            .accessibilityLabel("Órbita \(section.orbit.displayName), \(section.agents.count == 1 ? "1 planeta" : "\(section.agents.count) planetas")")

            VStack(spacing: 0) {
                if section.agents.isEmpty {
                    Text("Nenhum planeta nesta órbita.")
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, Tokens.Space.s14)
                }
                ForEach(Array(section.agents.enumerated()), id: \.element.id) { index, agent in
                    PlanetRow(
                        agent: agent, status: model.status(of: agent.id), isNew: model.isNew(agent.id),
                        isLocked: model.busy.contains(agent.id) || !isOnline,
                        onEdit: { onEdit(agent.id) },
                        onChat: { onChat(agent.id) },
                        onDelete: { deleting = agent }
                    )
                    .overlay(alignment: .top) { if index > 0 { RowDivider() } }
                }
            }
            .padding(.horizontal, Tokens.Space.s16)
            .background(Tokens.Colors.surface, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.borderSubtle, lineWidth: Tokens.Stroke.hairline))
        }
    }

    private var emptyText: String {
        switch model.connection {
        case .connected: "Nenhum planeta em órbita. Lance o primeiro conversando com o Lume."
        case .connecting: "Conectando ao Helper…"
        case .unavailable(let reason): "Sem o Helper não dá para ver os planetas. \(reason)"
        }
    }
}

/// Um planeta na lista: a esfera, o nome, o estado em texto com a função, o resumo, o gatilho e
/// o modelo, e os botões Editar e Apagar….
struct PlanetRow: View {
    let agent: AgentManifest
    let status: AgentStatus
    var isNew = false
    var isLocked = false
    var onEdit: () -> Void = {}
    var onChat: () -> Void = {}
    var onDelete: () -> Void = {}

    /// "Gatilho: Nova tarefa · Modelo: Claude Sonnet, esforço baixo".
    static func details(_ agent: AgentManifest) -> String {
        "Gatilho: \(agent.trigger.displayName) · Modelo: \(agent.model.displayName), \(agent.effortLine.lowercased())"
    }

    /// "Kepler, organizador, pede você, predefinido. Coloca cada tarefa no projeto certo. Gatilho:
    /// Nova tarefa. Modelo: Claude Sonnet, esforço baixo, o padrão."
    static func spokenLabel(_ agent: AgentManifest, status: AgentStatus, isNew: Bool = false) -> String {
        var parts = [agent.spokenLabel(status, isNew: isNew && status == .orbiting) + (agent.isNative ? ", predefinido." : ".")]
        if !agent.summary.isEmpty { parts.append(agent.summary) }
        parts.append("Gatilho: \(agent.trigger.displayName).")
        parts.append("Modelo: \(agent.model.displayName), esforço \(agent.spokenEffort.lowercased()).")
        return parts.joined(separator: " ")
    }

    var body: some View {
        HStack(alignment: .center, spacing: Tokens.Space.s14) {
            PlanetSphere(orbit: agent.orbit, status: status.withoutFlare, size: Tokens.Size.rowSphere)
            VStack(alignment: .leading, spacing: Tokens.Space.s4) {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s8) {
                    Text(agent.planet)
                        .font(Tokens.Fonts.bodySemibold)
                        .foregroundStyle(Tokens.Colors.textPrimary)
                        .lineLimit(1)
                    if agent.isNative { HUDLabel("Predefinido", tracking: Tokens.Tracking.legend) }
                }
                // Uma função comprida é cortada aqui: os botões não saem do lugar.
                StateLabel(manifest: agent, status: status, isNew: isNew, truncates: true)
                if !agent.summary.isEmpty {
                    Text(agent.summary)
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(Self.details(agent))
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.spokenLabel(agent, status: status, isNew: isNew))

            Button("Conversar", action: onChat)
                .buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
                .disabled(isLocked)
                .orbitaTip("Conversar com \(agent.planet)")
                .accessibilityLabel("Conversar com \(agent.planet)")
            Button("Editar", action: onEdit)
                .buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
                .disabled(isLocked)
                .orbitaTip("Abrir o editor de \(agent.planet)")
                .accessibilityLabel("Editar \(agent.planet)")
            Button("Apagar…", action: onDelete)
                .buttonStyle(.orbita(.danger, height: Tokens.Size.buttonBar))
                .disabled(isLocked)
                .orbitaTip("Apagar \(agent.planet) de vez, depois de confirmar")
                .accessibilityLabel(PlanetDeletion.button(agent))
        }
        .padding(.vertical, Tokens.Space.s14)
    }
}

#if DEBUG
struct PlanetsScreen_Previews: PreviewProvider {
    @MainActor
    private static func screen(_ sample: DemoSystem = .design, helperProblem: String? = nil) -> some View {
        let model = SystemModel(client: DemoRuntimeClient(sample: sample), registerHelper: { helperProblem })
        model.start()
        return PlanetsScreen(model: model)
            .frame(width: Tokens.Size.windowDefault.width - Tokens.Size.sidebar, height: Tokens.Size.windowDefault.height)
            .foregroundStyle(Tokens.Colors.textPrimary)
            .preferredColorScheme(.dark)
    }

    private static let empty: DemoSystem = {
        var sample = DemoSystem.design
        sample.agents = []
        sample.trajectories = []
        sample.approvals = []
        return sample
    }()

    static var previews: some View {
        screen().previewDisplayName("Planetas · quatro planetas")
        screen(.crowded).previewDisplayName("Planetas · órbitas cheias")
        screen(empty).previewDisplayName("Planetas · nenhum planeta")
        screen(helperProblem: "O Helper do Órbita não respondeu.").previewDisplayName("Planetas · Helper fora do ar")
        if let kepler = DemoSystem.design.agents.first(where: { $0.id == AgentID("kepler") }) {
            PlanetRow(agent: kepler, status: .waitingForYou)
                .padding(.horizontal, Tokens.Space.s16)
                .frame(width: Tokens.Size.planetsColumn)
                .background(Tokens.Colors.surface)
                .preferredColorScheme(.dark)
                .previewDisplayName("Planetas · linha pedindo você")
        }
    }
}
#endif
