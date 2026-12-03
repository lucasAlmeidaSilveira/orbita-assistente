import AVFoundation
import Foundation
import Testing
import OrbitaCore
import OrbitaTestSupport
@testable import OrbitaConnectors

private let me: ContactID = "5511999990000@s.whatsapp.net"
private let proxima = AgentID("proxima")

/// A fonte ligada a um bridge e a um transcritor de mentira. O "áudio" é um arquivo de texto e a
/// transcrição é o que está escrito nele.
private struct AudioHarness {
    let source: WhatsAppSource
    let bridge = FakeBridge()
    let transcriber: FakeTranscriber
    let events = Collector<WhatsAppSource.Event>()
    let root: URL
    let audioFolder: URL

    init(_ transcriber: FakeTranscriber = FakeTranscriber(), patience: Duration = .seconds(5)) {
        self.transcriber = transcriber
        root = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-audio-\(UUID().uuidString)")
        audioFolder = root.appendingPathComponent("audio", isDirectory: true)
        source = WhatsAppSource(
            supervisor: SidecarSupervisor(launcher: bridge.launcher, sleep: { _ in }),
            sessionDirectory: root.appendingPathComponent("sessao", isDirectory: true),
            audio: AudioInbox(transcriber: transcriber, directory: audioFolder, patience: patience)
        )
    }

    /// Conecta escutando a Ana e, no grupo, só o Thiago.
    func start(transcribing: Bool = true) async throws {
        await source.configure(
            listeners: [.init(agent: proxima, filters: [.chat(ana), .chat(grupo), .groupSenders(group: grupo, senders: [thiago])])],
            blocked: []
        )
        Task { [events, source] in for await event in source.events { await events.add(event) } }
        await source.start()
        try await source.connect()
        bridge.notify("status", ["state": "connected", "me": me, "lastSyncAt": NSNull()])
        #expect(await eventually { await source.status.state == .connected })
        if transcribing { #expect(await source.setTranscription(true).state == .ready) }
    }

    func stop() async {
        await source.stop()
        try? FileManager.default.removeItem(at: root)
    }

    func delivered() async -> [IncomingMessage] {
        await events.values.compactMap { if case .message(let delivery) = $0 { delivery.message } else { nil } }
    }

    func waitForDeliveries(_ count: Int) async -> [IncomingMessage] {
        _ = await eventually { await delivered().count >= count }
        return await delivered()
    }

    var audioRequests: Int { bridge.requests.filter { $0 == "audio" }.count }

    var leftovers: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: audioFolder.path)) ?? []
    }
}

@Suite("Transcrição de áudio")
struct AudioTranscriptionTests {
    @Test("áudio de conversa escutada vira texto com [áudio], e o arquivo some depois")
    func transcribesListenedAudio() async throws {
        let harness = AudioHarness()
        try await harness.start()
        harness.bridge.setAudio("A1", Data("Consegue me mandar o orçamento até amanhã?".utf8))
        harness.bridge.emit(wireAudio("A1"))

        let delivered = await harness.waitForDeliveries(1)
        #expect(delivered.map(\.text) == ["[áudio] Consegue me mandar o orçamento até amanhã?"])
        #expect(delivered.first?.attachments.first?.type == "audio")
        let params = harness.bridge.params(of: "audio")
        #expect(params?["chat"] as? String == ana)
        #expect(params?["id"] as? String == "A1")
        #expect(params?["dir"] as? String == harness.audioFolder.path)
        // O transcritor recebeu um arquivo de dentro da pasta combinada, e ele já não existe.
        #expect(harness.transcriber.files.count == 1)
        #expect(harness.transcriber.files.first?.deletingLastPathComponent().lastPathComponent == "audio")
        #expect(harness.leftovers.isEmpty)
        await harness.stop()
    }

    @Test("áudio de conversa não escutada não é baixado")
    func neverDownloadsUnlistened() async throws {
        let harness = AudioHarness()
        try await harness.start()
        for id in ["F1", "G1", "C1"] { harness.bridge.setAudio(id, Data("segredo".utf8)) }
        // Conversa fora do filtro, pessoa não escutada num grupo escutado e um contato qualquer.
        harness.bridge.emit(wireAudio("F1", chat: familia, chatName: "Família", isGroup: true, sender: ana))
        harness.bridge.emit(wireAudio("G1", chat: grupo, chatName: "Grupo Produção", isGroup: true, sender: ana))
        harness.bridge.emit(wireAudio("C1", chat: "5511900000077@s.whatsapp.net", chatName: "Carlos", senderName: "Carlos"))
        harness.bridge.emit(wireMessage("M1", text: "mensagem escutada, para saber que as outras já passaram"))

        #expect(await harness.waitForDeliveries(1).map(\.id) == ["M1"])
        #expect(await harness.source.discarded == 3)
        #expect(harness.audioRequests == 0)
        #expect(harness.transcriber.files.isEmpty)
        #expect(harness.leftovers.isEmpty)
        await harness.stop()
    }

