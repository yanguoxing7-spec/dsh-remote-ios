import Foundation
import SwiftUI

@MainActor
final class Store: ObservableObject {
    static let shared = Store()
    @Published var sessions: [SessionRow] = []
    @Published var groups: [ModelGroup] = []
    @Published var presets: [String] = ["standard", "unrestricted", "chat", "ptc", "minimal"]
    @Published var loadingList = false
    @Published var listError: String?
    @Published var loggedIn = false

    @Published var baseURL = UserDefaults.standard.string(forKey: "baseURL") ?? "https://dshweb.38-55-152-112.sslip.io" {
        didSet { UserDefaults.standard.set(baseURL, forKey: "baseURL") }
    }
    @Published var username = UserDefaults.standard.string(forKey: "username") ?? "yan" {
        didSet { UserDefaults.standard.set(username, forKey: "username") }
    }
    @Published var defaultPreset = UserDefaults.standard.string(forKey: "defaultPreset") ?? "standard" {
        didSet { UserDefaults.standard.set(defaultPreset, forKey: "defaultPreset") }
    }
    var password: String {
        get { Keychain.load(key: "dsh-password") ?? "" }
        set { Keychain.save(newValue, key: "dsh-password") }
    }
    var hasPassword: Bool { !password.isEmpty }

    var client: APIClient { APIClient(base: baseURL, username: username, password: password) }

    init() {
        sessions = Cache.loadSessions()
        loggedIn = hasPassword
    }

    func login(password: String) async throws {
        let c = APIClient(base: baseURL, username: username, password: password)
        try await c.login()
        self.password = password
        loggedIn = true
        await refreshAll()
    }

    func logout() {
        Keychain.delete(key: "dsh-password")
        loggedIn = false
    }

    func refreshAll() async {
        async let a: Void = refreshSessions()
        async let b: Void = refreshCatalog()
        _ = await (a, b)
    }

    func refreshSessions() async {
        loadingList = true
        defer { loadingList = false }
        do {
            let v = try await client.rpc("session/list", args: ["_request": [String: Any]()])
            let items = v["items"].arr
            sessions = items.map { item in
                let values = item["projections"]["values"]
                let sel = values["modelSelection"]
                let pick = !sel["next"].isNull ? sel["next"] : sel["lastUsed"]
                let provider = pick["provider"].str
                let model = pick["model"].str
                return SessionRow(
                    id: item["sessionId"].str ?? UUID().uuidString,
                    title: values["title"].str ?? "",
                    updatedAt: item["updatedAt"].num ?? 0,
                    running: item["running"].bool ?? false,
                    blank: item["blank"].bool ?? false,
                    preset: values["agentPreset"].str ?? "standard",
                    modelLabel: model ?? "",
                    provider: provider,
                    model: model)
            }.sorted { $0.updatedAt > $1.updatedAt }
            listError = nil
            Cache.saveSessions(sessions)
        } catch let e as DSHError {
            listError = e.message
            if e.isAuth { loggedIn = false }
        } catch {
            listError = "连不上云电脑，下拉重试"
        }
    }

    func refreshCatalog() async {
        do {
            let v = try await client.rpc("models/catalog")
            groups = v["groups"].arr.map { g in
                let gid = g["id"].str ?? ""
                let gname = g["name"].str ?? gid
                return ModelGroup(id: gid, name: gname, models: g["models"].arr.map {
                    ModelOption(provider: gid, providerName: gname,
                                model: $0["id"].str ?? "", name: $0["name"].str ?? ($0["id"].str ?? ""))
                })
            }
            if let p = try? await client.rpc("agentPresets/list") {
                let ids = p["presets"].arr.compactMap { $0["id"].str }
                if !ids.isEmpty { presets = ids }
            }
        } catch { /* keep old catalog */ }
    }

    func createSession() async throws -> SessionRow {
        let v = try await client.rpc("session/create", args: ["request": ["agentPreset": defaultPreset]])
        guard let sid = v["sessionId"].str else {
            throw DSHError(code: "create", message: "新建会话失败")
        }
        let row = SessionRow(id: sid, title: "", updatedAt: Date().timeIntervalSince1970 * 1000,
                             running: false, blank: true, preset: defaultPreset,
                             modelLabel: "", provider: nil, model: nil)
        sessions.insert(row, at: 0)
        Task { await refreshSessions() }
        return row
    }

    func rename(_ row: SessionRow, title: String) async {
        _ = try? await client.rpc("session/rename", args: ["request": ["sessionId": row.id, "title": title]])
        await refreshSessions()
    }

    func archive(_ row: SessionRow) async {
        _ = try? await client.rpc("workspace/archiveSession", args: ["request": ["sessionId": row.id]])
        sessions.removeAll { $0.id == row.id }
        Cache.saveSessions(sessions)
    }
}

// MARK: - Disk cache so the app opens instantly with real content
enum Cache {
    private static var dir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let d = base.appendingPathComponent("DSHNative", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    static func saveSessions(_ rows: [SessionRow]) {
        if let data = try? JSONEncoder().encode(rows) {
            try? data.write(to: dir.appendingPathComponent("sessions.json"), options: .atomic)
        }
    }
    static func loadSessions() -> [SessionRow] {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("sessions.json")),
              let rows = try? JSONDecoder().decode([SessionRow].self, from: data) else { return [] }
        return rows
    }
    static func saveMessages(_ items: [ChatItem], sessionId: String) {
        let tail = Array(items.suffix(300))
        if let data = try? JSONEncoder().encode(tail) {
            try? data.write(to: dir.appendingPathComponent("msgs-\(sessionId).json"), options: .atomic)
        }
    }
    static func loadMessages(sessionId: String) -> [ChatItem] {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("msgs-\(sessionId).json")),
              let items = try? JSONDecoder().decode([ChatItem].self, from: data) else { return [] }
        return items
    }
}
