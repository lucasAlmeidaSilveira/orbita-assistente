import Foundation
import os
import OrbitaCore

/// Transforma um arquivo de áudio em texto, sem sair do Mac.
public protocol AudioTranscribing: Sendable {
    /// O estado agora. Só lê: não pergunta nada a ninguém.
    func status() async -> TranscriptionStatus
    /// Pede a permissão de fala, se ela ainda não foi perguntada, e devolve o estado depois da resposta.
    func requestAccess() async -> TranscriptionStatus
    /// O texto do áudio. Lança se não deu para transcrever.
    func transcribe(_ file: URL) async throws -> String
}

public enum TranscriptionError: Error, Equatable, Sendable {
    /// Sem reconhecimento local ou sem permissão.
    case notReady
    /// O arquivo não abre como áudio.
    case unreadable
    /// Passa do limite de duração.
    case tooLong
    case timedOut
    /// O reconhecedor não devolveu texto (silêncio, ruído, erro dele).
    case failed
}

/// A fila dos áudios a transcrever: baixa pelo bridge, transcreve e apaga, um por vez.
/// O arquivo só existe durante a transcrição, numa pasta que só o usuário lê.
public actor AudioInbox {
    /// Como o texto de um áudio entra na mensagem.
    public static let prefix = "[áudio] "

    public nonisolated let transcriber: any AudioTranscribing
    public nonisolated let directory: URL
    private let patience: Duration
    /// A transcrição em andamento ou a última da fila: a próxima espera por ela.
    private var tail: Task<String?, Never>?

    private static let log = Logger(subsystem: OrbitaXPC.appBundleID, category: "áudio")

    /// - Parameter patience: quanto esperar uma transcrição antes de desistir dela.
    public init(
        transcriber: any AudioTranscribing, directory: URL = AudioInbox.defaultDirectory,
        patience: Duration = .seconds(300)
    ) {
        self.transcriber = transcriber
        self.directory = directory
        self.patience = patience
    }

    /// `~/Library/Application Support/Orbita/audio`
    public static var defaultDirectory: URL {
        URL.applicationSupportDirectory
            .appendingPathComponent("Orbita", isDirectory: true)
            .appendingPathComponent("audio", isDirectory: true)
    }

    /// Apaga o que sobrou de uma transcrição interrompida (o Helper caiu no meio).
    public func sweep() {
        let leftovers = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in leftovers { try? FileManager.default.removeItem(at: file) }
    }

    /// O texto de um áudio, ou `nil` se não deu: o bridge não tem mais o áudio, ele é longo
    /// demais, não tem fala. Espera a vez, porque só um áudio é transcrito por vez.
    /// - Parameter admits: perguntado quando a vez chega, logo antes de baixar. O áudio pode ter
    ///   esperado minutos na fila; se a conversa saiu da escuta ou a transcrição foi desligada
    ///   nesse meio-tempo, nada é baixado.
    public func text(
        chat: ContactID, id: String, using client: BridgeClient,
        admits: @escaping @Sendable () async -> Bool = { true }
    ) async -> String? {
        let previous = tail
        let task = Task { [weak self] () -> String? in
            _ = await previous?.value
            guard await admits() else { return nil }
            return await self?.run(chat: chat, id: id, client: client)
        }
        tail = task
        return await task.value
    }

    private func run(chat: ContactID, id: String, client: BridgeClient) async -> String? {
        let path: String
        do {
            path = try await client.audio(chat: chat, id: id, directory: directory.path)
        } catch {
            // Nunca o conteúdo nem a conversa: só o tipo do erro.
            Self.log.info("Áudio não baixado: \(String(describing: type(of: error)), privacy: .public)")
            return nil
        }
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        // O bridge grava dentro da pasta combinada. O que vier de outro lugar não é lido nem apagado.
        guard file.deletingLastPathComponent().path == directory.resolvingSymlinksInPath().path else { return nil }
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            let text = try await Self.withDeadline(patience) { [transcriber] in try await transcriber.transcribe(file) }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        } catch {
            Self.log.info("Áudio não transcrito: \(String(describing: type(of: error)), privacy: .public)")
            return nil
        }
    }

    /// Roda `work` até o prazo. Passou, a transcrição é cancelada e a fila anda.
    private static func withDeadline(
        _ limit: Duration, _ work: @escaping @Sendable () async throws -> String
    ) async throws -> String {
        try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(for: limit)
                throw TranscriptionError.timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw TranscriptionError.failed }
            return first
        }
    }
}
