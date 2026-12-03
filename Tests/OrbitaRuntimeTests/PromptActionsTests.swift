import Foundation
import Testing
import OrbitaConnectors
import OrbitaCore
import OrbitaProviders
import OrbitaStore
import class OrbitaTestSupport.TemporaryRepository
@testable import OrbitaRuntime

private let marker = "⟨local da arte: aguardando você⟩"

/// Tarefa de código com o prompt de exemplo e uma lacuna, gravada direto no banco (como o Galileo deixaria).
private func taskWithPrompt(project: Project.ID? = nil, answered: String? = nil, status: TaskStatus = .promptReady) -> TaskItem {
    let gap = Gap(question: "Onde está a arte nova?", options: ["na pasta public/", "no Drive do cliente"], placeholder: marker, answer: answered)
    let markdown = answered.map { validPrompt.replacingOccurrences(of: marker, with: $0) } ?? validPrompt
    return TaskItem(
        title: "Trocar banner da home", project: project, needsCode: true,
        prompt: CodePrompt(version: 1, markdown: markdown, gaps: [gap]),
        status: status, createdAt: testDate
    )
}

extension FlowHarness {
    func store(_ task: TaskItem) async throws {
        try await database.tasks.upsert(task)
    }

    func task(_ id: UUID) async throws -> TaskItem {
        try #require(try await database.tasks.get(id))
    }

    /// Só o Galileo, sem trajetórias: "Gerar de novo" entrega direto a ele.
    func startGalileoOnly(_ manifest: AgentManifest = galileoManifest()) async throws {
        try await service.start(seed: SeedData(manifests: [manifest]))
    }
}

@Suite("Lacunas, gerar de novo e abrir no Claude Code")
struct PromptActionsTests {
    // MARK: Lacunas

    @Test("Responder uma lacuna gera versão nova sem o marcador e sem chamar o modelo")
    func answerReplacesMarker() async throws {
        let harness = try FlowHarness()
        let task = taskWithPrompt()
        try await harness.store(task)
        let gap = try #require(task.prompt?.gaps.first)

        #expect(isOK(await harness.service.handle(.answerGap(task: task.id, gap: gap.id, answer: "  na pasta\npublic/banners  "))))
        let prompt = try #require(try await harness.task(task.id).prompt)
        #expect(prompt.version == 2)
        #expect(!prompt.markdown.contains(marker))
        #expect(prompt.markdown.contains("pela nova arte: na pasta public/banners"))
        #expect(prompt.gaps.first?.answer == "na pasta public/banners")
        #expect(CodePrompt.headings(in: prompt.markdown) == CodePrompt.sections)
        #expect(harness.provider.requests.isEmpty)
    }

    @Test("Resposta vazia, lacuna já respondida e prompt sendo gerado são recusados")
    func answerRefusals() async throws {
        let harness = try FlowHarness()
        let task = taskWithPrompt()
        try await harness.store(task)
        let gap = try #require(task.prompt?.gaps.first)

        #expect(failureMessage(await harness.service.handle(.answerGap(task: task.id, gap: gap.id, answer: " \n "))) != nil)
        #expect(failureMessage(await harness.service.handle(.answerGap(task: task.id, gap: UUID(), answer: "x"))) != nil)
        #expect(isOK(await harness.service.handle(.answerGap(task: task.id, gap: gap.id, answer: "public/"))))
        #expect(failureMessage(await harness.service.handle(.answerGap(task: task.id, gap: gap.id, answer: "outra")))?.contains("já foi respondida") == true)

        let generating = taskWithPrompt(status: .generatingPrompt)
        try await harness.store(generating)
        let other = try #require(generating.prompt?.gaps.first)
        #expect(failureMessage(await harness.service.handle(.answerGap(task: generating.id, gap: other.id, answer: "x")))?.contains("gerado") == true)
    }

    // MARK: Gerar de novo

