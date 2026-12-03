import Foundation

/// Catálogo fechado de interfaces que um agente pode devolver.
/// Um caso novo exige mudar `CONTRACTS.md`, o renderizador e os testes.
public indirect enum WidgetSpec: Sendable, Hashable {
    case metric(title: String, value: Double, unit: String, limit: Double?)
    case line(title: String, points: [DataPoint])
    case list(title: String, items: [ListItem])
    case task(TaskItem.ID)
    case stack([WidgetSpec])
}

extension WidgetSpec: Codable {
    private enum CodingKeys: String, CodingKey { case type, title, value, unit, limit, points, items, task, children }
    private enum Kind: String, Codable { case metric, line, list, task, stack }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .type) {
        case .metric:
            self = .metric(
                title: try container.decode(String.self, forKey: .title),
                value: try container.decode(Double.self, forKey: .value),
                unit: try container.decode(String.self, forKey: .unit),
                limit: try container.decodeIfPresent(Double.self, forKey: .limit)
            )
        case .line:
            self = .line(
                title: try container.decode(String.self, forKey: .title),
                points: try container.decode([DataPoint].self, forKey: .points)
            )
        case .list:
            self = .list(
                title: try container.decode(String.self, forKey: .title),
                items: try container.decode([ListItem].self, forKey: .items)
            )
        case .task:
            self = .task(try container.decode(UUID.self, forKey: .task))
        case .stack:
            self = .stack(try container.decode([WidgetSpec].self, forKey: .children))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .metric(let title, let value, let unit, let limit):
            try container.encode(Kind.metric, forKey: .type)
            try container.encode(title, forKey: .title)
            try container.encode(value, forKey: .value)
            try container.encode(unit, forKey: .unit)
            // A chave sai sempre, com `null` quando não há limite: é a forma do contrato.
            try container.encode(limit, forKey: .limit)
        case .line(let title, let points):
            try container.encode(Kind.line, forKey: .type)
            try container.encode(title, forKey: .title)
            try container.encode(points, forKey: .points)
        case .list(let title, let items):
            try container.encode(Kind.list, forKey: .type)
            try container.encode(title, forKey: .title)
            try container.encode(items, forKey: .items)
        case .task(let id):
            try container.encode(Kind.task, forKey: .type)
            try container.encode(id, forKey: .task)
        case .stack(let children):
            try container.encode(Kind.stack, forKey: .type)
            try container.encode(children, forKey: .children)
        }
    }
}

public struct DataPoint: Codable, Sendable, Hashable {
    public let at: Date
    public let value: Double

    public init(at: Date, value: Double) {
        self.at = at
        self.value = value
    }
}

public struct ListItem: Codable, Sendable, Hashable {
    public let title: String
    public let detail: String?
    public let tag: String?

    public init(title: String, detail: String? = nil, tag: String? = nil) {
        self.title = title
        self.detail = detail
        self.tag = tag
    }
}
