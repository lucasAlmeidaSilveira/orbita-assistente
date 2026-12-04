import AppKit
import SwiftUI
import OrbitaCore
import OrbitaDesign

/// O ícone do Órbita na barra de menus, em uma cor só (o sistema pinta conforme a barra): a estrela
/// do Lume ou, com leitura do Claude Code, o anel de uso; ao lado, a porcentagem (se ligada) e os
/// pedidos que esperam você.
struct MenuBarLabel: View {
    let model: MenuBarModel

    var body: some View {
        HStack(spacing: Tokens.Space.s4) {
            Image(nsImage: model.ringFraction.map(MenuBarGlyph.ring) ?? MenuBarGlyph.star)
            if let ring = model.ringText { Text(ring).font(Tokens.Fonts.bodyMedium).monospacedDigit() }
            if let badge = model.badge { Text(badge) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.spokenStatus)
    }
}

/// O painel que abre do ícone da barra de menus: Lume, Claude Code, agentes, "Aguardando você" e o
/// rodapé, na ordem de `MenuBarModel.sections`.
struct MenuBarPanel: View {
    let model: MenuBarModel
    /// Abre a janela, numa tela se pedido.
    var open: (AppDestination?) -> Void = { _ in }
    /// Abre o painel de comando (o mesmo do ⌥Espaço).
    var palette: () -> Void = {}
    var quit: () -> Void = { NSApp.terminate(nil) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(model.sections.enumerated()), id: \.element) { index, section in
                if index > 0 { Hairline(axis: .horizontal) }
                switch section {
                case .lume: lume
                case .claudeCode: claudeCode
                case .agents: agents
                case .approvals: approvals
                }
            }
            Hairline(axis: .horizontal)
            footer
        }
        .frame(width: Tokens.Size.menuBarPanel)
        .background(Tokens.Colors.bgChrome)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .preferredColorScheme(.dark)
        // A janela do painel fica criada e só some: é a visibilidade dela que diz aberto e fechado.
        .background(PanelVisibility { isOpen in
            isOpen ? model.plan.panelDidOpen() : model.plan.panelDidClose()
        })
    }

    // MARK: Claude Code

    @ViewBuilder
    private var claudeCode: some View {
        let plan = model.plan
        if plan.state.isConnected {
            PlanUsageReadout(state: plan.state, now: plan.now, isRequesting: plan.isRequesting) {
                Task { await plan.refreshNow() }
            }
            .padding(.horizontal, Tokens.Space.s14)
            .padding(.vertical, Tokens.Space.s12)
        } else {
            PlanUsageDisconnectedRow { open(.route(.fontes)) }
                .padding(.horizontal, Tokens.Space.s14)
                .padding(.vertical, Tokens.Space.s12)
        }
    }

    // MARK: Lume

    private var lume: some View {
        HStack(spacing: Tokens.Space.s10) {
            LumeStar(size: Tokens.Size.lumeAvatar)
            VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                HStack(spacing: Tokens.Space.s8) {
                    Text("Lume").font(Tokens.Fonts.captionSemibold)
                    HUDLabel(lumeState.text, color: lumeState.color, tracking: Tokens.Tracking.legend)
                }
                Text(model.lumeDetail)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Tokens.Space.s14)
        .padding(.vertical, Tokens.Space.s12)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Lume, \(lumeState.spoken). \(model.lumeDetail)")
    }

    /// O estado tem símbolo e texto, não só cor.
    private var lumeState: (text: String, color: Color, spoken: String) {
        switch model.lume {
        case .online: ("● Online", Tokens.Colors.success, "online")
        case .connecting: ("◌ Conectando", Tokens.Colors.textMuted, "conectando")
        case .offline: ("✕ Helper fora do ar", Tokens.Colors.danger, "Helper fora do ar")
        }
    }

    // MARK: Agentes

    private var agents: some View {
        VStack(alignment: .leading, spacing: 0) {
            HUDLabel("Agentes")
                .padding(.horizontal, Tokens.Space.s14)
                .padding(.bottom, Tokens.Space.s4)
                .accessibilityAddTraits(.isHeader)
            ForEach(model.agents) { row in
                MenuRow(help: "Abrir o Órbita em \(row.manifest.planet)") {
                    model.select(row.id)
                    open(.route(.sistema))
                } label: {
                    // O arco de "pede você" é maior que a esfera: a casa dela deixa espaço para ele.
                    PlanetSphere(orbit: row.manifest.orbit, status: row.status, size: Tokens.Size.menuBarSphere)
                        .frame(width: Tokens.Space.s20)
                    Text(row.manifest.planet).font(Tokens.Fonts.body).lineLimit(1)
                    Spacer(minLength: Tokens.Space.s8)
                    StateLabel(status: row.status, orbit: row.manifest.orbit)
                }
                .accessibilityLabel(row.manifest.spokenLabel(row.status))
            }
            if model.hiddenAgents > 0 {
                MenuRow(help: "Abrir o Órbita") { open(.route(.sistema)) } label: {
                    Text("+ \(model.hiddenAgents) \(model.hiddenAgents == 1 ? "agente" : "agentes")")
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.vertical, Tokens.Space.s10)
    }

    // MARK: Aguardando você

    private var approvals: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s8) {
            HUDLabel("Aguardando você · \(model.pendingCount)", color: Tokens.Colors.attention)
                .accessibilityAddTraits(.isHeader)
            ForEach(model.approvals) { approval in
                ApprovalCard(
                    approval: approval, planet: model.planet(of: approval), isBusy: model.isBusy(approval), width: nil
                ) { approve in
                    Task { await model.resolve(approval, approve: approve) }
                }
            }
            Button {
                open(.route(.aguardando))
            } label: {
                Text(model.hiddenApprovals > 0 ? "Ver todos · mais \(model.hiddenApprovals)" : "Ver todos")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.attention)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Abrir “Aguardando você” no Órbita")
            if let notice = model.system.notice {
                Text(notice)
                    .font(Tokens.Fonts.small)
                    .foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Tokens.Space.s12)
        .padding(.vertical, Tokens.Space.s12)
    }

    // MARK: Rodapé

    private var footer: some View {
        VStack(alignment: .leading, spacing: 0) {
            MenuRow(help: "Abrir a janela do Órbita") { open(nil) } label: {
                Text("Abrir Órbita").font(Tokens.Fonts.body)
                Spacer(minLength: 0)
            }
            MenuRow(
                help: model.shortcutUnavailable
                    ? "Outro app já usa ⌥Espaço. O painel de comando abre por aqui."
                    : "Buscar e comandar de qualquer app, com ⌥Espaço",
                action: palette
            ) {
                Text("Painel de comando").font(Tokens.Fonts.body)
                Spacer(minLength: Tokens.Space.s8)
                if model.shortcutUnavailable {
                    Text("⌥Espaço em uso").font(Tokens.Fonts.mono11).foregroundStyle(Tokens.Colors.attention)
                } else {
                    Text("⌥Espaço").font(Tokens.Fonts.mono11).foregroundStyle(Tokens.Colors.textMuted)
                }
            }
            MenuRow(help: "Encerrar o app. O Helper continua no ar e os agentes seguem decidindo.", action: quit) {
                Text("Encerrar").font(Tokens.Fonts.body)
                Spacer(minLength: 0)
                Text("⌘Q").font(Tokens.Fonts.mono11).foregroundStyle(Tokens.Colors.textMuted)
            }
            .keyboardShortcut("q")
        }
        .padding(.vertical, Tokens.Space.s6)
    }
}

