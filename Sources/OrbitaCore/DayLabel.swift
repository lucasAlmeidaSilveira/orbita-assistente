import Foundation

/// Datas ditas como na conversa: "hoje", "amanhã", "sexta", "12/12".
public enum DayLabel {
    /// - Parameter withTime: acrescenta a hora quando ela não é meia-noite ("amanhã 18:00").
    public static func text(for date: Date, relativeTo now: Date, calendar: Calendar = .current, withTime: Bool = false) -> String {
        let day = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)
        let distance = calendar.dateComponents([.day], from: today, to: day).day ?? 0
        var label: String
        switch distance {
        case 0: label = "hoje"
        case 1: label = "amanhã"
        case -1: label = "ontem"
        case 2...6:
            label = weekdays[(calendar.component(.weekday, from: date) + 6) % 7]
        default:
            let parts = calendar.dateComponents([.day, .month, .year], from: date)
            label = String(format: "%02d/%02d", parts.day ?? 0, parts.month ?? 0)
            if parts.year != calendar.component(.year, from: now) { label += "/\(parts.year ?? 0)" }
        }
        if withTime {
            let time = calendar.dateComponents([.hour, .minute], from: date)
            if (time.hour ?? 0) != 0 || (time.minute ?? 0) != 0 {
                label += String(format: " %02d:%02d", time.hour ?? 0, time.minute ?? 0)
            }
        }
        return label
    }

    /// "09:12"
    public static func time(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    private static let weekdays = ["domingo", "segunda", "terça", "quarta", "quinta", "sexta", "sábado"]
}

extension String {
    /// Para comparar nomes: sem acento, sem maiúsculas, sem espaço nas pontas.
    public var foldedForMatching: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .lowercased()
    }
}
