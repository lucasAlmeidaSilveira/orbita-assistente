import Foundation
import Testing
import OrbitaCore
import OrbitaDesign
import OrbitaProviders
@testable import Orbita

/// A tela Modelos com o acesso pelo Claude Code (fase 8, etapa 7): os pedidos que o modelo da tela
/// manda e o estado que ele mostra depois.
@MainActor
@Suite("Modelos · acesso pelo Claude Code")
struct ClaudeCodeAccessScreenTests {
    private func sample(_ state: DemoSystem.ClaudeCodeSample = .connected, access: AnthropicAccess = .claudeCode) -> DemoSystem {
        var sample = DemoSystem.design
        sample.keys = [.anthropic]
        sample.claudeCode = DemoSystem.claudeCode(state)
        sample.anthropicAccess = access
        return sample
    }

    @Test("Com a chave escolhida, abrir a tela não roda o claude; o seletor troca, e voltar à chave a mantém")
    func switchesAccess() async throws {
        let client = StagedClient(DemoRuntimeClient(sample: sample(access: .apiKey)))
        let model = ProvidersModel(client: client)
        await model.load()
        #expect(client.accessRequests.isEmpty)
        #expect(model.anthropic?.access == .apiKey)
        #expect(model.anthropic?.claudeCode == nil)
        #expect(model.shownAccess == .apiKey)

        await model.setAccess(.claudeCode)
        #expect(client.accessRequests == ["access claudeCode"])
        let chosen = try #require(model.anthropic)
        #expect(chosen.access == .claudeCode)
        #expect(chosen.claudeCode?.state == .connected)
        #expect(chosen.isReady)
        #expect(chosen.badge.text == "● Claude Code conectado")
        #expect(model.pendingAccess == nil)

        await model.setAccess(.apiKey)
        #expect(client.accessRequests == ["access claudeCode", "access apiKey"])
        #expect(model.anthropic?.access == .apiKey)
        #expect(model.anthropic?.hasKey == true)
        #expect(model.anthropic?.badge.text == "● Chave no Keychain")
    }

