import AppKit
import SwiftUI
import OrbitaCore
import OrbitaDesign

/// O ícone do Órbita na barra de menus, em uma cor só (o sistema pinta conforme a barra): a estrela
/// do Lume ou, com leitura do Claude Code, o anel de uso; ao lado, a porcentagem (se ligada) e
/// quantas propostas esperam você, somando as órbitas.
struct CompanyMenuBarLabel: View {
    let orbits: OrbitsModel
    let plan: PlanUsageModel

    var body: some View {
        let count = orbits.proposalCount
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
/// a chave do expediente e as propostas que esperam em cada órbita, e o rodapé de sempre.
struct CompanyMenuBarPanel: View {
    let orbits: OrbitsModel
    let plan: PlanUsageModel
    let loginItem: LoginItemModel
    /// O sistema recusou o ⌥Espaço: o painel de comando abre por aqui.
    var shortcutUnavailable = false
    /// Abre a janela; com um destino, já na tela dele, e com uma órbita, nela.
    var open: (AppDestination?, OrbitID?) -> Void = { _, _ in }
    /// Abre o painel de comando (o mesmo do ⌥Espaço).
    var palette: () -> Void = {}
    var quit: () -> Void = { NSApp.terminate(nil) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Tokens.Space.s10) {
                LumeStar(size: Tokens.Size.lumeAvatar)
                VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    Text(orbits.hasSeveral ? "Órbita · \(orbits.currentOrbit?.name ?? "")" : "Órbita").font(Tokens.Fonts.captionSemibold).lineLimit(1)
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
                if orbits.hasSeveral {
                    // Com muitas, a lista rola: o painel não passa da altura da tela.
                    if orbits.orbits.count > 4 {
                        ScrollView { orbitList }.frame(height: Tokens.Size.menuBarRow * 11)
                    } else {
                        orbitList
                    }
                } else {
                    shiftRow(model, title: "Expediente")
                    if !model.snapshot.proposals.isEmpty { proposalsRow(model.snapshot.proposals.count, in: nil) }
                }
            }
            .padding(.vertical, Tokens.Space.s6)
            if let kaggle = model.kaggle {
                Hairline(axis: .horizontal)
                engineRow(kaggle)
            }
            Hairline(axis: .horizontal)
            VStack(alignment: .leading, spacing: 0) {
                MenuRow(help: "Abrir a janela do Órbita") { open(nil, nil) } label: {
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

    private var model: CompanyModel { orbits.current.company }

    private var orbitList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(orbits.orbits.enumerated()), id: \.element.id) { index, orbit in
                if let company = orbits.entries[orbit.id]?.company {
                    orbitRows(orbit, company).padding(.top, index == 0 ? 0 : Tokens.Space.s6)
                }
            }
        }
    }

    /// Uma órbita, quando há várias: o nome, que abre a janela nela, a chave do expediente e as propostas.
    private func orbitRows(_ orbit: Orbit, _ company: CompanyModel) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            MenuRow(help: "Abrir a janela em \(orbit.name)") { open(nil, orbit.id) } label: {
                OrbitEmblem(color: orbit.color, symbol: orbit.symbol, size: Tokens.Size.orbitEmblemSmall)
                Text(orbit.name).font(Tokens.Fonts.bodySemibold).lineLimit(1)
                Spacer(minLength: 0)
            }
            shiftRow(company, title: "Expediente", orbit: orbit.name)
            if !company.snapshot.proposals.isEmpty { proposalsRow(company.snapshot.proposals.count, in: orbit.id) }
        }
    }

    private func shiftRow(_ company: CompanyModel, title: String, orbit: String? = nil) -> some View {
        let snapshot = company.snapshot
        return MenuRow(help: CompanyPresentation.shiftTip(isOn: snapshot.shiftIsOn, held: snapshot.heldCount)) {
            Task { await company.setShift(!snapshot.shiftIsOn) }
        } label: {
            Text(title).font(Tokens.Fonts.body)
            Spacer(minLength: Tokens.Space.s8)
            Text(shiftText(snapshot)).font(Tokens.Fonts.mono11).foregroundStyle(Tokens.Colors.textMuted)
            MiniToggle(isOn: snapshot.shiftIsOn)
        }
        .disabled(!company.isConnected)
        .accessibilityLabel(orbit.map { "Expediente de \($0)" } ?? "Expediente")
        .accessibilityValue(shiftText(snapshot))
        .accessibilityAddTraits(.isToggle)
    }

    /// Quem responde nos próximos turnos, em todas as órbitas. Sem endereço nem token, o Kaggle leva aos Ajustes.
    private func engineRow(_ kaggle: KaggleStatus) -> some View {
        HStack(spacing: Tokens.Space.s8) {
            VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                Text("Quem responde").font(Tokens.Fonts.body)
                if kaggle.isFallingBack {
                    Text("◐ saindo pelo Claude").font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.attention)
                }
            }
            .lineLimit(1)
            Spacer(minLength: Tokens.Space.s8)
            EngineSelector(model: model, kaggle: kaggle, fillsWidth: false) { open(.company(.settings), nil) }
        }
        .padding(.horizontal, Tokens.Space.s14)
        .padding(.vertical, Tokens.Space.s8)
    }

    private func proposalsRow(_ count: Int, in orbit: OrbitID?) -> some View {
        MenuRow(help: "Abrir as Propostas, onde estão os cartões") { open(.proposals, orbit) } label: {
            Text(count == 1 ? "◐ 1 proposta espera você" : "◐ \(count) propostas esperam você")
                .font(Tokens.Fonts.body)
                .foregroundStyle(Tokens.Colors.attention)
            Spacer(minLength: 0)
        }
    }

    /// Os limites do plano: a leitura, ou a linha que leva aos Ajustes para conectar.
    private var claudeCode: some View {
        VStack(alignment: .leading, spacing: 0) {
            if plan.state.isConnected {
                PlanUsageReadout(state: plan.state, now: plan.now, isRequesting: plan.isRequesting) {
                    Task { await plan.refreshNow() }
                }
            } else {
                PlanUsageDisconnectedRow(destination: "Ajustes") { open(.company(.settings), nil) }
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
        let orbits = OrbitsModel(helper: DemoHelperClient())
        let plan = PlanUsageModel(link: orbits.origin.company)
        CompanyMenuBarPanel(orbits: orbits, plan: plan, loginItem: .inMemory())
            .task {
                plan.start()
                orbits.start()
            }
            .previewDisplayName("Empresa · painel da barra de menus")
        CompanyMenuBarLabel(orbits: orbits, plan: plan)
            .padding()
            .previewDisplayName("Empresa · ícone da barra de menus")
    }
}
#endif
