import Foundation

/// Cron de 5 campos (minuto hora dia-do-mês mês dia-da-semana), avaliado no fuso do calendário informado.
/// Aceita `*`, listas (`1,15`), intervalos (`1-5`) e passos (`*/10`, `0-30/5`). Domingo é 0 ou 7.
public struct CronExpression: Sendable, Hashable {
    public let source: String
    let minutes: Set<Int>
    let hours: Set<Int>
    let days: Set<Int>
    let months: Set<Int>
    let weekdays: Set<Int>
    let dayIsRestricted: Bool
    let weekdayIsRestricted: Bool

    public init?(_ text: String) {
        let fields = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard fields.count == 5,
              let minutes = Self.parse(fields[0], range: 0...59),
              let hours = Self.parse(fields[1], range: 0...23),
              let days = Self.parse(fields[2], range: 1...31),
              let months = Self.parse(fields[3], range: 1...12),
              let weekdays = Self.parse(fields[4], range: 0...7)
        else { return nil }
        self.source = fields.joined(separator: " ")
        self.minutes = minutes
        self.hours = hours
        self.days = days
        self.months = months
        self.weekdays = Set(weekdays.map { $0 == 7 ? 0 : $0 })
        self.dayIsRestricted = !fields[2].hasPrefix("*")
        self.weekdayIsRestricted = !fields[4].hasPrefix("*")
    }

    public static func isValid(_ text: String) -> Bool { CronExpression(text) != nil }

    public func matches(_ date: Date, calendar: Calendar = .current) -> Bool {
        let parts = calendar.dateComponents([.month, .day, .hour, .minute, .weekday], from: date)
        guard let month = parts.month, let hour = parts.hour, let minute = parts.minute else { return false }
        return months.contains(month) && matchesDay(parts) && hours.contains(hour) && minutes.contains(minute)
    }

    /// Próximo disparo estritamente depois de `date`. `nil` se não houver em cinco anos (ex.: 30 de fevereiro).
    public func next(after date: Date, calendar: Calendar = .current) -> Date? {
        guard let startOfMinute = calendar.dateInterval(of: .minute, for: date)?.start,
              var candidate = calendar.date(byAdding: .minute, value: 1, to: startOfMinute),
              let limit = calendar.date(byAdding: .year, value: 5, to: date)
        else { return nil }

        while candidate <= limit {
            let parts = calendar.dateComponents([.month, .day, .hour, .minute, .weekday], from: candidate)
            guard let month = parts.month, let hour = parts.hour, let minute = parts.minute else { return nil }

            let unit: Calendar.Component
            if !months.contains(month) {
                unit = .month
            } else if !matchesDay(parts) {
                unit = .day
            } else if !hours.contains(hour) {
                unit = .hour
            } else if !minutes.contains(minute) {
                unit = .minute
            } else {
                return candidate
            }
            // Pula para o início da próxima unidade que não bateu.
            guard let interval = calendar.dateInterval(of: unit, for: candidate), interval.end > candidate else {
                return nil
            }
            candidate = interval.end
        }
        return nil
    }

    /// Regra do cron: com dia-do-mês e dia-da-semana restritos, basta um dos dois bater.
    private func matchesDay(_ parts: DateComponents) -> Bool {
        guard let day = parts.day, let weekday = parts.weekday else { return false }
        let dayMatches = days.contains(day)
        let weekdayMatches = weekdays.contains(weekday - 1)
        if dayIsRestricted && weekdayIsRestricted { return dayMatches || weekdayMatches }
        return dayMatches && weekdayMatches
    }

    private static func parse(_ field: String, range: ClosedRange<Int>) -> Set<Int>? {
        var values = Set<Int>()
        for part in field.split(separator: ",", omittingEmptySubsequences: false) {
            let pieces = part.split(separator: "/", omittingEmptySubsequences: false)
            guard pieces.count <= 2, let base = pieces.first, !base.isEmpty else { return nil }

            var step = 1
            if pieces.count == 2 {
                guard let parsed = Int(pieces[1]), parsed > 0 else { return nil }
                step = parsed
            }

            let bounds: ClosedRange<Int>
            if base == "*" {
                bounds = range
            } else if let dash = base.firstIndex(of: "-") {
                guard let low = Int(base[..<dash]), let high = Int(base[base.index(after: dash)...]),
                      low <= high, range.contains(low), range.contains(high)
                else { return nil }
                bounds = low...high
            } else {
                guard let single = Int(base), range.contains(single) else { return nil }
                // "5/15" significa de 5 até o fim, de 15 em 15.
                bounds = pieces.count == 2 ? single...range.upperBound : single...single
            }
            values.formUnion(stride(from: bounds.lowerBound, through: bounds.upperBound, by: step))
        }
        return values.isEmpty ? nil : values
    }
}
