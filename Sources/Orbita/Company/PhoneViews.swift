import SwiftUI
import OrbitaCore
import OrbitaDesign

/// O cartão Celular dos Ajustes: o bot do Telegram por onde as propostas e as demandas que pedem o
/// usuário chegam fora do Mac. Colar o token, gerar o código e desconectar são cliques do usuário;
/// abrir a tela só lê o estado.
struct PhoneCard: View {
    let phone: PhoneModel
    /// O Helper responde.
    var isConnected = true

    @State private var token = ""
    @State private var confirmsDisconnect = false

    private var state: PhoneState { phone.state }

    var body: some View {
        FichaCard("Celular", caption: PhonePresentation.caption) {
            status
            if let problem = state.problem {
                Text("✕ \(problem)")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            switch state.stage {
            case .off: tokenForm
            case .pairing(let code, _): codeBox(code)
            case .unpaired, .on: EmptyView()
            }
            if let notice = phone.notice {
                Text("✕ \(notice)")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(PhonePresentation.note)
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(!isConnected || !phone.isLoaded || phone.isBusy)
        .alert("Desconectar o celular?", isPresented: $confirmsDisconnect) {
            Button("Desconectar", role: .destructive) { Task { await phone.disconnect() } }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("O token do bot sai do Keychain e o celular deixa de receber as pendências. Para voltar, é preciso colar o token e parear de novo.")
        }
    }

    // MARK: Estado

    private var toneColor: Color {
        switch PhonePresentation.tone(state) {
        case .on: Tokens.Colors.success
        case .waiting: Tokens.Colors.attention
        case .problem: Tokens.Colors.danger
        case .off: Tokens.Colors.textPrimary
        }
    }

    private var status: some View {
        HStack(alignment: .center, spacing: Tokens.Space.s14) {
            VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                // O símbolo do estado vem no próprio título: a cor só reforça.
                Text(PhonePresentation.title(state)).font(Tokens.Fonts.bodyLargeMedium).foregroundStyle(toneColor)
                Text(phone.isLoaded || !isConnected ? PhonePresentation.detail(state) : "Lendo o estado do celular…")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            buttons
        }
        .padding(Tokens.Space.s12)
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.borderStrong, lineWidth: Tokens.Stroke.hairline))
    }

    @ViewBuilder private var buttons: some View {
        switch state.stage {
        case .off:
            EmptyView()
        case .unpaired:
            Button("Gerar código") { Task { await phone.pair() } }
                .buttonStyle(.orbita(.primary, height: Tokens.Size.buttonBar))
                .orbitaTip("Mostra um código de seis algarismos para mandar ao bot pelo Telegram")
            disconnect
        case .pairing:
            Button("Outro código") { Task { await phone.pair() } }
                .buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
            disconnect
        case .on:
            Button("Trocar de celular") { Task { await phone.pair() } }
                .buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
                .orbitaTip("Gera um código para parear outro celular. O de agora vale até o código novo chegar.")
            disconnect
        }
    }

    private var disconnect: some View {
        Button("Desconectar") { confirmsDisconnect = true }
            .buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
            .orbitaTip("Tira o token do Keychain e esquece o celular. Pede confirmação.")
    }

    // MARK: Token e código

    private var tokenForm: some View {
        HStack(alignment: .bottom, spacing: Tokens.Space.s12) {
            FichaField("TOKEN DO BOT") {
                SecretField("Token do bot do Telegram", text: $token, prompt: PhonePresentation.tokenPrompt)
                    .onSubmit(connect)
            }
            Button(phone.isBusy ? "Conferindo…" : "Conectar bot", action: connect)
                .buttonStyle(.orbita(.primary))
                .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .orbitaTip("Confere o token com o Telegram e o guarda no Keychain")
        }
    }

    private func connect() {
        let text = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        Task {
            // O campo só esvazia quando o Telegram aceita: recusado, o usuário corrige o que colou.
            if await phone.connect(token: text) { token = "" }
        }
    }

    private func codeBox(_ code: String) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s4) {
            HUDLabel("CÓDIGO", tracking: Tokens.Tracking.legend)
            Text(PhonePresentation.code(code))
                .font(Tokens.Fonts.pairingCode)
                .foregroundStyle(Tokens.Colors.textPrimary)
                .textSelection(.enabled)
                .accessibilityLabel("Código de pareamento: \(PhonePresentation.spokenCode(code))")
        }
        .padding(.vertical, Tokens.Space.s10)
        .padding(.horizontal, Tokens.Space.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.attentionBorder, lineWidth: Tokens.Stroke.hairline))
    }
}

struct PhoneViews_Previews: PreviewProvider {
    @MainActor private static func model(_ name: String) -> PhoneModel {
        let model = PhoneModel(helper: DemoHelperClient(phone: LaunchOptions.phone(name)))
        model.adopt(LaunchOptions.phone(name))
        return model
    }

    static var previews: some View {
        Group {
            PhoneCard(phone: model("desligado")).previewDisplayName("Celular · desligado")
            PhoneCard(phone: model("sem-celular")).previewDisplayName("Celular · sem celular")
            PhoneCard(phone: model("codigo")).previewDisplayName("Celular · esperando o código")
            PhoneCard(phone: model("pareado")).previewDisplayName("Celular · pareado")
            PhoneCard(phone: model("erro")).previewDisplayName("Celular · o Telegram não responde")
        }
        .padding(Tokens.Space.s24)
        .frame(width: Tokens.Size.fichaColumn)
        .background(Tokens.Colors.bg)
    }
}
