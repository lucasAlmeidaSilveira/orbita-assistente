import AVFoundation
import Foundation
import Speech

/// O microfone de verdade: `AVAudioEngine` entrega o áudio ao framework Speech, só com
/// reconhecimento local (o que você fala não sai do Mac).
struct MicrophoneListener: SpeechListening {
    static let locale = Locale(identifier: "pt-BR")

    func listen() -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            let session = MicrophoneSession(continuation)
            continuation.onTermination = { _ in session.stop() }
            // Fora do ator principal: o áudio e o reconhecedor chamam de outras filas.
            Task.detached { await session.start() }
        }
    }

    /// Confere, e pede se preciso, as duas permissões: fala e microfone.
    static func ensureAccess() async throws {
        // Sem os textos de permissão no Info.plist (app fora do pacote) o macOS encerra quem pergunta.
        guard Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil,
              Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil else {
            throw DictationError.notBundled
        }
        guard SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition == true else {
            throw DictationError.noLocalRecognition
        }
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            break
        case .notDetermined:
            let granted = await withCheckedContinuation { answer in
                SFSpeechRecognizer.requestAuthorization { answer.resume(returning: $0 == .authorized) }
            }
            guard granted else { throw DictationError.speechDenied }
        default:
            throw DictationError.speechDenied
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw DictationError.microphoneDenied }
        default:
            throw DictationError.microphoneDenied
        }
    }
}

/// Uma escuta: do clique no microfone até ele desligar. O áudio chega numa fila, o texto em outra
/// e o `stop` de uma terceira; o cadeado guarda o que elas dividem.
private final class MicrophoneSession: @unchecked Sendable {
    private let continuation: AsyncThrowingStream<String, any Error>.Continuation
    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var recognizer: SFSpeechRecognizer?
    private var isStopped = false

    init(_ continuation: AsyncThrowingStream<String, any Error>.Continuation) {
        self.continuation = continuation
    }

    func start() async {
        do {
            try await MicrophoneListener.ensureAccess()
            try begin()
        } catch {
            stop()
            continuation.finish(throwing: error)
        }
    }

    private func begin() throws {
        guard let recognizer = SFSpeechRecognizer(locale: MicrophoneListener.locale), recognizer.isAvailable else {
            throw DictationError.noLocalRecognition
        }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw DictationError.noMicrophone }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true

        let alreadyStopped = lock.withLock {
            if !isStopped {
                self.engine = engine
                self.request = request
                self.recognizer = recognizer
            }
            return isStopped
        }
        // Desligaram enquanto a permissão era pedida: o microfone nem abre.
        guard !alreadyStopped else { return }

        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            throw DictationError.noMicrophone
        }
        let started = recognizer.recognitionTask(with: request) { [weak self] result, error in
            if let result {
                self?.continuation.yield(result.bestTranscription.formattedString)
                if result.isFinal { self?.finish(nil) }
            } else if error != nil {
                self?.finish(DictationError.failed)
            }
        }
        let stoppedMeanwhile = lock.withLock {
            task = started
            return isStopped
        }
        if stoppedMeanwhile { started.cancel() }
    }

    /// O reconhecedor terminou sozinho (ou falhou): fecha o microfone e o fluxo.
    private func finish(_ error: (any Error)?) {
        let wasStopped = lock.withLock { isStopped }
        stop()
        // Erro depois de desligarem é só o cancelamento: não vai para a tela.
        continuation.finish(throwing: wasStopped ? nil : error)
    }

    /// Desliga o microfone e solta o reconhecedor. Pode ser chamado mais de uma vez.
    func stop() {
        let held: (AVAudioEngine?, SFSpeechAudioBufferRecognitionRequest?, SFSpeechRecognitionTask?) = lock.withLock {
            defer {
                engine = nil
                request = nil
                task = nil
                recognizer = nil
            }
            isStopped = true
            return (engine, request, task)
        }
        if let engine = held.0 {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        held.1?.endAudio()
        held.2?.cancel()
    }
}
