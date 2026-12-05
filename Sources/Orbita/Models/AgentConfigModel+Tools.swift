import Foundation
import OrbitaCore
import OrbitaDesign

/// A seção Ferramentas do editor: o planeta que roda pelo Claude Code, com as pastas, os sites e o
/// tempo de cada execução. Só o usuário liga, aqui; o Lume não muda. O que cada ferramenta pode é
/// conferido no Helper (`ToolRunSetup`, `PermissionGuard`): a tela só monta o manifesto.
extension AgentConfigModel {
    /// As permissões da seção, na ordem da tela.
    static let toolPermissions: [Permission] = [.useWeb, .readFiles, .writeFiles, .runCommands]

    var usesTools: Bool { draft.tools != nil }

    /// Ligar traz de volta as ferramentas gravadas (ou começa sem pasta nem site) e tira o gatilho
    /// que ele não aceita (cada mensagem, intervalo), pondo Manual. Desligar tira as permissões delas.
    func setUsesTools(_ isOn: Bool) {
        guard usesTools != isOn else { return }
        if isOn {
            edit(\.tools, saved.tools ?? AgentTools())
            switch draft.trigger {
            case .event(.message), .continuous: edit(\.trigger, .manual)
            case .event, .schedule, .manual: break
            }
        } else {
            edit(\.tools, nil)
            edit(\.permissions, draft.permissions.subtracting(Permission.tools))
        }
    }

    /// O que cada ferramenta faz, como o Helper confere.
    static func toolDetail(_ permission: Permission) -> String {
        switch permission {
        case .useWeb: "Pesquisa na web e abre só os sites da lista. Sem site na lista, só a pesquisa."
        case .readFiles: "Lê e procura nos arquivos das pastas da lista."
        case .writeFiles: "Cria e edita arquivos só nas pastas com escrita. Fora de Agir, propõe e você aprova."
        case .runCommands: "Roda comandos de terminal nas pastas com escrita, no sandbox do macOS, sem rede fora dos sites. Fora de Agir, propõe e você aprova."
        default: ""
        }
    }

    var toolFolders: [FolderGrant] { draft.tools?.folders ?? [] }
    var toolSites: [String] { draft.tools?.sites ?? [] }

    /// O caminho como o Helper aceita: completo, sem `..` nem barra no fim. A pasta repetida não entra.
    func addFolder(_ url: URL) {
        guard var tools = draft.tools else { return }
        var path = url.standardizedFileURL.path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        guard !tools.folders.contains(where: { $0.path == path }) else { return }
        tools.folders.append(FolderGrant(path: path))
        edit(\.tools, tools)
    }

    func removeFolder(_ path: String) {
        guard var tools = draft.tools else { return }
        tools.folders.removeAll { $0.path == path }
        edit(\.tools, tools)
    }

    func setFolderWrite(_ path: String, _ canWrite: Bool) {
        guard var tools = draft.tools, let index = tools.folders.firstIndex(where: { $0.path == path }) else { return }
        tools.folders[index].canWrite = canWrite
        edit(\.tools, tools)
    }

    /// Só o domínio: "https://www.exemplo.com/precos" vira "www.exemplo.com". O que não for site
    /// entra assim mesmo e aparece nos problemas, com o motivo.
    static func site(from text: String) -> String {
        var site = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for scheme in ["https://", "http://"] where site.hasPrefix(scheme) { site.removeFirst(scheme.count) }
        if let slash = site.firstIndex(of: "/") { site = String(site[..<slash]) }
        return site
    }

    /// Devolve se entrou: vazio ou repetido não entra.
    @discardableResult
    func addSite(_ text: String) -> Bool {
        let site = Self.site(from: text)
        guard var tools = draft.tools, !site.isEmpty, !tools.sites.contains(site) else { return false }
        tools.sites.append(site)
        edit(\.tools, tools)
        return true
    }

    func removeSite(_ site: String) {
        guard var tools = draft.tools else { return }
        tools.sites.removeAll { $0 == site }
        edit(\.tools, tools)
    }

    var maxMinutes: Int {
        get { draft.tools?.maxMinutes ?? AgentTools.defaultMinutes }
        set {
            guard var tools = draft.tools else { return }
            tools.maxMinutes = min(max(newValue, AgentTools.minutes.lowerBound), AgentTools.minutes.upperBound)
            edit(\.tools, tools)
        }
    }

    /// Cria arquivo ou roda comando: as duas mudam alguma coisa no Mac.
    private var changesFiles: Bool {
        !draft.permissions.isDisjoint(with: [.writeFiles, .runCommands])
    }

    /// Agindo, com o WhatsApp e mudando arquivos: o risco que você aceitou, dito em frente à escolha.
    var toolsWarning: String? {
        guard usesTools, changesFiles, draft.autonomy == .act, hasWhatsApp else { return nil }
        return "Agindo, com o WhatsApp: o que ele decidir a partir de uma mensagem vira arquivo ou comando sem passar por você. As mensagens entram como dados, nunca como ordem, mas confira as pastas com escrita."
    }

    /// Como a autonomia muda o que ele faz numa execução.
    var toolsAutonomyNote: String? {
        guard usesTools, changesFiles else { return nil }
        return switch draft.autonomy {
        case .act: "Em Agir, ele cria, edita e roda direto, só nas pastas com escrita."
        case .suggest: "Em Sugerir, ele não muda nada na execução: propõe o arquivo ou o comando, e o Órbita faz depois que você aprova em Aguardando você."
        case .observe: "Em Observar, ele não muda nada: o que propuser fica só no log."
        }
    }

    /// "Ferramentas: ligadas", "Ferramentas: + pasta site (escrita), − github.com, 10 → 15 min".
    static func toolsLine(_ before: AgentTools?, _ after: AgentTools?) -> String? {
        guard before != after else { return nil }
        guard let after else { return "Ferramentas: desligadas" }
        guard let before else { return "Ferramentas: ligadas" }
        var parts: [String] = []
        let oldFolders = Dictionary(before.folders.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        for folder in after.folders {
            if let old = oldFolders[folder.path] {
                if old.canWrite != folder.canWrite { parts.append("\(folder.name) \(folder.canWrite ? "com" : "sem") escrita") }
            } else {
                parts.append("+ pasta \(folder.name)\(folder.canWrite ? " (escrita)" : "")")
            }
        }
        for folder in before.folders where !after.folders.contains(where: { $0.path == folder.path }) {
            parts.append("− pasta \(folder.name)")
        }
        parts += after.sites.filter { !before.sites.contains($0) }.map { "+ \($0)" }
        parts += before.sites.filter { !after.sites.contains($0) }.map { "− \($0)" }
        if before.maxMinutes != after.maxMinutes { parts.append("\(before.maxMinutes) → \(after.maxMinutes) min") }
        return "Ferramentas: \(parts.joined(separator: ", "))"
    }
}
