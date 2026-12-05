import Foundation
import OrbitaCore

/// As skills do skills.sh (`docs/ARCHITECTURE.md`, "Skills"). O usuário procura e instala nos
/// Ajustes, pelo CLI `npx skills`; o texto instalado fica no banco e entra no SYSTEM do agente que
/// a leva na ficha. Uma skill é texto de terceiros: não dá ferramenta nem permissão, só muda com
/// o Atualizar do usuário, e nenhum agente instala uma.
extension Company {
    static let unknownSkill = "Essa skill não está instalada."
    static let skillsAreBusy = "Outra skill está sendo instalada ou removida. Espere terminar."

    func skillsState() -> SkillsState {
        SkillsState(packs: packs, unavailable: skillsCLI.npx == nil ? SkillsCLI.missingNode : nil)
    }

    func respondToSkills(_ request: CompanyRequest) async throws -> CompanyResponse {
        switch request {
        case .skills:
            return .skills(skillsState())
        case .searchSkills(let query):
            return .skillListings(try await skillsCLI.search(query))
        case .installSkill(let source, let name):
            return try await installSkill(source: source, name: name)
        case .updateSkill(let name):
            guard let pack = skillsState().pack(name) else { return .failure(message: Self.unknownSkill) }
            return try await installSkill(source: pack.source, name: pack.title)
        case .removeSkill(let name):
            return try await removeSkill(name)
        case .skillText(let name):
            let handle = SkillPack.handle(name)
            guard let body = try await database.skillPacks.bodies(of: [handle])[handle] else {
                return .failure(message: Self.unknownSkill)
            }
            return .skillText(body)
        default:
            return .failure(message: "Pedido desconhecido.")
        }
    }

    /// Instala a skill, ou instala de novo no commit mais novo. O CLI roda sem a vez da empresa
    /// (leva rede e pode demorar); só a gravação espera a vez.
    private func installSkill(source: String, name: String) async throws -> CompanyResponse {
        guard !skillsBusy else { return .failure(message: Self.skillsAreBusy) }
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // O CLI grava por cima de uma pasta com o mesmo nome: a de outro repositório sai antes, pelo usuário.
        let folder = name.lowercased().replacingOccurrences(of: " ", with: "-")
        if let existing = packs.first(where: { $0.name == folder }), existing.source.lowercased() != source.lowercased() {
            return .failure(message: "Já existe uma skill “\(existing.name)” instalada, de \(existing.source). Remova essa antes.")
        }
        if packs.count >= SkillPack.maxInstalled, !packs.contains(where: { $0.name == folder }) {
            return .failure(message: "Já são \(SkillPack.maxInstalled) skills instaladas. Remova uma antes.")
        }
        skillsBusy = true
        defer { skillsBusy = false }
        let installed = try await skillsCLI.install(source: source, name: name, now: now())

        await beginChange()
        defer { endChange() }
        try await database.skillPacks.upsert(installed.pack, body: installed.body)
        packs.removeAll { $0.name == installed.pack.name }
        packs.append(installed.pack)
        packs.sort { $0.name < $1.name }
        let state = skillsState()
        broadcast(.skills(state))
        return .skills(state)
    }

    /// Remove a skill: ela sai do banco e das fichas que a levavam (a versão de cada uma sobe, como
    /// em toda mudança do usuário), e só depois o CLI a tira do disco.
    private func removeSkill(_ name: String) async throws -> CompanyResponse {
        guard !skillsBusy else { return .failure(message: Self.skillsAreBusy) }
        guard let pack = skillsState().pack(name) else { return .failure(message: Self.unknownSkill) }
        skillsBusy = true
        defer { skillsBusy = false }
        do {
            await beginChange()
            defer { endChange() }
            try await database.skillPacks.delete(pack.name)
            packs.removeAll { $0.name == pack.name }
            for agent in agents where agent.packs.contains(pack.name) {
                var edited = agent
                edited.packs.removeAll { $0 == pack.name }
                try await store(edited, replacing: agent)
            }
        }
        await skillsCLI.remove(pack)
        let state = skillsState()
        broadcast(.skills(state))
        await broadcastSnapshot()
        return .skills(state)
    }

    /// As skills da ficha que estão instaladas, na ordem da ficha, com o texto do banco. `readable`:
    /// o turno tem as ferramentas de arquivo, e a pasta da skill com arquivos de apoio entra na leitura.
    func packContexts(for agent: Agent, readable: Bool) async -> [TurnAssembler.PackContext] {
        guard !agent.packs.isEmpty else { return [] }
        let bodies = (try? await database.skillPacks.bodies(of: agent.packs)) ?? [:]
        return agent.packs.prefix(Agent.maxPacks).compactMap { name in
            guard let pack = packs.first(where: { $0.name == name }), let body = bodies[name] else { return nil }
            var folder: String?
            if readable, !pack.files.isEmpty {
                let path = skillsCLI.folder(of: pack.name).path
                var isFolder: ObjCBool = false
                if FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue { folder = path }
            }
            return TurnAssembler.PackContext(pack: pack, body: body, folder: folder)
        }
    }
}
