import AppKit
import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Os bancos de dados da ficha (só com a habilidade Banco de dados): o arquivo `.env` de cada um e
/// o host que vale nele. A tela lê do arquivo só os hosts, para o menu; usuário e senha quem lê é
/// o Helper, na hora de cada consulta.
struct DatabaseCard: View {
    let planet: String
    @Binding var databases: [AgentDatabase]
    /// O que não deixou adicionar o arquivo escolhido.
    @State private var problem: String?
    /// Os hosts de cada arquivo, lidos uma vez: a ficha redesenha a cada letra digitada.
    @State private var hostsByFile: [String: [String]] = [:]

    var body: some View {
        FichaCard(
            "Bancos de dados",
            caption: "Os bancos MySQL que \(planet) consulta, só para ler. Você aponta o arquivo .env do projeto e o host que vale nele; o Órbita lê o usuário e a senha desse bloco na hora de cada consulta e não guarda nenhum dos dois. Nada grava no banco: só passam SELECT, SHOW, DESCRIBE e EXPLAIN, e cada consulta aparece num aviso na conversa."
        ) {
            if databases.isEmpty {
                Text("Nenhum banco ainda. Sem banco, a habilidade Banco de dados não tem o que consultar.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
            }
            ForEach(databases, id: \.self) { database in
                row(database)
            }
            if let problem {
                Text("✕ \(problem)")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Adicionar .env…") { add() }
                .buttonStyle(.orbita(.secondary, isCompact: true))
                .disabled(databases.count >= AgentDatabase.maxDatabases)
                .orbitaTip("Escolha o arquivo .env do projeto (DB_HOST, DB_PORT, DB_DATABASE, DB_USERNAME e DB_PASSWORD). O nome da pasta dele é como \(planet) vai chamar o banco.")
        }
        .task(id: databases.map(\.envFile)) {
            for file in Set(databases.map(\.envFile)) where hostsByFile[file] == nil {
                hostsByFile[file] = Self.hosts(inFileAt: file)
            }
        }
    }

    private func row(_ database: AgentDatabase) -> some View {
        // O host de agora fica na lista mesmo se o arquivo mudou ou sumiu.
        var hosts = hostsByFile[database.envFile] ?? []
        if !database.host.isEmpty, !hosts.contains(database.host) { hosts.insert(database.host, at: 0) }
        return HStack(alignment: .center, spacing: Tokens.Space.s12) {
            VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                Text(database.name).font(Tokens.Fonts.mono12).foregroundStyle(Tokens.Colors.textPrimary)
                Text((database.envFile as NSString).abbreviatingWithTildeInPath)
                    .font(Tokens.Fonts.small)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: Tokens.Space.s8)
            OrbitaMenu {
                hosts.map { host in
                    .item(host, isChecked: host == database.host) { set(host, for: database) }
                }
            } label: { isOpen in
                MenuLabel(title: database.host.isEmpty ? "◐ Escolha o host" : Self.short(database.host), isOpen: isOpen)
            }
            .fixedSize()
            .orbitaTip(database.host.isEmpty ? "O arquivo tem mais de um DB_HOST: escolha qual vale, de preferência o de somente leitura." : database.host)
            .accessibilityLabel(database.host.isEmpty ? "Host do banco \(database.name): escolha" : "Host do banco \(database.name): \(database.host)")
            Button("Tirar") { databases.removeAll { $0 == database } }
                .buttonStyle(.orbita(.secondary, isCompact: true))
                .orbitaTip("\(planet) deixa de consultar esse banco. O arquivo não é apagado.")
                .accessibilityLabel("Tirar o banco \(database.name)")
        }
        .padding(.vertical, Tokens.Space.s6)
        .padding(.horizontal, Tokens.Space.s12)
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.borderStrong, lineWidth: Tokens.Stroke.hairline))
        .accessibilityElement(children: .contain)
    }

    private func set(_ host: String, for database: AgentDatabase) {
        guard let index = databases.firstIndex(of: database) else { return }
        databases[index].host = host
    }

    /// O arquivo escolhido entra com o nome da pasta dele. Com um host só, ele já vem escolhido;
    /// com mais de um, a escolha é sua.
    private func add() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        // O `.env` é um arquivo oculto.
        panel.showsHiddenFiles = true
        panel.prompt = "Usar este arquivo"
        panel.message = "Escolha o arquivo .env com a conexão do banco que \(planet) vai consultar."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let path = url.standardizedFileURL.path
        let hosts = Self.hosts(inFileAt: path)
        hostsByFile[path] = hosts
        guard !hosts.isEmpty else {
            problem = "Esse arquivo não tem nenhum DB_HOST: o Órbita lê a conexão de um .env com DB_HOST, DB_DATABASE, DB_USERNAME e DB_PASSWORD."
            return
        }
        problem = nil
        databases.append(AgentDatabase(
            name: Self.name(for: path, among: databases), envFile: path, host: hosts.count == 1 ? hosts[0] : ""
        ))
    }

    /// Os hosts do arquivo, para o menu.
    static func hosts(inFileAt path: String) -> [String] {
        (try? String(contentsOfFile: path, encoding: .utf8)).map(EnvDatabases.hosts(in:)) ?? []
    }

    /// O nome curto de um banco novo: o da pasta do `.env`, com um número se já houver um igual.
    static func name(for path: String, among databases: [AgentDatabase]) -> String {
        let folder = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        let base = folder.isEmpty || folder == "/" ? "banco" : folder
        var name = base
        var number = 2
        while databases.contains(where: { $0.name.lowercased() == name.lowercased() }) {
            name = "\(base)-\(number)"
            number += 1
        }
        return name
    }

    /// O host no botão: os endereços de nuvem são longos, e o começo é o que os distingue.
    static func short(_ host: String) -> String {
        host.count > 34 ? String(host.prefix(33)) + "…" : host
    }
}

struct DatabaseCard_Previews: PreviewProvider {
    private struct Ficha: View {
        @State var chosen = [AgentDatabase(name: "loja", envFile: NSHomeDirectory() + "/Dev/loja/.env", host: "loja-db.cluster-ro-exemplo.us-east-1.rds.amazonaws.com")]
        @State var pending = [AgentDatabase(name: "loja", envFile: NSHomeDirectory() + "/Dev/loja/.env", host: "")]
        @State var none: [AgentDatabase] = []

        var body: some View {
            VStack(spacing: Tokens.Space.s16) {
                DatabaseCard(planet: "Netuno", databases: $chosen)
                DatabaseCard(planet: "Netuno", databases: $pending)
                DatabaseCard(planet: "Netuno", databases: $none)
            }
            .padding(Tokens.Space.s24)
            .frame(width: Tokens.Size.fichaColumn)
            .background(Tokens.Colors.bg)
            .foregroundStyle(Tokens.Colors.textPrimary)
        }
    }

    static var previews: some View {
        Ficha()
    }
}
