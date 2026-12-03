import AVFoundation
import Foundation
import OrbitaCore
import Speech

/// Transcrição pelo framework Speech do macOS, só com reconhecimento local: o áudio não sai do Mac.
public struct LocalTranscriber: AudioTranscribing {
    public static let locale = Locale(identifier: "pt-BR")
    /// Áudio mais longo que isto não é transcrito.
    public static let maxSeconds: TimeInterval = 600
    /// Quanto esperar a resposta ao pedido de permissão do macOS.
    private static let answerPatience = Duration.seconds(60)

    public init() {}

    // MARK: Estado

    /// O que o macOS diz sobre a permissão de fala deste processo.
    public enum Access: Sendable {
        case authorized, notDetermined, denied

        init(_ status: SFSpeechRecognizerAuthorizationStatus) {
            switch status {
            case .authorized: self = .authorized
            case .notDetermined: self = .notDetermined
            default: self = .denied
            }
        }
    }

    /// O estado a partir dos três fatos que o decidem.
    /// - Parameter canAsk: o `Info.plist` do processo tem o texto da permissão de fala. Sem ele o
    ///   macOS encerra o processo que pergunta, então ninguém pergunta.
    public static func status(hasLocalRecognition: Bool, access: Access, canAsk: Bool) -> TranscriptionStatus {
        guard hasLocalRecognition else {
            return TranscriptionStatus(
                state: .unavailable,
                reason: "Este Mac não tem reconhecimento de fala local em português. Baixe o idioma em Ajustes do Sistema › Teclado › Ditado."
            )
        }
        switch access {
        case .authorized:
            return .ready
        case .denied:
            return TranscriptionStatus(
                state: .denied,
                reason: "Permita o reconhecimento de fala para o Órbita em Ajustes do Sistema › Privacidade e Segurança › Reconhecimento de Fala."
            )
        case .notDetermined where canAsk:
            return TranscriptionStatus(
                state: .needsPermission, reason: "O macOS ainda não perguntou se o Órbita pode usar o reconhecimento de fala."
            )
        case .notDetermined:
            return TranscriptionStatus(
                state: .unavailable, reason: "Esta cópia do Órbita roda fora do pacote do app e não pode pedir a permissão de fala."
            )
        }
    }

    public func status() async -> TranscriptionStatus {
        Self.status(
            hasLocalRecognition: SFSpeechRecognizer(locale: Self.locale)?.supportsOnDeviceRecognition ?? false,
            access: Access(SFSpeechRecognizer.authorizationStatus()),
            canAsk: Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil
        )
    }

    public func requestAccess() async -> TranscriptionStatus {
        let current = await status()
        guard current.state == .needsPermission else { return current }
        // A resposta chega quando a pessoa decide. Se o pedido nunca aparecer, o prazo devolve o controle.
        let (answers, answer) = AsyncStream.makeStream(of: Void.self)
        SFSpeechRecognizer.requestAuthorization { _ in answer.finish() }
        let deadline = Task {
            try? await Task.sleep(for: Self.answerPatience)
            answer.finish()
        }
        for await _ in answers {}
        deadline.cancel()
        let after = await status()
        guard after.state == .needsPermission else { return after }
        return TranscriptionStatus(
            state: .needsPermission, reason: "Responda ao pedido de permissão do macOS e ligue de novo."
        )
    }

    // MARK: Transcrição

    public func transcribe(_ file: URL) async throws -> String {
        guard await status().state == .ready, let recognizer = SFSpeechRecognizer(locale: Self.locale) else {
            throw TranscriptionError.notReady
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        // Nada de servidor: se o reconhecimento local não der conta, falha.
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        try AudioDecoder.read(file, as: request.nativeAudioFormat, maxSeconds: Self.maxSeconds) { request.append($0) }
        request.endAudio()

        let recognition = Recognition()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                recognition.begin(continuation) {
                    recognizer.recognitionTask(with: request) { result, error in
                        if let result, result.isFinal {
                            recognition.finish(.success(result.bestTranscription.formattedString))
                        } else if error != nil {
                            recognition.finish(.failure(TranscriptionError.failed))
                        }
                    }
                }
            }
        } onCancel: {
            recognition.cancel()
        }
    }
}

