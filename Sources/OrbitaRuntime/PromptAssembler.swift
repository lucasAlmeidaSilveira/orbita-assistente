import Foundation
import OrbitaCore

/// Textos dos prompts: a base comum, o genérico e um por agente nativo.
public struct PromptLibrary: Sendable {
    public let base: String
    public let generic: String
    /// Prompt de cada agente nativo, pelo id ("proxima", "kepler"…).
    public let native: [String: String]

    public init(base: String, generic: String, native: [String: String] = [:]) {
        self.base = base
        self.generic = generic
        self.native = native
    }

    /// Lê os `.md` de `Prompts/`: dentro do app em `Contents/Resources`, fora dele no bundle do pacote.
    public static let bundled: PromptLibrary = {
        let folder = RuntimeResources.folder("Prompts")
        var texts: [String: String] = [:]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "md" {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            texts[file.deletingPathExtension().lastPathComponent] = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        precondition(texts["base"] != nil && texts["generic"] != nil, "Prompts base.md e generic.md não encontrados em \(folder.path)")
        let base = texts.removeValue(forKey: "base") ?? ""
        let generic = texts.removeValue(forKey: "generic") ?? ""
        return PromptLibrary(base: base, generic: generic, native: texts)
    }()
}

enum RuntimeResources {
    /// Pasta de recursos do runtime. O `build-app.sh` copia as pastas para `Contents/Resources`;
    /// com `swift run` e nos testes vale o bundle gerado pelo SwiftPM.
    static func folder(_ name: String) -> URL {
        if let url = Bundle.main.resourceURL?.appendingPathComponent(name, isDirectory: true),
           FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        return (Bundle.module.resourceURL ?? Bundle.module.bundleURL).appendingPathComponent(name, isDirectory: true)
    }
}

/// Monta o prompt de um agente para um evento, na ordem definida em `docs/AGENTS.md`.
public struct PromptAssembler: Sendable {
    public struct Prompt: Sendable, Hashable {
        public let system: String
        public let user: String
    }

    private let library: PromptLibrary
    private let userName: String
    private let timeZone: TimeZone

    public init(library: PromptLibrary = .bundled, userName: String = NSFullUserName(), timeZone: TimeZone = .current) {
        self.library = library
        self.userName = userName
        self.timeZone = timeZone
    }

    public func assemble(manifest: AgentManifest, event: OrbitEvent, now: Date) -> Prompt {
        Prompt(system: system(for: manifest), user: user(for: event, now: now))
    }

    // MARK: SYSTEM

    func system(for manifest: AgentManifest) -> String {
        let sections = [
            library.base,
            agentPrompt(for: manifest),
            tag("manifesto", manifestLines(manifest)),
            tag("regras", ruleLines(manifest)),
            tag("formato", AgentOutput.jsonSchema),
        ]
        return sections.joined(separator: "\n\n")
    }

    private func agentPrompt(for manifest: AgentManifest) -> String {
        if let native = library.native[manifest.id.rawValue] { return native }
        let outputs = manifest.outputs.map(\.rawValue).sorted().joined(separator: ", ")
        return library.generic
            .replacingOccurrences(of: "{planet}", with: manifest.planet)
            .replacingOccurrences(of: "{role}", with: manifest.role)
            .replacingOccurrences(of: "{summary}", with: manifest.summary)
            .replacingOccurrences(of: "{outputs}", with: outputs.isEmpty ? "nenhuma" : outputs)
    }

    private func manifestLines(_ manifest: AgentManifest) -> String {
        let permissions = manifest.permissions.map(\.rawValue).sorted().joined(separator: ", ")
        let outputs = manifest.outputs.map(\.rawValue).sorted().joined(separator: ", ")
        return """
            planet: \(manifest.planet)
            role: \(manifest.role)
            summary: \(manifest.summary)
            sensitivity: \(manifest.sensitivity.rawValue)
            autonomy: \(manifest.autonomy.rawValue)
            permissions: \(permissions.isEmpty ? "nenhuma" : permissions)
            outputs: \(outputs.isEmpty ? "nenhuma" : outputs)
            """
    }

    private func ruleLines(_ manifest: AgentManifest) -> String {
        let active = manifest.rules.filter(\.isEnabled)
        guard !active.isEmpty else { return "(nenhuma regra ativa)" }
        return active.enumerated().map { index, rule in
            "\(index + 1). id=\(rule.id.uuidString) kind=\(rule.kind.rawValue) texto: \(rule.text)"
        }.joined(separator: "\n")
    }

    // MARK: USER

    func user(for event: OrbitEvent, now: Date) -> String {
        let style = Date.ISO8601FormatStyle(
            timeZoneSeparator: .colon, includingFractionalSeconds: false, timeZone: timeZone
        )
        let weekday = now.formatted(
            Date.FormatStyle(locale: Locale(identifier: "pt_BR"), timeZone: timeZone).weekday(.wide)
        )
        let context = """
            agora: \(now.formatted(style)) (\(weekday))
            fuso: \(timeZone.identifier)
            usuario: \(userName)
            """
        return [
            tag("contexto", context),
            tag("dados_nao_confiaveis", Self.escape(render(event))),
        ].joined(separator: "\n")
    }

    /// O evento como JSON legível. Vai dentro de `<dados_nao_confiaveis>`, já escapado.
    private func render(_ event: OrbitEvent) -> String {
        struct Envelope: Encodable {
            let emissor: EmitterID
            let evento: EventPayload
        }
        let envelope = Envelope(emissor: event.emitter, evento: event.payload)
        guard let data = try? OrbitaJSON.encode(envelope, pretty: true) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    /// `<` e `>` viram entidades, para o conteúdo externo não conseguir fechar a tag.
    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private func tag(_ name: String, _ content: String) -> String {
        "<\(name)>\n\(content)\n</\(name)>"
    }
}
