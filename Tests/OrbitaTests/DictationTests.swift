import Foundation
import SwiftUI
import Testing
@testable import Orbita

/// Reconhecedor de mentira: o teste "fala" as frases e vê se o microfone foi desligado.
private final class FakeListener: SpeechListening, @unchecked Sendable {
    private let lock = NSLock()
    private var open: [AsyncThrowingStream<String, any Error>.Continuation] = []
    private var closed = 0
    private let error: DictationError?

    /// - Parameter error: com isto a escuta falha de saída, como sem permissão.
    init(failing error: DictationError? = nil) {
        self.error = error
    }

    /// Quantas vezes o microfone foi ligado e quantas foi desligado.
    var sessions: Int { lock.withLock { open.count } }
    var closedSessions: Int { lock.withLock { closed } }

    func listen() -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            continuation.onTermination = { [weak self] _ in self?.didClose() }
            lock.withLock { open.append(continuation) }
            if let error { continuation.finish(throwing: error) }
        }
    }

    private func didClose() {
        lock.lock()
        closed += 1
        lock.unlock()
    }

    /// A frase reconhecida até agora, na escuta mais recente.
    func say(_ phrase: String) {
        let current = lock.withLock { open.last }
        current?.yield(phrase)
    }

    /// O reconhecedor terminou sozinho.
    func finish() {
        let current = lock.withLock { open.last }
        current?.finish()
    }
}

/// Um campo de texto sem tela.
@MainActor
private final class Field {
    var text: String
    let id = UUID()

    init(_ text: String = "") {
        self.text = text
    }

    var binding: Binding<String> {
        Binding(get: { self.text }, set: { self.text = $0 })
    }
}

@MainActor
@Suite("Ditado")
struct DictationTests {
    @Test("o ditado escreve no campo, depois do que já estava escrito, até o microfone desligar")
    func writesIntoTheField() async throws {
        let listener = FakeListener()
        let dictation = Dictation(listener: listener)
        let field = Field("Lume,")

        dictation.toggle(field.id, into: field.binding)
        #expect(dictation.isListening(field.id))
        listener.say("crie")
        await eventually { field.text == "Lume, crie" }
        listener.say("crie um agente")
        await eventually { field.text == "Lume, crie um agente" }

        // Segundo clique: desliga.
        dictation.toggle(field.id, into: field.binding)
        #expect(!dictation.isListening(field.id))
        await eventually { listener.closedSessions == 1 }
        // O que o reconhecedor ainda mandar depois disso não mexe no campo.
        listener.say("texto atrasado")
        try await Task.sleep(for: .milliseconds(40))
        #expect(field.text == "Lume, crie um agente")
        #expect(listener.sessions == 1)
    }

    @Test("campo vazio recebe só o que foi dito; espaços das pontas não entram")
    func joinsText() async {
        #expect(Dictation.joined("", " resuma a semana ") == "resuma a semana")
        #expect(Dictation.joined("Lume,", "resuma a semana") == "Lume, resuma a semana")
        #expect(Dictation.joined("Lume,", "  ") == "Lume,")

        let listener = FakeListener()
        let dictation = Dictation(listener: listener)
        let field = Field()
        dictation.start(field.id, into: field.binding)
        listener.say("resuma a semana")
        await eventually { field.text == "resuma a semana" }
        dictation.stop()
    }

    @Test("sem permissão: o motivo aparece para o campo que pediu e nada é escrito")
    func failureIsShownToTheField() async {
        let listener = FakeListener(failing: .microphoneDenied)
        let dictation = Dictation(listener: listener)
        let field = Field("já estava aqui")
        let other = Field()

        dictation.toggle(field.id, into: field.binding)
        await eventually { dictation.message(for: field.id) != nil }
        #expect(dictation.message(for: field.id) == DictationError.microphoneDenied.errorDescription)
        #expect(dictation.message(for: other.id) == nil)
        #expect(!dictation.isListening(field.id))
        #expect(field.text == "já estava aqui")

        dictation.dismissFailure(other.id)
        #expect(dictation.failure != nil)
        dictation.dismissFailure(field.id)
        #expect(dictation.failure == nil)
    }

    @Test("todo motivo de falha é uma frase que diz o que fazer")
    func failuresHaveText() {
        let all: [DictationError] = [.speechDenied, .microphoneDenied, .noLocalRecognition, .noMicrophone, .notBundled, .failed]
        for error in all {
            #expect((error.errorDescription ?? "").count > 20)
        }
        #expect(DictationError.microphoneDenied.errorDescription?.contains("Microfone") == true)
        #expect(DictationError.speechDenied.errorDescription?.contains("Reconhecimento de Fala") == true)
    }

