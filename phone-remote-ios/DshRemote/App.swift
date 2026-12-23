import SwiftUI
import WebKit
import UIKit
import Security

// MARK: - 云电脑入口配置（只保存入口和公网入口密码，不保存会话数据）

struct GatewayConfig: Codable, Equatable {
    var urlString: String = ""
    var username: String = "yan"
    var password: String = ""

    init(urlString: String = "", username: String = "yan", password: String = "") {
        self.urlString = urlString
        self.username = username
        self.password = password
    }

    var url: URL? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let raw = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else { return nil }
        return components.url
    }
}

enum GatewayKeychain {
    private static let service = "com.dshremote.web-gateway"
    private static let account = "cloud-entry"

    static func save(_ config: GatewayConfig) {
        guard let data = try? JSONEncoder().encode(config) else { return }
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func load() -> GatewayConfig? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(GatewayConfig.self, from: data)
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

// MARK: - WKWebView 模型：真正加载云电脑上的原版 DSH Web

final class WebGatewayModel: NSObject, ObservableObject {
    @Published var config: GatewayConfig?
    @Published var loading = false
    @Published var progress = 0.0
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var pageTitle = "DSH"
    @Published var errorMessage: String?

    private var webView: WKWebView?
    private var observations: [NSKeyValueObservation] = []
    private var started = false

    override init() {
        super.init()
        if let saved = GatewayKeychain.load(), saved.url != nil {
            config = saved
        }
    }

    private var basicCredential: URLCredential? {
        guard let config, !config.password.isEmpty else { return nil }
        let user = config.username.trimmingCharacters(in: .whitespacesAndNewlines)
        return URLCredential(user: user.isEmpty ? "yan" : user, password: config.password, persistence: .forSession)
    }

    private var basicAuthorization: String? {
        guard let config, !config.password.isEmpty else { return nil }
        let user = config.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let pair = (user.isEmpty ? "yan" : user) + ":" + config.password
        return "Basic " + Data(pair.utf8).base64EncodedString()
    }

    /// 由 UIViewRepresentable 在 SwiftUI 主线程调用一次；`configuration` 是让首页
    /// HTTP Basic 头与 App 内导航共享同一份 Cookie / 本地存储的 WebKit 配置。
    func attachWebView(configuration: WKWebViewConfiguration) -> WKWebView {
        if let webView { return webView }
        configuration.websiteDataStore = .default()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.allowsInlineMediaPlayback = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
        view.allowsLinkPreview = true
        view.scrollView.keyboardDismissMode = .interactive
        webView = view

        observations.append(view.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
            DispatchQueue.main.async { self?.progress = view.estimatedProgress }
        })
        observations.append(view.observe(\.canGoBack, options: [.new]) { [weak self] view, _ in
            DispatchQueue.main.async { self?.canGoBack = view.canGoBack }
        })
        observations.append(view.observe(\.canGoForward, options: [.new]) { [weak self] view, _ in
            DispatchQueue.main.async { self?.canGoForward = view.canGoForward }
        })
        observations.append(view.observe(\.title, options: [.new]) { [weak self] view, _ in
            DispatchQueue.main.async {
                let title = view.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                self?.pageTitle = title.isEmpty ? "DSH" : title
            }
        })
        if config != nil && !started {
            started = true
            loadTarget()
        }
        return view
    }

    func startIfNeeded() {
        guard !started, config != nil else { return }
        started = true
        loadTarget()
    }

    @discardableResult
    func connect(urlString: String, username: String = "yan", password: String) -> Bool {
        let candidate = GatewayConfig(urlString: urlString, username: username, password: password)
        guard candidate.url != nil else {
            errorMessage = "请输入有效的 http 或 https 云电脑入口地址"
            return false
        }
        config = candidate
        GatewayKeychain.save(candidate)
        if webView != nil {
            started = true
            loadTarget()
        } else {
            started = false
        }
        return true
    }

    func loadTarget() {
        guard let config, let url = config.url else {
            errorMessage = "云电脑入口地址无效"
            return
        }
        guard let webView else { return }
        errorMessage = nil
        loading = true
        progress = 0.04
        var request = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 60)
        if let authorization = basicAuthorization {
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
        }
        webView.load(request)
    }

