import SwiftUI
import UIKit
import AVFoundation
import PhotosUI
import UniformTypeIdentifiers

struct RootView: View {
    @StateObject private var vm = AppViewModel()

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.03, green: 0.04, blue: 0.08), Color(red: 0.06, green: 0.08, blue: 0.14)],
                startPoint: .top, endPoint: .bottom
            ).ignoresSafeArea()

            if vm.config == nil {
                ConnectView(vm: vm)
            } else {
                MainTabView(vm: vm)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { vm.connectIfNeeded() }
    }
}

// MARK: - 连接页

struct ConnectView: View {
    @ObservedObject var vm: AppViewModel
    @State private var host = ""
    @State private var port = "8787"
    @State private var code = ""
    @State private var showScanner = false

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Spacer(minLength: 30)
                VStack(spacing: 10) {
                    Image(systemName: "display.and.arrow.down.forward")
                        .font(.system(size: 46, weight: .medium))
                        .foregroundStyle(.cyan)
                    Text("DSH 手机遥控").font(.title2.bold())
                    Text("扫电脑上的二维码，即自动配对连接").font(.footnote).foregroundStyle(.secondary)
                }

                Button { showScanner = true } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "qrcode.viewfinder")
                        Text("扫码配对").font(.headline)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                }
                .buttonStyle(.plain)
                .background(LinearGradient(colors: [.cyan, .blue], startPoint: .leading, endPoint: .trailing),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .foregroundStyle(.black)
                .padding(.horizontal, 20)

                HStack(spacing: 12) {
                    Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1)
                    Text("或").font(.caption).foregroundStyle(.secondary)
                    Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1)
                }
                .padding(.horizontal, 32)

                VStack(alignment: .leading, spacing: 14) {
                    Text("输 6 位配对码").font(.subheadline.weight(.semibold))
                    field("电脑地址", text: $host, hint: "例如 192.168.1.100", keyboard: .URL)
                    field("端口", text: $port, hint: "默认 8787", keyboard: .numberPad)
                    field("6 位配对码", text: $code, hint: "电脑配对页上的 6 位数字", keyboard: .numberPad)
                    Button {
                        var c = ServerConfig()
                        c.host = host; c.port = port; c.code = code
                        vm.saveAndConnect(c)
                    } label: {
                        Text("连接").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 13)
                    }
                    .buttonStyle(.plain)
                    .background(Color.cyan, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .foregroundStyle(.black)
                    .disabled(!ServerConfig(host: host, port: port, code: code).isValid)
                }
                .padding(20)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Color.white.opacity(0.08)))
                .padding(.horizontal, 20)

                Spacer(minLength: 30)
            }
        }
        .sheet(isPresented: $showScanner) {
            QRScannerView { value in
                showScanner = false
                if let cfg = ServerConfig.from(pairingString: value) {
                    vm.saveAndConnect(cfg)
                }
            }
            .ignoresSafeArea()
        }
    }

    private func field(_ title: String, text: Binding<String>, hint: String, keyboard: UIKeyboardType) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(hint, text: text)
                .keyboardType(keyboard)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(12)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

// MARK: - 主标签页

struct MainTabView: View {
    @ObservedObject var vm: AppViewModel
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            ChatView(vm: vm)
                .tabItem { Label("聊天", systemImage: "bubble.left.and.bubble.right.fill") }
                .tag(0)
            ScreenConsoleView(vm: vm)
                .tabItem { Label("屏幕遥控", systemImage: "display") }
                .tag(1)
            FilesView(vm: vm)
                .tabItem { Label("文件", systemImage: "folder.fill") }
                .tag(2)
        }
        .toolbarBackground(.ultraThinMaterial, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
    }
}

// MARK: - 聊天页

private enum Sheet: String, Identifiable, Equatable {
    case picker, approval
    var id: String { rawValue }
}

struct ChatView: View {
    @ObservedObject var vm: AppViewModel
    @State private var input = ""
    @State private var activeSheet: Sheet?

