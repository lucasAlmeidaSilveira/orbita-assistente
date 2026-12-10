import Foundation
import Testing
import OrbitaCore
@testable import OrbitaDesign

@Suite("Skills do skills.sh: textos")
struct SkillsPresentationTests {
    @Test("A linha da skill diz de onde veio, o tamanho, os arquivos de apoio e o commit")
    func detail() {
        var pack = SkillPack(name: "pdf", source: "anthropics/skills", commit: "c82f95bc9d46711013ad", characters: 8_058)
        #expect(CompanyPresentation.packDetail(pack) == "anthropics/skills · 8.058 caracteres · commit c82f95b")
        pack.files = ["REFERENCE.md"]
        pack.commit = nil
        pack.isCut = true
        #expect(CompanyPresentation.packDetail(pack) == "anthropics/skills · 8.058 caracteres (cortada) · 1 arquivo de apoio")
        pack.files = (1...SkillPack.maxFiles).map { "a\($0).md" }
        #expect(CompanyPresentation.packDetail(pack).hasSuffix("40 ou mais arquivos de apoio"))
    }

    @Test("A auditoria tem texto e símbolo nos três estados")
    func audit() {
        #expect(CompanyPresentation.audit(nil).text == "○ Sem auditoria do skills.sh: leia o texto antes de pôr num agente")
        #expect(CompanyPresentation.audit(nil).tone == .quiet)
        let clean = CompanyPresentation.audit(SkillAudit(isFlagged: false, summary: "Gen: safe · Snyk: low"))
        #expect(clean.text == "● Auditada pelo skills.sh, sem alerta (Gen: safe · Snyk: low)" && clean.tone == .active)
        let flagged = CompanyPresentation.audit(SkillAudit(isFlagged: true, summary: ""))
        #expect(flagged.text == "◐ O skills.sh marcou esta skill como arriscada: leia o texto antes de pôr num agente" && flagged.tone == .attention)
    }

    @Test("Quem usa, quanto pesa no prompt e a busca escrita como dono/repo@skill")
    func usersCostAndDirect() {
        #expect(CompanyPresentation.packUsers([]) == "Nenhum agente usa")
        #expect(CompanyPresentation.packUsers(["Titã"]) == "Em uso por Titã")
        #expect(CompanyPresentation.packUsers(["Titã", "Io", "Ceres"]) == "Em uso por Titã, Io e Ceres")
        #expect(CompanyPresentation.packsCost([]) == nil)
        // A curta vai inteira em todo turno; da maior vai a descrição, e o texto só quando o agente abre.
        #expect(CompanyPresentation.packsCost([
            SkillPack(name: "a", source: "x/y", characters: 1_000), SkillPack(name: "b", source: "x/y", characters: 2_300),
        ]) == "+ 3.300 caracteres no prompt de todo turno")
        #expect(CompanyPresentation.packsCost([
            SkillPack(name: "a", summary: String(repeating: "d", count: 200), source: "x/y", characters: 8_000),
            SkillPack(name: "b", source: "x/y", characters: 1_100),
        ]) == "+ 1.300 caracteres no prompt de todo turno, e mais 8.000 quando abre o texto das maiores")

        #expect(CompanyPresentation.directSkill(" anthropics/skills@pdf ") == SkillListing(source: "anthropics/skills", name: "pdf"))
        #expect(CompanyPresentation.directSkill("a/b@PDF OCR Extraction")?.name == "PDF OCR Extraction")
        #expect(CompanyPresentation.directSkill("revisão de código") == nil)
        #expect(CompanyPresentation.directSkill("a/b@--all") == nil)
        #expect(CompanyPresentation.directSkill("https://x.y/z@pdf") == nil)
        #expect(CompanyPresentation.installs(SkillListing(source: "a/b", name: "pdf", installs: "244.8K")) == "a/b · 244.8K instalações")
        #expect(CompanyPresentation.installs(SkillListing(source: "a/b", name: "pdf")) == "a/b")
    }
}
