import Foundation
import OrbitaCore
import OrbitaProviders
import OrbitaStore

/// O modelo do notebook do Kaggle (`docs/ARCHITECTURE.md`, "Kaggle"): o seletor, o endereço e o token.
/// A escolha é do Mac inteiro, como o Claude Code: quem cuida dela é a órbita original, e as outras
/// seguem. O token entra por aqui uma vez, vai para o Keychain e não volta.
extension Company {
    static let kaggleUnavailable = "O Kaggle não está disponível nesta cópia do Órbita."
    static let kaggleNotReady = "Falta o endereço do túnel ou o token: preencha em Ajustes, no cartão Kaggle."

    /// O aviso na conversa quando o Kaggle largou um turno no meio.
    static func kaggleNotice(_ reason: String) -> String {
        "O Kaggle não terminou este turno: \(reason). Quem respondeu foi o Claude."
    }

    /// O prazo de uma chamada: o modelo do notebook é mais lento.
    static func timeout(_ limit: TimeInterval, with engine: ModelEngine) -> TimeInterval {
        engine.isKaggle ? limit * KaggleTimeouts.factor : limit
    }

    /// Ao subir: o endereço, o modelo e a escolha vêm de `settings`, e o token, do Keychain.
    func startKaggle() async {
        guard leadsClaudeCode, let kaggle else { return }
        let saved = await KaggleSettings.load(from: database.settings)
        kaggle.configure(address: saved.address, model: saved.model, isSelected: saved.isSelected)
        kaggle.setOnChange { [weak self] in await self?.kaggleChanged() }
        guard kaggle.status.isSelected else { return }
        Task { await kaggle.check() }
    }

    func respondToKaggle(_ request: CompanyRequest) async throws -> CompanyResponse {
        guard let kaggle else { return .failure(message: Self.kaggleUnavailable) }
        switch request {
        case .kaggleStatus:
            return .kaggle(kaggle.status)
        case .setKaggle(let draft):
            if let problem = draft.problem(hasToken: kaggle.status.hasToken) {
                return .failure(message: problem.localizedDescription)
            }
            let address = KaggleStatus.normalizedAddress(draft.address) ?? ""
            let model = draft.model.trimmingCharacters(in: .whitespacesAndNewlines)
            let token = draft.token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !token.isEmpty { try kaggle.setToken(token) }
            let isSelected = kaggle.status.isSelected
            try await KaggleSettings(address: address, model: model, isSelected: isSelected).save(to: sharedSettings)
            kaggle.configure(address: address, model: model, isSelected: isSelected)
            await kaggle.check()
        case .selectEngine(let usesKaggle):
            guard !usesKaggle || kaggle.status.isConfigured else { return .failure(message: Self.kaggleNotReady) }
            try await sharedSettings.set(usesKaggle ? "1" : "0", for: KaggleSettings.selectedKey)
            kaggle.select(usesKaggle)
            if usesKaggle { await kaggle.check() }
        case .checkKaggle:
            await kaggle.check()
        case .removeKaggle:
            // Esquecer tira tudo: a escolha volta para o Claude, e o token sai do Keychain.
            try kaggle.setToken(nil)
            try await KaggleSettings().save(to: sharedSettings)
            kaggle.configure(address: "", model: KaggleStatus.defaultModel, isSelected: false)
        default:
            return .failure(message: Self.kaggleUnavailable)
        }
        await kaggleChanged()
        return .kaggle(kaggle.status)
    }

    /// O estado do notebook mudou: as telas mostram, as outras órbitas seguem, e quem esperava a volta
    /// do plano roda, se o Kaggle passou a servir.
    private func kaggleChanged() async {
        await followKaggle()
        await tellFollowers?()
    }

    func followKaggle() async {
        guard let kaggle else { return }
        broadcast(.kaggle(kaggle.status))
        await resumeOnReserve()
    }
}

/// O que fica em `settings` do Kaggle. O token não: ele está no Keychain.
struct KaggleSettings: Sendable, Hashable {
    static let addressKey = "kaggle.address"
    static let modelKey = "kaggle.model"
    static let selectedKey = "kaggle.selected"

    var address = ""
    var model = KaggleStatus.defaultModel
    var isSelected = false

    static func load(from store: SettingsStore) async -> KaggleSettings {
        func value(_ key: String) async -> String { ((try? await store.value(for: key)) ?? nil) ?? "" }
        let model = await value(modelKey)
        return KaggleSettings(
            address: KaggleStatus.normalizedAddress(await value(addressKey)) ?? "",
            model: KaggleStatus.isValidModel(model) ? model : KaggleStatus.defaultModel, isSelected: await value(selectedKey) == "1"
        )
    }

    func save(to store: SettingsStore) async throws {
        try await store.set(address, for: Self.addressKey)
        try await store.set(model, for: Self.modelKey)
        try await store.set(isSelected ? "1" : "0", for: Self.selectedKey)
    }
}
