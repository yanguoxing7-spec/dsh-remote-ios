import Foundation
import Security

// MARK: - Keychain (password only, never leaves the phone)
enum Keychain {
    static func save(_ value: String, key: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrAccount as String: key]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
    static func load(key: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrAccount as String: key,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func delete(key: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrAccount as String: key]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - DSH backend client
// Talks to the same backend the DSH Web client uses:
//   POST {base}/api/<endpoint>  {type:"client-request",rpcId,method,payload:{args}}
//   WS   {base}/api/remote.mux  {type:"open",streamId,endpoint,payload:{args}}
// Outer gate is HTTP Basic Auth (Caddy); DSH then sets its own auth cookie.
final class APIClient {
    var baseURL: URL
    var username: String
    var password: String

    private let session: URLSession

    init(base: String, username: String, password: String) {
        self.baseURL = URL(string: base.trimmingCharacters(in: .whitespaces)) ?? URL(string: "https://dshweb.38-55-152-112.sslip.io")!
        self.username = username
        self.password = password
        let cfg = URLSessionConfiguration.default
        cfg.httpCookieAcceptPolicy = .always
        cfg.httpCookieStorage = HTTPCookieStorage.shared
        cfg.timeoutIntervalForRequest = 30
        cfg.waitsForConnectivity = true
        self.session = URLSession(configuration: cfg)
    }

    private var basicHeader: String {
        "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
    }

    /// Verify password and pick up the DSH auth cookie.
    func login() async throws {
        var req = URLRequest(url: baseURL)
        req.setValue(basicHeader, forHTTPHeaderField: "Authorization")
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw DSHError(code: "network", message: "连不上入口，检查网络或入口地址")
        }
        if http.statusCode == 401 {
            throw DSHError(code: "auth", message: "密码不对，再检查一下")
        }
        guard http.statusCode == 200 else {
            throw DSHError(code: "http", message: "入口返回 \(http.statusCode)，云电脑可能没开机或 DSH 没在跑")
        }
        let body = String(data: data, encoding: .utf8) ?? ""
        if body.contains("401") && body.count < 200 {
            throw DSHError(code: "auth", message: "密码不对，再检查一下")
        }
    }

    func rpc(_ endpoint: String, args: [String: Any] = [:]) async throws -> JSONValue {
        let url = baseURL.appendingPathComponent("api").appendingPathComponent(endpoint)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(basicHeader, forHTTPHeaderField: "Authorization")
        let rpcId = UUID().uuidString.lowercased()
        let body: [String: Any] = ["type": "client-request", "rpcId": rpcId,
                                   "method": endpoint, "payload": ["args": args]]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw DSHError(code: "network", message: "连不上云电脑")
        }
        if http.statusCode == 401 {
            throw DSHError(code: "auth", message: "登录失效，密码可能变了，去设置里重新填")
        }
        guard http.statusCode == 200 else {
            throw DSHError(code: "http", message: "服务器返回 \(http.statusCode)")
        }
        let root = try JSONDecoder().decode(JSONValue.self, from: data)
        let result = root["result"]
        if result["ok"].bool == true { return result["value"] }
        let err = result["error"]
        throw DSHError(code: err["code"].str ?? "error",
                       message: err["message"].str ?? "请求失败")
    }

    // MARK: WebSocket stream (session/follow)
    func openFollow(sessionId: String) -> URLSessionWebSocketTask {
        var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        comps.scheme = (comps.scheme == "https") ? "wss" : "ws"
        comps.path = "/api/remote.mux"
        var req = URLRequest(url: comps.url!)
        req.setValue(basicHeader, forHTTPHeaderField: "Authorization")
        if let cookies = HTTPCookieStorage.shared.cookies(for: baseURL), !cookies.isEmpty {
            let header = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            req.setValue(header, forHTTPHeaderField: "Cookie")
        }
        let task = session.webSocketTask(with: req)
        task.resume()
        let open: [String: Any] = [
            "type": "open",
            "streamId": UUID().uuidString.lowercased(),
            "endpoint": "session/follow",
            "payload": ["args": ["request": [
                "address": ["kind": "session", "sessionId": sessionId],
                "activate": true,
                "assistantStream": true,
                "maxMessages": 5
            ]]]
        ]
        if let data = try? JSONSerialization.data(withJSONObject: open),
           let text = String(data: data, encoding: .utf8) {
            task.send(.string(text)) { _ in }
        }
        return task
    }
}