    @Test("com o toggle desligado nada é baixado nem transcrito")
    func offMeansOff() async throws {
        let harness = AudioHarness()
        try await harness.start(transcribing: false)
        harness.bridge.setAudio("A1", Data("texto que ninguém pediu".utf8))
        harness.bridge.emit(wireAudio("A1"))

        let delivered = await harness.waitForDeliveries(1)
        #expect(delivered.map(\.text) == [""])
        #expect(!delivered[0].hasReadableContent)
        #expect(harness.audioRequests == 0)

        // Ligou e desligou: volta a não baixar.
        await harness.source.setTranscription(true)
        await harness.source.setTranscription(false)
        harness.bridge.setAudio("A2", Data("outro".utf8))
        harness.bridge.emit(wireAudio("A2"))
        #expect(await harness.waitForDeliveries(2).map(\.text) == ["", ""])
        #expect(harness.audioRequests == 0)
        await harness.stop()
    }

    @Test("o toggle só liga com o reconhecimento pronto, e só pede a permissão quando mandam")
    func onlyTurnsOnWhenReady() async throws {
        let denied = TranscriptionStatus(state: .denied, reason: "Permita o reconhecimento de fala.")
        let waiting = TranscriptionStatus(state: .needsPermission, reason: "Ainda não perguntou.")
        let harness = AudioHarness(FakeTranscriber(waiting, afterAsking: denied))
        try await harness.start(transcribing: false)

        // Ao subir, o Helper religa sem perguntar: sem a permissão, fica desligado.
        #expect(await harness.source.setTranscription(true) == waiting)
        #expect(harness.transcriber.requests == 0)
        // Ao ligar pela tela, pergunta. A pessoa negou: continua desligado e o motivo volta.
        #expect(await harness.source.setTranscription(true, asking: true) == denied)
        #expect(harness.transcriber.requests == 1)
        #expect(await harness.source.transcriptionStatus() == denied)

        harness.bridge.setAudio("A1", Data("não era para baixar".utf8))
        harness.bridge.emit(wireAudio("A1"))
        #expect(await harness.waitForDeliveries(1).map(\.text) == [""])
        #expect(harness.audioRequests == 0)

        // Permissão dada nos Ajustes do Sistema: agora liga.
        harness.transcriber.set(.ready)
        #expect(await harness.source.setTranscription(true, asking: true) == .ready)
        harness.bridge.setAudio("A2", Data("agora sim".utf8))
        harness.bridge.emit(wireAudio("A2"))
        #expect(await harness.waitForDeliveries(2).map(\.text) == ["", "[áudio] agora sim"])
        await harness.stop()
    }

    @Test("sem transcritor a fonte responde que esta cópia não transcreve")
    func missingTranscriber() async throws {
        let source = WhatsAppSource(
            supervisor: SidecarSupervisor(launcher: FakeBridge().launcher, sleep: { _ in }),
            sessionDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("orbita-audio-\(UUID().uuidString)")
        )
        #expect(await source.transcriptionStatus() == .missing)
        #expect(await source.setTranscription(true, asking: true) == .missing)
    }

    @Test("a conversa sai em ordem: o que chega depois do áudio espera a transcrição")
    func keepsChatOrder() async throws {
        let harness = AudioHarness()
        try await harness.start()
        harness.transcriber.hold()
        harness.bridge.setAudio("A1", Data("primeiro o áudio".utf8))
        harness.bridge.emit(wireAudio("A1"))
        harness.bridge.emit(wireMessage("A2", text: "viu o áudio?"))
        harness.bridge.emit(wireMessage("G1", chat: grupo, chatName: "Grupo Produção", isGroup: true, sender: thiago, senderName: "Thiago", text: "subi o layout"))

        // A outra conversa não espera pelo áudio da Ana.
        #expect(await harness.waitForDeliveries(1).map(\.id) == ["G1"])
        #expect(await eventually { harness.transcriber.files.count == 1 })
        #expect(await harness.delivered().map(\.id) == ["G1"])

        harness.transcriber.open()
        let delivered = await harness.waitForDeliveries(3)
        #expect(delivered.map(\.id) == ["G1", "A1", "A2"])
        #expect(delivered[1].text == "[áudio] primeiro o áudio")
        await harness.stop()
    }

