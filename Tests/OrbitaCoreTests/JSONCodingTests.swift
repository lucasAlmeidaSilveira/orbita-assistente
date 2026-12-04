import Foundation
import Testing
@testable import OrbitaCore

@Suite("JSON dos contratos")
struct JSONCodingTests {
    private func json<Value: Encodable>(_ value: Value) throws -> String {
        try OrbitaJSON.encodeString(value)
    }

    @Test("Gatilhos usam o formato do schema do manifesto")
    func triggers() throws {
        #expect(try json(Trigger.event(.message)) == #"{"event":"message"}"#)
        #expect(try json(Trigger.schedule(cron: "0 18 * * 5")) == #"{"schedule":"0 18 * * 5"}"#)
        #expect(try json(Trigger.continuous(everySeconds: 60)) == #"{"continuousSeconds":60}"#)
        #expect(try json(Trigger.manual) == #"{"manual":true}"#)
        for trigger in [Trigger.event(.task), .schedule(cron: "*/5 * * * *"), .continuous(everySeconds: 30), .manual] {
            #expect(try OrbitaJSON.decode(Trigger.self, from: try json(trigger)) == trigger)
        }
        #expect(throws: DecodingError.self) { try OrbitaJSON.decode(Trigger.self, from: "{}") }
    }

    @Test("Filtros carregam o tipo e o contato")
    func filters() throws {
        let filters: [Filter] = [
            .chat("a@s.whatsapp.net"),
            .groupSenders(group: "g@g.us", senders: ["a@s.whatsapp.net"]),
            .never("b@s.whatsapp.net"),
            .keyword("orçamento"),
        ]
        #expect(try json(filters[0]) == #"{"contact":"a@s.whatsapp.net","type":"chat"}"#)
        #expect(try json(filters[3]) == #"{"keyword":"orçamento","type":"keyword"}"#)
        #expect(try OrbitaJSON.decode([Filter].self, from: try json(filters)) == filters)
    }

    @Test("Emissor é uma string com prefixo")
    func emitters() throws {
        #expect(try json(EmitterID.source(.whatsapp)) == #""source:whatsapp""#)
        #expect(try json(EmitterID.agent(AgentID("proxima"))) == #""agent:proxima""#)
        #expect(try json(EmitterID.lume) == #""lume""#)
        #expect(try OrbitaJSON.decode(EmitterID.self, from: #""user""#) == .user)
        #expect(throws: DecodingError.self) { try OrbitaJSON.decode(EmitterID.self, from: #""agent:""#) }
    }

    @Test("Origem de regra, entrega e estado de agente")
    func smallEnums() throws {
        let decision = UUID()
        #expect(try json(Rule.Origin.user) == #""user""#)
        #expect(try OrbitaJSON.decode(Rule.Origin.self, from: try json(Rule.Origin.correction(decision))) == .correction(decision))
        #expect(try json(Delivery.immediate) == #""immediate""#)
        #expect(try json(Delivery.batched(everySeconds: 300)) == #"{"batchedSeconds":300}"#)
        #expect(try json(AgentStatus.eclipse) == #""eclipse""#)
        #expect(try json(AgentStatus.failing("sem chave")) == #"{"failing":"sem chave"}"#)
        #expect(try OrbitaJSON.decode(AgentStatus.self, from: #"{"failing":"x"}"#) == .failing("x"))
    }

    @Test("Datas aceitam fuso e fração de segundo")
    func dates() throws {
        let expected = Date(timeIntervalSince1970: 1_796_331_600) // 2026-12-03T21:00:00Z
        #expect(OrbitaJSON.parseDate("2026-12-03T18:00:00-03:00") == expected)
        #expect(OrbitaJSON.parseDate("2026-12-03T21:00:00Z") == expected)
        #expect(OrbitaJSON.parseDate("2026-12-03T21:00:00.000Z") == expected)
        #expect(OrbitaJSON.parseDate("amanhã") == nil)
        let encoded = try json([expected])
        #expect(encoded.contains("2026-12-03T21:00:00"))
        #expect(try OrbitaJSON.decode([Date].self, from: encoded) == [expected])
    }

