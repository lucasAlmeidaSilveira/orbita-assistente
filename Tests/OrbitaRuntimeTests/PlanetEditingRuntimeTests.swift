import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

private extension FlowHarness {
    func startSamples() async throws {
        try await service.start(seed: try SeedData.load(from: repositoryRoot.appendingPathComponent("Resources")))
    }

    func systemNow() async throws -> SystemSnapshot {
        guard case .snapshot(let snapshot) = await service.handle(.snapshot) else { throw ProviderError.invalidOutput("snapshot") }
        return snapshot
    }

    func stored(_ id: String) async throws -> AgentManifest {
        try #require(try await database.manifests.get(AgentID(id)))
    }

    func original(_ manifest: AgentManifest) async -> String? {
        guard case .instructions(let text) = await service.handle(.originalInstructions(manifest)) else { return nil }
        return text
    }
}

/// Sem fonte nem filtro, como o Kepler e o Galileo da carga.
private func inner(_ id: String, trigger: Trigger, permissions: Set<Permission>, outputs: Set<PayloadKind>) -> AgentManifest {
    var manifest = makeManifest(id, trigger: trigger, autonomy: .act, permissions: permissions, outputs: outputs)
    manifest.sources = []
    manifest.filters = []
    return manifest
}

@Suite("Planetas: editar e apagar no runtime (fase 9)")
struct PlanetEditingRuntimeTests {
    @Test("As instruções entram no lugar do prompt do agente; sem elas volta o nativo, com o nome atual")
    func instructionsReplaceAgentPrompt() {
        let library = PromptLibrary.bundled
        var kepler = makeManifest("kepler", trigger: .event(.task))
        kepler.instructions = "  Você é o Vesta. Organize só as tarefas da Loja.\n"
        let system = testAssembler.system(for: kepler)
        #expect(system.hasPrefix(library.base + "\n\nVocê é o Vesta. Organize só as tarefas da Loja.\n\n<manifesto>"))
        #expect(!system.contains("Você recebe tarefas propostas"))

        kepler.instructions = nil
        kepler.planet = "Vesta"
        let restored = testAssembler.system(for: kepler)
        #expect(restored.contains("Você é o Vesta. Você recebe tarefas propostas por outros agentes e as organiza."))
        #expect(!restored.contains("{planet}"))
        #expect(testAssembler.originalInstructions(for: kepler)
            == library.native["kepler"]?.replacingOccurrences(of: "{planet}", with: "Vesta"))
    }

    @Test("As instruções originais seguem quem está gravado como nativo, com o nome do rascunho, sem chamar o modelo")
    func originalInstructionsRequest() async throws {
        let harness = try FlowHarness()
        try await harness.startSamples()
        var kepler = try await harness.stored("kepler")
        kepler.planet = "Vesta"
        // Quem é nativo é o que está gravado: o pedido não decide.
        kepler.isNative = false
        let native = try #require(await harness.original(kepler))
        #expect(native.hasPrefix("Você é o Vesta. Você recebe tarefas propostas por outros agentes e as organiza."))

        // A Hypatia é da carga, mas não tem arquivo: vale o genérico.
        let hypatia = try await harness.stored("hypatia")
        #expect(await harness.original(hypatia)?.hasPrefix("Você é Hypatia, um agente do Órbita com a função") == true)

        // Um agente que não está gravado não vira nativo por pedir.
        let stranger = makeManifest("galileo-2", isNative: true)
        #expect(await harness.original(stranger)?.hasPrefix("Você é Galileo-2, um agente do Órbita") == true)
        #expect(harness.provider.requests.isEmpty)
        await harness.service.stop()
    }

    @Test("A decisão seguinte usa as instruções novas; restaurar volta ao nativo, com o nome novo e o mesmo id")
    func nextDecisionUsesInstructions() async throws {
        let harness = try FlowHarness(route: { request in
            request.system.contains("Você é o Vesta") ? .json(Outputs.ignored) : .json(Outputs.task())
        })
        try await harness.startProximaKepler()
        var kepler = try await harness.stored("kepler")
        kepler.planet = "Vesta"
        kepler.instructions = "Você é o Vesta. Organize só as tarefas da Loja."
        #expect(isOK(await harness.service.handle(.upsertManifest(kepler))))

        await harness.service.publish(makeMessageEvent("Pode revisar o banner da loja?"))
        try await harness.waitForDecision(of: "kepler")
        let edited = try #require(harness.provider.requests.last { $0.system.contains("Você é o Vesta") })
        #expect(edited.system.contains("Você é o Vesta. Organize só as tarefas da Loja."))
        #expect(!edited.system.contains("Você recebe tarefas propostas"))
        #expect(edited.system.contains("planet: Vesta"))

        kepler.instructions = nil
        #expect(isOK(await harness.service.handle(.upsertManifest(kepler))))
        await harness.service.publish(makeMessageEvent("Manda o orçamento revisado?"))
        try await harness.waitForDecision(of: "kepler", count: 2)
        let restored = try #require(harness.provider.requests.last { $0.system.contains("Você é o Vesta") })
        #expect(restored.system.contains("Você é o Vesta. Você recebe tarefas propostas por outros agentes e as organiza."))
        #expect(try await harness.decisions(of: "kepler").count == 2)
        await harness.service.stop()
    }

    @Test("Tirar a saída tarefa do Kepler tira a ligação Kepler → Galileo na mesma gravação, e o app vê as duas juntas")
    func upsertReconcilesTrajectories() async throws {
        let harness = try FlowHarness()
        try await harness.startSamples()
        let kepler = AgentID("kepler")
        let before = try await harness.systemNow().trajectories
        #expect(before.contains { $0.from == .agent(kepler) && $0.to == AgentID("galileo") })

        var changed = try await harness.stored("kepler")
        changed.outputs = []
        changed.permissions = [.readMessages]
        let updates = await harness.service.updates()
        #expect(isOK(await harness.service.handle(.upsertManifest(changed))))

        let after = try await harness.systemNow().trajectories
        #expect(after == before.filter { $0.from != .agent(kepler) })
        #expect(try await harness.database.trajectories.all() == after)
        // O primeiro aviso com o manifesto novo já traz as ligações novas.
        let seen = await firstUpdate(in: updates) { update -> SystemSnapshot? in
            guard case .snapshot(let snapshot) = update, snapshot.agents.first(where: { $0.id == kepler })?.outputs == [] else { return nil }
            return snapshot
        }
        #expect(try #require(seen).trajectories == after)

        // A saída volta, mas a ligação não volta sozinha: ligar é no Sistema ou no ⌘K.
        changed.outputs = [.task]
        changed.permissions = [.readMessages, .createTasks]
        #expect(isOK(await harness.service.handle(.upsertManifest(changed))))
        #expect(try await harness.systemNow().trajectories == after)
        await harness.service.stop()
    }

    @Test("Ligar a fonte WhatsApp num planeta cria a ligação WhatsApp → planeta; tirar a fonte tira a ligação")
    func whatsappSourceCreatesLink() async throws {
        let harness = try FlowHarness()
        try await harness.startSamples()
        var kepler = try await harness.stored("kepler")
        let fromWhatsApp = { (list: [Trajectory]) in list.filter { $0.to == kepler.id && $0.from == .source(.whatsapp) } }

        kepler.sources = [SourceRef(source: .whatsapp)]
        kepler.filters = [.chat("5511900000001@s.whatsapp.net")]
        #expect(isOK(await harness.service.handle(.upsertManifest(kepler))))
        #expect(fromWhatsApp(try await harness.systemNow().trajectories).map(\.carries) == [[.message]])

        kepler.sources = []
        kepler.filters = []
        #expect(isOK(await harness.service.handle(.upsertManifest(kepler))))
        #expect(fromWhatsApp(try await harness.systemNow().trajectories).isEmpty)
        await harness.service.stop()
    }

    @Test("Ligações recusadas: o manifesto também não é gravado")
    func refusedLinksSaveNothing() async throws {
        // Uma ligação do Claude Code gravada sem limiar (de antes da fase 7) trava toda mudança de ligações.
        var watcher = makeManifest("vigia", trigger: .event(.metric), permissions: [.notify], outputs: [.alert])
        watcher.sources = [SourceRef(source: .claudeCode)]
        watcher.filters = []
        let kepler = inner("kepler", trigger: .event(.task), permissions: [.createTasks], outputs: [.task])
        let galileo = inner("galileo", trigger: .event(.task), permissions: [.createCodePrompt], outputs: [.codePrompt])
        let seed = SeedData(manifests: [kepler, galileo, watcher], trajectories: [
            Trajectory(from: .agent(kepler.id), to: galileo.id, carries: [.task]),
            Trajectory(from: .source(.claudeCode), to: watcher.id, carries: [.metric]),
        ])
        let harness = try FlowHarness()
        try await harness.service.start(seed: seed)

        var changed = try await harness.stored("kepler")
        changed.outputs = []
        changed.permissions = []
        #expect(failureMessage(await harness.service.handle(.upsertManifest(changed))) == TrajectoryRules.claudeCodeRefusal)
        #expect(try await harness.stored("kepler").outputs == [.task])
        #expect(try await harness.stored("kepler").version == kepler.version)
        #expect(try await harness.database.trajectories.all() == seed.trajectories)
        await harness.service.stop()
    }

    @Test("Apagado, o predefinido não volta: as decisões ficam no log, e um agente novo com o mesmo id nasce com o prompt genérico")
    func deletedNativeComesBackGeneric() async throws {
        let harness = try FlowHarness(route: { request in
            request.system.contains("Você é o Kepler") ? .json(Outputs.ignored) : .json(Outputs.task())
        })
        try await harness.startProximaKepler()
        await harness.service.publish(makeMessageEvent())
        try await harness.waitForDecision(of: "kepler")

        let kepler = AgentID("kepler")
        #expect(isOK(await harness.service.handle(.deleteAgent(kepler))))
        #expect(try await harness.decisions(of: "kepler").count == 1)
        #expect(try await harness.systemNow().trajectories.allSatisfy { $0.to != kepler && $0.from != .agent(kepler) })

        // Mesmo dizendo que é nativo, o novo nasce sem o prompt nativo.
        let reborn = inner("kepler", trigger: .event(.task), permissions: [.createTasks], outputs: [.task])
        #expect(reborn.isNative)
        #expect(isOK(await harness.service.handle(.upsertManifest(reborn))))
        #expect(try await harness.stored("kepler").isNative == false)
        #expect(await harness.original(reborn)?.hasPrefix("Você é Kepler, um agente do Órbita") == true)
        await harness.service.stop()
    }
}