    var body: some View {
        VStack(spacing: 0) {
            topbar
            if vm.isScreenVisible { screenPanel }
            chatList
            composer
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .picker:
                MediaPicker { results in
                    activeSheet = nil
                    handlePicked(results)
                }
            case .approval:
                if let req = vm.approvals.first {
                    ApprovalSheet(req: req, vm: vm)
                        .presentationDetents([.medium, .large])
                        .presentationBackground(.ultraThinMaterial)
                }
            }
        }
        .onChange(of: vm.approvals.isEmpty) { empty in
            if empty { if activeSheet == .approval { activeSheet = nil } }
            else { activeSheet = .approval }
        }
    }

    private var topbar: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(vm.connectionState == .connected ? Color.green : (vm.connectionState == .connecting ? Color.orange : Color.gray))
                .frame(width: 9, height: 9)
                .shadow(color: vm.connectionState == .connected ? .green : .clear, radius: 6)
            Text(vm.computerName).font(.subheadline.weight(.bold))
            Text(vm.statusText).font(.caption2).foregroundStyle(.secondary)
            Spacer()
            Button { vm.toggleScreen() } label: {
                Image(systemName: "tv").font(.title3).foregroundStyle(vm.isScreenVisible ? .cyan : .primary)
            }
            Button { vm.disconnect() } label: {
                Image(systemName: "gearshape").font(.title3)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private var screenPanel: some View {
        VStack(spacing: 0) {
            ZStack {
                if let img = vm.screenImage {
                    Image(uiImage: img).resizable().scaledToFit().frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                } else {
                    RoundedRectangle(cornerRadius: 16).fill(Color.black.opacity(0.45)).frame(height: 210)
                        .overlay(ProgressView().tint(.cyan))
                }
            }
            .padding(9).background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(.horizontal, 12).padding(.top, 10)

            HStack(spacing: 8) {
                chip("直播", mode: .live)
                chip("轮询", mode: .poll)
                Spacer()
                Button { vm.setScreenVisible(false) } label: {
                    Image(systemName: "xmark").font(.footnote.bold())
                        .padding(8).background(Color.white.opacity(0.08), in: Circle())
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
    }

    private func chip(_ t: String, mode: AppViewModel.ScreenMode) -> some View {
        Button { vm.setScreenMode(mode) } label: {
            Text(t).font(.caption.weight(.semibold))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(vm.screenMode == mode ? Color.cyan : Color.white.opacity(0.08), in: Capsule())
                .foregroundStyle(vm.screenMode == mode ? .black : .primary)
        }
    }

    private var chatList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    ForEach(vm.messages) { m in
                        Bubble(message: m).id(m.id)
                    }
                }
                .padding(14)
            }
            .onChange(of: vm.messages.count) { _ in
                if let last = vm.messages.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
        }
    }

    private var composer: some View {
        HStack(spacing: 8) {
            Button { activeSheet = .picker } label: {
                Image(systemName: "paperclip").font(.title3).foregroundStyle(.cyan)
                    .frame(width: 38, height: 38).background(Color.white.opacity(0.08), in: Circle())
            }
            TextField("告诉它做什么…", text: $input)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .onSubmit { send() }
            Button { vm.toggleRecording() } label: {
                Image(systemName: vm.isRecording ? "stop.fill" : "mic.fill")
                    .font(.title3).foregroundStyle(vm.isRecording ? .red : .cyan)
                    .frame(width: 38, height: 38).background(vm.isRecording ? Color.red.opacity(0.2) : Color.white.opacity(0.08), in: Circle())
            }
            Button { send() } label: {
                Image(systemName: "arrow.up").font(.headline).foregroundStyle(.black)
                    .frame(width: 38, height: 38)
                    .background(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.white.opacity(0.15) : Color.cyan, in: Circle())
            }
            .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26).strokeBorder(Color.white.opacity(0.10)))
        .padding(.horizontal, 12).padding(.bottom, 10)
    }

    private func send() {
        let t = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        vm.send(t)
        input = ""
    }

    private func handlePicked(_ results: [PHPickerResult]) {
        guard let item = results.first, let provider = item.itemProvider else { return }
        if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
            loadVideo(provider)
        } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            loadImage(provider)
        }
    }

    private func loadImage(_ provider: NSItemProvider) {
        provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, _ in
            guard let url else { return }
            let jpeg = (try? Data(contentsOf: url)).flatMap { UIImage(data: $0)?.jpegData(compressionQuality: 0.85) }
            if let jpeg {
                DispatchQueue.main.async {
                    vm.upload(kind: "image", text: nil,
                              files: [(name: url.lastPathComponent, mediaType: "image/jpeg", data: jpeg)])
                }
            }
        }
    }

    private func loadVideo(_ provider: NSItemProvider) {
        provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { url, _ in
            guard let url else { return }
            var files: [(name: String, mediaType: String, data: Data)] = []
            if let raw = try? Data(contentsOf: url) {
                let ext = url.pathExtension.lowercased()
                let mime = ext == "mov" ? "video/quicktime" : "video/mp4"
                files.append((name: "video." + ext, mediaType: mime, data: raw))
            }
            for (i, frame) in extractVideoFrames(from: url).enumerated() {
                files.append((name: "frame-\(i).jpg", mediaType: "image/jpeg", data: frame))
            }
            DispatchQueue.main.async { vm.upload(kind: "video", text: nil, files: files) }
        }
    }
}

