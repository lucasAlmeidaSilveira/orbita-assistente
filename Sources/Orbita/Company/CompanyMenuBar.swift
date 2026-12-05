import AppKit
import SwiftUI
import OrbitaCore
import OrbitaDesign

/// O ícone do Órbita na barra de menus, em uma cor só (o sistema pinta conforme a barra): a estrela
/// do Lume ou, com leitura do Claude Code, o anel de uso; ao lado, a porcentagem (se ligada) e
/// quantas propostas esperam você.
struct CompanyMenuBarLabel: View {
    let model: CompanyModel
    let plan: PlanUsageModel

    var body: some View {
        let count = model.snapshot.proposals.count
        HStack(spacing: Tokens.Space.s4) {
            Image(nsImage: plan.ringFraction.map(MenuBarGlyph.ring) ?? MenuBarGlyph.star)
            if let ring = plan.ringText { Text(ring).font(Tokens.Fonts.bodyMedium).monospacedDigit() }
            // "◐ 2": o símbolo de "pede você", para o número não se confundir com a porcentagem.
            if count > 0 { Text("◐ \(count)") }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(CompanyPresentation.menuBarLabel(ring: plan.ringLimit, proposals: count))
    }
}

/// O painel que abre do ícone da barra de menus: o estado da empresa, os limites do Claude Code,
/// a chave do expediente, as propostas que esperam e o rodapé de sempre.
struct CompanyMenuBarPanel: View {
    let model: CompanyModel
    let plan: PlanUsageModel
    let loginItem: LoginItemModel
    /// O sistema recusou o ⌥Espaço: o painel de comando abre por aqui.
    var shortcutUnavailable = false
    /// Abre a janela; com um destino, já na tela dele.
    var open: (AppDestination?) -> Void = { _ in }
    /// Abre o painel de comando (o mesmo do ⌥Espaço).
    var palette: () -> Void = {}
    var quit: () -> Void = { NSApp.terminate(nil) }

    var body: some View {
        let snapshot = model.snapshot
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Tokens.Space.s10) {
                LumeStar(size: Tokens.Size.lumeAvatar)
                VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    Text("Órbita").font(Tokens.Fonts.captionSemibold)
                    Text(model.statusLine)
                        .font(Tokens.Fonts.hudLabel)
                        .foregroundStyle(model.isConnected ? Tokens.Colors.textMuted : Tokens.Colors.attention)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(Tokens.Space.s12)
            .accessibilityElement(children: .combine)
            if model.isConnected {
                Hairline(axis: .horizontal)
                claudeCode
            }
            Hairline(axis: .horizontal)
            VStack(alignment: .leading, spacing: 0) {
                MenuRow(help: CompanyPresentation.shiftTip(isOn: snapshot.shiftIsOn, held: snapshot.heldCount)) {
                    Task { await model.setShift(!snapshot.shiftIsOn) }
                } label: {
                    Text("Expediente").font(Tokens.Fonts.body)
                    Spacer(minLength: Tokens.Space.s8)
                    Text(shiftText(snapshot)).font(Tokens.Fonts.mono11).foregroundStyle(Tokens.Colors.textMuted)
                    MiniToggle(isOn: snapshot.shiftIsOn)
                }
                .disabled(!model.isConnected)
                .accessibilityLabel("Expediente")
                .accessibilityValue(shiftText(snapshot))
                .accessibilityAddTraits(.isToggle)
                if !snapshot.proposals.isEmpty {
                    MenuRow(help: "Abrir as Propostas, onde estão os cartões") { open(.proposals) } label: {
                        Text(snapshot.proposals.count == 1 ? "◐ 1 proposta espera você" : "◐ \(snapshot.proposals.count) propostas esperam você")
                            .font(Tokens.Fonts.body)
                            .foregroundStyle(Tokens.Colors.attention)
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(.vertical, Tokens.Space.s6)
            Hairline(axis: .horizontal)
            VStack(alignment: .leading, spacing: 0) {
                MenuRow(help: "Abrir a janela do Órbita") { open(nil) } label: {
                    Text("Abrir Órbita").font(Tokens.Fonts.body)
                    Spacer(minLength: 0)
                }
                MenuRow(
                    help: shortcutUnavailable
                        ? "Outro app já usa ⌥Espaço. O painel de comando abre por aqui."
                        : "Buscar e comandar de qualquer app, com ⌥Espaço",
                    action: palette
                ) {
                    Text("Painel de comando").font(Tokens.Fonts.body)
                    Spacer(minLength: Tokens.Space.s8)
                    if shortcutUnavailable {
                        Text("⌥Espaço em uso").font(Tokens.Fonts.mono11).foregroundStyle(Tokens.Colors.attention)
                    } else {
                        Text("⌥Espaço").font(Tokens.Fonts.mono11).foregroundStyle(Tokens.Colors.textMuted)
                    }
                }
                LoginItemRow(model: loginItem)
                MenuRow(help: "Encerrar o app. O Helper continua no ar, com a equipe.", action: quit) {
                    Text("Encerrar").font(Tokens.Fonts.body)
                    Spacer(minLength: 0)
                    Text("⌘Q").font(Tokens.Fonts.mono11).foregroundStyle(Tokens.Colors.textMuted)
                }
                .keyboardShortcut("q")
            }
            .padding(.vertical, Tokens.Space.s6)
        }
        .frame(width: Tokens.Size.menuBarPanel)
        .background(Tokens.Colors.bgChrome)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .preferredColorScheme(.dark)
        // A janela do painel fica criada e só some: é a visibilidade dela que diz aberto e fechado.
        .background(WindowVisibility { isOpen in
            guard isOpen else { return plan.panelDidClose() }
            plan.panelDidOpen()
            // O item de início também muda por Ajustes do Sistema: relê a cada abertura.
            loginItem.reload()
        })
    }

    /// Os limites do plano: a leitura, ou a linha que leva aos Ajustes para conectar.
    private var claudeCode: some View {
        VStack(alignment: .leading, spacing: 0) {
            if plan.state.isConnected {
                PlanUsageReadout(state: plan.state, now: plan.now, isRequesting: plan.isRequesting) {
                    Task { await plan.refreshNow() }
                }
            } else {
                PlanUsageDisconnectedRow(destination: "Ajustes") { open(.company(.settings)) }
            }
        }
        .padding(.horizontal, Tokens.Space.s14)
        .padding(.vertical, Tokens.Space.s12)
    }

    private func shiftText(_ snapshot: CompanySnapshot) -> String {
        if snapshot.shiftIsOn { return "ligado" }
        let held = snapshot.heldCount
        return held == 0 ? "desligado" : "desligado · \(held) \(held == 1 ? "guardada" : "guardadas")"
    }
}

#if DEBUG
struct CompanyMenuBarPanel_Previews: PreviewProvider {
    static var previews: some View {
        let model = CompanyModel(client: DemoCompanyClient())
        let plan = PlanUsageModel(link: model)
        CompanyMenuBarPanel(model: model, plan: plan, loginItem: .inMemory())
            .task {
                plan.start()
                model.start()
            }
            .previewDisplayName("Empresa · painel da barra de menus")
        CompanyMenuBarLabel(model: model, plan: plan)
            .padding()
            .previewDisplayName("Empresa · ícone da barra de menus")
    }
}
#endif
