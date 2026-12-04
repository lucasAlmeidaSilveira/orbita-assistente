import Foundation

// Limites do plano do Claude Code (fase 7). A matemática dos limites veio do Orbita antigo
// (`../orbita`, commit 88f558e, licença MIT em `LICENSES/orbita-MIT.txt`): `UsageLimit`,
// `UsageSnapshot` e `UsageError`, com o prefixo `Plan` para não confundir com o consumo de
// tokens dos agentes (`UsageReport`, `UsageTotals`).

/// Um limite do plano: a sessão de 5 horas, a semana de todos os modelos ou a semana de um modelo.
public struct PlanLimit: Identifiable, Hashable, Codable, Sendable {
    public enum Kind: Hashable, Codable, Sendable {
        /// A janela móvel de 5 horas.
        case session
        /// A cota da semana, de todos os modelos.
        case weekly
        /// A cota da semana de um modelo só ("Fable").
        case weeklyModel(String)
        /// Um limite que esta versão ainda não conhece; aparece com o nome cru.
        case other(String)

        /// Duração da janela, quando conhecida.
        public var window: TimeInterval? {
            switch self {
            case .session: 5 * 3600
            case .weekly, .weeklyModel: 7 * 86_400
            case .other: nil
            }
        }

        /// O nome da métrica no barramento (CONTRACTS, seção 3): `plan.session`, `plan.weekly`,
        /// `plan.weekly.fable` e `plan.<tipo>` para um tipo desconhecido.
        public var metricName: String {
            switch self {
            case .session: "plan.session"
            case .weekly: "plan.weekly"
            case .weeklyModel(let model): "plan.weekly.\(Self.slug(model))"
            case .other(let name): "plan.\(Self.slug(name))"
            }
        }

        /// Minúsculas, sem acento; o que não for letra, número ou `_` vira `-`.
        static func slug(_ text: String) -> String {
            let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
            var result = ""
            for scalar in folded.unicodeScalars {
                let isAllowed = ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) || scalar == "_"
                if isAllowed {
                    result.unicodeScalars.append(scalar)
                } else if !result.isEmpty, !result.hasSuffix("-") {
                    result += "-"
                }
            }
            while result.hasSuffix("-") { result.removeLast() }
            return result.isEmpty ? "outro" : result
        }
    }

    public enum Severity: Int, Comparable, Codable, Sendable {
        case normal, elevated, critical

        public static let elevatedThreshold = 70.0
        public static let criticalThreshold = 90.0

        public init(usedPercent: Double) {
            switch usedPercent {
            case Self.criticalThreshold...: self = .critical
            case Self.elevatedThreshold...: self = .elevated
            default: self = .normal
            }
        }

        public static func < (lhs: Severity, rhs: Severity) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    public let id: String
    public let kind: Kind
    /// Quanto do limite já foi usado, entre 0 e 100.
    public let usedPercent: Double
    /// Quando a janela reinicia; `nil` sem janela aberta.
    public let resetsAt: Date?

    public init(id: String, kind: Kind, usedPercent: Double, resetsAt: Date?) {
        self.id = id
        self.kind = kind
        self.usedPercent = min(max(usedPercent, 0), 100)
        self.resetsAt = resetsAt
    }

    private enum CodingKeys: String, CodingKey { case id, kind, usedPercent, resetsAt }

    /// Decodificar passa pelo `init`, com o mesmo limite de 0 a 100.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(String.self, forKey: .id),
            kind: try container.decode(Kind.self, forKey: .kind),
            usedPercent: try container.decode(Double.self, forKey: .usedPercent),
            resetsAt: try container.decodeIfPresent(Date.self, forKey: .resetsAt)
        )
    }

    public var severity: Severity { Severity(usedPercent: usedPercent) }

    /// `usedPercent` de 0 a 1.
    public var fraction: Double { usedPercent / 100 }

    /// Segundos até reiniciar, nunca negativo.
    public func timeRemaining(at now: Date) -> TimeInterval? {
        resetsAt.map { max($0.timeIntervalSince(now), 0) }
    }

    /// Quanto da janela já passou, de 0 a 1. Uso abaixo disso está num ritmo que cabe na janela.
    public func elapsedFraction(at now: Date) -> Double? {
        guard let window = kind.window, let remaining = timeRemaining(at: now) else { return nil }
        return min(max(1 - remaining / window, 0), 1)
    }

    /// O limite como está em `now`: passada a hora de reiniciar, a janela acabou, e a leitura
    /// velha aparece vazia em vez de mostrar um uso que não conta mais.
    public func resolved(at now: Date) -> PlanLimit {
        guard let resetsAt, resetsAt <= now else { return self }
        return PlanLimit(id: id, kind: kind, usedPercent: 0, resetsAt: nil)
    }
}

