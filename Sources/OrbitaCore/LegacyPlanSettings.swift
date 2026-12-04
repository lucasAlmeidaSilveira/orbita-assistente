import Foundation

/// As preferências dos limites que o Orbita antigo gravou no domínio dele
/// (`io.github.lucasalmeidasilveira.orbita`), como estavam lá: cada valor é `nil` sem a chave ou
/// com um tipo que não é o esperado. O Helper as lê uma vez, na primeira subida desta versão
/// (fase 7, decisão 7).
public struct LegacyPlanSettings: Hashable, Sendable {
    public static let domain = "io.github.lucasalmeidasilveira.orbita"

    /// As chaves que o app antigo usava.
    public enum Key {
        public static let isConnected = "isConnected"
        public static let refreshInterval = "refreshIntervalSeconds"
        public static let menuBarMetric = "menuBarMetric"
        public static let showsPercent = "showsPercentInMenuBar"
        public static let all = [isConnected, refreshInterval, menuBarMetric, showsPercent]
    }

    public var isConnected: Bool?
    public var refreshIntervalSeconds: Int?
    public var menuBarMetric: String?
    public var showsPercentInMenuBar: Bool?

    public init(isConnected: Bool? = nil, refreshIntervalSeconds: Int? = nil, menuBarMetric: String? = nil, showsPercentInMenuBar: Bool? = nil) {
        self.isConnected = isConnected
        self.refreshIntervalSeconds = refreshIntervalSeconds
        self.menuBarMetric = menuBarMetric
        self.showsPercentInMenuBar = showsPercentInMenuBar
    }

    /// Conectado lá, conectado aqui.
    public var connectsHere: Bool { isConnected ?? false }

    /// As preferências que valem aqui. O valor que este app não reconhece volta ao padrão, como o
    /// app antigo também fazia: 2 minutos, sessão e com porcentagem.
    public var preferences: PlanUsagePreferences {
        let standard = PlanUsagePreferences.standard
        return PlanUsagePreferences(
            refreshSeconds: refreshIntervalSeconds ?? standard.refreshSeconds,
            ringMetric: menuBarMetric.flatMap(PlanRingMetric.init(rawValue:)) ?? standard.ringMetric,
            showsPercent: showsPercentInMenuBar ?? standard.showsPercent
        ).normalized()
    }
}
