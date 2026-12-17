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
    /// o turno tem as ferramentas de arquivo. A skill curta vai inteira no SYSTEM; a maior vai só
    /// pela descrição, e o agente abre o texto quando a tarefa pede: com as ferramentas de arquivo,
    /// lendo o `SKILL.md` da pasta dela (que entra só para leitura); sem elas, pedindo em `open`. A
    /// pasta entra na leitura também quando a skill tem arquivos de apoio.
    func packContexts(for agent: Agent, readable: Bool) async -> [TurnAssembler.PackContext] {
        guard !agent.packs.isEmpty else { return [] }
        let bodies = (try? await database.skillPacks.bodies(of: agent.packs)) ?? [:]
        return agent.packs.prefix(Agent.maxPacks).compactMap { name in
            guard let pack = packs.first(where: { $0.name == name }), let body = bodies[name] else { return nil }
            var context = TurnAssembler.PackContext(pack: pack, body: body)
            guard readable else {
                context.delivery = pack.isInline ? .inline : .open
                return context
            }
            let folder = skillsCLI.folder(of: pack.name)
            var isFolder: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder) && isFolder.boolValue
            let document = folder.appendingPathComponent("SKILL.md").path
            // Sem o arquivo no disco, o turno com ferramentas não tem como abrir: o texto vai inteiro.
            // Pedir em `open` faria a execução recomeçar depois de já ter usado as ferramentas.
            let isReadable = exists && FileManager.default.isReadableFile(atPath: document)
            if isReadable { context.document = document }
            if !pack.isInline, isReadable {
                context.delivery = .read(document)
                context.folder = folder.path
            } else if exists, !pack.files.isEmpty {
                context.folder = folder.path
            }
            return context
        }
    }

    /// O que o agente pediu para abrir e o turno pode abrir: as skills da ficha que vieram só pela
    /// descrição (as que ele lê com o Read ficam de fora: é por lá) e os arquivos das conversas cujo
    /// texto ficou fora do turno.
    static func opening(
        _ open: TurnOutput.Open, packs: [TurnAssembler.PackContext], files: [TurnAssembler.TurnFile]
    ) -> (packs: [String], files: Set<TurnAssembler.FileKey>) {
        var names: [String] = []
        for wanted in open.skills.map(SkillPack.handle) {
            if let item = packs.first(where: { $0.pack.name == wanted }), item.delivery == .open, !names.contains(wanted) {
                names.append(wanted)
            }
        }
        var keys: Set<TurnAssembler.FileKey> = []
        for ref in open.files.map({ $0.lowercased() }) {
            if let file = files.first(where: { $0.ref == ref }), !file.inTurn { keys.insert(file.key) }
        }
        return (names, keys)
    }

    /// Por que um pedido de abrir que sobrou na saída não valeu, item por item.
    static func openRefusals(
        _ open: TurnOutput.Open, packs: [TurnAssembler.PackContext], files: [TurnAssembler.TurnFile], alreadyOpened: Bool
    ) -> [String] {
        var reasons: [String] = []
        for name in open.skills {
            let label = PromptText.oneLine(name, limit: 40)
            guard let item = packs.first(where: { $0.pack.name == SkillPack.handle(name) }) else {
                reasons.append("Abrir a skill “\(label)”: ela não está na sua ficha.")
                continue
            }
            switch item.delivery {
            case .inline: reasons.append("Abrir a skill “\(label)”: o texto dela já está em <skills>.")
            case .read(let path): reasons.append("Abrir a skill “\(label)”: neste turno você a lê com o Read, em \(path).")
            case .open:
                reasons.append(
                    alreadyOpened
                        ? "Abrir a skill “\(label)”: o turno já teve a rodada de abrir. Peça tudo de uma vez, na primeira."
                        : "Abrir a skill “\(label)”: não pôde ser aberta."
                )
            }
        }
        for ref in open.files {
            let label = PromptText.oneLine(ref, limit: 20)
            guard let file = files.first(where: { $0.ref == ref.lowercased() }) else {
                reasons.append("Abrir o arquivo “\(label)”: essa referência não é de um arquivo deste turno.")
                continue
            }
            if file.inTurn {
                reasons.append("Abrir o arquivo \(file.ref): o texto dele já está em <arquivos>.")
            } else {
                reasons.append(
                    alreadyOpened
                        ? "Abrir o arquivo \(file.ref): não coube, ou o turno já teve a rodada de abrir. Peça tudo de uma vez, na primeira."
                        : "Abrir o arquivo \(file.ref): não pôde ser aberto."
                )
            }
        }
        return reasons
    }
}