    @Test("Evento vai e volta e recusa kind diferente do payload")
    func events() throws {
        let event = OrbitEvent(
            emitter: .source(.whatsapp), payload: .message(Fixtures.message()), createdAt: Fixtures.date
        )
        #expect(event.kind == .message)
        let text = try json(event)
        #expect(try OrbitaJSON.decode(OrbitEvent.self, from: text) == event)
        let tampered = text.replacingOccurrences(of: #""kind":"message","payload""#, with: #""kind":"task","payload""#)
        #expect(tampered != text)
        #expect(throws: DecodingError.self) { try OrbitaJSON.decode(OrbitEvent.self, from: tampered) }
    }

    @Test("Manifesto completo vai e volta")
    func manifestRoundTrip() throws {
        var manifest = Fixtures.manifest()
        manifest.widget = .stack([.metric(title: "RAM", value: 70, unit: "%", limit: 85), .task(UUID())])
        manifest.filters.append(.groupSenders(group: "g@g.us", senders: ["a@s.whatsapp.net"]))
        #expect(try OrbitaJSON.decode(AgentManifest.self, from: try json(manifest)) == manifest)
    }

    @Test("Widget de métrica sem limite leva a chave com null, como no contrato, e lê as duas formas")
    func metricWithoutLimit() throws {
        let widget = WidgetSpec.metric(title: "RAM", value: 70, unit: "%", limit: nil)
        let text = try json(widget)
        #expect(text.contains(#""limit":null"#))
        #expect(try OrbitaJSON.decode(WidgetSpec.self, from: text) == widget)
        #expect(try OrbitaJSON.decode(WidgetSpec.self, from: #"{"type":"metric","title":"RAM","value":70,"unit":"%"}"#) == widget)
    }

    @Test("Snapshot codifica o estado por id de agente como objeto")
    func snapshot() throws {
        let snapshot = SystemSnapshot(
            agents: [Fixtures.manifest()], trajectories: [],
            agentStatus: [AgentID("proxima"): .orbiting, AgentID("hypatia"): .eclipse],
            pendingApprovals: []
        )
        let text = try json(snapshot)
        #expect(text.contains(#""agentStatus":{"hypatia":"eclipse","proxima":"orbiting"}"#))
        #expect(try OrbitaJSON.decode(SystemSnapshot.self, from: text) == snapshot)
    }

    @Test("Pedidos e respostas do XPC vão e voltam")
    func runtimeMessages() throws {
        let request = RuntimeRequest.setEnabled(AgentID("proxima"), false)
        let decoded = try OrbitaJSON.decode(RuntimeRequest.self, from: try json(request))
        guard case .setEnabled(let id, let enabled) = decoded else {
            Issue.record("pedido decodificado para outro caso")
            return
        }
        #expect(id == AgentID("proxima"))
        #expect(enabled == false)

        let response = RuntimeResponse.invalid([ManifestIssue(field: "id", message: "ruim")])
        guard case .invalid(let issues) = try OrbitaJSON.decode(RuntimeResponse.self, from: try json(response)) else {
            Issue.record("resposta decodificada para outro caso")
            return
        }
        #expect(issues == [ManifestIssue(field: "id", message: "ruim")])
    }

    @Test("O pedido de prévia leva o refresh, e a resposta diz quantas mensagens faltam")
    func previewMessages() throws {
        // Cada chamada de `Fixtures.manifest()` cria regras com id novo: compara com o mesmo valor.
        let manifest = Fixtures.manifest()
        for refresh in [false, true] {
            let request = RuntimeRequest.previewRules(manifest, refresh: refresh)
            guard case .previewRules(let draft, let back) = try OrbitaJSON.decode(RuntimeRequest.self, from: try json(request)) else {
                Issue.record("pedido decodificado para outro caso"); return
            }
            #expect(draft == manifest && back == refresh)
        }
        let item = PreviewItem(message: Fixtures.message(), verdict: .ignored, detail: "conversa casual")
        let result = PreviewResult(items: [item], total: 20, pending: 12)
        guard case .preview(let decoded) = try OrbitaJSON.decode(RuntimeResponse.self, from: try json(RuntimeResponse.preview(result))) else {
            Issue.record("resposta decodificada para outro caso"); return
        }
        #expect(decoded == result)
        // Sem dizer o total, ele é o que já tem prévia mais o que falta.
        #expect(PreviewResult(items: [item]).total == 1 && PreviewResult(items: [item]).pending == 0)
        #expect(PreviewResult(items: [item], pending: 3).total == 4)
    }

    @Test("O aviso de alerta publicado vai e volta pelo XPC, com o agente ou sem")
    func alertNotice() throws {
        for agent in [AgentID("draugr"), nil] {
            let notice = AlertNotice(
                id: UUID(), agent: agent, title: "Cliente cobrando", level: .urgent,
                correlationID: UUID(), createdAt: Date(timeIntervalSince1970: 1_796_212_800)
            )
            guard case .alertRaised(let decoded) = try OrbitaJSON.decode(RuntimeUpdate.self, from: try json(RuntimeUpdate.alertRaised(notice))) else {
                Issue.record("aviso decodificado para outro caso"); return
            }
            #expect(decoded == notice)
        }
    }

    @Test("A atividade do dia das ligações vai e volta pelo XPC")
    func flowActivity() throws {
        let trajectory = UUID()
        let activity = FlowActivity(
            trajectories: [trajectory: 3],
            outputs: [AgentID("kepler"): [.task: 2, .alert: 1]],
            pending: [trajectory: PendingDelivery(count: 4, deliverAt: Fixtures.date)]
        )
        guard case .flowActivity(let decoded) = try OrbitaJSON.decode(RuntimeResponse.self, from: try json(RuntimeResponse.flowActivity(activity))) else {
            Issue.record("resposta decodificada para outro caso"); return
        }
        #expect(decoded == activity)
        let passages = [TrajectoryPassage(at: Fixtures.date, text: "Tarefa criada")]
        guard case .trajectoryActivity(let back) = try OrbitaJSON.decode(RuntimeResponse.self, from: try json(RuntimeResponse.trajectoryActivity(passages))) else {
            Issue.record("resposta decodificada para outro caso"); return
        }
        #expect(back == passages)
        guard case .trajectoryActivity(let id) = try OrbitaJSON.decode(RuntimeRequest.self, from: try json(RuntimeRequest.trajectoryActivity(trajectory))) else {
            Issue.record("pedido decodificado para outro caso"); return
        }
        #expect(id == trajectory)
    }

    @Test("Id do agente sai do nome do planeta")
    func agentIDFromPlanet() {
        #expect(AgentID(planet: "Proxima") == AgentID("proxima"))
        #expect(AgentID(planet: "Mercúrio") == AgentID("mercurio"))
        #expect(AgentID(planet: " 55 Cancri e ") == AgentID("55-cancri-e"))
    }
}

@Suite("Saída estruturada dos agentes")
struct AgentOutputTests {
    @Test("Decodifica o exemplo do contrato")
    func contractExample() throws {
        let text = """
        {
          "verdict": "task", "confidence": "medium", "summary": "Pedido de orçamento",
          "steps": [{ "kind": "ok", "text": "Pedido dirigido ao usuário" }, { "kind": "warning", "text": "Prazo implícito" }],
          "rulesApplied": ["8E1B0C52-5B0A-4E0B-9C1D-0A6C1F3D2A01"],
          "outputs": [
            { "kind": "task", "task": { "title": "Enviar orçamento revisado", "projectHint": "Loja", "due": "2026-12-03T18:00:00-03:00", "needsCode": false, "urgency": null, "sourceMessageIDs": ["MSG1"] } },
            { "kind": "alert", "alert": { "title": "Cliente cobrando", "body": "Ana pediu hoje", "level": "urgent", "relatedMessageID": "MSG1" } }
          ]
        }
        """
        let output = try OrbitaJSON.decode(AgentOutput.self, from: text)
        #expect(output.verdict == .task)
        #expect(output.steps.count == 2)
        #expect(output.outputs.map(\.kind) == [.task, .alert])
        guard case .task(let draft) = output.outputs[0] else {
            Issue.record("primeira saída deveria ser tarefa")
            return
        }
        #expect(draft.due == Date(timeIntervalSince1970: 1_796_331_600))
        #expect(draft.urgency == nil)
    }