/// Todos os limites da conta numa leitura.
public struct PlanUsage: Hashable, Codable, Sendable {
    public let limits: [PlanLimit]
    /// O plano, como o login salvo diz ("max", "pro").
    public let plan: String?
    public let fetchedAt: Date

    public init(limits: [PlanLimit], plan: String?, fetchedAt: Date) {
        self.limits = limits
        self.plan = plan
        self.fetchedAt = fetchedAt
    }

    public func limit(_ kind: PlanLimit.Kind) -> PlanLimit? {
        limits.first { $0.kind == kind }
    }

    /// O limite mais perto de acabar.
    public var highest: PlanLimit? {
        limits.max { $0.usedPercent < $1.usedPercent }
    }

    /// A leitura com cada limite resolvido em `now` (ver `PlanLimit.resolved(at:)`).
    public func resolved(at now: Date) -> PlanUsage {
        PlanUsage(limits: limits.map { $0.resolved(at: now) }, plan: plan, fetchedAt: fetchedAt)
    }

    /// A primeira vez que um limite reinicia depois de `now`: a hora em que o ícone precisa se
    /// refazer sem uma leitura nova.
    public func nextReset(after now: Date) -> Date? {
        limits.compactMap(\.resetsAt).filter { $0 > now }.min()
    }
}

/// Tudo o que pode dar errado ao ler o uso. Cada caso tem um texto e um caminho de volta.
public enum PlanUsageError: Error, Hashable, Codable, Sendable {
    /// O Claude Code nunca entrou neste Mac (ou entrou com chave de API).
    case credentialsNotFound
    /// O login salvo existe, mas não deu para ler ou entender.
    case credentialsUnreadable
    /// O token salvo venceu; o Claude Code renova no próximo uso.
    case sessionExpired
    /// A conta entrou, mas não pode consultar o uso.
    case unauthorized
    case rateLimited(retryAfter: TimeInterval?)
    case network
    case server(status: Int)
    /// A resposta veio num formato que esta versão não entende.
    case invalidResponse

    /// O que aconteceu, numa linha.
    public var title: String {
        switch self {
        case .credentialsNotFound: "Login do Claude Code não encontrado"
        case .credentialsUnreadable: "Não foi possível ler o login do Claude Code"
        case .sessionExpired: "Sessão do Claude Code expirada"
        case .unauthorized: "Esta conta não pode consultar o uso"
        case .rateLimited: "Muitas consultas"
        case .network: "Sem conexão com a Anthropic"
        case .server, .invalidResponse: "Resposta inesperada da Anthropic"
        }
    }

    /// O que fazer.
    public var message: String {
        switch self {
        case .credentialsNotFound: "Rode claude no terminal e entre com a sua assinatura. Depois tente de novo."
        case .credentialsUnreadable: "Desbloqueie as Chaves do Mac ou entre de novo no Claude Code. Depois tente de novo."
        case .sessionExpired: "Abra o Claude Code uma vez para renovar o login. O Órbita percebe sozinho."
        case .unauthorized: "Os limites de uso só existem para logins com assinatura do Claude."
        case .rateLimited: "O Órbita vai diminuir o ritmo e tentar de novo sozinho."
        case .network: "Verifique sua internet. O Órbita continua tentando em segundo plano."
        case .server, .invalidResponse: "O serviço pode estar fora do ar ou ter mudado. O Órbita continua tentando."
        }
    }
}

/// O limite que o anel da barra segue.
public enum PlanRingMetric: String, Codable, Sendable, CaseIterable {
    case session, weekly, highest
}