/// Uma transcrição em andamento: o reconhecedor chama de outra fila e pode chamar mais de uma vez;
/// só a primeira resposta vale.
private final class Recognition: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String, any Error>?
    private var task: SFSpeechRecognitionTask?
    private var isCancelled = false

    func begin(_ continuation: CheckedContinuation<String, any Error>, start: () -> SFSpeechRecognitionTask) {
        let wasCancelled = lock.withLock {
            if !isCancelled { self.continuation = continuation }
            return isCancelled
        }
        guard !wasCancelled else {
            continuation.resume(throwing: CancellationError())
            return
        }
        let started = start()
        let cancelledMeanwhile = lock.withLock {
            task = started
            return isCancelled
        }
        if cancelledMeanwhile { started.cancel() }
    }

    func finish(_ result: Result<String, any Error>) {
        let waiting = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(with: result)
    }

    func cancel() {
        let running = lock.withLock {
            isCancelled = true
            return task
        }
        running?.cancel()
        finish(.failure(CancellationError()))
    }
}

/// Abre um arquivo de áudio (Ogg Opus das notas de voz, M4A, MP3, WAV) e o entrega em PCM.
enum AudioDecoder {
    /// Lê o arquivo inteiro, convertido para `format`, em pedaços de até um segundo.
    /// - Returns: a duração lida, em segundos.
    @discardableResult
    static func read(
        _ file: URL, as format: AVAudioFormat, maxSeconds: TimeInterval, into sink: (AVAudioPCMBuffer) -> Void
    ) throws -> TimeInterval {
        guard let reader = Reader(file) else { throw TranscriptionError.unreadable }
        guard reader.declaredSeconds <= maxSeconds else { throw TranscriptionError.tooLong }
        guard let converter = AVAudioConverter(from: reader.format, to: format) else { throw TranscriptionError.unreadable }
        // A duração que o arquivo declara pode ser uma estimativa: o limite vale também para o que foi lido.
        let limit = Int(maxSeconds * format.sampleRate)
        var total = 0
        while true {
            guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate)) else {
                throw TranscriptionError.unreadable
            }
            var failure: NSError?
            let status = converter.convert(to: output, error: &failure) { _, state in
                let next = reader.next()
                state.pointee = next == nil ? .endOfStream : .haveData
                return next
            }
            if status == .error { throw TranscriptionError.unreadable }
            if output.frameLength > 0 {
                total += Int(output.frameLength)
                guard total <= limit else { throw TranscriptionError.tooLong }
                sink(output)
            }
            if status == .endOfStream || output.frameLength == 0 { break }
        }
        return Double(total) / format.sampleRate
    }

    /// O arquivo aberto e o pedaço que o conversor pede a cada vez. O conversor chama `next`
    /// dentro do próprio `convert`, na mesma tarefa: nada aqui roda em paralelo.
    private final class Reader: @unchecked Sendable {
        private let audio: AVAudioFile
        private let chunk: AVAudioPCMBuffer
        private var reachedEnd = false

        init?(_ file: URL) {
            guard let audio = try? AVAudioFile(forReading: file),
                  let chunk = AVAudioPCMBuffer(
                      pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.processingFormat.sampleRate)
                  ) else { return nil }
            self.audio = audio
            self.chunk = chunk
        }

        var format: AVAudioFormat { audio.processingFormat }
        var declaredSeconds: TimeInterval { Double(audio.length) / audio.processingFormat.sampleRate }

        /// O próximo segundo de áudio, ou `nil` no fim do arquivo.
        func next() -> AVAudioPCMBuffer? {
            guard !reachedEnd else { return nil }
            do { try audio.read(into: chunk) } catch { reachedEnd = true }
            if chunk.frameLength == 0 { reachedEnd = true }
            return reachedEnd ? nil : chunk
        }
    }
}
