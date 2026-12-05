import AppKit
import SwiftUI
import OrbitaCore
import OrbitaDesign

/// O ícone do Órbita na barra de menus: a estrela do Lume e, ao lado, quantas propostas esperam você.
struct CompanyMenuBarLabel: View {
    let model: CompanyModel

    var body: some View {
        let count = model.snapshot.proposals.count
        HStack(spacing: Tokens.Space.s4) {
            Image(nsImage: MenuBarGlyph.star)
            if count > 0 { Text("\(count)") }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count == 0 ? "Órbita" : "Órbita, \(count == 1 ? "1 proposta espera você" : "\(count) propostas esperam você")")
    }
}

/// O painel que abre do ícone da barra de menus: o estado da empresa, a chave do expediente, as
/// propostas que esperam e o rodapé de sempre.
struct CompanyMenuBarPanel: View {
    let model: CompanyModel
    let loginItem: LoginItemModel
    /// Abre a janela; com `true`, na conversa com o Lume.
    var open: (_ atLume: Bool) -> Void = { _ in }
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
                    MenuRow(help: "Abrir a conversa com o Lume, onde estão os cartões") { open(true) } label: {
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
                MenuRow(help: "Abrir a janela do Órbita") { open(false) } label: {
                    Text("Abrir Órbita").font(Tokens.Fonts.body)
                    Spacer(minLength: 0)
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
        // O item de início também muda por Ajustes do Sistema: relê a cada abertura.
        .background(WindowVisibility { isOpen in if isOpen { loginItem.reload() } })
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
        CompanyMenuBarPanel(model: model, loginItem: .inMemory())
            .task { model.start() }
            .previewDisplayName("Empresa · painel da barra de menus")
        CompanyMenuBarLabel(model: model)
            .padding()
            .previewDisplayName("Empresa · ícone da barra de menus")
    }
}
#endif