/// Uma linha clicável do painel, com realce ao passar o mouse.
private struct MenuRow<Label: View>: View {
    let help: String
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Tokens.Space.s8) { label() }
                .padding(.horizontal, Tokens.Space.s14)
                .frame(height: Tokens.Size.menuBarRow)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(isHovered ? Tokens.Colors.surfaceSelected : .clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(help)
    }
}

/// O item do Órbita na barra de menus, como o AppKit o enxerga.
@MainActor
enum MenuBarItem {
    /// O botão do item, achado pelas janelas do app (o `MenuBarExtra` não o entrega).
    static var button: NSStatusBarButton? {
        func find(in view: NSView?) -> NSStatusBarButton? {
            guard let view else { return nil }
            if let button = view as? NSStatusBarButton { return button }
            return view.subviews.lazy.compactMap { find(in: $0) }.first
        }
        return NSApp.windows.lazy.compactMap { find(in: $0.contentView) }.first
    }

    /// Abre ou fecha o painel, como um clique no item.
    static func toggle() {
        button?.performClick(nil)
    }
}

/// Diz quando a janela do painel aparece e some. O `MenuBarExtra` cria a janela uma vez e só a
/// esconde; o `onAppear` do SwiftUI não acompanha cada abertura.
struct PanelVisibility: NSViewRepresentable {
    let onChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> Probe {
        Probe(onChange: onChange)
    }