    @Test("um áudio por vez, mesmo com áudios de conversas diferentes")
    func oneAtATime() async throws {
        let harness = AudioHarness()
        try await harness.start()
        harness.transcriber.hold()
        harness.bridge.setAudio("A1", Data("da Ana".utf8))
        harness.bridge.setAudio("G1", Data("do Thiago".utf8))
        harness.bridge.emit(wireAudio("A1"))
        harness.bridge.emit(wireAudio("G1", chat: grupo, chatName: "Grupo Produção", isGroup: true, sender: thiago, senderName: "Thiago"))

        #expect(await eventually { harness.transcriber.files.count == 1 })
        try await Task.sleep(for: .milliseconds(50))
        // O segundo nem foi baixado enquanto o primeiro não termina.
        #expect(harness.transcriber.files.count == 1)
        #expect(harness.audioRequests == 1)

        harness.transcriber.open()
        let delivered = await harness.waitForDeliveries(2)
        #expect(Set(delivered.map(\.text)) == ["[áudio] da Ana", "[áudio] do Thiago"])
        #expect(harness.transcriber.maxConcurrent == 1)
        #expect(harness.leftovers.isEmpty)
        await harness.stop()
    }

    @Test("sem áudio no bridge ou sem texto na transcrição, a mensagem segue vazia e nada fica em disco")
    func failuresLeaveNoText() async throws {
        let harness = AudioHarness()
        try await harness.start()
        // O bridge não tem mais como baixar este.
        harness.bridge.emit(wireAudio("A1"))
        // Este baixa, mas o reconhecedor não devolve texto (silêncio).
        harness.bridge.setAudio("A2", Data())
        harness.bridge.emit(wireAudio("A2"))

        let delivered = await harness.waitForDeliveries(2)
        #expect(delivered.map(\.id) == ["A1", "A2"])
        #expect(delivered.map(\.text) == ["", ""])
        #expect(delivered.allSatisfy { !$0.hasReadableContent && $0.emptyContentLabel == "Áudio sem transcrição" })
        #expect(harness.audioRequests == 2)
        #expect(harness.leftovers.isEmpty)
        await harness.stop()
    }

    @Test("transcrição que não termina é cancelada no prazo, e a fila anda")
    func deadlineUnblocksTheQueue() async throws {
        let harness = AudioHarness(patience: .milliseconds(80))
        try await harness.start()
        harness.transcriber.hold()
        harness.bridge.setAudio("A1", Data("nunca termina".utf8))
        harness.bridge.emit(wireAudio("A1"))
        harness.bridge.emit(wireMessage("A2", text: "depois do áudio"))

        let delivered = await harness.waitForDeliveries(2)
        #expect(delivered.map(\.id) == ["A1", "A2"])
        #expect(delivered[0].text == "")
        #expect(harness.leftovers.isEmpty)
        await harness.stop()
    }

    @Test("sessão encerrada no meio da transcrição: o áudio não é entregue")
    func disconnectDropsPendingAudio() async throws {
        let harness = AudioHarness()
        try await harness.start()
        harness.transcriber.hold()
        harness.bridge.setAudio("A1", Data("da sessão que acabou".utf8))
        harness.bridge.emit(wireAudio("A1"))
        harness.bridge.emit(wireMessage("A2", text: "também some"))
        #expect(await eventually { harness.transcriber.files.count == 1 })

        try await harness.source.disconnect()
        harness.transcriber.open()
        #expect(await eventually { harness.leftovers.isEmpty })
        try await Task.sleep(for: .milliseconds(50))
        #expect(await harness.delivered().isEmpty)
        await harness.stop()
    }

    @Test("o filtro que vale é o do fim da transcrição")
    func filterIsCheckedAgain() async throws {
        let harness = AudioHarness()
        try await harness.start()
        harness.transcriber.hold()
        harness.bridge.setAudio("A1", Data("a Ana entrou em Nunca ler".utf8))
        harness.bridge.emit(wireAudio("A1"))
        #expect(await eventually { harness.transcriber.files.count == 1 })

        await harness.source.configure(listeners: [.init(agent: proxima, filters: [.chat(ana)])], blocked: [ana])
        harness.transcriber.open()
        #expect(await eventually { await harness.source.discarded == 1 })
        #expect(await harness.delivered().isEmpty)
        #expect(harness.leftovers.isEmpty)
        await harness.stop()
    }

