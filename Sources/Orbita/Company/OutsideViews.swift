import SwiftUI
import OrbitaCore
import OrbitaDesign

// O mundo de fora na janela: o WhatsApp nos Ajustes, a escuta e a rotina na ficha do agente, e o
// pedido do WhatsApp de onde uma demanda nasceu.

// MARK: Busca de conversas

/// A busca de conversas do WhatsApp: pergunta ao bridge (nunca a um modelo) enquanto você escreve
/// e devolve a conversa escolhida. Serve à escuta de um agente e ao "Nunca ler".
struct ChatPicker: View {
    let model: CompanyModel
    /// O verbo do botão de cada linha: "Escutar", "Nunca ler".
    let action: String
    /// Por que uma conversa não pode ser escolhida ("já está na escuta"); `nil` quando pode.
    let unavailable: (ChatSummary) -> String?
    let pick: (ListenedChat) -> Void

    @State private var query = ""
    @State private var results: [ChatSummary] = []
    @State private var didLoad = false

    /// Quantas conversas a busca mostra de cada vez.
    private static let shown = 8

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s6) {
            SearchField(text: $query, prompt: "Buscar grupo ou contato pelo nome", height: Tokens.Size.field)
            if !didLoad {
                note("Buscando no WhatsApp…")
            } else if results.isEmpty {
                note(query.isEmpty ? "Nenhuma conversa recente." : "Nenhuma conversa com esse nome.")
            }
            ForEach(results.prefix(Self.shown), id: \.id) { chat in
                let reason = unavailable(chat)
                ChatRow(
                    name: chat.name,
                    detail: [CompanyPresentation.chatKind(isGroup: chat.isGroup, participants: chat.participantCount), reason]
                        .compactMap { $0 }.joined(separator: " · ")
                ) {
                    Button(action) { pick(ListenedChat(chat)) }
                        .buttonStyle(.orbita(.secondary, isCompact: true))
                        .disabled(reason != nil)
                        .accessibilityLabel("\(action): \(chat.name)")
                }
            }
            if results.count > Self.shown {
                note("Mais \(results.count - Self.shown) conversas casam: escreva mais do nome.")
            }
        }
        .task(id: query) {
            // Espera você parar de escrever antes de perguntar ao bridge.
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled else { return }
            results = await model.chats(matching: query)
            didLoad = true
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textMuted)
    }
}

/// Uma conversa do WhatsApp numa lista: o nome, o que ela é e o botão da linha.
struct ChatRow<Control: View>: View {
    let name: String
    let detail: String
    @ViewBuilder var control: Control

    var body: some View {
        HStack(alignment: .center, spacing: Tokens.Space.s12) {
            VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                Text(name).font(Tokens.Fonts.bodyMedium).foregroundStyle(Tokens.Colors.textPrimary).lineLimit(1)
                Text(detail).font(Tokens.Fonts.small).foregroundStyle(Tokens.Colors.textMuted).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: Tokens.Space.s8)
            control
        }
        .padding(.vertical, Tokens.Space.s6)
        .padding(.horizontal, Tokens.Space.s12)
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.borderStrong, lineWidth: Tokens.Stroke.hairline))
    }
}

// MARK: Escuta (ficha)

/// As conversas do WhatsApp que o agente escuta. Só aparece com a habilidade Ler WhatsApp.
struct ListenCard: View {
    let model: CompanyModel
    let planet: String
    @Binding var listen: [ListenedChat]
    /// O modelo da triagem (`Agent.triageModel`); `nil` é o da ficha.
    @Binding var triageModel: String?
    /// O modelo da ficha, para dizer qual é "o da ficha".
    let fichaModel: String

    @State private var isAdding = false

    private var triageLabel: String {
        triageModel.map { ModelCatalog.label(of: $0) ?? $0 } ?? "O da ficha"
    }

    private var triageMenu: some View {
        OrbitaMenu {
            [.item("O da ficha", detail: ModelCatalog.label(of: fichaModel) ?? fichaModel, isChecked: triageModel == nil) {
                triageModel = nil
            }]
            + ModelCatalog.entries.map { entry in
                .item(entry.label, detail: entry.note, isChecked: triageModel == entry.model.model) {
                    triageModel = entry.model.model
                }
            }
        } label: { isOpen in
            FieldCard(
                "Modelo da triagem", value: triageLabel,
                detail: "No turno que só lê mensagem nova", showsMenuIndicator: true, isOpen: isOpen
            )
        }
        .accessibilityLabel("Modelo da triagem: \(triageLabel)")
        .frame(width: Tokens.Size.fichaColumn / 3)
        .orbitaTip("O turno que só traz mensagens novas do WhatsApp roda com este modelo: ler o que chegou e separar o que é pedido pede menos do que o trabalho do cargo. Os outros turnos seguem com o modelo da ficha.")
    }

