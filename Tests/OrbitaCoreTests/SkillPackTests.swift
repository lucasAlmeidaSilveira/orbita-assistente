import Foundation
import Testing
@testable import OrbitaCore

@Suite("Skills do skills.sh: tipos")
struct SkillPackTests {
    private static let date = Date(timeIntervalSince1970: 1_796_212_800)

    @Test("O SKILL.md perde o cabeçalho e dá o nome e a descrição: na linha, entre aspas, em bloco ou continuada")
    func document() {
        var document = SkillDocument("---\nname: pdf\ndescription: Mexe com PDF.\nlicense: MIT\n---\n\n# PDF\n\nTexto.\n")
        #expect(document.name == "pdf" && document.summary == "Mexe com PDF.")
        #expect(document.body == "# PDF\n\nTexto." && !document.isCut)

        document = SkillDocument("---\r\nname: \"x\"\r\ndescription: 'Usa ''aspas'' simples: sim'\r\nmetadata:\r\n  internal: true\r\n---\r\nCorpo")
        #expect(document.name == "x" && document.summary == "Usa 'aspas' simples: sim" && document.body == "Corpo")

        document = SkillDocument("---\ndescription: >-\n  Primeira linha\n  e a segunda.\n\nname: bloco\n---\nCorpo")
        #expect(document.summary == "Primeira linha e a segunda." && document.name == "bloco")

        document = SkillDocument("---\ndescription: Começa aqui\n  e continua.\n---\nCorpo")
        #expect(document.summary == "Começa aqui e continua.")

        // Sem cabeçalho (ou com ele sem fim), o texto inteiro é o corpo.
        document = SkillDocument("# Só o texto\n---\nlinha")
        #expect(document.name == nil && document.summary.isEmpty && document.body == "# Só o texto\n---\nlinha")
        document = SkillDocument("---\nname: aberto\nTexto sem fechar o cabeçalho")
        #expect(document.name == nil && document.body.hasPrefix("---"))
    }

    @Test("O texto que passa do limite entra cortado, e a descrição longa é encurtada")
    func limits() {
        let document = SkillDocument("---\ndescription: \(String(repeating: "d", count: 900))\n---\n" + String(repeating: "a", count: SkillPack.maxText + 50))
        #expect(document.isCut && document.body.count == SkillPack.maxText)
        #expect(document.summary.count == SkillPack.maxSummary && document.summary.hasSuffix("…"))
    }

    @Test("Só dono/repo do GitHub é origem, e nome de skill nunca começa por traço")
    func names() {
        #expect(SkillPack.isSource("anthropics/skills") && SkillPack.isSource("obra/superpowers.v2"))
        for bad in ["", "skills", "a/b/c", "https://github.com/a/b", "git@github.com:a/b.git", "--global/x", "../a/b", "a/..", "a/b c", "a/b."] {
            #expect(!SkillPack.isSource(bad), "\(bad)")
        }
        #expect(SkillPack.isTitle("pdf") && SkillPack.isTitle("PDF OCR Extraction") && SkillPack.isTitle("core.v2_x"))
        for bad in ["", "--all", "-y", "*", "a/b", "x;rm", String(repeating: "a", count: 81)] {
            #expect(!SkillPack.isTitle(bad), "\(bad)")
        }
        #expect(SkillPack.isName("pdf-ocr-extraction") && !SkillPack.isName("PDF") && !SkillPack.isName(".oculta") && !SkillPack.isName("a/b"))
        #expect(SkillPack.handle("  Revisao-De-Texto \n") == "revisao-de-texto")
    }