    @Test("Recusa saída de tipo que agente não emite")
    func rejectsForeignKinds() {
        let text = #"{"verdict":"task","confidence":"high","summary":"x","steps":[],"rulesApplied":[],"outputs":[{"kind":"message","message":{}}]}"#
        #expect(throws: DecodingError.self) { try OrbitaJSON.decode(AgentOutput.self, from: text) }
    }

    @Test("O schema é JSON válido e fecha todos os objetos")
    func schemaIsWellFormed() throws {
        let schema = try JSONSerialization.jsonObject(with: Data(AgentOutput.jsonSchema.utf8))
        func check(_ node: Any) {
            if let object = node as? [String: Any] {
                if object["type"] as? String == "object" {
                    #expect(object["additionalProperties"] as? Bool == false)
                    let properties = (object["properties"] as? [String: Any]) ?? [:]
                    let required = Set((object["required"] as? [String]) ?? [])
                    #expect(required == Set(properties.keys))
                }
                object.values.forEach(check)
            } else if let array = node as? [Any] {
                array.forEach(check)
            }
        }
        check(schema)
    }
}

@Suite("Manifestos de exemplo")
struct SampleManifestTests {
    private func loadManifests() throws -> [AgentManifest] {
        let folder = Fixtures.repositoryRoot.appendingPathComponent("Resources/sample-manifests")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        return try files.map { try OrbitaJSON.decode(AgentManifest.self, from: Data(contentsOf: $0)) }
    }

    @Test("Os planetas de exemplo decodificam e passam na validação")
    func samplesAreValid() throws {
        let manifests = try loadManifests()
        #expect(Set(manifests.map(\.id.rawValue)) == ["proxima", "kepler", "galileo", "hypatia"])
        let validator = ManifestValidator()
        for manifest in manifests {
            #expect(validator.validate(manifest, existing: manifests) == [], "manifesto \(manifest.id)")
            #expect(AgentID(planet: manifest.planet) == manifest.id)
        }
        #expect(manifests.first { $0.id == AgentID("hypatia") }?.isEnabled == false)
        #expect(manifests.allSatisfy { $0.isNative })
    }

    @Test("As trajetórias de exemplo apontam para agentes que existem")
    func sampleTrajectories() throws {
        let ids = Set(try loadManifests().map(\.id))
        let url = Fixtures.repositoryRoot.appendingPathComponent("Resources/sample-trajectories.json")
        let trajectories = try OrbitaJSON.decode([Trajectory].self, from: Data(contentsOf: url))
        #expect(trajectories.count == 4)
        for trajectory in trajectories {
            #expect(ids.contains(trajectory.to))
            if case .agent(let from) = trajectory.from { #expect(ids.contains(from)) }
        }
    }
}
