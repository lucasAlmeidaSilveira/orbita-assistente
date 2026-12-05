import SwiftUI
import OrbitaCore
import OrbitaDesign

/// O chat de um agente, num painel por cima da tela em que se está, como o do Lume: você conversa
/// com ele, pede uma ação (que segue a autonomia dele) ou uma mudança na inteligência, que só vale
/// com o Confirmar no cartão. Esc, ✕ ou clicar fora fecham sem perder a conversa, que fica só
/// enquanto o app está aberto.
struct AgentChatPanel: View {
    let model: AgentChatModel
    /// O agente como está no Helper; `nil` se ele saiu.
    let agent: AgentManifest?
    var onClose: () -> Void = {}
    /// "Ver no log": a casca abre o log no agente.
    var onLog: (AgentID) -> Void = { _ in }

    @State private var input = ""
    @FocusState private var isInputFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let suggestions = [
        "O que você faz?",
        "Faça o seu trabalho agora",
        "Quero mudar uma regra sua",
    ]

    private var planet: String { agent?.planet ?? model.agent.rawValue.capitalized }
    private var orbit: Orbit { agent?.orbit ?? .maquina }
    private var isEclipse: Bool { agent?.isEnabled == false }
    private var scrollAnimation: Animation? { reduceMotion ? nil : .default }

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.state.messages.isEmpty, !model.isThinking {
                welcome
            } else {
                conversation
            }
            inputBar
        }
        .background(Tokens.Colors.bg)
        .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.borderStrong, lineWidth: Tokens.Stroke.hairline))
        .frame(width: Tokens.Size.lumePanel.width)
        .frame(maxHeight: Tokens.Size.lumePanel.height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Conversa com \(planet)")
        .onAppear { isInputFocused = true }
    }

    // MARK: Cabeçalho

    private var header: some View {
        HStack(spacing: Tokens.Space.s10) {
            HStack(spacing: Tokens.Space.s10) {
                PlanetSphere(orbit: orbit, status: isEclipse ? .eclipse : .orbiting, size: Tokens.Size.lumeBar)
                    .frame(width: Tokens.Size.lumeBar, height: Tokens.Size.lumeBar)
                Text(planet).font(Tokens.Fonts.bodySemibold)
                if let agent {
                    Text(agent.usesTools ? "\(agent.model.displayName) · ferramentas" : agent.model.displayName)
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textMuted)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(agent.map { "\(planet), \($0.model.displayName)" } ?? planet)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: Tokens.Space.s12)
            Button("Limpar") { Task { await model.clear() } }
                .buttonStyle(.orbita(.secondary, height: Tokens.Size.reply))
                .disabled(model.state.messages.isEmpty && !model.isThinking)
                .orbitaTip("Apaga a conversa. O que já foi feito ou confirmado continua.")
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(Tokens.Fonts.iconClose)
                    .foregroundStyle(Tokens.Colors.textSecondary)
                    .frame(width: Tokens.Size.reply, height: Tokens.Size.reply)
                    .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .orbitaTip("Fechar. A conversa continua aqui enquanto o app estiver aberto.", shortcut: "esc")
            .accessibilityLabel("Fechar a conversa com \(planet)")
        }
        .padding(.leading, Tokens.Space.s20)
        .padding(.trailing, Tokens.Space.s12)
        .frame(height: Tokens.Size.commandBar)
        .overlay(alignment: .bottom) { Hairline(axis: .horizontal) }
    }

    // MARK: Começo

    private var welcome: some View {
        VStack(spacing: Tokens.Space.s16) {
            Spacer(minLength: Tokens.Space.s20)
            PlanetSphere(orbit: orbit, status: isEclipse ? .eclipse : .orbiting, size: Tokens.Size.planetConfig)
                .frame(width: Tokens.Size.planetConfig, height: Tokens.Size.planetConfig)
            Text("Converse com \(planet)")
                .font(Tokens.Fonts.launchTitle)
                .accessibilityAddTraits(.isHeader)
            Text("Pergunte o que ele faz, peça uma ação ou mude como ele pensa. O que ele fizer segue a autonomia dele, e mudar instruções, regras ou autonomia só vale com o seu Confirmar. A conversa fica só enquanto o app está aberto.")
                .font(Tokens.Fonts.body)
                .foregroundStyle(Tokens.Colors.textTertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if !isEclipse {
                FlowLayout(spacing: Tokens.Space.s8) {
                    ForEach(Self.suggestions, id: \.self) { suggestion in
                        ReplyButton(suggestion) { Task { await model.send(suggestion) } }
                    }
                }
                .padding(.top, Tokens.Space.s4)
            }
            Spacer(minLength: Tokens.Space.s20)
        }
        .padding(.horizontal, Tokens.Space.s24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Conversa

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Tokens.Space.s24) {
                    ForEach(model.state.messages) { message in
                        row(message).id(message.id)
                    }
                    if model.isThinking {
                        AgentMessageView(planet: planet, orbit: orbit, text: "") {
                            Shimmer {
                                Text(thinkingText).font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textTertiary)
                            }
                        }
                        .id("pensando")
                    }
                }
                .padding(.vertical, Tokens.Space.s20)
                .padding(.horizontal, Tokens.Space.s20)
            }
            .onChange(of: model.state.messages.count) {
                withAnimation(scrollAnimation) {
                    if model.isThinking {
                        proxy.scrollTo("pensando", anchor: .bottom)
                    } else if let last = model.state.messages.last?.id {
                        proxy.scrollTo(last, anchor: .bottom)
                    }
                }
            }
            .onChange(of: model.isThinking) {
                if model.isThinking { withAnimation(scrollAnimation) { proxy.scrollTo("pensando", anchor: .bottom) } }
            }
        }
    }

    /// Com ferramentas, a execução pode levar minutos.
    private var thinkingText: String {
        guard let tools = agent?.tools else { return "◌ pensando…" }
        return "◌ trabalhando… (até \(tools.maxMinutes) min)"
    }

    @ViewBuilder
    private func row(_ message: AgentChatMessage) -> some View {
        switch message.role {
        case .user:
            UserBubble(message.text)
        case .agent:
            AgentMessageView(planet: planet, orbit: orbit, text: message.text) {
                if let card = message.card {
                    AgentChatCardView(card, isBusy: model.resolving.contains(card.id)) { approve in
                        Task { await model.resolve(card, approve: approve) }
                    }
                }
                if message.decision != nil {
                    Button("Ver no log") { onLog(model.agent) }
                        .buttonStyle(.orbita(.secondary, height: Tokens.Size.reply))
                        .orbitaTip("O que ele fez ficou no log de \(planet), com os passos.")
                }
            }
        case .system:
            AgentChatNote(message.text, isError: message.isError)
        }
    }

    // MARK: Campo

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s8) {
            if isEclipse {
                Text("\(planet) está em eclipse. Retome para conversar.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.attention)
            } else if let notice = model.notice {
                Text(notice).font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.danger)
            }
            HStack(spacing: Tokens.Space.s12) {
                TextField(
                    "", text: $input,
                    prompt: Text("Escreva para \(planet)").foregroundStyle(Tokens.Colors.textMuted)
                )
                .textFieldStyle(.plain)
                .font(Tokens.Fonts.bodyLarge)
                .focused($isInputFocused)
                .onSubmit(submit)
                .disabled(isEclipse)
                .accessibilityLabel("Mensagem para \(planet)")
                MicButton(text: $input)
                    .disabled(isEclipse)
                Button(action: submit) {
                    Image(systemName: "arrow.up")
                        .font(Tokens.Fonts.iconBar.weight(.semibold))
                        .foregroundStyle(Tokens.Colors.onAccent)
                        .frame(width: Tokens.Size.button, height: Tokens.Size.button)
                        .background(Tokens.Colors.accent, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty || model.isThinking || isEclipse)
                .accessibilityLabel("Enviar")
            }
            .padding(.leading, Tokens.Space.s16)
            .padding(.trailing, Tokens.Space.s8)
            .frame(height: Tokens.Size.commandBar)
            .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
        }
        .padding(.top, Tokens.Space.s12)
        .padding(.horizontal, Tokens.Space.s16)
        .padding(.bottom, Tokens.Space.s16)
    }

    private func submit() {
        guard !model.isThinking, !isEclipse else { return }
        // Enviou: o microfone desliga antes de o campo esvaziar.
        Dictation.shared.stop()
        let text = input
        Task {
            if await model.send(text) { input = "" }
        }
    }
}
