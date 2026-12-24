import Foundation
import SwiftUI

@MainActor
final class ChatViewModel: ObservableObject {
    let sessionId: String
    @Published var items: [ChatItem] = []
    @Published var streamingText = ""
    @Published var isRunning = false
    @Published var banner: String?
    @Published var connected = false
    @Published var hasMore = false
    @Published var loadingOlder = false

    private weak var store: Store?
    private var ws: URLSessionWebSocketTask?
    private var lastSeq: Double = 0
    private var firstSeq: Double = 0
    private var stopped = false
    private var reconnectDelay: UInt64 = 1_000_000_000

    init(sessionId: String, store: Store) {
        self.sessionId = sessionId
        self.store = store
        self.items = Cache.loadMessages(sessionId: sessionId)
        if let last = items.last { lastSeq = last.seq }
        if let first = items.first { firstSeq = first.seq }
    }

    func start() async {
        stopped = false
        await loadPage()
        connect()
    }

    func stop() {
        stopped = true
        ws?.cancel(with: .goingAway, reason: nil)
        ws = nil
        connected = false
    }

    // MARK: History page
    func loadPage(beforeSeq: Double? = nil) async {
        guard let store else { return }
        var request: [String: Any] = ["address": ["kind": "session", "sessionId": sessionId],
                                      "maxMessages": 40]
        if let beforeSeq { request["beforeSeq"] = beforeSeq }
        do {
            let v = try await store.client.rpc("session/page", args: ["request": request])
            let records = v["records"].arr
            var parsed: [ChatItem] = []
            for rec in records {
                let ev = rec["event"]
                if ev.isNull { continue }
                parsed.append(contentsOf: Self.parseEvent(ev))
                let seq = ev["seq"].num ?? 0
                if beforeSeq == nil { lastSeq = max(lastSeq, seq) }
            }
            hasMore = v["hasMore"].bool ?? false
            if let first = records.first?["event"]["seq"].num { firstSeq = first }
            if beforeSeq == nil {
                if !parsed.isEmpty { items = parsed }
            } else {
                let known = Set(items.map(\.id))
                items = parsed.filter { !known.contains($0.id) } + items
            }
            Cache.saveMessages(items, sessionId: sessionId)
            banner = nil
        } catch let e as DSHError {
            if items.isEmpty { banner = e.message }
        } catch {
            if items.isEmpty { banner = "历史加载失败，下拉重试" }
        }
    }

    func loadOlder() async {
        guard hasMore, !loadingOlder, firstSeq > 0 else { return }
        loadingOlder = true
        await loadPage(beforeSeq: firstSeq)
        loadingOlder = false
    }

    // MARK: Send / cancel / model
    func send(_ text: String) async {
        guard let store else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        items.append(ChatItem(id: "local-\(UUID().uuidString)", kind: .user, text: trimmed,
                              seq: lastSeq + 0.5, time: Date().timeIntervalSince1970 * 1000))
        isRunning = true
        do {
            _ = try await store.client.rpc("session/prompt", args: ["request": [
                "requestId": UUID().uuidString.lowercased(),
                "sessionId": sessionId,
                "mode": isRunning ? "queue" : "queue",
                "content": [["type": "text", "text": trimmed]],
                "clientTimeZone": TimeZone.current.identifier
            ]])
            banner = nil
        } catch let e as DSHError {
            isRunning = false
            banner = e.isWriterHeld
                ? "这个会话正被电脑端占用，现在只能看。等电脑那边跑完或关掉那个窗口再发。"
                : e.message
        } catch {
            isRunning = false
            banner = "发送失败，检查网络后重试"
        }
    }

    func cancelTurn() async {
        guard let store else { return }
        _ = try? await store.client.rpc("session/cancel", args: ["request": ["sessionId": sessionId]])
    }

    func selectModel(_ option: ModelOption) async -> Bool {
        guard let store else { return false }
        do {
            _ = try await store.client.rpc("session/selectModel", args: ["request": [
                "sessionId": sessionId, "provider": option.provider, "model": option.model]])
            return true
        } catch let e as DSHError {
            banner = e.isWriterHeld ? "会话被电脑端占用，暂时切不了模型" : e.message
            return false
        } catch { return false }
    }

    // MARK: Live stream
    private func connect() {
        guard !stopped, let store else { return }
        let task = store.client.openFollow(sessionId: sessionId)
        ws = task
        receive(task)
    }

