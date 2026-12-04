import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Fontes (`docs/design/fontes.png`): de onde vem o que os agentes recebem. Um cartão por fonte,
/// numa coluna de 760 pt. Aberta, a hora dos limites anda a cada 30 s e a leitura
/// velha (mais de 30 s) é refeita; escondida, nada roda.
struct SourcesScreen: View {
    let model: SourcesModel
    var onOpenFlow: () -> Void = {}
    var onOpenConnection: (AgentID) -> Void = { _ in }

    var body: some View {
        let plan = model.plan
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Space.s24) {
                VStack(alignment: .leading, spacing: Tokens.Space.s8) {
                    Text(SourcesPresentation.title)
                        .font(Tokens.Fonts.display())
                        .accessibilityAddTraits(.isHeader)
                    Text(SourcesPresentation.lede)
                        .font(Tokens.Fonts.body)
                        .lineSpacing(Tokens.Space.s3)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                ClaudeCodeSourceCard(
                    state: plan.state, now: plan.now, isRequesting: plan.isRequesting, notice: plan.notice,
                    routes: model.routes,
                    actions: .init(
                        connect: { Task { await model.connect() } },
                        disconnect: { Task { await model.disconnect() } },
                        refresh: { Task { await model.refreshNow() } },
                        preferences: { preferences in Task { await model.setPreferences(preferences) } },
                        openFlow: onOpenFlow
                    )
                )
                .disabled(model.system.connection != .connected)

                let listener = model.whatsappListener
                WhatsAppSourceCard(status: model.whatsapp, listener: listener?.planet) {
                    if let listener { onOpenConnection(listener.id) }
                }
            }
            // A coluna de 760 é a dos cartões; o respiro de 32 fica em volta (`fontes.html`).
            .frame(maxWidth: Tokens.Size.modelsColumn, alignment: .leading)
            .padding(Tokens.Space.s32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Tokens.Colors.bg)
        .background(WindowVisibility { isVisible in
            isVisible ? plan.sourcesDidOpen() : plan.sourcesDidClose()
        })
        .task(id: model.system.connection == .connected) { await model.loadWhatsApp() }
        .task { await model.follow(model.system.hub.stream()) }
    }
}

#if DEBUG
struct SourcesScreen_Previews: PreviewProvider {
    @MainActor
    private static func screen(_ plan: DemoSystem.PlanSample = .normal) -> some View {
        var sample = DemoSystem.design
        sample.plan = DemoSystem.plan(plan)
        let system = SystemModel(client: DemoRuntimeClient(sample: sample))
        let usage = PlanUsageModel(system: system)
        usage.start()
        system.start()
        return SourcesScreen(model: SourcesModel(system: system, plan: usage))
            .frame(width: 1000, height: 900)
            .preferredColorScheme(.dark)
    }

    static var previews: some View {
        screen().previewDisplayName("Fontes · conectado")
        screen(.elevated).previewDisplayName("Fontes · elevado")
        screen(.errorWithNumbers).previewDisplayName("Fontes · erro com números")
        screen(.error).previewDisplayName("Fontes · sem leitura")
        screen(.loading).previewDisplayName("Fontes · lendo")
        screen(.disconnected).previewDisplayName("Fontes · desconectado")
    }
}
#endif
