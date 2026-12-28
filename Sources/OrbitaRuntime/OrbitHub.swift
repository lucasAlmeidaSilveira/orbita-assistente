import Foundation
import os
import OrbitaConnectors
import OrbitaCore
import OrbitaProviders
import OrbitaStore

/// O que uma órbita recebe do `OrbitHub` ao nascer. Cada uma tem o banco, as skills e as chaves só
/// dela; o que é do Mac (o plano do Claude Code, a vez dos turnos com ferramentas, o WhatsApp, "Nunca
/// ler" e a privacidade) é um só para todas.
public struct OrbitSeat: Sendable {
    public let orbit: Orbit
    public let database: OrbitaDatabase
    /// `nil` sem o bridge no pacote.
    public let whatsapp: (any WhatsAppLine)?
    /// As chaves das APIs e os logins dos conectores desta órbita.
    public let secrets: any SecretStore
    /// Onde as skills dela ficam; `nil` na original, que usa a pasta de sempre.
    public let skillsFolder: URL?
    public let share: CompanyShare
}

/// O que a empresa de uma órbita divide com as outras.
public struct CompanyShare: Sendable {
    /// As preferências do app inteiro ("Nunca ler", a privacidade): moram no banco da original.
    let settings: SettingsStore
    let toolTurns: ClaudeCodeSlots
    /// Quem cuida do Claude Code e dos limites do plano: só a original. As outras seguem o que ela
    /// lê (`Company.followClaudeCode`).
    let leadsClaudeCode: Bool
    /// Entra no nome das pastas de trabalho: duas órbitas podem ter o mesmo planeta na mesma demanda
    /// do mesmo repositório. `nil` na original.
    let folderTag: String?
}

/// As chaves de uma órbita no mesmo Keychain das outras, com o id dela na frente do nome.
final class OrbitSecretStore: SecretStore {
    private let base: any SecretStore
    private let orbit: OrbitID
    /// A órbita está sendo apagada: só se apaga chave. Sem isto, um login de conector que terminasse
    /// depois deixaria no Keychain uma chave de que ninguém mais sabe.
    private let isRetired = OSAllocatedUnfairLock(initialState: false)

    struct Retired: LocalizedError {
        var errorDescription: String? { OrbitHub.unknownOrbit }
    }

    init(base: any SecretStore, orbit: OrbitID) {
        self.base = base
        self.orbit = orbit
    }

    func retire() { isRetired.withLock { $0 = true } }

    private func account(_ name: String) -> String { "orbita.\(orbit.rawValue).\(name)" }

    func secret(for name: String) throws -> String? { try base.secret(for: account(name)) }
    func setSecret(_ value: String?, for name: String) throws {
        // Com a trava durante a gravação: depois do `retire`, nenhuma está no meio.
        try isRetired.withLock { isRetired in
            if isRetired, value != nil { throw Retired() }
            try base.setSecret(value, for: account(name))
        }
    }
    func hasSecret(for name: String) -> Bool { base.hasSecret(for: account(name)) }
}