    private func receive(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            Task { @MainActor in
                guard let self, !self.stopped, self.ws === task else { return }
                switch result {
                case .success(let message):
                    self.connected = true
                    self.reconnectDelay = 1_000_000_000
                    if case .string(let text) = message { self.handleFrame(text) }
                    self.receive(task)
                case .failure:
                    self.connected = false
                    self.scheduleReconnect()
                }
            }
        }
    }

    private func scheduleReconnect() {
        guard !stopped else { return }
        banner = "连接断了，正在自动重连…"
        let delay = reconnectDelay
        reconnectDelay = min(reconnectDelay * 2, 15_000_000_000)
        Task {
            try? await Task.sleep(nanoseconds: delay)
            guard !stopped else { return }
            await loadPage()
            connect()
        }
    }

    private func handleFrame(_ text: String) {
        guard let data = text.data(using: .utf8),
              let frame = try? JSONDecoder().decode(JSONValue.self, from: data) else { return }
        if frame["type"].str == "error" {
            let msg = frame["error"]["message"].str ?? ""
            if msg.contains("writer") || msg.contains("占用") {
                banner = "这个会话正被电脑端占用，现在只能看。"
            }
            return
        }
        let value = frame["value"]
        switch value["type"].str {
        case "snapshot":
            banner = nil
        case "assistant-stream":
            let f = value["frame"]
            switch f["type"].str {
            case "start":
                isRunning = true
                streamingText = ""
            case "chunk":
                let chunk = f["chunk"]
                if chunk["type"].str == "text-delta" {
                    streamingText += chunk["text"].str ?? ""
                }
            case "end":
                isRunning = false
            default: break
            }
        case "event":
            let ev = value["event"]
            let seq = ev["seq"].num ?? 0
            if seq > 0 && seq <= lastSeq { return }
            lastSeq = max(lastSeq, seq)
            switch ev["type"].str {
            case "turn/start": isRunning = true
            case "turn/end":
                isRunning = false
                streamingText = ""
                let reason = ev["data"]["reason"]
                if reason["kind"].str == "error" {
                    let msg = reason["error"]["message"].str ?? "这一轮出错了"
                    appendUnique(ChatItem(id: "err-\(Int(seq))", kind: .error, text: Self.humanError(msg), seq: seq))
                }
            case "user/message":
                // Replace optimistic local copy with the real one
                let parsed = Self.parseEvent(ev)
                if let p = parsed.first,
                   let idx = items.lastIndex(where: { $0.id.hasPrefix("local-") && $0.text == p.text }) {
                    items[idx] = p
                } else {
                    parsed.forEach { appendUnique($0) }
                }
            default:
                Self.parseEvent(ev).forEach { appendUnique($0) }
            }
            Cache.saveMessages(items, sessionId: sessionId)
        default:
            break
        }
    }

    private func appendUnique(_ item: ChatItem) {
        if items.contains(where: { $0.id == item.id }) { return }
        items.append(item)
    }

    static func humanError(_ msg: String) -> String {
        if msg.contains("429") || msg.contains("冷却") || msg.contains("rate_limit") {
            return "模型限流/冷却中：\(msg.prefix(160))"
        }
        return String(msg.prefix(300))
    }

    // MARK: Event -> chat items
    static func parseEvent(_ ev: JSONValue) -> [ChatItem] {
        let type = ev["type"].str ?? ""
        let seq = ev["seq"].num ?? 0
        let time = ev["time"].num ?? 0
        let data = ev["data"]
        switch type {
        case "user/message":
            let sourceKind = data["source"]["kind"].str ?? ""
            guard sourceKind == "user" else { return [] }
            let text = data["content"].arr.compactMap { $0["text"].str }.joined(separator: "\n")
            guard !text.isEmpty, !text.hasPrefix("[system-reminder") else { return [] }
            return [ChatItem(id: "u-\(Int(seq))", kind: .user, text: text, seq: seq, time: time)]
        case "assistant/message":
            var out: [ChatItem] = []
            for (i, block) in data["message"]["content"].arr.enumerated() {
                switch block["type"].str {
                case "text":
                    let t = block["text"].str ?? ""
                    if !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        out.append(ChatItem(id: "a-\(Int(seq))-\(i)", kind: .assistant, text: t, seq: seq, time: time))
                    }
                case "thinking", "reasoning":
                    let t = block["thinking"].str ?? block["text"].str ?? ""
                    if !t.isEmpty {
                        out.append(ChatItem(id: "th-\(Int(seq))-\(i)", kind: .thinking, text: t, seq: seq, time: time))
                    }
                case "tool-call":
                    let name = block["name"].str ?? "工具"
                    let args = block["arguments"].str ?? ""
                    out.append(ChatItem(id: "tc-\(Int(seq))-\(i)", kind: .toolCall,
                                        text: name, detail: String(args.prefix(2000)), seq: seq, time: time))
                default: break
                }
            }
            return out
        case "tool/result":
            let msg = data["message"]
            let text = msg["content"].arr.compactMap { $0["text"].str }.joined(separator: "\n")
            let isError = msg["isError"].bool ?? false
            return [ChatItem(id: "tr-\(Int(seq))", kind: .toolResult,
                             text: isError ? "工具出错" : "工具结果",
                             detail: String(text.prefix(4000)), seq: seq, time: time)]
        case "turn/end":
            let reason = data["reason"]
            if reason["kind"].str == "error" {
                let msg = reason["error"]["message"].str ?? "这一轮出错了"
                return [ChatItem(id: "err-\(Int(seq))", kind: .error, text: humanError(msg), seq: seq, time: time)]
            }
            return []
        default:
            return []
        }
    }
}
