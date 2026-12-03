import Foundation
import os
import OrbitaCore

/// A fonte `whatsapp`: liga o bridge, mantém o estado da conexão e entrega as mensagens que
/// algum agente escuta. O que não passa no `ListenFilter` é descartado aqui, em memória:
/// não sai deste actor, não é gravado e não chega a nenhum modelo.
public actor WhatsAppSource {
    /// Um agente ativo que escuta o WhatsApp, com os filtros do manifesto dele.
    public struct Listener: Sendable, Hashable {
        public let agent: AgentID
        public let filters: [Filter]

        public init(agent: AgentID, filters: [Filter]) {
            self.agent = agent
            self.filters = filters
        }
    }

    public struct Delivery: Sendable, Hashable {
        public let message: IncomingMessage
        /// Agentes cujo filtro a mensagem passou. Vazio quando é só contexto.
        public let agents: [AgentID]
        /// Mensagem enviada pelo próprio usuário numa conversa escutada: entra como contexto, nunca dispara decisão.
        public let isMine: Bool
    }

    public enum Event: Sendable, Hashable {
        case status(WhatsAppStatus)
        case message(Delivery)
        /// O telefone removeu este dispositivo: a sessão acabou sem o usuário pedir "Desconectar".
        case sessionEnded
    }

    /// Estado da conexão e mensagens já filtradas, em ordem.
    public nonisolated let events: AsyncStream<Event>

    private let supervisor: SidecarSupervisor
    private let sessionDirectory: URL
    private let sink: AsyncStream<Event>.Continuation
    /// A fila de transcrição. `nil`: esta cópia não transcreve.
    private let audio: AudioInbox?

    private var listeners: [(agent: AgentID, filter: ListenFilter)] = []
    private var blocked: Set<ContactID> = []
    private var bridge = BridgeStatus.disconnected
    private var qrCode: String?
    private var wantsConnection = false
    private var pump: Task<Void, Never>?
    /// "Transcrever áudios" ligado, com o reconhecimento pronto.
    private var transcribes = false
    /// Conversas com um áudio em transcrição e o que chegou depois dele: a conversa sai em ordem.
    private var waiting: [ContactID: [IncomingMessage]] = [:]
    /// Muda quando a sessão acaba: o áudio que estava em transcrição não é mais entregue.
    private var session = 0
    /// Quantas mensagens o filtro descartou desde que o Helper subiu. Só a contagem.
    public private(set) var discarded = 0
    /// Quantos eventos não couberam na fila da fonte (1.000) desde que o Helper subiu. Só a contagem.
    public private(set) var overflowed = 0

    private static let log = Logger(subsystem: OrbitaXPC.appBundleID, category: "whatsapp")

    public init(supervisor: SidecarSupervisor, sessionDirectory: URL, audio: AudioInbox? = nil) {
        self.supervisor = supervisor
        self.sessionDirectory = sessionDirectory
        self.audio = audio
        (events, sink) = AsyncStream.makeStream(of: Event.self, bufferingPolicy: .bufferingNewest(1000))
    }

    /// `~/Library/Application Support/Orbita/whatsapp-session`
    public static var defaultSessionDirectory: URL {
        URL.applicationSupportDirectory
            .appendingPathComponent("Orbita", isDirectory: true)
            .appendingPathComponent("whatsapp-session", isDirectory: true)
    }

    // MARK: Ciclo de vida

    /// Passa a ouvir o bridge. Se já existe uma sessão pareada em disco, sobe o processo e reconecta;
    /// sem sessão, o processo do Node nem é iniciado (fica para quando o usuário pedir "Conectar").
    public func start() async {
        guard pump == nil else { return }
        await audio?.sweep()
        let notifications = supervisor.notifications
        pump = Task { [weak self] in
            for await notification in notifications {
                await self?.receive(notification)
            }
        }
        await supervisor.setStartHandler { [weak self] client in
            await self?.bridgeStarted(client)
        }
        if hasStoredSession {
            wantsConnection = true
            await supervisor.start()
        }
    }

    public func stop() async {
        pump?.cancel()
        pump = nil
        await supervisor.stop()
        sink.finish()
    }

    /// Quem escuta o quê. Chamado pelo runtime sempre que um manifesto ou trajetória muda.
    public func configure(listeners: [Listener], blocked: Set<ContactID>) {
        self.blocked = blocked
        self.listeners = listeners.map { ($0.agent, ListenFilter($0.filters, blocked: blocked)) }
    }

    // MARK: Transcrição

    /// Se a transcrição pode ser ligada, e por que não. Só lê.
    public func transcriptionStatus() async -> TranscriptionStatus {
        await audio?.transcriber.status() ?? .missing
    }

    /// Liga ou desliga "Transcrever áudios". Só liga com o reconhecimento pronto; `asking` deixa
    /// pedir a permissão de fala ao macOS. Devolve o estado: ligou se, e só se, ele for `.ready`.
    @discardableResult
    public func setTranscription(_ isOn: Bool, asking: Bool = false) async -> TranscriptionStatus {
        guard isOn, let audio else {
            transcribes = false
            return await transcriptionStatus()
        }
        let status = asking ? await audio.transcriber.requestAccess() : await audio.transcriber.status()
        transcribes = status.state == .ready
        return status
    }

    // MARK: Conexão

    public var status: WhatsAppStatus {
        WhatsAppStatus(state: bridge.state, qrCode: bridge.state == .waitingForQR ? qrCode : nil, me: bridge.me, lastSyncAt: bridge.lastSyncAt)
    }

    /// Inicia o pareamento ou religa a sessão. O QR e as mudanças de estado chegam por `events`.
    public func connect() async throws {
        wantsConnection = true
        if await supervisor.isStarted, let client = try? await supervisor.client() {
            try await client.connect(sessionDir: sessionDirectory.path)
            return
        }
        // O processo sobe e `bridgeStarted` faz a conexão.
        await supervisor.start()
        _ = try await supervisor.waitForClient()
    }

    /// Desvincula o dispositivo, apaga a sessão e encerra o processo do bridge.
    public func disconnect() async throws {
        wantsConnection = false
        if let client = try? await supervisor.client() {
            try? await client.disconnect(wipeSession: true)
        }
        await supervisor.stop()
        try? FileManager.default.removeItem(at: sessionDirectory)
        forgetPendingAudio()
        qrCode = nil
        bridge = .disconnected
        emit(.status(status))
    }

    public func listChats(query: String?, limit: Int = 50) async throws -> [ChatSummary] {
        try await supervisor.client().listChats(query: query, limit: limit)
    }

    /// Mensagens recentes das conversas que `filters` escuta, já filtradas e sem as do próprio usuário.
    /// Serve à prévia ao vivo: nada daqui é gravado.
    public func history(filters: [Filter], since: Date, limit: Int = 200) async throws -> [IncomingMessage] {
        let filter = ListenFilter(filters, blocked: blocked)
        var chats: [ContactID] = []
        for case .chat(let chat) in filters where filter.listens(to: chat) && !chats.contains(chat) {
            chats.append(chat)
        }
        let client = try await supervisor.client()
        var found: [IncomingMessage] = []
        for chat in chats {
            let messages = try await client.history(chat: chat, since: since, limit: limit)
            for message in messages.map(\.incoming) where filter.allows(message) && !isMine(message) {
                found.append(message)
            }
        }
        return Array(found.sorted { $0.sentAt < $1.sentAt }.suffix(limit))
    }

    // MARK: Bridge

    private func bridgeStarted(_ client: BridgeClient) async {
        guard wantsConnection else { return }
        do {
            try await client.connect(sessionDir: sessionDirectory.path)
        } catch {
            Self.log.error("Bridge recusou a conexão: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func receive(_ notification: BridgeNotification) {
        switch notification {
        case .qr(let code):
            qrCode = code
            bridge = BridgeStatus(state: .waitingForQR, me: bridge.me, lastSyncAt: bridge.lastSyncAt)
            emit(.status(status))
        case .status(let fresh):
            bridge = fresh
            if fresh.state != .waitingForQR { qrCode = nil }
            emit(.status(status))
            // Desconectado sem eu ter pedido e sem sessão em disco: o bridge a apagou porque o
            // telefone removeu o dispositivo. O que foi lido sai junto, como no "Desconectar".
            if fresh.state == .disconnected, wantsConnection, !hasStoredSession {
                wantsConnection = false
                forgetPendingAudio()
                emit(.sessionEnded)
            }
        case .message(let wire):
            accept(wire.incoming)
        }
    }

    /// Põe o evento na fila que o runtime consome. Com a fila cheia o mais antigo sai sem ser
    /// gravado nem decidido: fica contado e vai ao log do sistema, sem conteúdo nem conversa.
    private func emit(_ event: Event) {
        guard case .dropped = sink.yield(event) else { return }
        overflowed += 1
        if overflowed == 1 || overflowed.isMultiple(of: 100) {
            Self.log.error("Fila da fonte WhatsApp cheia: \(self.overflowed, privacy: .public) eventos saíram sem decisão.")
        }
    }

    /// Enquanto um áudio da conversa é transcrito, o que chega depois dele espera a vez.
    private func accept(_ message: IncomingMessage) {
        if waiting[message.chat] != nil {
            waiting[message.chat]?.append(message)
        } else {
            route(message)
        }
    }

    private func route(_ message: IncomingMessage) {
        guard let delivery = delivery(of: message) else {
            // Descartada em memória: ninguém escuta esta conversa ou este remetente.
            discarded += 1
            return
        }
        // Só aqui, com o filtro já passado e a transcrição ligada, o áudio é pedido ao bridge.
        guard transcribes, let audio, message.isBareAudio else {
            emit(.message(delivery))
            return
        }
        waiting[message.chat] = []
        let started = session
        Task { [weak self] in
            await self?.transcribe(message, with: audio, session: started)
        }
    }

    /// Quem recebe a mensagem. `nil`: ninguém escuta a conversa ou o remetente.
    private func delivery(of message: IncomingMessage) -> Delivery? {
        if isMine(message) {
            // Minha resposta numa conversa escutada é contexto para a próxima decisão.
            let isListened = !blocked.contains(message.chat) && listeners.contains { $0.filter.listens(to: message.chat) }
            return isListened ? Delivery(message: message, agents: [], isMine: true) : nil
        }
        let agents = listeners.filter { $0.filter.allows(message) }.map(\.agent)
        return agents.isEmpty ? nil : Delivery(message: message, agents: agents, isMine: false)
    }

    private func transcribe(_ message: IncomingMessage, with audio: AudioInbox, session started: Int) async {
        var text: String?
        if let client = try? await supervisor.client() {
            text = await audio.text(chat: message.chat, id: message.id, using: client) { [weak self] in
                await self?.stillTranscribes(message, session: started) ?? false
            }
        }
        // A sessão acabou enquanto o áudio era transcrito: o que foi lido já saiu junto com ela.
        guard started == session else { return }
        // Desligaram a transcrição no meio: o texto não é entregue, a mensagem segue como chegou.
        let heard = (transcribes ? text : nil).map { message.replacingText(AudioInbox.prefix + $0) } ?? message
        // O filtro pode ter mudado no meio do caminho: vale o de agora.
        if let delivery = delivery(of: heard) {
            emit(.message(delivery))
        } else {
            discarded += 1
        }
        for next in waiting.removeValue(forKey: message.chat) ?? [] { accept(next) }
    }

    /// A vez do áudio chegou na fila. Só é baixado se, agora, a transcrição continua ligada, a sessão
    /// é a mesma e alguém ainda escuta a conversa e o remetente.
    private func stillTranscribes(_ message: IncomingMessage, session started: Int) -> Bool {
        transcribes && started == session && delivery(of: message) != nil
    }

    private func forgetPendingAudio() {
        session += 1
        waiting.removeAll()
    }

    private func isMine(_ message: IncomingMessage) -> Bool {
        guard let me = bridge.me else { return false }
        return message.sender == me
    }

    private var hasStoredSession: Bool {
        let contents = try? FileManager.default.contentsOfDirectory(atPath: sessionDirectory.path)
        return !(contents ?? []).isEmpty
    }
}

extension IncomingMessage {
    /// Um áudio sem texto nenhum: o que a transcrição pode preencher.
    var isBareAudio: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.contains { $0.type == "audio" }
    }

    func replacingText(_ text: String) -> IncomingMessage {
        IncomingMessage(
            id: id, chat: chat, chatName: chatName, isGroup: isGroup, sender: sender, senderName: senderName,
            text: text, mentionsMe: mentionsMe, quoted: quoted, attachments: attachments, sentAt: sentAt
        )
    }
}