    @Test("Gerar de novo leva as respostas ao Galileo e anexa a versão seguinte, sem criar tarefa")
    func regenerateWithAnswers() async throws {
        let fresh = validPrompt.replacingOccurrences(of: marker, with: "public/banners/home.png")
        let harness = try FlowHarness([.json(galileoReply(markdown: fresh, context: []))])
        let task = taskWithPrompt(answered: "public/banners")
        try await harness.store(task)
        try await harness.startGalileoOnly()
        let updates = await harness.service.updates()

        #expect(isOK(await harness.service.handle(.regeneratePrompt(task: task.id))))
        #expect(try await harness.task(task.id).status == .generatingPrompt)
        try await eventually { try await harness.task(task.id).status == .promptReady }

        let updated = try await harness.task(task.id)
        #expect(updated.prompt?.version == 2)
        #expect(updated.prompt?.markdown == fresh)
        #expect(updated.prompt?.gaps.isEmpty == true)
        #expect(try await harness.allTasks().count == 1)

        let user = try #require(harness.provider.requests.first).user
        #expect(user.contains("\"respostas_das_lacunas\""))
        #expect(user.contains("public\\/banners") || user.contains("public/banners"))
        #expect(user.contains("\"emissor\":\"user\""))
        let decision = try #require(try await harness.decisions(of: "galileo").first)
        #expect(decision.verdict == .promptGenerated)

        let ready = await firstUpdate(in: updates) { update -> TaskItem? in
            if case .taskChanged(let changed) = update, changed.status == .promptReady { return changed }
            return nil
        }
        #expect(ready?.id == task.id)
        await harness.service.stop()
    }

    @Test("Gerar de novo que falha devolve a tarefa a prompt pronto, com o prompt de antes")
    func regenerateFailureKeepsPrompt() async throws {
        let harness = try FlowHarness([.failure(.network("sem rede"))])
        let task = taskWithPrompt()
        try await harness.store(task)
        try await harness.startGalileoOnly()

        #expect(isOK(await harness.service.handle(.regeneratePrompt(task: task.id))))
        try await harness.waitForDecision(of: "galileo")
        try await eventually { try await harness.task(task.id).status == .promptReady }
        #expect(try await harness.task(task.id).prompt == task.prompt)
        await harness.service.stop()
    }

    @Test("Sem Galileo ativo, gerar de novo explica o que falta")
    func regenerateWithoutWriter() async throws {
        let harness = try FlowHarness()
        let task = taskWithPrompt()
        try await harness.store(task)
        var paused = galileoManifest()
        paused.isEnabled = false
        try await harness.startGalileoOnly(paused)
        #expect(failureMessage(await harness.service.handle(.regeneratePrompt(task: task.id)))?.contains("Galileo") == true)
        #expect(try await harness.task(task.id).status == .promptReady)
        await harness.service.stop()
    }

    // MARK: Abrir no Claude Code

    @Test("Abrir no Claude Code grava o prompt à parte e um script que entra na pasta em modo plano")
    func opensTerminal() async throws {
        let harness = try FlowHarness()
        let (loja, repo) = try await harness.addRepositoryProject()
        let task = taskWithPrompt(project: loja.id)
        try await harness.store(task)

        #expect(isOK(await harness.service.handle(.openInClaudeCode(task: task.id))))
        let script = try #require(harness.terminal.scripts.first)
        let text = try String(contentsOf: script, encoding: .utf8)
        let realPath = RepositoryReader.expand(repo.path).path
        #expect(text.contains("cd -- '\(realPath)'"))
        #expect(text.contains("exec claude --permission-mode plan -- \"$prompt\""))
        #expect(!text.contains("Substituir o banner"))
        #expect(try FileManager.default.attributesOfItem(atPath: script.path)[.posixPermissions] as? Int == 0o700)

        let promptFile = script.deletingPathExtension().appendingPathExtension("md")
        #expect(try String(contentsOf: promptFile, encoding: .utf8) == validPrompt)
        #expect(try FileManager.default.attributesOfItem(atPath: promptFile.path)[.posixPermissions] as? Int == 0o600)
        #expect(text.contains("prompt_file='\(promptFile.path)'"))
        #expect(try await harness.task(task.id).status == .inProgress)
    }

    @Test("O script entra na pasta, passa o prompt inteiro como um argumento só e apaga os dois arquivos")
    func scriptRuns() async throws {
        let harness = try FlowHarness()
        let (loja, repo) = try await harness.addRepositoryProject()
        // Prompt com aspas, $(…), crase e quebra de linha: nada disso pode ser interpretado.
        let tricky = validPrompt + "\nRode `pnpm lint` e \"$(whoami)\" — it's ok."
        var task = taskWithPrompt(project: loja.id)
        task.prompt?.markdown = tricky
        try await harness.store(task)
        #expect(isOK(await harness.service.handle(.openInClaudeCode(task: task.id))))
        let script = try #require(harness.terminal.scripts.first)

        // Um `claude` falso grava a pasta, quantos argumentos recebeu e o último.
        let bin = try TemporaryRepository()
        let output = bin.root.appendingPathComponent("saida")
        try bin.write("""
            #!/bin/sh
            printf '%s\\n%s\\n' "$PWD" "$#" > '\(output.path)'
            for last; do :; done
            printf '%s' "$last" >> '\(output.path)'
            """, to: "claude")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.root.appendingPathComponent("claude").path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        // -f: sem os arquivos de inicialização de quem roda o teste.
        process.arguments = ["-f", script.path]
        process.environment = ["PATH": "\(bin.root.path):/usr/bin:/bin", "HOME": bin.root.path]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)

