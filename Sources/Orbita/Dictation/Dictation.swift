import Foundation
import Observation
import SwiftUI

/// Quem ouve o microfone e devolve o que entendeu.
protocol SpeechListening: Sendable {
    /// Começa a ouvir. Cada valor é a frase inteira reconhecida até ali (o seguinte substitui o
    /// anterior). O fluxo acaba quando a escuta acaba; quem deixa de ler o fluxo desliga o microfone.
    func listen() -> AsyncThrowingStream<String, any Error>
}

/// Por que o ditado não começou. O texto vai para a tela.
enum DictationError: Error, Equatable, LocalizedError {
    case speechDenied
    case microphoneDenied
    case noLocalRecognition
    case noMicrophone
    case notBundled
    case failed

    var errorDescription: String? {
        switch self {
        case .speechDenied:
            "Permita o reconhecimento de fala para o Órbita em Ajustes do Sistema › Privacidade e Segurança › Reconhecimento de Fala."
        case .microphoneDenied:
            "Permita o microfone para o Órbita em Ajustes do Sistema › Privacidade e Segurança › Microfone."
        case .noLocalRecognition:
            "Este Mac não tem reconhecimento de fala local em português. Baixe o idioma em Ajustes do Sistema › Teclado › Ditado."
        case .noMicrophone:
            "Nenhum microfone encontrado."
        case .notBundled:
            "O ditado só funciona no app montado: abra o Órbita pelo Scripts/run.sh."
        case .failed:
            "O ditado parou: o reconhecimento de fala não respondeu."
        }
    }
}

/// O ditado do app: um microfone por vez, que escreve no campo que o ligou (fase 6, decisão 8).
/// A fala vira texto no próprio Mac; aqui nada chama modelo nem o Helper.
@Observable @MainActor
final class Dictation {
    /// O que um campo mostra quando o ditado dele não começa.
    struct Failure: Equatable {
        let field: UUID
        let message: String
    }

    /// O campo que está ouvindo agora.
    private(set) var listening: UUID?
    private(set) var failure: Failure?

    private let listener: any SpeechListening
    private let limit: Duration
    private var session: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?

    /// O ditado do app. Na demonstração e na captura de tela ninguém toca no microfone de verdade.
    static let shared = Dictation(
        listener: usesMicrophone(LaunchOptions.current) ? MicrophoneListener() : DemoListener()
    )

    /// Só o app aberto por uma pessoa ouve o microfone: `--demo` e `--snapshot` usam o ouvinte de mentira.
    static func usesMicrophone(_ options: LaunchOptions) -> Bool {
        !options.demo && options.snapshot == nil
    }

    /// - Parameter limit: o microfone nunca fica aberto mais que isto, mesmo esquecido.
    init(listener: any SpeechListening, limit: Duration = .seconds(60)) {
        self.listener = listener
        self.limit = limit
    }

    func isListening(_ field: UUID) -> Bool { listening == field }

    func message(for field: UUID) -> String? {
        failure?.field == field ? failure?.message : nil
    }

    /// Clique no microfone: liga para este campo, ou desliga se já era ele que ouvia.
    func toggle(_ field: UUID, into text: Binding<String>) {
        if listening == field {
            stop()
        } else {
            start(field, into: text)
        }
    }

    func start(_ field: UUID, into text: Binding<String>) {
        stop()
        failure = nil
        listening = field
        // O que já estava escrito fica; o ditado entra depois.
        let before = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let heard = listener.listen()
        session = Task { [weak self] in
            do {
                for try await phrase in heard {
                    guard let self, self.listening == field, !Task.isCancelled else { return }
                    text.wrappedValue = Self.joined(before, phrase)
                }
            } catch {
                self?.fail(field, error)
            }
            self?.ended(field)
        }
        watchdog = Task { [weak self, limit] in
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled else { return }
            self?.stop(field)
        }
    }

    /// Desliga o microfone. Com `field`, só se for ele que está ouvindo (o campo saiu da tela, enviou).
    func stop(_ field: UUID? = nil) {
        guard listening != nil, field == nil || field == listening else { return }
        listening = nil
        // Quem lê o fluxo parou: é isso que desliga o microfone.
        session?.cancel()
        session = nil
        watchdog?.cancel()
        watchdog = nil
    }

    func dismissFailure(_ field: UUID) {
        if failure?.field == field { failure = nil }
    }

    private func ended(_ field: UUID) {
        guard listening == field else { return }
        listening = nil
        session = nil
        watchdog?.cancel()
        watchdog = nil
    }

    private func fail(_ field: UUID, _ error: any Error) {
        guard listening == field, !(error is CancellationError) else { return }
        let message = (error as? LocalizedError)?.errorDescription ?? DictationError.failed.errorDescription ?? ""
        failure = Failure(field: field, message: message)
    }

    /// O texto do campo com o ditado depois do que já estava lá.
    static func joined(_ before: String, _ phrase: String) -> String {
        let heard = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        if before.isEmpty { return heard }
        return heard.isEmpty ? before : "\(before) \(heard)"
    }
}

/// O "microfone" da demonstração: dita uma frase pronta, palavra por palavra, e continua ouvindo.
struct DemoListener: SpeechListening {
    var phrase = "crie um agente que resuma as mensagens da Ana toda sexta"
    var pace = Duration.milliseconds(90)

    func listen() -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            let speaking = Task {
                var heard: [Substring] = []
                for word in phrase.split(separator: " ") {
                    try? await Task.sleep(for: pace)
                    guard !Task.isCancelled else { return }
                    heard.append(word)
                    continuation.yield(heard.joined(separator: " "))
                }
            }
            continuation.onTermination = { _ in speaking.cancel() }
        }
    }
}