    func retry() { loadTarget() }

    func reload() {
        if webView?.url == nil { loadTarget() } else { webView?.reload() }
    }

    func goBack() { if webView?.canGoBack == true { webView?.goBack() } }
    func goForward() { if webView?.canGoForward == true { webView?.goForward() } }

    func disconnect() {
        GatewayKeychain.clear()
        webView?.stopLoading()
        webView?.loadHTMLString("<html><body style='background:#080b12'></body></html>", baseURL: nil)
        config = nil
        started = false
        loading = false
        progress = 0
        errorMessage = nil
        canGoBack = false
        canGoForward = false
        pageTitle = "DSH"
    }

    private func handleFailure(_ error: Error) {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && (ns.code == NSURLErrorCancelled || ns.code == 102) { return }
        loading = false
        errorMessage = error.localizedDescription
    }
}

extension WebGatewayModel: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        loading = true
        errorMessage = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading = false
        progress = 1.0
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleFailure(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleFailure(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loading = false
        webView.reload()
    }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let method = challenge.protectionSpace.authenticationMethod
        if (method == NSURLAuthenticationMethodHTTPBasic || method == NSURLAuthenticationMethodHTTPDigest),
           let credential = basicCredential {
            completionHandler(.useCredential, credential)
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    /// SPA 中的 target=_blank 链接留在同一个 WebView，避免弹出窗口丢失登录态。
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }
}

// MARK: - SwiftUI 外壳

struct DshWebContainer: UIViewRepresentable {
    @ObservedObject var model: WebGatewayModel

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        return model.attachWebView(configuration: configuration)
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

@main
struct DshRemoteApp: App {
    var body: some Scene {
        WindowGroup {
            WebGatewayRoot()
                .preferredColorScheme(.dark)
        }
    }
}

struct WebGatewayRoot: View {
    @StateObject private var model = WebGatewayModel()

    var body: some View {
        Group {
            if model.config == nil {
                GatewayConnectView(model: model)
            } else {
                GatewayBrowserView(model: model)
            }
        }
        .preferredColorScheme(.dark)
    }
}

struct GatewayBrowserView: View {
    @ObservedObject var model: WebGatewayModel
    @State private var showSettings = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 18) {
                Button { model.goBack() } label: {
                    Image(systemName: "chevron.left").font(.body.weight(.semibold))
                }
                .disabled(!model.canGoBack)

                Button { model.goForward() } label: {
                    Image(systemName: "chevron.right").font(.body.weight(.semibold))
                }
                .disabled(!model.canGoForward)

                Spacer(minLength: 4)
                VStack(spacing: 1) {
                    Text(model.pageTitle).font(.footnote.weight(.semibold)).lineLimit(1)
                    Text("原版 DSH Web · 云电脑").font(.system(size: 9)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)

                Button { model.reload() } label: {
                    Image(systemName: "arrow.clockwise").font(.body.weight(.semibold))
                }
                Button { showSettings = true } label: {
                    Image(systemName: "gearshape.fill").font(.body.weight(.semibold))
                }
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 18).padding(.vertical, 9)
            .background(Color(red: 0.055, green: 0.072, blue: 0.105))

            ZStack(alignment: .top) {
                DshWebContainer(model: model)
                    .background(Color.black)

                if model.loading {
                    ProgressView(value: model.progress)
                        .progressViewStyle(.linear).tint(.cyan)
                        .frame(height: 2)
                }

                if let error = model.errorMessage {
                    VStack(spacing: 8) {
                        Image(systemName: "wifi.exclamationmark").font(.title2).foregroundStyle(.orange)
                        Text("暂时连不上云电脑").font(.subheadline.weight(.bold))
                        Text(error).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        HStack(spacing: 10) {
                            Button("重试") { model.retry() }.buttonStyle(.borderedProminent).tint(.cyan)
                            Button("检查入口") { showSettings = true }.buttonStyle(.bordered)
                        }
                    }
                    .padding(18).frame(maxWidth: 320)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .padding(.top, 64).padding(.horizontal, 20)
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .sheet(isPresented: $showSettings) {
            GatewaySettingsSheet(model: model)
        }
        .onAppear { model.startIfNeeded() }
    }
}

struct GatewayConnectView: View {
    @ObservedObject var model: WebGatewayModel
    @State private var urlString = "https://dshweb.38-55-152-112.sslip.io/"
    @State private var username = "yan"
    @State private var password = ""

    private var isEnabled: Bool { GatewayConfig(urlString: urlString).url != nil }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.025, green: 0.04, blue: 0.085), Color(red: 0.045, green: 0.085, blue: 0.13)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ).ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Spacer(minLength: 34)
                    HStack(spacing: 14) {
                        Image(systemName: "globe.asia.australia.fill")
                            .font(.system(size: 43)).foregroundStyle(.cyan)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("DSH · 原版 Web").font(.system(size: 31, weight: .heavy, design: .rounded))
                            Text("连上云电脑，用的就是同一套 DSH").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }

