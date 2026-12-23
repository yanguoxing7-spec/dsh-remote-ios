import Foundation
import UIKit
import Security

enum MessageRole: Equatable { case user, assistant }

struct ChatMessage: Identifiable {
    let id: String
    let role: MessageRole
    let text: String
    var image: UIImage? = nil
    var isVideo: Bool = false
    var videoFrames: Int = 0
}

struct FileItem: Identifiable {
    let name: String
    let size: Int
    var id: String { name }
}

struct ServerConfig: Codable, Equatable {
    var host: String = ""
    var port: String = "8787"
    var token: String = ""
    var code: String = ""

    var trimmedHost: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedPort: String { port.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedToken: String { token.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedCode: String { code.trimmingCharacters(in: .whitespacesAndNewlines) }

    var hasCredential: Bool { !trimmedToken.isEmpty || !trimmedCode.isEmpty }
    var isValid: Bool { !trimmedHost.isEmpty && Int(trimmedPort) != nil && hasCredential }

    func url(_ path: String, params: [String: String] = [:]) -> URL? {
        var comps = URLComponents()
        comps.scheme = "http"
        comps.host = trimmedHost
        comps.port = Int(trimmedPort)
        comps.path = path.hasPrefix("/") ? path : "/" + path
        var items: [URLQueryItem] = []
        if !trimmedToken.isEmpty {
            items.append(URLQueryItem(name: "token", value: trimmedToken))
        } else if !trimmedCode.isEmpty {
            items.append(URLQueryItem(name: "code", value: trimmedCode))
        }
        for (k, v) in params { items.append(URLQueryItem(name: k, value: v)) }
        comps.queryItems = items.isEmpty ? nil : items
        return comps.url
    }

    static func from(pairingString: String) -> ServerConfig? {
        guard let comps = URLComponents(string: pairingString.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        var cfg = ServerConfig()
        for item in comps.queryItems ?? [] {
            switch item.name {
            case "h", "host": cfg.host = item.value ?? ""
            case "p", "port": cfg.port = item.value ?? ""
            case "t", "token": cfg.token = item.value ?? ""
            case "c", "code": cfg.code = item.value ?? ""
            default: break
            }
        }
        return cfg.isValid ? cfg : nil
    }
}

struct ApprovalOption: Identifiable {
    let label: String
    let detail: String?
    var id: String { label }
}

struct ApprovalQuestion: Identifiable {
    let id: String
    let question: String
    let detail: String?
    let multiSelect: Bool
    let options: [ApprovalOption]
}

struct ApprovalRequest: Identifiable {
    let qid: String
    let questions: [ApprovalQuestion]
    var id: String { qid }
}

struct Frame {
    let type: String
    let id: String?
    let text: String?
    let qid: String?
    let error: String?
    let questions: [ApprovalQuestion]?

    init?(json: [String: Any]) {
        guard let type = json["type"] as? String else { return nil }
        self.type = type
        self.id = json["id"] as? String
        self.text = json["text"] as? String
        self.qid = json["qid"] as? String
        self.error = json["error"] as? String
        if let rawQuestions = json["questions"] as? [[String: Any]] {
            self.questions = rawQuestions.map { raw in
                let options = (raw["options"] as? [[String: Any]] ?? []).map {
                    ApprovalOption(label: $0["label"] as? String ?? "", detail: $0["description"] as? String)
                }
                return ApprovalQuestion(
                    id: raw["id"] as? String ?? "",
                    question: raw["question"] as? String ?? "",
                    detail: raw["detail"] as? String,
                    multiSelect: raw["multiSelect"] as? Bool ?? false,
                    options: options
                )
            }
        } else {
            self.questions = nil
        }
    }
}

enum KeychainStore {
    private static let service = "com.dshremote.phone-remote"
    private static let account = "server-config"

    static func save(_ config: ServerConfig) {
        guard let data = try? JSONEncoder().encode(config) else { return }
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = data
        SecItemAdd(add as CFDictionary, nil)
    }

    static func load() -> ServerConfig? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(ServerConfig.self, from: data)
    }

    static func clear() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