/// Preferências da fonte Claude Code. Gravadas em `settings` (`planUsage.preferences`) com esta forma.
public struct PlanUsagePreferences: Hashable, Codable, Sendable {
    /// Intervalos que a tela oferece, em segundos.
    public static let refreshChoices = [60, 120, 300, 900]
    public static let standard = PlanUsagePreferences()

    /// Entre as leituras agendadas; um de `refreshChoices`.
    public var refreshSeconds: Int
    public var ringMetric: PlanRingMetric
    /// A porcentagem ao lado do anel na barra.
    public var showsPercent: Bool

    public init(refreshSeconds: Int = 120, ringMetric: PlanRingMetric = .session, showsPercent: Bool = true) {
        self.refreshSeconds = refreshSeconds
        self.ringMetric = ringMetric
        self.showsPercent = showsPercent
    }

    /// Intervalo fora da lista volta ao padrão.
    public func normalized() -> PlanUsagePreferences {
        var copy = self
        if !Self.refreshChoices.contains(refreshSeconds) { copy.refreshSeconds = Self.standard.refreshSeconds }
        return copy
    }
}

/// A espera até a próxima leitura (a mesma regra do Orbita antigo): o intervalo escolhido sem
/// falha e depois da primeira; a partir da segunda falha seguida, o dobro a cada uma (com 2 min:
/// 2, 4, 8 e 15 min), até 15 minutos (ou o intervalo, se maior), e nunca antes do que o
/// `Retry-After` de um 429 pediu.
public enum PlanUsageBackoff {
    public static let maximum: TimeInterval = 15 * 60

    public static func delay(base: TimeInterval, failures: Int, retryAfter: TimeInterval?) -> TimeInterval {
        guard failures > 0 else { return base }
        let backoff = base * pow(2, Double(min(failures - 1, 4)))
        let capped = min(backoff, max(maximum, base))
        return max(capped, retryAfter ?? 0)
    }
}

/// Quanto cada parte de uma leitura pode demorar. "Atualizar agora" lê dentro do próprio pedido ao
/// Helper, então o app espera a resposta por mais que a soma.
public enum PlanUsageTimeouts {
    /// O `security` entrega o login na hora. Passar disso é ele preso, num pedido do macOS sem
    /// resposta, por exemplo: a leitura falha em vez de ficar presa.
    public static let credentials: TimeInterval = 30
    /// O pedido do uso, da conexão ao fim da resposta.
    public static let request: TimeInterval = 20
    /// A leitura mais lenta que ainda dá resultado.
    public static var read: TimeInterval { credentials + request }
}

/// O estado da fonte Claude Code, como o Helper manda ao app.
public struct PlanUsageState: Hashable, Codable, Sendable {
    public var isConnected: Bool
    public var preferences: PlanUsagePreferences
    /// A última leitura boa. Some ao desconectar.
    public var usage: PlanUsage?
    /// O erro da última tentativa; `nil` quando ela deu certo ou ainda não houve tentativa.
    public var error: PlanUsageError?
    public var isRefreshing: Bool
    /// Quando sai a próxima leitura agendada; `nil` desconectado.
    public var nextReadAt: Date?

    public init(
        isConnected: Bool = false, preferences: PlanUsagePreferences = .standard, usage: PlanUsage? = nil,
        error: PlanUsageError? = nil, isRefreshing: Bool = false, nextReadAt: Date? = nil
    ) {
        self.isConnected = isConnected
        self.preferences = preferences
        self.usage = usage
        self.error = error
        self.isRefreshing = isRefreshing
        self.nextReadAt = nextReadAt
    }

    public static let disconnected = PlanUsageState()

    /// O limite que o anel segue em `now`: o escolhido, ou o mais alto se a leitura não o tem.
    /// `nil` desconectado ou sem leitura.
    public func ringLimit(at now: Date) -> PlanLimit? {
        guard isConnected, let usage = usage?.resolved(at: now) else { return nil }
        let preferred: PlanLimit? = switch preferences.ringMetric {
        case .session: usage.limit(.session)
        case .weekly: usage.limit(.weekly)
        case .highest: usage.highest
        }
        return preferred ?? usage.highest
    }
}
