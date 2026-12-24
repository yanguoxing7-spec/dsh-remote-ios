import SwiftUI

struct RootView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        Group {
            if store.loggedIn {
                SessionListView()
            } else {
                LoginView()
            }
        }
        .preferredColorScheme(.dark)
        .tint(Color(red: 0.25, green: 0.55, blue: 1.0))
    }
}

// MARK: - Login
struct LoginView: View {
    @EnvironmentObject var store: Store
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?
    @State private var showAdvanced = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    Spacer(minLength: 40)
                    Image("LaunchLogo")
                        .resizable().frame(width: 104, height: 104)
                        .clipShape(RoundedRectangle(cornerRadius: 24))
                        .shadow(color: .blue.opacity(0.35), radius: 24, y: 8)
                    VStack(spacing: 6) {
                        Text("DSH").font(.system(size: 34, weight: .bold))
                        Text("云电脑上的 DSH，装进口袋").foregroundStyle(.secondary)
                    }
                    VStack(spacing: 14) {
                        SecureField("入口密码", text: $password)
                            .textContentType(.password)
                            .padding(14)
                            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
                        if let error {
                            Text(error).font(.footnote).foregroundStyle(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Button {
                            Task { await doLogin() }
                        } label: {
                            HStack {
                                if busy { ProgressView().tint(.white) }
                                Text(busy ? "正在连接…" : "进入").fontWeight(.semibold)
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 14)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(busy || password.isEmpty)
                        DisclosureGroup("高级：入口地址", isExpanded: $showAdvanced) {
                            VStack(spacing: 10) {
                                TextField("入口地址", text: $store.baseURL)
                                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                                    .keyboardType(.URL)
                                TextField("用户名", text: $store.username)
                                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                            }
                            .padding(12)
                            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
                        }
                        .font(.footnote)
                    }
                    Text("密码只存在这台手机的钥匙串里，之后打开自动进。历史、模型、插件都在云电脑上，和电脑版是同一份。")
                        .font(.footnote).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 24)
            }
            .background(LinearGradient(colors: [Color(red: 0.03, green: 0.05, blue: 0.13),
                                                Color(red: 0.02, green: 0.10, blue: 0.12)],
                                       startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        }
    }

    func doLogin() async {
        busy = true; error = nil
        do { try await store.login(password: password) }
        catch let e as DSHError { error = e.message }
        catch { self.error = "连不上入口，检查网络后重试" }
        busy = false
    }
}

// MARK: - Session list
struct SessionListView: View {
    @EnvironmentObject var store: Store
    @State private var search = ""
    @State private var creating = false
    @State private var path: [SessionRow] = []
    @State private var renameTarget: SessionRow?
    @State private var renameText = ""

    var filtered: [SessionRow] {
        if search.isEmpty { return store.sessions }
        return store.sessions.filter { $0.displayTitle.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if let err = store.listError {
                    Label(err, systemImage: "wifi.exclamationmark")
                        .font(.footnote).foregroundStyle(.orange)
                }
                ForEach(filtered) { row in
                    NavigationLink(value: row) { SessionRowView(row: row) }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                Task { await store.archive(row) }
                            } label: { Label("归档", systemImage: "archivebox") }
                            Button {
                                renameTarget = row; renameText = row.displayTitle
                            } label: { Label("改名", systemImage: "pencil") }
                        }
                }
            }
            .listStyle(.plain)
            .searchable(text: $search, prompt: "搜会话")
            .refreshable { await store.refreshAll() }
            .navigationTitle("DSH 会话")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink { SettingsView() } label: { Image(systemName: "gearshape") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task {
                            creating = true
                            if let row = try? await store.createSession() { path.append(row) }
                            creating = false
                        }
                    } label: {
                        if creating { ProgressView() } else { Image(systemName: "square.and.pencil") }
                    }
                }
            }
            .navigationDestination(for: SessionRow.self) { row in
                ChatView(row: row)
            }
            .alert("改名", isPresented: Binding(get: { renameTarget != nil },
                                               set: { if !$0 { renameTarget = nil } })) {
                TextField("新标题", text: $renameText)
                Button("取消", role: .cancel) { renameTarget = nil }
                Button("保存") {
                    if let t = renameTarget { Task { await store.rename(t, title: renameText) } }
                    renameTarget = nil
                }
            }
            .overlay {
                if store.sessions.isEmpty && !store.loadingList {
                    VStack(spacing: 10) {
                        Image(systemName: "bubble.left.and.bubble.right")
                            .font(.system(size: 40)).foregroundStyle(.secondary)
                        Text("还没有会话，点右上角新建").foregroundStyle(.secondary)
                    }
                }
            }
        }
        .task { await store.refreshAll() }
    }
}

struct SessionRowView: View {
    let row: SessionRow
    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11)
                    .fill(LinearGradient(colors: [Color.blue.opacity(0.85), Color.teal.opacity(0.8)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 42, height: 42)
                Image(systemName: row.running ? "bolt.fill" : "bubble.left.fill")
                    .foregroundStyle(.white).font(.system(size: 17))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(row.displayTitle).font(.body).lineLimit(1)
                HStack(spacing: 6) {
                    if row.running { Text("运行中").foregroundStyle(.green) }
                    Text(row.date, style: .relative).foregroundStyle(.secondary)
                    if !row.modelLabel.isEmpty {
                        Text(row.modelLabel).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .font(.caption)
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Settings
struct SettingsView: View {
    @EnvironmentObject var store: Store
    @State private var newPassword = ""
    @State private var message: String?

    var body: some View {
        Form {
            Section("连接") {
                TextField("入口地址", text: $store.baseURL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                TextField("用户名", text: $store.username)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("改密码（留空不改）", text: $newPassword)
                Button("保存并测试连接") {
                    Task {
                        let pw = newPassword.isEmpty ? store.password : newPassword
                        do {
                            try await APIClient(base: store.baseURL, username: store.username, password: pw).login()
                            store.password = pw
                            message = "连接正常，已保存"
                            await store.refreshAll()
                        } catch let e as DSHError { message = e.message }
                        catch { message = "连不上，检查地址和网络" }
                    }
                }
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
            Section("新会话") {
                Picker("默认预设", selection: $store.defaultPreset) {
                    ForEach(store.presets, id: \.self) { Text($0).tag($0) }
                }
            }
            Section {
                Button("退出登录", role: .destructive) { store.logout() }
            } footer: {
                Text("插件、MCP、工具都在云电脑上执行，手机只负责看和发。免费签名 7 天到期后用 SideStore 续签，数据不会丢。")
            }
        }
        .navigationTitle("设置")
    }
}
