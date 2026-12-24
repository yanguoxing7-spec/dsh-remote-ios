import Foundation

// MARK: - Loose JSON value (DSH events are open-ended)
enum JSONValue: Codable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else if let v = try? c.decode([String: JSONValue].self) { self = .object(v) }
        else { self = .null }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }
    var obj: [String: JSONValue] { if case .object(let o) = self { return o }; return [:] }
    var arr: [JSONValue] { if case .array(let a) = self { return a }; return [] }
    var str: String? { if case .string(let s) = self { return s }; return nil }
    var num: Double? { if case .number(let n) = self { return n }; return nil }
    var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    subscript(key: String) -> JSONValue { obj[key] ?? .null }
    var isNull: Bool { self == .null }
    var pretty: String {
        guard let data = try? JSONEncoder().encode(self),
              let s = String(data: data, encoding: .utf8) else { return "" }
        return s
    }
}

// MARK: - Session list row
struct SessionRow: Codable, Identifiable, Equatable, Hashable {
    var id: String
    var title: String
    var updatedAt: Double
    var running: Bool
    var blank: Bool
    var preset: String
    var modelLabel: String
    var provider: String?
    var model: String?

    var displayTitle: String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
        return blank ? "新会话" : "未命名会话"
    }
    var date: Date { Date(timeIntervalSince1970: updatedAt / 1000) }
}

// MARK: - Chat item shown in the conversation
struct ChatItem: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case user, assistant, thinking, toolCall, toolResult, error, notice }
    var id: String
    var kind: Kind
    var text: String
    var detail: String = ""
    var seq: Double = 0
    var time: Double = 0
}

// MARK: - Model catalog
struct ModelOption: Identifiable, Equatable {
    var provider: String
    var providerName: String
    var model: String
    var name: String
    var id: String { provider + "/" + model }
}
struct ModelGroup: Identifiable, Equatable {
    var id: String
    var name: String
    var models: [ModelOption]
}

struct DSHError: LocalizedError {
    var code: String
    var message: String
    var errorDescription: String? { message }
    var isWriterHeld: Bool { code.contains("writer-held") || message.contains("已被占用") || message.lowercased().contains("writer") }
    var isAuth: Bool { code == "auth" }
}