                    VStack(alignment: .leading, spacing: 14) {
                        Text("云电脑入口").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        TextField("https://你的入口/ 或 http://100.x.x.x:21080/?token=…", text: $urlString)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(14)
                            .background(Color.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        Text("填云电脑上原版 DSH Web 的公网 HTTPS 地址；如需 DSH 启动令牌，可直接粘贴带 ?token= 的登录链接。")
                            .font(.caption2).foregroundStyle(.secondary)

                        Text("入口用户名").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        TextField("yan", text: $username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(14)
                            .background(Color.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 13, style: .continuous))

                        Text("入口访问密码（没有就留空）").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .padding(.top, 4)
                        SecureField("公网入口的 Basic Auth 密码", text: $password)
                            .textContentType(.password)
                            .padding(14)
                            .background(Color.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        Text("密码只保存在本机 Keychain。界面、历史记录、模型、插件、MCP 连接器和预设全部由云电脑上的 DSH 提供。")
                            .font(.caption2).foregroundStyle(.secondary)

                        Button {
                            _ = model.connect(urlString: urlString, username: username, password: password)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "arrow.right.circle.fill")
                                Text("连接并打开 DSH").font(.headline)
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 14)
                        }
                        .buttonStyle(.plain)
                        .background(isEnabled ? Color.cyan : Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(isEnabled ? Color.black : Color.secondary)
                        .disabled(!isEnabled)
                        .padding(.top, 5)
                    }
                    .padding(20)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.white.opacity(0.08)))

                    VStack(alignment: .leading, spacing: 7) {
                        Label("不是重画的手机版：网页、历史、插件全部原装", systemImage: "checkmark.seal.fill")
                        Label("Cookie / 本地存储持久保存，下次自动打开", systemImage: "key.fill")
                        Label("PC 上的 DSH 更新后，网页端同步生效，无需重写功能", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 30)
                }
                .padding(.horizontal, 20)
            }
        }
    }
}

struct GatewaySettingsSheet: View {
    @ObservedObject var model: WebGatewayModel
    @Environment(\.dismiss) private var dismiss
    @State private var urlString = ""
    @State private var username = "yan"
    @State private var password = ""

    var body: some View {
        NavigationView {
            Form {
                Section("云电脑入口") {
                    TextField("https://你的入口/", text: $urlString)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("入口用户名", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("入口访问密码（可留空）", text: $password)
                        .textContentType(.password)
                }
                Section {
                    Button("保存并重新连接") {
                        if model.connect(urlString: urlString, username: username, password: password) {
                            dismiss()
                        }
                    }
                    .disabled(GatewayConfig(urlString: urlString).url == nil)
                }
                Section {
                    Button("断开并清除本机入口", role: .destructive) {
                        model.disconnect()
                        dismiss()
                    }
                }
                Section("数据在哪里") {
                    Text("聊天历史、文件、模型、插件、MCP 连接器和预设都保存在云电脑上的 DSH 中。本 App 只保存入口地址与入口密码，并使用 WebKit 的持久 Cookie 保持登录。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("连接设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .onAppear {
            if let config = model.config {
                urlString = config.urlString
                username = config.username
                password = config.password
            }
        }
    }
}