    func updateNSView(_ probe: Probe, context: Context) {
        probe.onChange = onChange
    }

    final class Probe: NSView {
        var onChange: @MainActor (Bool) -> Void
        private var isOpen = false
        private var observers: [NSObjectProtocol] = []

        init(onChange: @escaping @MainActor (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else {
                report(false)
                return
            }
            let names: [Notification.Name] = [NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeKeyNotification]
            observers = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.update() }
                }
            }
            update()
        }

        private func update() {
            guard let window else { return report(false) }
            report(window.isVisible && window.occlusionState.contains(.visible))
        }

        private func report(_ open: Bool) {
            guard open != isOpen else { return }
            isOpen = open
            onChange(open)
        }
    }
}

/// Fecha o painel da barra de menus depois de uma ação que leva à janela.
struct MenuBarDismisser: NSViewRepresentable {
    final class Holder {
        weak var view: NSView?

        /// Fecha pelo próprio item, como um clique. Fechar a janela do painel direto deixaria o
        /// `MenuBarExtra` achando que ele segue aberto, e o clique seguinte no item não abriria nada.
        @MainActor func dismiss() {
            guard view?.window?.isVisible == true else { return }
            MenuBarItem.toggle()
        }
    }

    let holder: Holder

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        holder.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

#if DEBUG
struct MenuBarPanel_Previews: PreviewProvider {
    @MainActor
    private static func panel(_ sample: DemoSystem = .design, plan: DemoSystem.PlanSample? = nil, helperProblem: String? = nil) -> some View {
        var sample = sample
        if let plan { sample.plan = DemoSystem.plan(plan) }
        let system = SystemModel(client: DemoRuntimeClient(sample: sample), registerHelper: { helperProblem })
        system.start()
        return MenuBarPanel(model: MenuBarModel(system: system))
    }

    static var previews: some View {
        panel().previewDisplayName("Barra de menus · um pedido esperando")
        panel(.budgetExhausted).previewDisplayName("Barra de menus · agente sem orçamento")
        panel(.crowded).previewDisplayName("Barra de menus · muitos agentes")
        panel(helperProblem: "O Helper do Órbita não respondeu.").previewDisplayName("Barra de menus · Helper fora do ar")
        panel(plan: .elevated).previewDisplayName("Barra de menus · Claude Code elevado")
        panel(plan: .critical).previewDisplayName("Barra de menus · Claude Code crítico")
        panel(plan: .errorWithNumbers).previewDisplayName("Barra de menus · Claude Code com erro e números")
        panel(plan: .error).previewDisplayName("Barra de menus · Claude Code com erro")
        panel(plan: .loading).previewDisplayName("Barra de menus · Claude Code lendo")
        panel(plan: .disconnected).previewDisplayName("Barra de menus · Claude Code desconectado")
    }
}
#endif