// MARK: - 气泡

struct Bubble: View {
    let message: ChatMessage

    var body: some View {
        HStack {
            if message.role == .user { Spacer(minLength: 44) }
            content
            if message.role == .assistant { Spacer(minLength: 44) }
        }
    }

    @ViewBuilder private var content: some View {
        if let img = message.image {
            VStack(alignment: .trailing, spacing: 0) {
                Image(uiImage: img).resizable().scaledToFit()
                    .frame(maxWidth: 220).clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                Text("图片").font(.caption2).foregroundStyle(.secondary).padding(4)
            }
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else if message.isVideo {
            VStack(alignment: .trailing, spacing: 0) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14).fill(Color.black.opacity(0.5)).frame(width: 220, height: 120)
                    Image(systemName: "play.circle.fill").font(.system(size: 34)).foregroundStyle(.white)
                }
                Text("视频 · \(message.videoFrames) 帧").font(.caption2).foregroundStyle(.secondary).padding(4)
            }
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else {
            Text(message.text)
                .font(.body).padding(.horizontal, 13).padding(.vertical, 9)
                .background(message.role == .user ? Color.blue.opacity(0.9) : Color.white.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .foregroundStyle(.primary).textSelection(.enabled)
        }
    }
}

// MARK: - 批准弹层

struct ApprovalSheet: View {
    let req: ApprovalRequest
    @ObservedObject var vm: AppViewModel
    @State private var selections: [String: [String]] = [:]
    @State private var confirmed: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Capsule().fill(Color.white.opacity(0.25)).frame(width: 40, height: 5)
                .frame(maxWidth: .infinity)
            ForEach(req.questions) { q in
                VStack(alignment: .leading, spacing: 7) {
                    Text(q.question).font(.headline)
                    if let d = q.detail { Text(d).font(.footnote).foregroundStyle(.secondary) }
                    HStack(spacing: 9) {
                        ForEach(q.options) { opt in optionButton(q, opt) }
                    }
                    if q.multiSelect && !confirmed.contains(q.id) {
                        Button { confirmed.insert(q.id); maybeSubmit() } label: {
                            Text("确定").font(.caption.bold()).padding(.horizontal, 14).padding(.vertical, 6)
                                .background(Color.cyan, in: Capsule()).foregroundStyle(.black)
                        }
                        .disabled((selections[q.id] ?? []).isEmpty)
                    }
                }
            }
        }
        .padding(20)
    }

    private func optionButton(_ q: ApprovalQuestion, _ opt: ApprovalOption) -> some View {
        let selected = selections[q.id]?.contains(opt.label) ?? false
        return Button {
            if q.multiSelect {
                var cur = selections[q.id] ?? []
                if selected { cur.removeAll { $0 == opt.label } } else { cur.append(opt.label) }
                selections[q.id] = cur
            } else {
                selections[q.id] = [opt.label]
                confirmed.insert(q.id)
                maybeSubmit()
            }
        } label: {
            Text(opt.label).font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity).padding(.vertical, 11)
                .background(selected ? Color.cyan : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                .foregroundStyle(selected ? .black : .primary)
        }
    }

    private func maybeSubmit() {
        guard confirmed.count == req.questions.count else { return }
        vm.answer(req.qid, selections: selections)
    }
}

