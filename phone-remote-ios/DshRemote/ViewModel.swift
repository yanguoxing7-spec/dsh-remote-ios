import Foundation
import UIKit
import Combine

enum ConnectionState: Equatable { case disconnected, connecting, connected }

final class AppViewModel: ObservableObject {
    @Published var config: ServerConfig?
    @Published var connectionState: ConnectionState = .disconnected
    @Published var statusText = "未连接"
    @Published var messages: [ChatMessage] = []
    @Published var approvals: [ApprovalRequest] = []
    @Published var screenImage: UIImage?
    @Published var isScreenVisible = false
    @Published var screenMode: ScreenMode = .off
    @Published var isRecording = false
    @Published var pendingTranscript = ""
    @Published var computerName = "电脑"
    @Published var files: [FileItem] = []

    enum ScreenMode: Equatable { case off, live, poll }

    private var sse: SSEClient?
    private var mjpeg: MJPEGClient?
    private var pollTimer: Timer?
    private var pollURL: URL?
    private var seenIds = Set<String>()
    private let speech = SpeechRecognizer()
    private var cancellables = Set<AnyCancellable>()

    init() {
        config = KeychainStore.load()
        speech.onFinal = { [weak self] text in self?.send(text) }
        speech.$transcript.receive(on: RunLoop.main).sink { [weak self] t in self?.pendingTranscript = t }.store(in: &cancellables)
        speech.$isListening.receive(on: RunLoop.main).sink { [weak self] v in self?.isRecording = v }.store(in: &cancellables)
    }

    func connectIfNeeded() {
        if config != nil && connectionState == .disconnected && messages.isEmpty {
            connect()
        }
    }

