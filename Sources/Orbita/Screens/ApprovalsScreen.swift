import SwiftUI
import OrbitaCore
import OrbitaDesign

/// "Aguardando você" (fase 6, decisão 3): os pedidos que os agentes não fazem sem a sua
/// confirmação. É para onde levam o "Ver todos" da barra de menus e a notificação de um pedido.
struct ApprovalsScreen: View {
    let model: SystemModel
    var onLog: (AgentID) -> Void = { _ in }

    private var approvals: [ApprovalRequest] { model.snapshot.pendingApprovals }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Space.s24) {
                VStack(alignment: .leading, spacing: Tokens.Space.s8) {
                    Text("Aguardando você")
                        .font(Tokens.Fonts.display())
                        .accessibilityAddTraits(.isHeader)
                    Text("O que os agentes não fazem sem a sua confirmação. Aprovar publica o que foi proposto; recusar descarta, e a decisão fica no log.")
                        .font(Tokens.Fonts.body)
                        .lineSpacing(Tokens.Space.s3)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let notice = model.notice {
                    Text(notice)
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if approvals.isEmpty {
                    Text(emptyText)
                        .font(Tokens.Fonts.body)
                        .foregroundStyle(Tokens.Colors.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: Tokens.Space.s10) {
                        ForEach(approvals) { approval in
                            ApprovalRow(
                                approval: approval, agent: model.agents.first { $0.id == approval.agent },
                                isBusy: model.busy.contains(approval.agent),
                                resolve: { approve in Task { await model.resolve(approval, approve: approve) } },
                                onLog: { onLog(approval.agent) }
                            )
                        }
                    }
                }
            }
            .padding(Tokens.Space.s32)
            .frame(maxWidth: Tokens.Size.approvalsColumn, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Tokens.Colors.bg)
    }

    private var emptyText: String {
        switch model.connection {
        case .connected: "Nada esperando por você. Quando um agente precisar da sua confirmação, o pedido aparece aqui."
        case .connecting: "Conectando ao Helper…"
        case .unavailable(let reason): "Sem o Helper não dá para ver os pedidos. \(reason)"
        }
    }
}

/// Um pedido na lista: quem pede, o quê, quando, e os dois botões.
struct ApprovalRow: View {
    let approval: ApprovalRequest
    let agent: AgentManifest?
    let isBusy: Bool
    let resolve: (Bool) -> Void
    var onLog: () -> Void = {}

    private var planet: String { agent?.planet ?? approval.agent.rawValue.capitalized }

    private var when: String {
        DayLabel.text(for: approval.createdAt, relativeTo: Date()) + " " + DayLabel.time(approval.createdAt)
    }

    var body: some View {
        HStack(alignment: .center, spacing: Tokens.Space.s14) {
            // Sem o arco de "pede você": aqui todos pedem, e o texto e a cor do cartão já dizem isso.
            PlanetSphere(orbit: agent?.orbit ?? .projetos, size: Tokens.Size.lumeAvatar)
            VStack(alignment: .leading, spacing: Tokens.Space.s4) {
                HStack(spacing: Tokens.Space.s8) {
                    HUDLabel("◐ \(planet) pede", color: Tokens.Colors.attention, tracking: Tokens.Tracking.legend)
                    HUDLabel(when, tracking: Tokens.Tracking.legend)
                }
                Text(approval.title)
                    .font(Tokens.Fonts.bodyMedium)
                    .foregroundStyle(Tokens.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let notice = approval.notice {
                    Text(notice)
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.attention)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(planet) pede: \(approval.title). \(approval.notice ?? "") \(when)")

            Button("Ver no log", action: onLog)
                .buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
                .orbitaTip("Abrir as decisões de \(planet) no log")
            Button("Recusar") { resolve(false) }
                .buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
            Button("Aprovar") { resolve(true) }
                .buttonStyle(.orbita(.attention, height: Tokens.Size.buttonBar))
        }
        .disabled(isBusy)
        .padding(.horizontal, Tokens.Space.s16)
        .padding(.vertical, Tokens.Space.s14)
        .background(Tokens.Colors.attentionBg, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.attentionBorder, lineWidth: Tokens.Stroke.hairline))
    }
}

#if DEBUG
struct ApprovalsScreen_Previews: PreviewProvider {
    @MainActor
    private static func screen(_ sample: DemoSystem = .design, helperProblem: String? = nil) -> some View {
        let model = SystemModel(client: DemoRuntimeClient(sample: sample), registerHelper: { helperProblem })
        model.start()
        return ApprovalsScreen(model: model)
            .frame(width: Tokens.Size.windowDefault.width - Tokens.Size.sidebar, height: Tokens.Size.windowDefault.height)
            .foregroundStyle(Tokens.Colors.textPrimary)
            .preferredColorScheme(.dark)
    }

    private static let empty: DemoSystem = {
        var sample = DemoSystem.design
        sample.approvals = []
        return sample
    }()

    static var previews: some View {
        screen().previewDisplayName("Aguardando você · um pedido")
        screen(empty).previewDisplayName("Aguardando você · vazio")
        screen(helperProblem: "O Helper do Órbita não respondeu.").previewDisplayName("Aguardando você · Helper fora do ar")
    }
}
#endif
