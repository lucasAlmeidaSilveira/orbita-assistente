import CoreFoundation
import Foundation
import OrbitaCore

/// Lê as preferências dos limites que o Orbita antigo deixou no domínio dele. Só lê: nada é
/// gravado nem apagado lá, e o app antigo segue funcionando até você aposentá-lo.
public enum LegacyOrbitaPreferences {
    /// `nil` quando o domínio não tem nenhuma das chaves (o app antigo nunca rodou nesta conta).
    /// Lê só o domínio do usuário, sem cair no global (`NSGlobalDomain`), como faria um
    /// `UserDefaults(suiteName:)`.
    public static func read(domain: String = LegacyPlanSettings.domain) -> LegacyPlanSettings? {
        var values: [String: Any] = [:]
        for key in LegacyPlanSettings.Key.all {
            if let value = CFPreferencesCopyValue(key as CFString, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) {
                values[key] = value
            }
        }
        guard !values.isEmpty else { return nil }
        typealias Key = LegacyPlanSettings.Key
        return LegacyPlanSettings(
            isConnected: boolean(values[Key.isConnected]),
            refreshIntervalSeconds: integer(values[Key.refreshInterval]),
            menuBarMetric: values[Key.menuBarMetric] as? String,
            showsPercentInMenuBar: boolean(values[Key.showsPercent])
        )
    }

    /// Só um booleano de verdade: o número 1 gravado por outro caminho não conta.
    private static func boolean(_ value: Any?) -> Bool? {
        guard let value, CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID() else { return nil }
        return value as? Bool
    }

    /// Só um número inteiro: um booleano não vira 0 ou 1.
    private static func integer(_ value: Any?) -> Int? {
        guard let value, CFGetTypeID(value as CFTypeRef) == CFNumberGetTypeID() else { return nil }
        return (value as? NSNumber).flatMap { Double($0.intValue) == $0.doubleValue ? $0.intValue : nil }
    }
}