        let lines = try String(contentsOf: output, encoding: .utf8).components(separatedBy: "\n")
        let folder = try #require(lines.first)
        #expect(FileManager.default.fileExists(atPath: folder + "/package.json"))
        #expect(lines.dropFirst().first == "4")  // --permission-mode, plan, --, prompt
        #expect(lines.dropFirst(2).joined(separator: "\n") == tricky)
        #expect(!FileManager.default.fileExists(atPath: script.path))
        #expect(!FileManager.default.fileExists(atPath: ClaudeCodeHandoff.promptFile(of: script).path))
        withExtendedLifetime(repo) {}
    }

    @Test("Se o Terminal não abre, nem o script nem o prompt ficam no disco")
    func terminalFailureCleansUp() async throws {
        let harness = try FlowHarness()
        let (loja, repo) = try await harness.addRepositoryProject()
        let task = taskWithPrompt(project: loja.id)
        try await harness.store(task)
        harness.terminal.failure = HandoffError.terminalFailed(1)
        _ = await harness.service.handle(.openInClaudeCode(task: task.id))
        let folder = harness.handoff.root.appendingPathComponent("handoff")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        #expect(try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int == 0o700)
        #expect(try await harness.task(task.id).status == .promptReady)
        withExtendedLifetime(repo) {}
    }

    @Test("Com o modo plano desligado, o script roda claude sem a opção")
    func planModeOff() async throws {
        let harness = try FlowHarness()
        let (loja, repo) = try await harness.addRepositoryProject()
        var task = taskWithPrompt(project: loja.id)
        try await harness.store(task)
        task.prompt?.startInPlanMode = false
        #expect(isOK(await harness.service.handle(.updateTask(task))))
        #expect(try await harness.task(task.id).prompt?.version == 1)

        #expect(isOK(await harness.service.handle(.openInClaudeCode(task: task.id))))
        let text = try String(contentsOf: try #require(harness.terminal.scripts.first), encoding: .utf8)
        #expect(text.contains("exec claude -- \"$prompt\""))
        #expect(!text.contains("--permission-mode"))
        withExtendedLifetime(repo) {}
    }

    @Test("Sem repositório, ou na Caixa geral, o Terminal não abre")
    func needsRepository() async throws {
        let harness = try FlowHarness()
        let loja = Project(name: "Loja")
        await harness.addProject(loja)
        let inProject = taskWithPrompt(project: loja.id)
        let inInbox = taskWithPrompt()
        try await harness.store(inProject)
        try await harness.store(inInbox)

        #expect(failureMessage(await harness.service.handle(.openInClaudeCode(task: inProject.id)))?.contains("Configure o repositório do projeto “Loja”") == true)
        #expect(failureMessage(await harness.service.handle(.openInClaudeCode(task: inInbox.id)))?.contains("Caixa geral") == true)
        #expect(harness.terminal.scripts.isEmpty)
        #expect(try await harness.task(inProject.id).status == .promptReady)
    }

    @Test("Aspas do shell guardam qualquer caminho, inclusive com aspa simples")
    func shellQuoting() throws {
        for text in ["/Users/eu/Dev/loja", "/tmp/it's here", "/tmp/$(rm -rf ~)/`x`", "/tmp/a\"b"] {
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", "printf %s \(ClaudeCodeHandoff.shellQuote(text))"]
            process.standardOutput = pipe
            try process.run()
            process.waitUntilExit()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            #expect(output == text)
        }
    }

    // MARK: Editar

    @Test("Editar o texto sobe a versão; lacunas e contexto continuam os do runtime")
    func editingBumpsVersion() async throws {
        let harness = try FlowHarness()
        let task = taskWithPrompt()
        try await harness.store(task)

        var edited = task
        edited.prompt?.markdown = validPrompt + "\nRode também os testes."
        edited.prompt?.gaps = []
        edited.prompt?.context = [.stack("inventado")]
        edited.prompt?.version = 99
        #expect(isOK(await harness.service.handle(.updateTask(edited))))

        let prompt = try #require(try await harness.task(task.id).prompt)
        #expect(prompt.version == 2)
        #expect(prompt.markdown.hasSuffix("Rode também os testes."))
        #expect(prompt.gaps == task.prompt?.gaps)
        #expect(prompt.context.isEmpty)
    }

    @Test("Durante a geração, editar o texto é recusado e concluir ainda funciona")
    func editingWhileGenerating() async throws {
        let harness = try FlowHarness()
        let task = taskWithPrompt(status: .generatingPrompt)
        try await harness.store(task)

        var edited = task
        edited.prompt?.markdown = "outro"
        #expect(failureMessage(await harness.service.handle(.updateTask(edited)))?.contains("gerado") == true)

        var stale = task
        stale.status = .open
        #expect(isOK(await harness.service.handle(.updateTask(stale))))
        #expect(try await harness.task(task.id).status == .generatingPrompt)

        var done = task
        done.status = .done
        #expect(isOK(await harness.service.handle(.updateTask(done))))
        #expect(try await harness.task(task.id).status == .done)
    }

    @Test("A interface não cria prompt numa tarefa que não tem")
    func cannotInventPrompt() async throws {
        let harness = try FlowHarness()
        var task = TaskItem(title: "Sem prompt", needsCode: true, createdAt: testDate)
        try await harness.store(task)
        task.prompt = CodePrompt(markdown: "# Contexto")
        #expect(isOK(await harness.service.handle(.updateTask(task))))
        #expect(try await harness.task(task.id).prompt == nil)
        #expect(await versions(harness, task.id).isEmpty)
        #expect(failureMessage(await harness.service.handle(.restorePrompt(task: task.id, version: 1)))?.contains("não tem prompt") == true)
    }

    // MARK: Histórico

    private func versions(_ harness: FlowHarness, _ task: UUID) async -> [PromptVersion] {
        guard case .promptVersions(let list) = await harness.service.handle(.promptVersions(task: task)) else {
            Issue.record("sem a lista de versões")
            return []
        }
        return list
    }

    /// Muda o texto do prompt, como o editor da tela: a versão sobe.
    private func edit(_ harness: FlowHarness, _ id: UUID, adding line: String) async throws {
        var edited = try await harness.task(id)
        edited.prompt?.markdown += "\n\(line)"
        #expect(isOK(await harness.service.handle(.updateTask(edited))))
    }

    @Test("Cada mudança do prompt fica guardada com a data; restaurar cria uma versão nova com o texto antigo, sem chamar o modelo")
    func restoresAnOlderVersion() async throws {
        let harness = try FlowHarness()
        let task = taskWithPrompt()
        try await harness.store(task)
        let gap = try #require(task.prompt?.gaps.first)
        #expect(isOK(await harness.service.handle(.answerGap(task: task.id, gap: gap.id, answer: "public/"))))
        try await edit(harness, task.id, adding: "Rode também os testes.")

        var list = await versions(harness, task.id)
        #expect(list.map(\.version) == [3, 2, 1])
        // A v1 foi gravada sem dizer quando (como as de antes de o histórico existir).
        #expect(list.map(\.savedAt) == [testDate, testDate, nil])

        // O modo plano desligado não é versão nova, e continua desligado depois de restaurar.
        var unplanned = try await harness.task(task.id)
        unplanned.prompt?.startInPlanMode = false
        #expect(isOK(await harness.service.handle(.updateTask(unplanned))))
        #expect(await versions(harness, task.id).count == 3)

        // De volta à v1: o texto com o marcador e a lacuna sem resposta, como versão 4.
        let updates = await harness.service.updates()
        #expect(isOK(await harness.service.handle(.restorePrompt(task: task.id, version: 1))))
        let restored = try #require(try await harness.task(task.id).prompt)
        #expect(restored.version == 4)
        #expect(restored.markdown == validPrompt)
        #expect(restored.gaps == task.prompt?.gaps)
        #expect(!restored.startInPlanMode)
        let told = await firstUpdate(in: updates) { update -> TaskItem? in
            if case .taskChanged(let changed) = update { return changed }
            return nil
        }
        #expect(told?.prompt?.version == 4)
        list = await versions(harness, task.id)
        #expect(list.map(\.version) == [4, 3, 2, 1])
        #expect(list.first?.savedAt == testDate)

        // Nada foi apagado: a v3 continua lá, e voltar a ela é a versão 5.
        #expect(isOK(await harness.service.handle(.restorePrompt(task: task.id, version: 3))))
        let again = try #require(try await harness.task(task.id).prompt)
        #expect(again.version == 5)
        #expect(again.markdown.hasSuffix("Rode também os testes."))
        #expect(again.gaps.first?.answer == "public/")
        #expect(try await harness.task(task.id).status == .promptReady)
        #expect(harness.provider.requests.isEmpty)
    }

    @Test("Ficam as 10 últimas versões; a que saiu do histórico não dá para restaurar")
    func keepsTheLastTen() async throws {
        let harness = try FlowHarness()
        let task = taskWithPrompt()
        try await harness.store(task)
        for index in 2...13 { try await edit(harness, task.id, adding: "Linha \(index).") }

        let list = await versions(harness, task.id)
        #expect(list.map(\.version) == Array((4...13).reversed()))
        #expect(list.count == PromptVersion.kept)
        let gone = failureMessage(await harness.service.handle(.restorePrompt(task: task.id, version: 1)))
        #expect(gone == "A versão 1 não está mais guardada: ficam as 10 últimas.")

        // Histórico cheio, rascunho no editor e a versão pedida é a mais antiga (a v4): o rascunho
        // vira a v14, a v4 volta como v15 e nenhum dos dois textos se perde.
        let oldest = try #require(try await harness.database.tasks.prompt(of: task.id, version: 4))
        let draft = try await harness.task(task.id).prompt!.markdown + "\nRascunho ainda sem gravar."
        #expect(isOK(await harness.service.handle(.restorePrompt(task: task.id, version: 4, draft: draft))))
        let restored = try #require(try await harness.task(task.id).prompt)
        #expect(restored.version == 15)
        #expect(restored.markdown == oldest.markdown)
        #expect(try await harness.database.tasks.prompt(of: task.id, version: 14)?.markdown == draft)
        #expect(await versions(harness, task.id).map(\.version) == Array((6...15).reversed()))
        // Rascunho igual ao texto atual não é versão nova.
        #expect(isOK(await harness.service.handle(.restorePrompt(task: task.id, version: 14, draft: oldest.markdown))))
        #expect(try await harness.task(task.id).prompt?.version == 16)

        // Mudar só o andamento não cria versão.
        let before = await versions(harness, task.id)
        var started = try await harness.task(task.id)
        started.status = .inProgress
        #expect(isOK(await harness.service.handle(.updateTask(started))))
        #expect(await versions(harness, task.id) == before)

        // A tarefa de outra pessoa não entra na conta, e tarefa que não existe não tem versões.
        let other = taskWithPrompt()
        try await harness.store(other)
        #expect(await versions(harness, other.id).map(\.version) == [1])
        #expect(await versions(harness, UUID()).isEmpty)
    }

    @Test("Restaurar a versão atual, com o prompt sendo gerado ou com a tarefa concluída é recusado")
    func restoreRefusals() async throws {
        let harness = try FlowHarness()
        let task = taskWithPrompt()
        try await harness.store(task)
        try await edit(harness, task.id, adding: "Rode também os testes.")
        #expect(failureMessage(await harness.service.handle(.restorePrompt(task: task.id, version: 2))) == "A versão 2 já é a atual.")
        #expect(failureMessage(await harness.service.handle(.restorePrompt(task: UUID(), version: 1)))?.contains("não tem prompt") == true)

        var generating = try await harness.task(task.id)
        generating.status = .generatingPrompt
        try await harness.store(generating)
        #expect(failureMessage(await harness.service.handle(.restorePrompt(task: task.id, version: 1)))?.contains("gerado") == true)

        var done = generating
        done.status = .done
        try await harness.store(done)
        #expect(failureMessage(await harness.service.handle(.restorePrompt(task: task.id, version: 1)))?.contains("concluída") == true)
        #expect(try await harness.task(task.id).prompt?.version == 2)
    }

    @Test("O prompt que o Galileo escreve entra no histórico com a data")
    func generatedPromptIsKept() async throws {
        let fresh = validPrompt.replacingOccurrences(of: marker, with: "public/banners/home.png")
        let harness = try FlowHarness([.json(galileoReply(markdown: fresh, context: []))])
        let task = taskWithPrompt(answered: "public/banners")
        try await harness.store(task)
        try await harness.startGalileoOnly()

        #expect(isOK(await harness.service.handle(.regeneratePrompt(task: task.id))))
        try await eventually { try await harness.task(task.id).status == .promptReady }
        let list = await versions(harness, task.id)
        #expect(list == [PromptVersion(version: 2, savedAt: testDate), PromptVersion(version: 1, savedAt: nil)])

        // O texto de antes de gerar de novo volta, com a lacuna respondida como estava.
        #expect(isOK(await harness.service.handle(.restorePrompt(task: task.id, version: 1))))
        let restored = try #require(try await harness.task(task.id).prompt)
        #expect(restored.version == 3)
        #expect(restored.markdown == task.prompt?.markdown)
        #expect(restored.gaps.first?.answer == "public/banners")
        await harness.service.stop()
    }
}
