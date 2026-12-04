import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Fontes (`docs/design/fontes.png`): de onde vem o que os agentes recebem. Um cartão por fonte,
/// numa coluna de 760 pt. Aberta, a hora dos limites anda a cada 30 s e a leitura
/// velha (mais de 30 s) é refeita; escondida, nada roda. Com o Orbita antigo instalado, o aviso
/// dele fica no alto (ou, depois de "Agora não", numa linha no fim).
struct SourcesScreen: View {
    let model: SourcesModel
    /// Abre o Sistema, onde as ligações da fonte Claude Code aparecem e mudam.
    var onOpenSystem: () -> Void = {}
    var onOpenConnection: (AgentID) -> Void = { _ in }
    @State private var confirmsRetire = false
    private static let end = "fim"

    var body: some View {
        let plan = model.plan
        let legacy = model.legacy
        ScrollViewReader { proxy in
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

                    if legacy.showsTrashedNote {
                        LegacyAppTrashedNote()
                    } else if legacy.showsNotice {
                        LegacyAppNotice(
                            phase: legacy.noticePhase, login: model.loginItem.offer,
                            retire: { confirmsRetire = true }, dismiss: { legacy.dismiss() }
                        )
                        .onAppear { legacy.noticeDidAppear() }
                    }

                    ClaudeCodeSourceCard(
                        state: plan.state, now: plan.now, isRequesting: plan.isRequesting, notice: plan.notice,
                        routes: model.routes,
                        actions: .init(
                            connect: { Task { await model.connect() } },
                            disconnect: { Task { await model.disconnect() } },
                            refresh: { Task { await model.refreshNow() } },
                            preferences: { preferences in Task { await model.setPreferences(preferences) } },
                            openSystem: onOpenSystem
                        )
                    )
                    .disabled(model.system.connection != .connected)

                    let listener = model.whatsappListener
                    WhatsAppSourceCard(status: model.whatsapp, listener: listener?.planet) {
                        if let listener { onOpenConnection(listener.id) }
                    }

                    if legacy.showsLine {
                        LegacyAppLine(phase: legacy.noticePhase) { confirmsRetire = true }
                    }
                }
                // A coluna de 760 é a dos cartões; o respiro de 32 fica em volta (`fontes.html`).
                .frame(maxWidth: Tokens.Size.modelsColumn, alignment: .leading)
                .padding(Tokens.Space.s32)
                .frame(maxWidth: .infinity, alignment: .leading)
                Color.clear.frame(height: 0).id(Self.end)
            }
            .task {
                // `--scroll=fim`: capturar o fim da tela (a linha do Orbita antigo) sem rolar à mão.
                guard LaunchOptions.current.scroll == "fim" else { return }
                try? await Task.sleep(for: .milliseconds(300))
                proxy.scrollTo(Self.end, anchor: .bottom)
            }
        }
        .background(Tokens.Colors.bg)
        .background(WindowVisibility { isVisible in
            isVisible ? plan.sourcesDidOpen() : plan.sourcesDidClose()
        })
        .task(id: model.system.connection == .connected) { await model.loadWhatsApp() }
        .task { await model.follow(model.system.hub.stream()) }
        .onAppear {
            legacy.refresh()
            model.loginItem.reload()
        }
        // A confirmação é o alerta do sistema, com Cancelar no Esc.
        .alert(LegacyAppPresentation.confirmTitle, isPresented: $confirmsRetire) {
            Button(LegacyAppPresentation.confirm) { Task { await legacy.retire() } }
            Button(LegacyAppPresentation.cancel, role: .cancel) {}
        } message: {
            Text(LegacyAppPresentation.confirmMessage(path: legacy.path))
        }
    }
}

#if DEBUG
struct SourcesScreen_Previews: PreviewProvider {
    @MainActor
    private static func screen(_ plan: DemoSystem.PlanSample = .normal, legacy: LegacyAppModel = .absent()) -> some View {
        var sample = DemoSystem.design
        sample.plan = DemoSystem.plan(plan)
        let system = SystemModel(client: DemoRuntimeClient(sample: sample))
        let usage = PlanUsageModel(system: system)
        usage.start()
        system.start()
        return SourcesScreen(model: SourcesModel(system: system, plan: usage, legacy: legacy))
            .frame(width: 1000, height: 900)
            .preferredColorScheme(.dark)
    }

    @MainActor
    private static func legacy(_ phase: LegacyAppModel.Phase = .idle, dismissed: Bool = false) -> LegacyAppModel {
        LegacyAppModel(control: MemoryLegacyApp(), defaults: nil, phase: phase, isDismissed: dismissed)
    }

    static var previews: some View {
        screen().previewDisplayName("Fontes · conectado")
        screen(.elevated).previewDisplayName("Fontes · elevado")
        screen(.errorWithNumbers).previewDisplayName("Fontes · erro com números")
        screen(.error).previewDisplayName("Fontes · sem leitura")
        screen(.loading).previewDisplayName("Fontes · lendo")
        screen(.disconnected).previewDisplayName("Fontes · desconectado")
        screen(legacy: legacy()).previewDisplayName("Fontes · Orbita antigo")
        screen(legacy: legacy(.failed(LegacyAppPresentation.didNotQuit))).previewDisplayName("Fontes · Orbita antigo não encerrou")
        screen(legacy: legacy(dismissed: true)).previewDisplayName("Fontes · Orbita antigo depois de Agora não")
        screen(legacy: legacy(.trashed)).previewDisplayName("Fontes · Orbita antigo no Lixo")
    }
}
#endif