    func connect() {
        guard let config else { return }
        connectionState = .connecting
        statusText = "连接中…"
        stopSSE()
        guard let url = config.url("/stream") else { return }
        let client = SSEClient(url: url)
        client.onOpen = { [weak self] in
            self?.connectionState = .connected
            self?.statusText = "已连接"
        }
        client.onDisconnect = { [weak self] in
            self?.connectionState = .disconnected
            self?.statusText = "连接断开，重连中…"
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                if self?.connectionState == .disconnected { self?.connect() }
            }
        }
        client.onFrame = { [weak self] frame in self?.handle(frame) }
        sse = client
        refreshMeta()
    }

    func refreshMeta() {
        guard let config else { return }
        if let h = config.url("/health") {
            URLSession.shared.dataTask(with: h) { [weak self] data, _, _ in
                guard let data,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let host = obj["hostname"] as? String else { return }
                DispatchQueue.main.async { self?.computerName = host }
            }.resume()
        }
        if let f = config.url("/files") {
            URLSession.shared.dataTask(with: f) { [weak self] data, _, _ in
                guard let data,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let list = obj["files"] as? [[String: Any]] else { return }
                let items = list.map { FileItem(name: $0["name"] as? String ?? "", size: $0["size"] as? Int ?? 0) }
                DispatchQueue.main.async { self?.files = items }
            }.resume()
        }
    }

    private func handle(_ frame: Frame) {
        switch frame.type {
        case "user":
            if let id = frame.id { if seenIds.contains(id) { return }; seenIds.insert(id) }
            if let t = frame.text { messages.append(ChatMessage(id: frame.id ?? UUID().uuidString, role: .user, text: t)) }
        case "assistant":
            if let id = frame.id { if seenIds.contains(id) { return }; seenIds.insert(id) }
            if let t = frame.text, !t.isEmpty { messages.append(ChatMessage(id: frame.id ?? UUID().uuidString, role: .assistant, text: t)) }
        case "ask":
            if let qid = frame.qid, let qs = frame.questions, !approvals.contains(where: { $0.qid == qid }) {
                approvals.append(ApprovalRequest(qid: qid, questions: qs))
            }
        case "turn_start": statusText = "工作中…"
        case "turn_end": statusText = "已连接"
        case "ready": connectionState = .connected; statusText = "已连接"
        case "error": if let e = frame.error { statusText = e }
        default: break
        }
    }

    func send(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let config else { return }
        if let url = config.url("/message") { HTTP.post(url, body: ["text": t]) }
    }

    func upload(kind: String, text: String?, files: [(name: String, mediaType: String, data: Data)]) {
        guard let config, let url = config.url("/upload") else { return }
        if kind == "image", let first = files.first(where: { $0.mediaType.hasPrefix("image/") }) {
            let img = UIImage(data: first.data)
            messages.append(ChatMessage(id: UUID().uuidString, role: .user, text: "图片", image: img))
        } else if kind == "video" {
            let frames = files.filter { $0.mediaType.hasPrefix("image/") }.count
            messages.append(ChatMessage(id: UUID().uuidString, role: .user, text: "视频", isVideo: true, videoFrames: frames))
        }
        let fileDicts: [[String: Any]] = files.map {
            ["name": $0.name, "mediaType": $0.mediaType, "data": $0.data.base64EncodedString()]
        }
        var body: [String: Any] = ["kind": kind, "files": fileDicts]
        if let text = text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            body["text"] = text
        }
        HTTP.post(url, body: body)
    }

    func answer(_ qid: String, selections: [String: [String]]) {
        guard let config else { return }
        if let url = config.url("/answer") { HTTP.post(url, body: ["qid": qid, "answers": selections]) }
        approvals.removeAll { $0.qid == qid }
    }

    func dismissApproval(_ qid: String) { approvals.removeAll { $0.qid == qid } }

    // MARK: - 原生鼠标 / 键盘遥控

    /// 坐标为屏幕画面内的归一化位置（左上 0,0；右下 1,1），由桌面端映射到真实虚拟桌面。
    func movePointer(x: Double, y: Double) {
        let nx = min(max(x, 0), 1)
        let ny = min(max(y, 0), 1)
        sendInput(["type": "move", "x": nx, "y": ny])
    }

    /// action: down / up / click / double；button: left / right / middle。
    func pointerButton(button: String, action: String) {
        sendInput(["type": "button", "button": button, "action": action])
    }

    /// deltaY 以滚轮格为单位：正数向上，负数向下。
    func scrollWheel(deltaY: Int) {
        guard deltaY != 0 else { return }
        sendInput(["type": "wheel", "deltaY": min(max(deltaY, -40), 40)])
    }

    func typeDesktopText(_ text: String) {
        guard !text.isEmpty else { return }
        sendInput(["type": "text", "text": String(text.prefix(4000))])
    }

    func pressDesktopKey(_ key: String, modifiers: [String] = []) {
        sendInput(["type": "key", "key": key, "modifiers": modifiers])
    }

    private func sendInput(_ body: [String: Any]) {
        guard config != nil, let url = config?.url("/input") else { return }
        HTTP.post(url, body: body)
    }

    func saveAndConnect(_ c: ServerConfig) {
        config = c
        KeychainStore.save(c)
        seenIds.removeAll()
        messages.removeAll()
        connect()
    }

    func disconnect() {
        KeychainStore.clear()
        stopAll()
        config = nil
        messages.removeAll()
        approvals.removeAll()
        seenIds.removeAll()
        connectionState = .disconnected
        statusText = "未连接"
    }

    func toggleRecording() {
        speech.requestAuth()
        speech.toggle()
    }

    // —— 屏幕 ——
    func toggleScreen() {
        if isScreenVisible { setScreenVisible(false) }
        else { setScreenVisible(true); if screenMode == .off { setScreenMode(.live) } }
    }

    func setScreenVisible(_ visible: Bool) {
        isScreenVisible = visible
        if visible { startScreen(screenMode) } else { stopScreen() }
    }

    func setScreenMode(_ mode: ScreenMode) {
        screenMode = mode
        if isScreenVisible { startScreen(mode) }
    }

    private func startScreen(_ mode: ScreenMode) {
        stopScreen()
        guard let config else { return }
        switch mode {
        case .off: break
        case .live:
            if let url = config.url("/stream.mjpeg") {
                let client = MJPEGClient(url: url)
                client.onFrame = { [weak self] img in self?.screenImage = img }
                client.onError = { [weak self] in self?.setScreenMode(.poll) }
                mjpeg = client
            }
        case .poll:
            pollURL = config.url("/screen")
            loadPoll()
            pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.loadPoll() }
        }
    }

    private func loadPoll() {
        guard let url = pollURL else { return }
        HTTP.getImage(url) { [weak self] img in
            DispatchQueue.main.async { self?.screenImage = img }
        }
    }

    private func stopScreen() {
        mjpeg?.stop(); mjpeg = nil
        pollTimer?.invalidate(); pollTimer = nil
        screenImage = nil
    }

    private func stopSSE() { sse?.stop(); sse = nil }

    private func stopAll() {
        stopSSE()
        stopScreen()
    }
}