    @Test("áudio que esperava na fila não é baixado se a conversa saiu da escuta enquanto esperava")
    func queuedAudioIsCheckedBeforeDownload() async throws {
        let harness = AudioHarness()
        try await harness.start()
        harness.transcriber.hold()
        harness.bridge.setAudio("A1", Data("da Ana".utf8))
        harness.bridge.setAudio("G1", Data("do Thiago, que entrou em Nunca ler".utf8))
        harness.bridge.emit(wireAudio("A1"))
        harness.bridge.emit(wireAudio("G1", chat: grupo, chatName: "Grupo Produção", isGroup: true, sender: thiago, senderName: "Thiago"))
        #expect(await eventually { harness.transcriber.files.count == 1 })

        // O áudio do grupo ainda espera a vez quando o grupo entra em "Nunca ler".
        await harness.source.configure(
            listeners: [.init(agent: proxima, filters: [.chat(ana), .chat(grupo), .groupSenders(group: grupo, senders: [thiago])])],
            blocked: [grupo]
        )
        harness.transcriber.open()
        #expect(await harness.waitForDeliveries(1).map(\.text) == ["[áudio] da Ana"])
        #expect(await eventually { await harness.source.discarded == 1 })
        // Nunca foi a disco: o bridge só recebeu o pedido do primeiro.
        #expect(harness.audioRequests == 1)
        #expect(harness.transcriber.files.count == 1)
        #expect(harness.leftovers.isEmpty)
        await harness.stop()
    }

    @Test("transcrição desligada com áudio na fila: o da fila não é baixado e o que estava no meio segue sem o texto")
    func turningOffStopsTheQueue() async throws {
        let harness = AudioHarness()
        try await harness.start()
        harness.transcriber.hold()
        harness.bridge.setAudio("A1", Data("já estava sendo transcrito".utf8))
        harness.bridge.setAudio("G1", Data("esperava a vez".utf8))
        harness.bridge.emit(wireAudio("A1"))
        harness.bridge.emit(wireAudio("G1", chat: grupo, chatName: "Grupo Produção", isGroup: true, sender: thiago, senderName: "Thiago"))
        #expect(await eventually { harness.transcriber.files.count == 1 })

        await harness.source.setTranscription(false)
        harness.transcriber.open()
        let delivered = await harness.waitForDeliveries(2)
        // As duas mensagens chegam, como áudio sem texto: nada de "[áudio] …" com o toggle desligado.
        #expect(Set(delivered.map(\.id)) == ["A1", "G1"])
        #expect(delivered.allSatisfy { !$0.text.hasPrefix(AudioInbox.prefix) })
        #expect(harness.audioRequests == 1)
        #expect(harness.leftovers.isEmpty)
        await harness.stop()
    }

    @Test("sobra de uma transcrição interrompida sai quando a fonte sobe")
    func sweepsLeftovers() async throws {
        let harness = AudioHarness()
        try FileManager.default.createDirectory(at: harness.audioFolder, withIntermediateDirectories: true)
        try Data("áudio de antes de o Helper cair".utf8).write(to: harness.audioFolder.appendingPathComponent("sobra.ogg"))
        try await harness.start()
        #expect(harness.leftovers.isEmpty)
        await harness.stop()
    }

    @Test("caminho fora da pasta combinada não é lido nem apagado")
    func ignoresFilesOutsideTheFolder() async throws {
        let harness = AudioHarness()
        try await harness.start()
        try FileManager.default.createDirectory(at: harness.root, withIntermediateDirectories: true)
        let outside = harness.root.appendingPathComponent("fora.txt")
        try Data("arquivo de outra pasta".utf8).write(to: outside)
        harness.bridge.audioPathOverride = outside.path
        harness.bridge.setAudio("A1", Data("qualquer".utf8))
        harness.bridge.emit(wireAudio("A1"))

        #expect(await harness.waitForDeliveries(1).map(\.text) == [""])
        #expect(harness.transcriber.files.isEmpty)
        #expect(FileManager.default.fileExists(atPath: outside.path))
        await harness.stop()
    }
}

