import Foundation
import OrbitaCore

// Formato da resposta do uso (fase 7). Veio do Orbita antigo (`../orbita`, commit 88f558e,
// licença MIT em `LICENSES/orbita-MIT.txt`): `UsageResponse`, `ISO8601Timestamp` e `LossyArray`.

/// A resposta do endereço de uso. Ele não é documentado: todo campo é opcional e o que não for
/// conhecido é ignorado. Uma mudança do lado de lá estraga uma linha, não a leitura toda.
struct PlanUsageResponse: Decodable {
    struct Limit: Decodable {
        struct Scope: Decodable {
            struct Model: Decodable {
                let displayName: String?
            }
            let model: Model?
        }

        let kind: String
        let percent: Double?
        let resetsAt: String?
        let scope: Scope?
    }

    /// A forma antiga: uma chave fixa por janela.
    struct Window: Decodable {
        let utilization: Double?
        let resetsAt: String?
    }

    let limits: LossyArray<Limit>?
    let fiveHour: Window?
    let sevenDay: Window?
    let sevenDayOpus: Window?
    let sevenDaySonnet: Window?

    static func decode(_ data: Data) throws -> PlanUsageResponse {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(PlanUsageResponse.self, from: data)
    }
}

extension PlanUsage {
    init(response: PlanUsageResponse, plan: String?, fetchedAt: Date) {
        var limits = (response.limits?.elements ?? []).map(PlanLimit.init(wire:))
        if limits.isEmpty {
            limits = Self.legacyLimits(from: response)
        }
        self.init(limits: Self.normalized(limits), plan: plan, fetchedAt: fetchedAt)
    }

    private static func legacyLimits(from response: PlanUsageResponse) -> [PlanLimit] {
        let windows: [(PlanLimit.Kind, PlanUsageResponse.Window?)] = [
            (.session, response.fiveHour),
            (.weekly, response.sevenDay),
            (.weeklyModel("Opus"), response.sevenDayOpus),
            (.weeklyModel("Sonnet"), response.sevenDaySonnet),
        ]
        return windows.compactMap { kind, window in
            guard let window, let utilization = window.utilization else { return nil }
            return PlanLimit(id: kind.stableID, kind: kind, usedPercent: utilization, resetsAt: window.resetsAt.flatMap(ISO8601Timestamp.parse))
        }
    }

    /// Ordem fixa (sessão, semana, semana por modelo, desconhecidos) e ids únicos.
    private static func normalized(_ limits: [PlanLimit]) -> [PlanLimit] {
        var seen: [String: Int] = [:]
        let unique = limits.map { limit -> PlanLimit in
            let count = seen[limit.id, default: 0]
            seen[limit.id] = count + 1
            guard count > 0 else { return limit }
            return PlanLimit(id: "\(limit.id)#\(count)", kind: limit.kind, usedPercent: limit.usedPercent, resetsAt: limit.resetsAt)
        }
        return unique.enumerated()
            .sorted { ($0.element.kind.rank, $0.offset) < ($1.element.kind.rank, $1.offset) }
            .map(\.element)
    }
}

private extension PlanLimit {
    init(wire: PlanUsageResponse.Limit) {
        let kind: Kind
        switch (wire.kind, wire.scope?.model?.displayName) {
        case ("session", _): kind = .session
        case ("weekly_all", _): kind = .weekly
        case ("weekly_scoped", let model?) where !model.isEmpty: kind = .weeklyModel(model)
        default: kind = .other(wire.kind)
        }
        self.init(id: kind.stableID, kind: kind, usedPercent: wire.percent ?? 0, resetsAt: wire.resetsAt.flatMap(ISO8601Timestamp.parse))
    }
}

private extension PlanLimit.Kind {
    var stableID: String {
        switch self {
        case .session: "session"
        case .weekly: "weekly"
        case .weeklyModel(let model): "weekly:\(model.lowercased())"
        case .other(let name): "other:\(name)"
        }
    }

    var rank: Int {
        switch self {
        case .session: 0
        case .weekly: 1
        case .weeklyModel: 2
        case .other: 3
        }
    }
}

/// As datas que a API manda, como `2026-12-01T23:00:00.489797+00:00`.
enum ISO8601Timestamp {
    static func parse(_ string: String) -> Date? {
        if let date = try? Date(string, strategy: fractional) { return date }
        if let date = try? Date(string, strategy: plain) { return date }
        // Fração de segundo com precisão inesperada: tira e tenta de novo.
        let stripped = string.replacing(/\.\d+/, with: "")
        return try? Date(stripped, strategy: plain)
    }

    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let plain = Date.ISO8601FormatStyle()
}

/// Uma lista que pula o elemento que não decodifica, para um item estranho não levar o resto junto.
struct LossyArray<Element: Decodable>: Decodable {
    let elements: [Element]

    init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var elements: [Element] = []
        while !container.isAtEnd {
            if let element = try? container.decode(Element.self) {
                elements.append(element)
            } else {
                // Consome o elemento estragado para o contêiner andar.
                _ = try container.decode(Skipped.self)
            }
        }
        self.elements = elements
    }

    private struct Skipped: Decodable {
        init(from decoder: any Decoder) throws {}
    }
}