/// As órbitas no Helper: abre a empresa de cada uma, leva cada pedido à dela e cria, muda e apaga
/// órbitas. É a porta do XPC.
public actor OrbitHub: XPCPort {
    static let log = Logger(subsystem: OrbitaXPC.appBundleID, category: "orbitas")

    private let origin: OrbitaDatabase
    private let folder: URL
    private let switchboard: WhatsAppSwitchboard?
    private let secrets: any SecretStore
    private let make: @Sendable (OrbitSeat) -> Company
    private let makePhone: @Sendable (any TelegramCalling, SettingsStore, any SecretStore, PhoneDesk.Wiring) -> PhoneDesk
    private let trash: @Sendable (URL) throws -> Void
    private let now: @Sendable () -> Date
    private let toolTurns = ClaudeCodeSlots(capacity: ClaudeCodeProvider.toolConcurrency)
    /// Quem fala com o Telegram; `nil` numa cópia sem o canal do celular (testes e prévias).
    private let telegram: (any TelegramCalling)?
    /// O celular do usuário: um só para todas as órbitas (`PhoneDesk`).
    private var phone: PhoneDesk?

    private struct Open {
        let company: Company
        let database: OrbitaDatabase
        /// `nil` na original, que não sai.
        let secrets: OrbitSecretStore?
    }

    private var orbits: [Orbit] = []
    private var open: [OrbitID: Open] = [:]
    private var problems: [OrbitID: String] = [:]
    private var revision = 0
    /// Criar, mudar e apagar uma órbita é um de cada vez.
    private var isChanging = false

    private struct Subscriber {
        let sink: AsyncStream<HelperUpdate>.Continuation
        var pumps: [OrbitID: Task<Void, Never>] = [:]
    }
    private var subscribers: [UUID: Subscriber] = [:]

    static let unknownOrbit = "Essa órbita não existe mais."
    static let busy = "Outra mudança nas órbitas está em andamento. Tente de novo."
    static let noPhone = "Esta cópia do Órbita não tem o canal do celular."

    /// - Parameters:
    ///   - origin: o banco da órbita original, com a lista das outras.
    ///   - folder: onde ficam as outras, uma pasta por órbita.
    ///   - telegram: por onde o celular do usuário é alcançado; sem ele, não há canal.
    ///   - phoneDesk: monta o canal do celular; os testes trocam o relógio e a espera.
    ///   - make: monta a empresa de uma órbita com o que o hub dá a ela.
    public init(
        origin: OrbitaDatabase, folder: URL, whatsapp: (any WhatsAppLine)? = nil, secrets: any SecretStore,
        telegram: (any TelegramCalling)? = nil,
        phoneDesk: (@Sendable (any TelegramCalling, SettingsStore, any SecretStore, PhoneDesk.Wiring) -> PhoneDesk)? = nil,
        trash: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
        now: @escaping @Sendable () -> Date = { Date() },
        make: @escaping @Sendable (OrbitSeat) -> Company
    ) {
        self.origin = origin
        self.folder = folder
        switchboard = whatsapp.map(WhatsAppSwitchboard.init(source:))
        self.secrets = secrets
        self.telegram = telegram
        makePhone = phoneDesk ?? { PhoneDesk(telegram: $0, settings: $1, secrets: $2, wiring: $3) }
        self.trash = trash
        self.now = now
        self.make = make
    }

    /// `~/Library/Application Support/Orbita/orbitas`
    public static var defaultFolder: URL {
        OrbitaDatabase.defaultURL.deletingLastPathComponent().appendingPathComponent("orbitas", isDirectory: true)
    }

    // MARK: Subida

    /// Abre todas. A original precisa subir; outra que falhe fica na lista com o motivo, e as demais seguem.
    public func start() async throws {
        orbits = try await origin.orbits.all()
        if !orbits.contains(where: \.isOrigin) {
            // A empresa que já existia vira a primeira órbita, como está.
            let first = Orbit(id: .origin, name: Orbit.originName, createdAt: Date(timeIntervalSince1970: 0))
            try await origin.orbits.upsert(first)
            orbits.insert(first, at: 0)
        }
        for orbit in orbits {
            do {
                try await launch(orbit)
            } catch {
                guard !orbit.isOrigin else { throw error }
                Self.log.error("Órbita não abriu: \(String(describing: type(of: error)), privacy: .public)")
                problems[orbit.id] = "Esta órbita não pôde ser aberta: \(Company.text(of: error))"
            }
        }
        await switchboard?.start()
        await startPhone()
    }

    /// O canal do celular sobe depois das órbitas: ele ouve os avisos delas e pede como a tela.
    private func startPhone() async {
        guard let telegram, phone == nil else { return }
        let desk = makePhone(telegram, origin.settings, secrets, PhoneDesk.Wiring(
            updates: { [weak self] in await self?.updates() ?? AsyncStream { $0.finish() } },
            ask: { [weak self] orbit, request in
                await self?.respond(to: request, in: orbit) ?? .failure(message: Self.unknownOrbit)
            },
            orbits: { [weak self] in await self?.orbits ?? [] },
            outsideTurns: { [weak self] orbit, turns in await self?.outsideTurns(among: turns, in: orbit) ?? Set(turns) },
            publish: { [weak self] state in await self?.broadcastPhone(state) }
        ))
        phone = desk
        await desk.start()
    }

    private func outsideTurns(among turns: [UUID], in orbit: OrbitID) async -> Set<UUID> {
        guard let company = open[orbit]?.company else { return Set(turns) }
        return await company.outsideTurns(among: turns)
    }

    public func stop() async {
        await phone?.stop()
        phone = nil
        for entry in open.values { await entry.company.stop() }
        open.removeAll()
        await switchboard?.stop()
        for subscriber in subscribers.values {
            subscriber.pumps.values.forEach { $0.cancel() }
            subscriber.sink.finish()
        }
        subscribers.removeAll()
    }

    private func home(of id: OrbitID) -> URL { folder.appendingPathComponent(id.rawValue, isDirectory: true) }

    /// Abre o banco da órbita e sobe a empresa dela.
    private func launch(_ orbit: Orbit) async throws {
        let home = home(of: orbit.id)
        let database = orbit.isOrigin ? origin : try OrbitaDatabase(url: home.appendingPathComponent("orbita.sqlite"))
        let own = orbit.isOrigin ? nil : OrbitSecretStore(base: secrets, orbit: orbit.id)
        let company = make(OrbitSeat(
            orbit: orbit, database: database, whatsapp: await switchboard?.line(),
            secrets: own ?? secrets,
            skillsFolder: orbit.isOrigin ? nil : home.appendingPathComponent("skills", isDirectory: true),
            share: CompanyShare(
                settings: origin.settings, toolTurns: toolTurns, leadsClaudeCode: orbit.isOrigin,
                folderTag: orbit.isOrigin ? nil : String(orbit.id.rawValue.prefix(8))
            )
        ))
        await company.setOrbit(orbit)
        if orbit.isOrigin {
            await company.setFollowers { [weak self] in await self?.claudeCodeMoved() }
        }
        do {
            try await company.start()
        } catch {
            await company.stop()
            throw error
        }
        open[orbit.id] = Open(company: company, database: database, secrets: own)
        for id in subscribers.keys { await attach(orbit.id, to: id) }
    }

    /// A original leu o Claude Code ou os limites do plano: as outras seguem.
    private func claudeCodeMoved() async {
        for (id, entry) in open where id != .origin { await entry.company.followClaudeCode() }
    }

    // MARK: Pedidos

    private var state: OrbitsState { OrbitsState(orbits: orbits, problems: problems, revision: revision) }

    public nonisolated func respond(to request: Data) async -> Data {
        guard let decoded = try? OrbitaJSON.decode(HelperRequest.self, from: request) else {
            return XPCCoding.encode(HelperResponse.failure(message: "Pedido em formato desconhecido."))
        }
        return XPCCoding.encode(await handle(decoded))
    }

    public func handle(_ request: HelperRequest) async -> HelperResponse {
        switch request {
        case .orbits:
            return .orbits(state)
        case .company(let id, let request):
            return .company(await respond(to: request, in: id))
        case .createOrbit(let draft):
            return await change { try await self.create(draft) }
        case .updateOrbit(let id, let draft):
            return await change { try await self.update(id, with: draft) }
        case .deleteOrbit(let id):
            return await change { try await self.delete(id) }
        case .phone(let request):
            guard let phone else { return .failure(message: Self.noPhone) }
            return await phone.handle(request)
        }
    }

    private func change(_ work: () async throws -> HelperResponse) async -> HelperResponse {
        guard !isChanging else { return .failure(message: Self.busy) }
        isChanging = true
        defer { isChanging = false }
        do {
            return try await work()
        } catch {
            Self.log.error("Mudança nas órbitas falhou: \(String(describing: type(of: error)), privacy: .public)")
            return .failure(message: Company.text(of: error))
        }
    }

    private func respond(to request: CompanyRequest, in id: OrbitID) async -> CompanyResponse {
        let target = request.isAboutClaudeCode ? OrbitID.origin : id
        guard let entry = open[target] else { return .failure(message: problems[id] ?? Self.unknownOrbit) }
        let response = await entry.company.handle(request)
        // O que vale para o app inteiro já está gravado: as outras órbitas passam a seguir.
        switch response {
        case .neverRead where request.changesSharedSettings, .privacy where request.changesSharedSettings:
            for (other, entry) in open where other != target { await entry.company.followSharedSettings() }
        default:
            break
        }
        return response
    }

    private func create(_ draft: OrbitDraft) async throws -> HelperResponse {
        guard orbits.count < Orbit.maxCount else {
            return .failure(message: "O Órbita guarda até \(Orbit.maxCount) órbitas. Apague uma para criar outra.")
        }
        if let problem = draft.problem(among: orbits) { return .failure(message: problem.message) }
        let draft = draft.normalized
        let orbit = Orbit(
            id: .new(), name: draft.name, purpose: draft.purpose, color: draft.color, symbol: draft.symbol, createdAt: now()
        )
        do {
            try await launch(orbit)
            try await origin.orbits.upsert(orbit)
        } catch {
            // Nada ficou na lista: a pasta que nasceu pela metade está vazia e sai.
            if let entry = open.removeValue(forKey: orbit.id) {
                await entry.company.stop()
                try? entry.database.close()
            }
            try? FileManager.default.removeItem(at: home(of: orbit.id))
            throw error
        }
        orbits.append(orbit)
        broadcastOrbits()
        return .created(orbit.id, state)
    }

    private func update(_ id: OrbitID, with draft: OrbitDraft) async throws -> HelperResponse {
        guard let index = orbits.firstIndex(where: { $0.id == id }) else { return .failure(message: Self.unknownOrbit) }
        if let problem = draft.problem(among: orbits, editing: id) { return .failure(message: problem.message) }
        let draft = draft.normalized
        var orbit = orbits[index]
        orbit.name = draft.name
        orbit.purpose = draft.purpose
        orbit.color = draft.color
        orbit.symbol = draft.symbol
        try await origin.orbits.upsert(orbit)
        orbits[index] = orbit
        await open[id]?.company.setOrbit(orbit)
        broadcastOrbits()
        return .orbits(state)
    }

    /// A equipe para, as liberações de código terminam, as chaves saem do Keychain e a pasta vai
    /// para o Lixo. A órbita que não abriu também pode sair: dela só há a pasta.
    private func delete(_ id: OrbitID) async throws -> HelperResponse {
        guard id != .origin else {
            return .failure(message: "A órbita original guarda o que vale para o app inteiro e não pode ser apagada.")
        }
        guard orbits.contains(where: { $0.id == id }) else { return .failure(message: Self.unknownOrbit) }
        try await origin.orbits.delete(id)
        orbits.removeAll { $0.id == id }
        problems[id] = nil
        if let entry = open.removeValue(forKey: id) {
            entry.secrets?.retire()
            await entry.company.leave()
            try? entry.database.close()
        }
        let home = home(of: id)
        if FileManager.default.fileExists(atPath: home.path) {
            do {
                try trash(home)
            } catch {
                // A órbita já saiu da lista; a pasta que ficou não é lida por ninguém.
                Self.log.error("A pasta da órbita não foi para o Lixo: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
        broadcastOrbits()
        return .orbits(state)
    }

    // MARK: Avisos

    public func pushes() async -> AsyncStream<Data> {
        XPCCoding.stream(await updates())
    }

    /// Os avisos de todas as órbitas numa sequência só, cada um com a dela. Só volta com todas inscritas.
    public func updates() async -> AsyncStream<HelperUpdate> {
        let id = UUID()
        let (stream, sink) = AsyncStream.makeStream(of: HelperUpdate.self, bufferingPolicy: .bufferingNewest(300))
        subscribers[id] = Subscriber(sink: sink)
        sink.onTermination = { [weak self] _ in Task { await self?.drop(id) } }
        for orbit in open.keys { await attach(orbit, to: id) }
        return stream
    }

    private func attach(_ orbit: OrbitID, to id: UUID) async {
        guard let company = open[orbit]?.company, subscribers[id]?.pumps[orbit] == nil else { return }
        let updates = await company.updates()
        // A vez foi solta no `await`: quem assinava pode ter saído, ou a órbita já pode estar ligada.
        guard let sink = subscribers[id]?.sink, subscribers[id]?.pumps[orbit] == nil else { return }
        subscribers[id]?.pumps[orbit] = Task {
            for await update in updates { sink.yield(.company(orbit, update)) }
        }
    }

    private func drop(_ id: UUID) {
        subscribers.removeValue(forKey: id)?.pumps.values.forEach { $0.cancel() }
    }

    private func broadcastPhone(_ state: PhoneState) {
        for subscriber in subscribers.values { subscriber.sink.yield(.phone(state)) }
    }

    private func broadcastOrbits() {
        revision += 1
        for id in subscribers.keys {
            for gone in (subscribers[id]?.pumps.keys).map(Array.init) ?? [] where open[gone] == nil {
                subscribers[id]?.pumps.removeValue(forKey: gone)?.cancel()
            }
            subscribers[id]?.sink.yield(.orbits(state))
        }
    }
}

extension CompanyRequest {
    /// O Claude Code e os limites do plano são do Mac, não da órbita: a original responde por todas.
    var isAboutClaudeCode: Bool {
        switch self {
        case .claudeCodeStatus, .refreshClaudeCode, .confirmClaudeCodeAuth, .claudeCodeLogin, .setClaudeCodeReserve,
             .planUsageStatus, .planUsageConnect, .planUsageDisconnect, .planUsageRefresh, .setPlanUsagePreferences: true
        default: false
        }
    }

    var changesSharedSettings: Bool {
        switch self {
        case .setNeverRead, .setPrivacy: true
        default: false
        }
    }
}