@Suite("Transcritor local")
struct LocalTranscriberTests {
    @Test("o estado sai dos três fatos: reconhecimento local, permissão e se dá para perguntar")
    func statusFromFacts() {
        #expect(LocalTranscriber.status(hasLocalRecognition: true, access: .authorized, canAsk: true) == .ready)
        #expect(LocalTranscriber.status(hasLocalRecognition: true, access: .authorized, canAsk: false) == .ready)
        #expect(LocalTranscriber.status(hasLocalRecognition: true, access: .notDetermined, canAsk: true).state == .needsPermission)
        #expect(LocalTranscriber.status(hasLocalRecognition: true, access: .denied, canAsk: true).state == .denied)
        // Sem o texto de permissão no Info.plist o macOS encerra quem pergunta: ninguém pergunta.
        #expect(LocalTranscriber.status(hasLocalRecognition: true, access: .notDetermined, canAsk: false).state == .unavailable)
        // Sem pt-BR local não adianta nem ter a permissão.
        let missing = LocalTranscriber.status(hasLocalRecognition: false, access: .authorized, canAsk: true)
        #expect(missing.state == .unavailable)
        #expect(missing.reason?.contains("português") == true)
        for access in [LocalTranscriber.Access.notDetermined, .denied] {
            #expect(LocalTranscriber.status(hasLocalRecognition: true, access: access, canAsk: true).reason?.isEmpty == false)
        }
    }

    @Test("o processo de teste não tem o texto de permissão: o transcritor de verdade não pergunta")
    func neverAsksWithoutUsageDescription() async {
        // Sem isto, pedir a permissão encerraria o processo. O estado nunca é "pede permissão" aqui.
        let transcriber = LocalTranscriber()
        let before = await transcriber.status()
        #expect(before.state != .needsPermission)
        #expect(await transcriber.requestAccess() == before)
    }

    private static let speechFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!

    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-som-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test("nota de voz em Ogg Opus, o formato do WhatsApp, abre e vira PCM de 16 kHz")
    func decodesOggOpus() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("nota.ogg")
        try #require(Data(base64Encoded: Self.oggOpusTone, options: .ignoreUnknownCharacters)).write(to: file)

        var frames = 0
        let seconds = try AudioDecoder.read(file, as: Self.speechFormat, maxSeconds: 600) { buffer in
            #expect(buffer.format == Self.speechFormat)
            frames += Int(buffer.frameLength)
        }
        #expect(abs(seconds - 1.0) < 0.1)
        #expect(abs(frames - 16_000) < 1_600)
    }

    @Test("áudio em estéreo de 44,1 kHz é lido em pedaços, até o limite de duração")
    func decodesInChunksUpToTheLimit() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("tom.wav")
        try Self.writeTone(to: file, seconds: 2.5)

        var chunks = 0
        let seconds = try AudioDecoder.read(file, as: Self.speechFormat, maxSeconds: 600) { _ in chunks += 1 }
        #expect(abs(seconds - 2.5) < 0.05)
        #expect(chunks >= 3)

        #expect(throws: TranscriptionError.tooLong) {
            try AudioDecoder.read(file, as: Self.speechFormat, maxSeconds: 2) { _ in }
        }
    }

    @Test("arquivo que não é áudio não abre")
    func rejectsNonAudio() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("nota.ogg")
        try Data("isto não é um áudio".utf8).write(to: file)
        #expect(throws: TranscriptionError.unreadable) {
            try AudioDecoder.read(file, as: Self.speechFormat, maxSeconds: 600) { _ in }
        }
        #expect(throws: TranscriptionError.unreadable) {
            try AudioDecoder.read(folder.appendingPathComponent("não-existe.ogg"), as: Self.speechFormat, maxSeconds: 600) { _ in }
        }
    }

    /// Um tom de 440 Hz em WAV, estéreo, 44,1 kHz.
    private static func writeTone(to file: URL, seconds: Double) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let count = AVAudioFrameCount(seconds * format.sampleRate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count))
        buffer.frameLength = count
        for channel in 0..<2 {
            let samples = try #require(buffer.floatChannelData?[channel])
            for frame in 0..<Int(count) {
                samples[frame] = 0.3 * sin(2 * .pi * 440 * Float(frame) / Float(format.sampleRate))
            }
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ]
        try AVAudioFile(forWriting: file, settings: settings).write(from: buffer)
    }

    /// Um segundo de tom de 440 Hz em Ogg Opus mono (1,4 KB): pacotes Opus do codificador do macOS
    /// empacotados em Ogg, como a nota de voz do WhatsApp.
    private static let oggOpusTone = """
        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
        """
}