    @Test("A ficha gravada antes das skills é lida sem nenhuma, e a nova volta igual")
    func agentDecoding() throws {
        var agent = Agent(id: AgentID("io"), planet: "Io", role: "Dev", context: "Desenvolve.", packs: ["pdf"], createdAt: Self.date)
        let text = try OrbitaJSON.encodeString(agent)
        #expect(try OrbitaJSON.decode(Agent.self, from: text) == agent)
        let old = text.replacingOccurrences(of: #""packs":["pdf"],"#, with: "")
        #expect(old != text)
        agent.packs = []
        #expect(try OrbitaJSON.decode(Agent.self, from: old) == agent)
    }

    @Test("A ficha proposta guarda as skills normalizadas; sem dizer, as de agora ficam; a validação confere o teto, a repetição e as instaladas")
    func draftAndValidation() {
        let current = Agent(id: AgentID("io"), planet: "Io", role: "Dev", context: "Desenvolve.", packs: ["pdf"], createdAt: Self.date)
        var draft = AgentDraft(planet: "Io", role: "Dev", context: "Desenvolve.")
        #expect(draft.applied(to: current).packs == ["pdf"])
        #expect(draft.agent(existing: [], now: Self.date).packs.isEmpty)
        draft.packs = [" Revisao ", "pdf", "REVISAO", ""]
        #expect(draft.applied(to: current).packs == ["revisao", "pdf"])
        #expect(draft.agent(existing: [], now: Self.date).packs == ["revisao", "pdf"])
        draft.packs = []
        #expect(draft.applied(to: current).packs.isEmpty)

        let validator = AgentValidator()
        var agent = current
        #expect(validator.validate(agent, existing: [current], mode: .update).isEmpty)
        #expect(validator.validate(agent, existing: [current], mode: .update, installed: ["pdf"]).isEmpty)
        #expect(validator.validate(agent, existing: [current], mode: .update, installed: []).map(\.message)
            == ["A skill “pdf” não está instalada. Instale nos Ajustes."])
        agent.packs = ["a", "b", "c", "d", "e"]
        #expect(validator.validate(agent, existing: [current], mode: .update).map(\.message) == ["Um agente leva no máximo 4 skills."])
        agent.packs = ["a", "a"]
        #expect(validator.validate(agent, existing: [current], mode: .update).map(\.field) == ["packs"])
    }

    @Test("A saída do agente e a do Lume levam as skills em \"packs\", e o schema pede o campo")
    func outputs() throws {
        let output = try OrbitaJSON.decode(TurnOutput.self, from: #"""
            {"messages":[],"newConversations":[],"demandUpdates":[],"newDemands":[],"proposals":[
              {"kind":"editPacks","conversation":"c1","agent":"Io","planet":"","role":"","context":"","skills":[],"model":"","text":"","packs":["pdf","revisao"],"demand":"","repository":"","summary":"","plan":"","testing":"","sites":[]},
              {"kind":"createAgent","conversation":"c1","agent":"","planet":"Reia","role":"Revisão","context":"Revisa.","skills":[],"model":"","text":"","packs":["revisao"],"demand":"","repository":"","summary":"","plan":"","testing":"","sites":[]}
            ],"pullRequest":{"demand":"","title":"","body":""},"memory":{"update":false,"text":""}}
            """#)
        #expect(output.proposals.map(\.kind) == [
            .editPacks(agent: "Io", packs: ["pdf", "revisao"]),
            .createAgent(AgentDraft(planet: "Reia", role: "Revisão", context: "Revisa.", packs: ["revisao"])),
        ])
        let turn = try OrbitaJSON.decode(ReceptionTurn.self, from: #"""
            {"reply":"Proponho.","read":{"kind":"none","agent":"","demand":""},"actions":[
              {"kind":"editAgent","agent":"Io","planet":"Io","role":"Dev","context":"Desenvolve.","skills":[],"model":"","manual":"","routine":"","packs":[],"demand":"","title":"","details":"","priority":"","state":""}
            ]}
            """#)
        #expect(turn.actions == [.editAgent(name: "Io", AgentDraft(planet: "Io", role: "Dev", context: "Desenvolve.", packs: []))])
        #expect(TurnOutput.jsonSchema.contains(#""enum":["editContext","createAgent","editPacks","decision","code"]"#))
        for schema in [TurnOutput.jsonSchema, ReceptionTurn.jsonSchema] {
            #expect(schema.contains(#""packs":{"items":{"type":"string"},"type":"array"}"#))
        }
    }

    @Test("O estado das skills acha a instalada pelo nome, sem caixa")
    func state() {
        let state = SkillsState(packs: [SkillPack(name: "pdf", source: "anthropics/skills")])
        #expect(state.pack(" PDF ")?.source == "anthropics/skills")
        #expect(state.pack("outra") == nil)
    }
}