    @Test("Enquanto o Helper lê o Claude Code, o seletor já mostra a escolha, o cartão diz que está lendo e outro toque não pede nada")
    func showsTheChoiceWhileReading() async throws {
        let client = StagedClient(DemoRuntimeClient(sample: sample(access: .apiKey)))
        let model = ProvidersModel(client: client)
        await model.load()
        client.holdsAccess = true
        let switching = Task { await model.setAccess(.claudeCode) }
        await eventually { client.accessRequests == ["access claudeCode"] }
        #expect(model.shownAccess == .claudeCode)
        #expect(model.isReadingClaudeCode)
        let reading = model.shown(try #require(model.anthropic))
        #expect(reading.access == .claudeCode)
        #expect(reading.claudeCode == nil)
        #expect(reading.badge.text == "◐ Verificando o Claude Code")
        await model.setAccess(.apiKey)
        await model.refreshClaudeCode()
        #expect(client.accessRequests == ["access claudeCode"])

        client.releaseAccess()
        await switching.value
        #expect(!model.isReadingClaudeCode)
        #expect(model.shown(try #require(model.anthropic)).claudeCode?.state == .connected)
    }

    @Test("Com o Claude Code escolhido, abrir a tela lê o estado de novo")
    func readsOnOpen() async {
        let client = StagedClient(DemoRuntimeClient(sample: sample()))
        let model = ProvidersModel(client: client)
        await model.load()
        #expect(client.accessRequests == ["refresh"])
        #expect(model.anthropic?.claudeCode?.text == "Conectado, plano Max")
        #expect(!model.isReadingClaudeCode)
        // Salvar a chave não lê o Claude Code de novo.
        model.draftKey = "sk-ant-teste"
        await model.saveKey(for: .anthropic)
        #expect(client.accessRequests == ["refresh"])
    }

    @Test("Entrar no Claude Code abre o Terminal; Verificar de novo lê o login feito, e o aviso do menu some")
    func loginThenCheckAgain() async {
        let client = StagedClient(DemoRuntimeClient(sample: sample(.signedOut)))
        let model = ProvidersModel(client: client)
        await model.load()
        #expect(model.anthropic?.claudeCode?.state == .signedOut)
        #expect(model.anthropic?.accessWarning == "O Claude Code não está pronto")

        await model.claudeCodeLogin()
        #expect(model.message == AccessTexts.loginOpened)
        #expect(!model.failed)
        await model.refreshClaudeCode()
        #expect(client.accessRequests == ["refresh", "login", "refresh"])
        #expect(model.anthropic?.claudeCode?.state == .connected)
        #expect(model.anthropic?.accessWarning == nil)
        #expect(model.message == nil)
    }

    @Test("Sem o claude no Mac, Entrar responde o motivo, como o Helper")
    func loginWithoutClaude() async {
        let model = ProvidersModel(client: DemoRuntimeClient(sample: sample(.notInstalled)))
        await model.load()
        await model.claudeCodeLogin()
        #expect(model.failed)
        #expect(model.message == ProviderError.claudeCodeMissing.localizedDescription)
    }

    @Test("Usar assim mesmo aceita o outro método, e o acesso fica pronto")
    func acceptsOtherCredential() async {
        let client = StagedClient(DemoRuntimeClient(sample: sample(.otherCredential)))
        let model = ProvidersModel(client: client)
        await model.load()
        #expect(model.anthropic?.isReady == false)
        #expect(model.anthropic?.claudeCode?.asksConfirmation == true)
        await model.confirmClaudeCodeAuth()
        #expect(client.accessRequests == ["refresh", "confirm"])
        #expect(model.anthropic?.isReady == true)
        #expect(model.anthropic?.claudeCode?.asksConfirmation == false)
        #expect(model.anthropic?.badge.text == "● Outra credencial aceita")
    }

    @Test("O aviso .providers do Helper muda o cartão sem a tela pedir")
    func followsProviderUpdates() async {
        let model = ProvidersModel(client: DemoRuntimeClient(sample: sample()))
        await model.load()
        let (updates, sink) = AsyncStream.makeStream(of: RuntimeUpdate.self)
        let following = Task { await model.follow(updates) }
        let expired = ProviderStatus(
            provider: .anthropic, isAvailable: true, hasKey: true, access: .claudeCode,
            claudeCode: DemoSystem.claudeCode(.loginExpired)
        )
        sink.yield(.providers([expired]))
        await eventually { model.anthropic?.claudeCode?.state == .loginExpired }
        #expect(model.anthropic?.badge.text == "◐ Login vencido")
        sink.finish()
        await following.value
    }

    @Test("A demonstração responde aos pedidos do acesso como o Helper")
    func demoParity() async {
        let client = DemoRuntimeClient(sample: sample(.notInstalled, access: .apiKey))
        guard case .providers(let before) = await client.send(.providerStatus) else {
            Issue.record("sem estado"); return
        }
        // Como no Helper: a chave por padrão, e o Claude Code sem leitura até trocar para ele.
        #expect(before.first { $0.provider == .anthropic }?.access == .apiKey)
        #expect(before.first { $0.provider == .anthropic }?.claudeCode == nil)
        #expect(before.filter { $0.provider != .anthropic }.allSatisfy { $0.access == nil && $0.claudeCode == nil })
        guard case .providers(let after) = await client.send(.setAnthropicAccess(.claudeCode)) else {
            Issue.record("a troca não respondeu .providers"); return
        }
        #expect(after.first { $0.provider == .anthropic }?.claudeCode?.state == .notInstalled)
        #expect(DemoSystem.claudeCodeMissing == ProviderError.claudeCodeMissing.localizedDescription)
        guard case .failure(let message) = await client.send(.claudeCodeLogin) else {
            Issue.record("o login sem o claude não falhou"); return
        }
        #expect(message == ProviderError.claudeCodeMissing.localizedDescription)
    }

    @Test("O limite do plano na demonstração tem o texto do Helper, hoje e depois da meia-noite")
    func demoPlanLimitText() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Sao_Paulo"))
        let noon = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 12)))
        for now in [noon, noon.addingTimeInterval(11 * 3600)] {
            let back = now.addingTimeInterval(2 * 3600 + 14 * 60)
            let demo = DemoSystem.claudeCode(.planLimit, now: now, calendar: calendar).lastError
            #expect(demo == ProviderError.planExhaustedText(resetsAt: back, now: now, calendar: calendar))
        }
    }

    @Test("--claude-code= põe a demonstração no Claude Code, no estado pedido")
    func launchOption() {
        let options = LaunchOptions(arguments: ["--demo", "--claude-code=sem-login", "--screen=modelos"])
        #expect(options.claudeCode == .signedOut)
        #expect(options.demoSample.anthropicAccess == .claudeCode)
        #expect(options.demoSample.claudeCode.state == .signedOut)
        #expect(LaunchOptions(arguments: ["--demo"]).demoSample.anthropicAccess == .apiKey)
        let names = ["conectado", "sem-login", "vencido", "nao-instalado", "outra-credencial", "aceita", "limite"]
        #expect(names.compactMap(DemoSystem.ClaudeCodeSample.init(option:)) == DemoSystem.ClaudeCodeSample.allCases)
    }
}