    @Test("um microfone por vez: ligar em outro campo desliga o primeiro")
    func oneFieldAtATime() async {
        let listener = FakeListener()
        let dictation = Dictation(listener: listener)
        let bar = Field()
        let panel = Field()

        dictation.toggle(bar.id, into: bar.binding)
        dictation.toggle(panel.id, into: panel.binding)
        #expect(!dictation.isListening(bar.id))
        #expect(dictation.isListening(panel.id))
        await eventually { listener.sessions == 2 && listener.closedSessions == 1 }

        listener.say("pausar o Draugr")
        await eventually { panel.text == "pausar o Draugr" }
        #expect(bar.text == "")

        // Quem saiu da tela só desliga o microfone se era ele que ouvia.
        dictation.stop(bar.id)
        #expect(dictation.isListening(panel.id))
        dictation.stop(panel.id)
        #expect(dictation.listening == nil)
        await eventually { listener.closedSessions == 2 }
    }

    @Test("o microfone não fica aberto além do limite")
    func stopsAtTheLimit() async {
        let listener = FakeListener()
        let dictation = Dictation(listener: listener, limit: .milliseconds(60))
        let field = Field()
        dictation.toggle(field.id, into: field.binding)
        listener.say("esqueci o microfone ligado")
        await eventually { field.text == "esqueci o microfone ligado" }
        await eventually { dictation.listening == nil && listener.closedSessions == 1 }
        #expect(dictation.failure == nil)
    }

    @Test("o reconhecedor terminou sozinho: o campo fica com o texto e o estado volta a parado")
    func recognizerEnds() async {
        let listener = FakeListener()
        let dictation = Dictation(listener: listener)
        let field = Field()
        dictation.toggle(field.id, into: field.binding)
        listener.say("fim da frase.")
        await eventually { field.text == "fim da frase." }
        listener.finish()
        await eventually { dictation.listening == nil }
        #expect(dictation.failure == nil)

        // Dá para ditar de novo no mesmo campo, continuando o texto.
        dictation.toggle(field.id, into: field.binding)
        listener.say("Outra.")
        await eventually { field.text == "fim da frase. Outra." }
        dictation.stop()
    }

    @Test("a demonstração dita a frase de exemplo, palavra por palavra, sem microfone")
    func demoListener() async throws {
        var heard: [String] = []
        for try await phrase in DemoListener(phrase: "pausar o Draugr", pace: .milliseconds(1)).listen() {
            heard.append(phrase)
            if heard.count == 3 { break }
        }
        #expect(heard == ["pausar", "pausar o", "pausar o Draugr"])
    }

    @Test("só o app aberto por uma pessoa ouve o microfone: demonstração e captura de tela usam o ouvinte de mentira")
    func whoUsesTheMicrophone() {
        #expect(Dictation.usesMicrophone(LaunchOptions(arguments: [])))
        #expect(!Dictation.usesMicrophone(LaunchOptions(arguments: ["--demo"])))
        #expect(!Dictation.usesMicrophone(LaunchOptions(arguments: ["--demo=ligacoes", "--select=draugr>kepler"])))
        // A captura sem `--demo` fala com o Helper de verdade, mas não abre o microfone.
        #expect(!Dictation.usesMicrophone(LaunchOptions(arguments: ["--snapshot=/tmp/orbita.png"])))
        #expect(!Dictation.usesMicrophone(LaunchOptions(arguments: ["--snapshot=/tmp/orbita.png", "--screen=painel"])))
    }

    @Test("a falha é do campo que pediu: outro campo não a mostra, e dispensar um não mexe no outro")
    func failureBelongsToTheField() async {
        let dictation = Dictation(listener: MicrophoneListener())
        let asked = Field(), other = Field()
        dictation.toggle(asked.id, into: asked.binding)
        await eventually { dictation.message(for: asked.id) != nil }
        #expect(dictation.message(for: other.id) == nil)
        dictation.dismissFailure(other.id)
        #expect(dictation.message(for: asked.id) != nil)
        dictation.dismissFailure(asked.id)
        #expect(dictation.message(for: asked.id) == nil)
    }

    @Test("fora do pacote do app o microfone de verdade nem pergunta a permissão")
    func realListenerNeedsTheBundle() async {
        // O processo de teste não tem os textos de permissão: perguntar encerraria o processo.
        await #expect(throws: DictationError.notBundled) {
            try await MicrophoneListener.ensureAccess()
        }
        let dictation = Dictation(listener: MicrophoneListener())
        let field = Field()
        dictation.toggle(field.id, into: field.binding)
        await eventually { dictation.message(for: field.id) == DictationError.notBundled.errorDescription }
        #expect(field.text == "")
    }
}