// MARK: - 文件库

struct FilesView: View {
    @ObservedObject var vm: AppViewModel

    private let cols = [GridItem(.adaptive(minimum: 96), spacing: 10)]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("文件库").font(.title3.bold())
                Spacer()
                Button { vm.refreshMeta() } label: { Image(systemName: "arrow.clockwise") }
            }
            .padding(.horizontal, 16).padding(.vertical, 12).background(.ultraThinMaterial)

            ScrollView {
                LazyVGrid(columns: cols, spacing: 12) {
                    ForEach(vm.files) { f in
                        VStack(spacing: 4) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.05))
                                Text(f.name.lowercased().hasSuffix(".jpg") || f.name.lowercased().hasSuffix(".png") ? "🖼️" : "📄").font(.title2)
                            }
                            .frame(height: 64)
                            Text(f.name).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .padding(14)
            }
        }
        .onAppear { vm.refreshMeta() }
    }
}

// MARK: - 屏幕遥控（原生鼠标 / 键盘）

struct ScreenConsoleView: View {
    @ObservedObject var vm: AppViewModel
    @State private var desktopText = ""
    @FocusState private var typingDesktopText: Bool

    var body: some View {
        VStack(spacing: 0) {
            screenHeader

            GeometryReader { geo in
                ZStack {
                    Color.black
                    if let image = vm.screenImage {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(width: geo.size.width, height: geo.size.height)
                            .allowsHitTesting(false)

                        RemoteTouchView(
                            aspect: max(image.size.width / max(image.size.height, 1), 0.01),
                            enabled: true,
                            onMove: { point in
                                vm.movePointer(x: Double(point.x), y: Double(point.y))
                            },
                            onButton: { button, action in
                                vm.pointerButton(button: button, action: action)
                            },
                            onWheel: { delta in
                                vm.scrollWheel(deltaY: delta)
                            }
                        )
                        .frame(width: geo.size.width, height: geo.size.height)
                    } else {
                        VStack(spacing: 10) {
                            ProgressView().tint(.cyan)
                            Text(vm.connectionState == .connected ? "正在读取电脑画面…" : "正在连接电脑…")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .background(Color.black)

            desktopKeyboard
            shortcutBar

            Text("单指拖动＝拖鼠标 · 轻点＝左键 · 双击＝双击 · 长按＝右键 · 双指滑动＝滚轮")
                .font(.caption2).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .onAppear { vm.setScreenVisible(true) }
        .onDisappear { vm.setScreenVisible(false) }
    }

    private var screenHeader: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(vm.connectionState == .connected ? Color.green : Color.orange)
                .frame(width: 8, height: 8)
            Text(vm.computerName).font(.subheadline.weight(.bold)).lineLimit(1)
            Text(vm.statusText).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 4)
            modeButton("直播", mode: .live)
            modeButton("轮询", mode: .poll)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private func modeButton(_ title: String, mode: AppViewModel.ScreenMode) -> some View {
        Button { vm.setScreenMode(mode) } label: {
            Text(title).font(.caption.weight(.semibold))
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(vm.screenMode == mode ? Color.cyan : Color.white.opacity(0.08), in: Capsule())
                .foregroundStyle(vm.screenMode == mode ? .black : .primary)
        }
    }

    private var desktopKeyboard: some View {
        HStack(spacing: 8) {
            Image(systemName: "keyboard").foregroundStyle(.cyan)
            TextField("向电脑当前窗口输入文字…", text: $desktopText)
                .focused($typingDesktopText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit { sendDesktopText() }
            Button("发送") { sendDesktopText() }
                .font(.subheadline.weight(.semibold))
                .disabled(desktopText.isEmpty)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private func sendDesktopText() {
        guard !desktopText.isEmpty else { return }
        vm.typeDesktopText(desktopText)
        desktopText = ""
    }

    private var shortcutBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                keyButton("Esc", "escape")
                keyButton("Tab", "tab")
                keyButton("⌫", "backspace")
                keyButton("回车", "enter")
                keyButton("←", "left")
                keyButton("↑", "up")
                keyButton("↓", "down")
                keyButton("→", "right")
                keyButton("Ctrl+C", "c", ["ctrl"])
                keyButton("Ctrl+V", "v", ["ctrl"])
                keyButton("Ctrl+Z", "z", ["ctrl"])
                keyButton("Alt+Tab", "tab", ["alt"])
                keyButton("Win", "win")
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
        }
        .background(Color.white.opacity(0.04))
    }

    private func keyButton(_ title: String, _ key: String, _ modifiers: [String] = []) -> some View {
        Button { vm.pressDesktopKey(key, modifiers: modifiers) } label: {
            Text(title).font(.caption.weight(.semibold))
                .padding(.horizontal, 11).padding(.vertical, 7)
                .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// 透明触摸层：把 UIKit 手势转换为经过认证的桌面鼠标 / 滚轮事件。
/// 桌面端以画面归一化坐标映射到完整虚拟桌面，因此 Retina / 缩放不影响定位。
struct RemoteTouchView: UIViewRepresentable {
    let aspect: CGFloat
    let enabled: Bool
    let onMove: (CGPoint) -> Void
    let onButton: (String, String) -> Void
    let onWheel: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.isMultipleTouchEnabled = true
        view.isUserInteractionEnabled = enabled
        let c = context.coordinator

        let pan = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.handlePan(_:)))
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = false

        let scroll = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.handleScroll(_:)))
        scroll.minimumNumberOfTouches = 2
        scroll.maximumNumberOfTouches = 2
        scroll.cancelsTouchesInView = false

        let doubleTap = UITapGestureRecognizer(target: c, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        let tap = UITapGestureRecognizer(target: c, action: #selector(Coordinator.handleTap(_:)))
        tap.numberOfTapsRequired = 1
        tap.require(toFail: doubleTap)

        let longPress = UILongPressGestureRecognizer(target: c, action: #selector(Coordinator.handleLongPress(_:)))
        longPress.minimumPressDuration = 0.55

        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(scroll)
        view.addGestureRecognizer(doubleTap)
        view.addGestureRecognizer(tap)
        view.addGestureRecognizer(longPress)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
        uiView.isUserInteractionEnabled = enabled
    }

    final class Coordinator: NSObject {
        var parent: RemoteTouchView
        private var dragActive = false
        private var wheelRemainder: CGFloat = 0
        private var lastScrollY: CGFloat = 0

        init(_ parent: RemoteTouchView) {
            self.parent = parent
        }

        /// 将触摸点映射到等比居中的电脑画面内，返回 0...1 的归一化坐标。
        private func normalized(_ gesture: UIGestureRecognizer, clamp: Bool) -> CGPoint? {
            guard let view = gesture.view else { return nil }
            let bounds = view.bounds
            guard bounds.width > 0, bounds.height > 0, parent.aspect > 0 else { return nil }
            let fit: CGRect
            if bounds.width / bounds.height > parent.aspect {
                let width = bounds.height * parent.aspect
                fit = CGRect(x: (bounds.width - width) / 2, y: 0, width: width, height: bounds.height)
            } else {
                let height = bounds.width / parent.aspect
                fit = CGRect(x: 0, y: (bounds.height - height) / 2, width: bounds.width, height: height)
            }
            let point = gesture.location(in: view)
            if !clamp, !fit.insetBy(dx: -1, dy: -1).contains(point) { return nil }
            var nx = (point.x - fit.minX) / fit.width
            var ny = (point.y - fit.minY) / fit.height
            if clamp {
                nx = min(max(nx, 0), 1)
                ny = min(max(ny, 0), 1)
            }
            return CGPoint(x: nx, y: ny)
        }

        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            switch gesture.state {
            case .began:
                guard let point = normalized(gesture, clamp: true) else { return }
                dragActive = true
                parent.onMove(point)
                parent.onButton("left", "down")
            case .changed:
                if dragActive, let point = normalized(gesture, clamp: true) {
                    parent.onMove(point)
                }
            case .ended, .cancelled, .failed:
                if dragActive {
                    if let point = normalized(gesture, clamp: true) { parent.onMove(point) }
                    parent.onButton("left", "up")
                    dragActive = false
                }
            default:
                break
            }
        }

        @objc func handleScroll(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view else { return }
            switch gesture.state {
            case .began:
                wheelRemainder = 0
                lastScrollY = 0
            case .changed:
                let translation = gesture.translation(in: view)
                let delta = translation.y - lastScrollY
                lastScrollY = translation.y
                wheelRemainder += delta
                let step: CGFloat = 14
                while wheelRemainder <= -step {
                    parent.onWheel(-1)
                    wheelRemainder += step
                }
                while wheelRemainder >= step {
                    parent.onWheel(1)
                    wheelRemainder -= step
                }
            default:
                wheelRemainder = 0
                lastScrollY = 0
            }
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended, let point = normalized(gesture, clamp: false) else { return }
            parent.onMove(point)
            parent.onButton("left", "click")
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended, let point = normalized(gesture, clamp: false) else { return }
            parent.onMove(point)
            parent.onButton("left", "double")
        }

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began, let point = normalized(gesture, clamp: false) else { return }
            parent.onMove(point)
            parent.onButton("right", "click")
        }
    }
}

// MARK: - 扫码器

struct QRScannerView: UIViewControllerRepresentable {
    var onScan: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> ScannerController {
        let vc = ScannerController()
        vc.onScan = onScan
        vc.onDismiss = { dismiss() }
        return vc
    }

    func updateUIViewController(_ vc: ScannerController, context: Context) {}
}

final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onScan: ((String) -> Void)?
    var onDismiss: (() -> Void)?
    private let session = AVCaptureSession()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            unavailable()
            return
        }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        if session.canAddOutput(output) {
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
        }
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        view.layer.addSublayer(preview)

        let close = UIButton(type: .system)
        close.setTitle("取消", for: .normal)
        close.setTitleColor(.white, for: .normal)
        close.titleLabel?.font = .systemFont(ofSize: 17, weight: .medium)
        close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        close.frame = CGRect(x: 20, y: 50, width: 80, height: 44)
        view.addSubview(close)

        DispatchQueue.global(qos: .userInitiated).async { self.session.startRunning() }
    }

    @objc private func closeTapped() {
        session.stopRunning()
        onDismiss?()
    }

    private func unavailable() {
        let label = UILabel()
        label.text = "相机不可用，请返回用「输配对码」"
        label.textColor = .white
        label.textAlignment = .center
        label.numberOfLines = 0
        label.frame = view.bounds
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(label)
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput,
                        didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let value = obj.stringValue, !value.isEmpty else { return }
        session.stopRunning()
        onScan?(value)
    }
}

// MARK: - 相册选择 + 抽帧

func extractVideoFrames(from url: URL, fps: Int = 1, maxFrames: Int = 30) -> [Data] {
    let asset = AVURLAsset(url: url)
    let seconds = CMTimeGetSeconds(asset.duration)
    guard seconds.isFinite, seconds > 0 else { return [] }
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 1280, height: 1280)
    var frames: [Data] = []
    let count = min(maxFrames, max(1, Int(seconds)))
    for i in 0..<count {
        let time = CMTime(seconds: Double(i), preferredTimescale: 600)
        if let cg = try? generator.copyCGImage(at: time, actualTime: nil) {
            if let data = UIImage(cgImage: cg).jpegData(compressionQuality: 0.7) {
                frames.append(data)
            }
        }
        if frames.count >= maxFrames { break }
    }
    return frames
}

struct MediaPicker: UIViewControllerRepresentable {
    var onPick: ([PHPickerResult]) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .any(of: [.images, .videos])
        config.selectionLimit = 1
        let vc = PHPickerViewController(configuration: config)
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let parent: MediaPicker
        init(_ parent: MediaPicker) { self.parent = parent }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            parent.onPick(results)
        }
    }
}