    private var blocked: Set<ContactID> { Set(model.neverRead.map(\.id)) }
    private var isFull: Bool { listen.count >= ListenedChat.maxListened }

    var body: some View {
        FichaCard(
            "Escuta no WhatsApp",
            caption: "As conversas que \(planet) recebe. Só o que algum agente escuta é guardado neste Mac. \(planet) espera a conversa parar (3 minutos sem mensagem nova, no máximo 30) e então lê tudo de uma vez. Ninguém no Órbita envia mensagem."
        ) {
            if listen.isEmpty {
                Text("Nenhuma conversa ainda. Sem escuta, a habilidade Ler WhatsApp não recebe nada.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
            }
            ForEach(listen) { chat in
                let isBlocked = blocked.contains(chat.id)
                ChatRow(
                    name: chat.name,
                    detail: CompanyPresentation.chatKind(isGroup: chat.isGroup) + (isBlocked ? " · está em Nunca ler: não é lida" : "")
                ) {
                    Button("Tirar") { listen.removeAll { $0.id == chat.id } }
                        .buttonStyle(.orbita(.secondary, isCompact: true))
                        .orbitaTip("\(planet) deixa de receber essa conversa. O que já foi lido fica até o prazo de retenção.")
                        .accessibilityLabel("Tirar \(chat.name) da escuta")
                }
            }
            if model.whatsapp.state != .connected {
                Text("◐ O WhatsApp não está conectado. Conecte em Ajustes para escolher conversas.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.attention)
            } else if isFull {
                Text("\(planet) já escuta \(ListenedChat.maxListened) conversas, o máximo.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
            } else if isAdding {
                ChatPicker(model: model, action: "Escutar") { chat in
                    if listen.contains(where: { $0.id == chat.id }) { return "já está na escuta" }
                    return blocked.contains(chat.id) ? "está em Nunca ler" : nil
                } pick: { chat in
                    listen.append(chat)
                }
                Button("Fechar a busca") { isAdding = false }
                    .buttonStyle(.orbita(.secondary, isCompact: true))
            } else {
                Button("Adicionar conversa…") { isAdding = true }
                    .buttonStyle(.orbita(.secondary, isCompact: true))
                    .orbitaTip("Busca um grupo ou um contato no seu WhatsApp. Vale ao Salvar.")
            }
            triageMenu
        }
    }
}

// MARK: Rotina (ficha)

/// A rotina do agente: os dias e a hora em que ele acorda sozinho.
struct RoutineCard: View {
    let planet: String
    @Binding var routine: String?

    private var simple: Routine? { routine.flatMap(Routine.init(cron:)) }

    private var isOn: Binding<Bool> {
        Binding(get: { routine != nil }, set: { routine = $0 ? Routine().cron : nil })
    }

    var body: some View {
        FichaCard(
            "Rotina",
            caption: "O horário em que \(planet) acorda sem ninguém chamar e faz o que o contexto diz para essa hora, pelo relógio deste Mac. Com o expediente desligado, a rotina vencida fica guardada até ele ligar."
        ) {
            HStack(alignment: .center, spacing: Tokens.Space.s12) {
                OrbitaToggle(isOn: isOn, label: "Rotina de \(planet)")
                Text(CompanyPresentation.routine(routine))
                    .font(Tokens.Fonts.bodyMedium)
                    .foregroundStyle(routine == nil ? Tokens.Colors.textMuted : Tokens.Colors.textPrimary)
                Spacer(minLength: Tokens.Space.s8)
                if let simple {
                    RoutineMenus(routine: simple, owner: "da rotina") { routine = $0.cron }
                } else if routine != nil {
                    Button("Trocar por dias e hora") { routine = Routine().cron }
                        .buttonStyle(.orbita(.secondary, isCompact: true))
                }
            }
            if routine != nil, simple == nil {
                note("Esse horário foi posto pelo Lume e não cabe nos menus daqui. Ele continua valendo; trocar por dias e hora o substitui.")
            } else if routine != nil {
                note("O contexto precisa dizer o que \(planet) faz nesse horário.")
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Tokens.Fonts.caption)
            .foregroundStyle(Tokens.Colors.textMuted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Os três menus de um horário simples: os dias, a hora e o minuto. Servem à rotina de um agente e
/// ao horário do expediente; `owner` diz de quem é o horário, para o VoiceOver.
struct RoutineMenus: View {
    let routine: Routine
    let owner: String
    let change: (Routine) -> Void

    private func set(_ edit: (inout Routine) -> Void) {
        var edited = routine
        edit(&edited)
        change(edited)
    }

    var body: some View {
        OrbitaMenu {
            Routine.Days.allCases.map { days in
                .item(days.label, isChecked: routine.days == days) { set { $0.days = days } }
            }
        } label: { isOpen in
            MenuLabel(title: routine.days.label, isOpen: isOpen)
        }
        .fixedSize()
        .accessibilityLabel("Dias \(owner): \(routine.days.label)")
        OrbitaMenu {
            (0..<24).map { hour in
                .item("\(CompanyPresentation.twoDigits(hour)) h", isChecked: routine.hour == hour) { set { $0.hour = hour } }
            }
        } label: { isOpen in
            MenuLabel(title: "\(CompanyPresentation.twoDigits(routine.hour)) h", isOpen: isOpen)
        }
        .fixedSize()
        .accessibilityLabel("Hora \(owner): \(routine.hour)")
        OrbitaMenu {
            CompanyPresentation.minuteChoices(including: routine.minute).map { minute in
                .item("\(CompanyPresentation.twoDigits(minute)) min", isChecked: routine.minute == minute) { set { $0.minute = minute } }
            }
        } label: { isOpen in
            MenuLabel(title: "\(CompanyPresentation.twoDigits(routine.minute)) min", isOpen: isOpen)
        }
        .fixedSize()
        .accessibilityLabel("Minuto \(owner): \(routine.minute)")
    }
}

// MARK: WhatsApp (Ajustes)

/// O WhatsApp nos Ajustes: a conexão (com o QR), o que ninguém lê, por quanto tempo as mensagens
/// ficam e a transcrição dos áudios. Quem escuta o quê fica na ficha de cada agente.
struct WhatsAppCard: View {
    let model: CompanyModel

    @State private var isBusy = false
    @State private var confirmsDisconnect = false
    @State private var isAddingNeverRead = false

    private var status: WhatsAppStatus { model.whatsapp }

    var body: some View {
        FichaCard(
            "WhatsApp",
            caption: "O Órbita entra como dispositivo vinculado e só lê. Só é guardado o que algum agente escuta; o resto nunca sai do WhatsApp."
        ) {
            connection
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s8) {
                Image(systemName: "exclamationmark.triangle").font(Tokens.Fonts.caption).accessibilityHidden(true)
                Text("Conexão não oficial. O Órbita nunca envia mensagens, mas o WhatsApp pode restringir números que usam clientes de terceiros.")
                    .font(Tokens.Fonts.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Tokens.Colors.warningText)
            Text(CompanyPresentation.listeners(model.agents).map { "\($0). A escuta de cada um fica na ficha dele." }
                ?? "Ninguém escuta nada ainda: dê a habilidade Ler WhatsApp a um agente e escolha as conversas na ficha dele.")
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            neverRead
            VStack(spacing: 0) {
                SettingRow(title: "Guardar mensagens lidas", detail: "Depois do prazo elas saem deste Mac. As demandas e as citações ficam.") {
                    OrbitaMenu {
                        PrivacySettings.retentionChoices.map { days in
                            .item(CompanyPresentation.retention(days), isChecked: model.privacy.retentionDays == days) {
                                var edited = model.privacy
                                edited.retentionDays = days
                                Task { await model.setPrivacy(edited) }
                            }
                        }
                    } label: { isOpen in
                        MenuLabel(title: CompanyPresentation.retention(model.privacy.retentionDays), isOpen: isOpen)
                    }
                    .fixedSize()
                    .accessibilityLabel("Guardar mensagens lidas por \(CompanyPresentation.retention(model.privacy.retentionDays))")
                }
                SettingRow(
                    title: "Transcrever áudios",
                    detail: CompanyPresentation.transcriptionDetail(model.transcription, isOn: model.privacy.transcribeAudio)
                ) {
                    OrbitaToggle(isOn: transcribes, label: "Transcrever áudios")
                        .disabled(!CompanyPresentation.canToggleTranscription(model.transcription, isOn: model.privacy.transcribeAudio))
                        .orbitaTip("A transcrição roda no próprio Mac: o áudio não é enviado a nenhum servidor")
                }
            }
            .disabled(!model.isConnected)
        }
        // Ler se a transcrição pode ligar é local, no Helper: nada chama o modelo por abrir a tela.
        .task(id: model.isConnected) { if model.isConnected { await model.loadTranscription() } }
        .alert("Desconectar o WhatsApp?", isPresented: $confirmsDisconnect) {
            Button("Desconectar", role: .destructive) { run { await model.disconnectWhatsApp() } }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("O dispositivo é desvinculado, e a sessão e as mensagens lidas são apagadas deste Mac. As demandas ficam. Para voltar, é preciso ler o código de novo.")
        }
    }

    private var transcribes: Binding<Bool> {
        Binding(get: { model.privacy.transcribeAudio }, set: { isOn in
            var edited = model.privacy
            edited.transcribeAudio = isOn
            Task {
                await model.setPrivacy(edited)
                await model.loadTranscription()
            }
        })
    }

    private func run(_ work: @escaping () async -> Void) {
        isBusy = true
        Task {
            await work()
            isBusy = false
        }
    }

    // MARK: Conexão

    private var dotColor: Color {
        switch status.state {
        case .connected: Tokens.Colors.success
        case .connecting, .waitingForQR: Tokens.Colors.attention
        case .disconnected: Tokens.Colors.textMuted
        }
    }

    private var connection: some View {
        HStack(alignment: .center, spacing: Tokens.Space.s14) {
            if status.state == .waitingForQR, let code = status.qrCode {
                QRCodeView(code)
            } else {
                Circle()
                    .fill(dotColor)
                    .frame(width: Tokens.Size.statusDot, height: Tokens.Size.statusDot)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                Text(CompanyPresentation.whatsappTitle(status)).font(Tokens.Fonts.bodyLargeMedium)
                Text(CompanyPresentation.whatsappDetail(status))
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            buttons
        }
        .padding(.horizontal, Tokens.Space.s12)
        .padding(.vertical, Tokens.Space.s12)
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.borderStrong, lineWidth: Tokens.Stroke.hairline))
        .disabled(!model.isConnected || isBusy)
    }

    @ViewBuilder private var buttons: some View {
        switch status.state {
        case .connected:
            Button("Desconectar") { confirmsDisconnect = true }
                .buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
                .orbitaTip("Desvincula o dispositivo e apaga a sessão e as mensagens lidas. Pede confirmação.")
        case .waitingForQR, .connecting:
            // Reconectando uma sessão que já existe, o botão diz o que faz: desconectar apaga tudo.
            if status.me == nil {
                Button("Cancelar") { run { await model.disconnectWhatsApp() } }
                    .buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
            } else {
                Button("Desconectar") { confirmsDisconnect = true }
                    .buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
            }
        case .disconnected:
            Button(isBusy ? "Conectando…" : "Conectar") { run { await model.connectWhatsApp() } }
                .buttonStyle(.orbita(.primary, height: Tokens.Size.buttonBar))
                .orbitaTip("Mostra o código para ler com o WhatsApp do celular")
        }
    }

    // MARK: Nunca ler

    private var neverRead: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s6) {
            HUDLabel("Nunca ler", tracking: Tokens.Tracking.legend)
            Text("Conversas e pessoas que nenhum agente lê, nem dentro de um grupo escutado. O que já foi lido delas é apagado na hora.")
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(model.neverRead) { chat in
                ChatRow(name: chat.name, detail: CompanyPresentation.chatKind(isGroup: chat.isGroup)) {
                    Button("Tirar") {
                        let list = model.neverRead.filter { $0.id != chat.id }
                        Task { await model.setNeverRead(list) }
                    }
                    .buttonStyle(.orbita(.secondary, isCompact: true))
                    .accessibilityLabel("Tirar \(chat.name) de Nunca ler")
                }
            }
            if status.state != .connected {
                if model.neverRead.isEmpty {
                    Text("Conecte o WhatsApp para escolher conversas.").font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textMuted)
                }
            } else if isAddingNeverRead {
                ChatPicker(model: model, action: "Nunca ler") { chat in
                    model.neverRead.contains { $0.id == chat.id } ? "já está em Nunca ler" : nil
                } pick: { chat in
                    let list = model.neverRead + [chat]
                    Task { await model.setNeverRead(list) }
                }
                Button("Fechar a busca") { isAddingNeverRead = false }
                    .buttonStyle(.orbita(.secondary, isCompact: true))
            } else {
                Button("Adicionar conversa…") { isAddingNeverRead = true }
                    .buttonStyle(.orbita(.secondary, isCompact: true))
                    .disabled(model.neverRead.count >= ListenedChat.maxNeverRead)
            }
        }
        .padding(.top, Tokens.Space.s4)
        .disabled(!model.isConnected)
    }
}

// MARK: Pedido de origem (demanda)

/// O pedido do WhatsApp de onde a demanda nasceu: quem pediu, onde, quando e as palavras da pessoa.
struct DemandQuoteBlock: View {
    let quote: DemandQuote

    @State private var isExpanded = false

    /// A partir de quantos caracteres o texto abre cortado.
    private static let longText = 280

    var body: some View {
        HStack(alignment: .top, spacing: Tokens.Space.s10) {
            RoundedRectangle(cornerRadius: Tokens.Stroke.hairline)
                .fill(Tokens.Colors.accent)
                .frame(width: Tokens.Stroke.menuBarRing)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Tokens.Space.s4) {
                HUDLabel(CompanyPresentation.quoteHeader(quote), tracking: Tokens.Tracking.legend)
                Text("“\(quote.text)”")
                    .font(Tokens.Fonts.body)
                    .foregroundStyle(Tokens.Colors.textSecondary)
                    .lineLimit(isExpanded ? nil : 3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if quote.text.count > Self.longText {
                    Button(isExpanded ? "Ver menos" : "Ver tudo") { isExpanded.toggle() }
                        .buttonStyle(.plain)
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.accent)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Tokens.Space.s24)
        .padding(.bottom, Tokens.Space.s12)
        .accessibilityElement(children: .contain)
    }
}

#if DEBUG
struct OutsideViews_Previews: PreviewProvider {
    private struct Ficha: View {
        let model: CompanyModel
        @State var listen = [ListenedChat(DemoCompany.chats[0]), ListenedChat(DemoCompany.chats[3])]
        @State var triageModel: String? = "claude-haiku-5-5"
        @State var routine: String? = "0 17 * * 5"
        @State var odd: String? = "0 9,18 * * *"
        @State var none: String?

        var body: some View {
            VStack(spacing: Tokens.Space.s16) {
                ListenCard(model: model, planet: "Europa", listen: $listen, triageModel: $triageModel, fichaModel: ModelCatalog.agentDefault.model)
                RoutineCard(planet: "Titã", routine: $routine)
                RoutineCard(planet: "Io", routine: $odd)
                RoutineCard(planet: "Ceres", routine: $none)
            }
            .padding(Tokens.Space.s24)
            .frame(width: Tokens.Size.fichaColumn)
            .background(Tokens.Colors.bg)
            .foregroundStyle(Tokens.Colors.textPrimary)
        }
    }

    static var previews: some View {
        let model = CompanyModel(client: DemoCompanyClient())
        Ficha(model: model)
            .task { model.start() }
            .previewDisplayName("Ficha · escuta e rotina")
        WhatsAppCard(model: model)
            .padding(Tokens.Space.s24)
            .frame(width: Tokens.Size.fichaColumn)
            .background(Tokens.Colors.bg)
            .foregroundStyle(Tokens.Colors.textPrimary)
            .task { model.start() }
            .previewDisplayName("Ajustes · WhatsApp")
        DemandQuoteBlock(quote: DemandQuote(
            messageID: "A1", chat: DemoCompany.chats[1].id, chatName: "Clientes · Gráfica", isGroup: true, senderName: "Marina",
            text: "Oi! Preciso que confirmem as medidas do banner até sexta, senão a gráfica não entrega no prazo.", sentAt: Date()
        ))
        .frame(width: Tokens.Size.fichaColumn)
        .background(Tokens.Colors.bg)
        .previewDisplayName("Demanda · pedido do WhatsApp")
    }
}
#endif
