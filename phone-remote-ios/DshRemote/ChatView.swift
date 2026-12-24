import SwiftUI

struct ChatView: View {
    let row: SessionRow
    @EnvironmentObject var store: Store
    @StateObject private var vm: ChatViewModel
    @State private var draft = ""
    @State private var showModels = false
    @State private var currentModel: String

    init(row: SessionRow) {
        self.row = row
        // Store is injected via environment in parent; placeholder replaced in onAppear if needed.
        _vm = StateObject(wrappedValue: ChatViewModel(sessionId: row.id, store: Store.shared))
        _currentModel = State(initialValue: row.modelLabel)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let banner = vm.banner {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(banner).font(.footnote)
                    Spacer()
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(Color.orange.opacity(0.18))
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if vm.hasMore {
                            Button(vm.loadingOlder ? "加载中…" : "加载更早的消息") {
                                Task { await vm.loadOlder() }
                            }
                            .font(.footnote)
                            .frame(maxWidth: .infinity)
                        }
                        ForEach(vm.items) { item in
                            ChatItemView(item: item).id(item.id)
                        }
                        if !vm.streamingText.isEmpty {
                            HStack(alignment: .top, spacing: 8) {
                                AvatarDot()
                                MarkdownText(text: vm.streamingText)
                                    .padding(12)
                                    .background(Color.white.opacity(0.07),
                                                in: RoundedRectangle(cornerRadius: 16))
                                Spacer(minLength: 30)
                            }
                            .id("streaming")
                        } else if vm.isRunning {
                            HStack(spacing: 8) {
                                AvatarDot()
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text("正在干活…").font(.footnote).foregroundStyle(.secondary)
                                }
                                .padding(12)
                                .background(Color.white.opacity(0.07),
                                            in: RoundedRectangle(cornerRadius: 16))
                                Spacer()
                            }
                            .id("running")
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 14).padding(.vertical, 14)
                }
                .scrollDismissesKeyboard(.interactively)
                .refreshable { await vm.loadPage() }
                .onChange(of: vm.items.count) { _ in
                    withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .onChange(of: vm.streamingText) { _ in
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
                .onAppear {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
            Divider()
            inputBar
        }
        .navigationTitle(row.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showModels = true } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "cpu")
                        if !currentModel.isEmpty {
                            Text(currentModel).font(.caption).lineLimit(1)
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showModels) {
            ModelPicker(current: currentModel) { option in
                Task {
                    if await vm.selectModel(option) { currentModel = option.name }
                }
            }
            .environmentObject(store)
        }
        .task { await vm.start() }
        .onDisappear { vm.stop() }
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("发消息给 DSH…", text: $draft, axis: .vertical)
                .lineLimit(1...6)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 20))
            if vm.isRunning {
                Button {
                    Task { await vm.cancelTurn() }
                } label: {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 32)).foregroundStyle(.red)
                }
            }
            Button {
                let text = draft
                draft = ""
                Task { await vm.send(text) }
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(draft.trimmingCharacters(in: .whitespaces).isEmpty ? Color.secondary : Color.blue)
            }
            .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(.bar)
    }
}

struct AvatarDot: View {
    var body: some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [.blue, .teal],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 28, height: 28)
            Image(systemName: "terminal.fill").font(.system(size: 12)).foregroundStyle(.white)
        }
    }
}

struct ChatItemView: View {
    let item: ChatItem
    @State private var expanded = false

    var body: some View {
        switch item.kind {
        case .user:
            HStack {
                Spacer(minLength: 44)
                Text(item.text)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Color.blue.opacity(0.9), in: RoundedRectangle(cornerRadius: 18))
                    .foregroundStyle(.white)
                    .textSelection(.enabled)
            }
        case .assistant:
            HStack(alignment: .top, spacing: 8) {
                AvatarDot()
                MarkdownText(text: item.text)
                    .padding(12)
                    .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
                    .textSelection(.enabled)
                Spacer(minLength: 24)
            }
        case .thinking:
            DisclosureGroup(isExpanded: $expanded) {
                Text(item.text).font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Label("思考过程", systemImage: "brain").font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.leading, 36)
        case .toolCall, .toolResult:
            VStack(alignment: .leading, spacing: 6) {
                Button { withAnimation { expanded.toggle() } } label: {
                    HStack(spacing: 7) {
                        Image(systemName: item.kind == .toolCall ? "wrench.and.screwdriver" : "checkmark.circle")
                            .foregroundStyle(item.kind == .toolCall ? .orange : .green)
                        Text(item.kind == .toolCall ? "调用工具 \(item.text)" : item.text)
                            .font(.footnote).fontWeight(.medium)
                        Spacer()
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                if expanded && !item.detail.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(item.detail)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 220)
                }
            }
            .padding(11)
            .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 13))
            .padding(.leading, 36)
        case .error:
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                Text(item.text).font(.footnote).foregroundStyle(.red)
                Spacer()
            }
            .padding(11)
            .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 13))
        case .notice:
            Text(item.text).font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }
}

/// Lightweight markdown: paragraphs, headings, code fences, inline code/bold/links.
struct MarkdownText: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                if block.isCode {
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(block.text)
                            .font(.system(.footnote, design: .monospaced))
                            .padding(10)
                    }
                    .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
                } else if block.isHeading {
                    Text(inline(block.text)).font(.headline)
                } else {
                    Text(inline(block.text)).font(.body)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private struct Block { var text: String; var isCode = false; var isHeading = false }
    private var blocks: [Block] {
        var out: [Block] = []
        var inCode = false
        var buf: [String] = []
        func flush(code: Bool) {
            let t = buf.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { out.append(Block(text: t, isCode: code)) }
            buf = []
        }
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix("```") {
                flush(code: inCode)
                inCode.toggle()
                continue
            }
            if !inCode && line.hasPrefix("#") {
                flush(code: false)
                out.append(Block(text: line.drop(while: { $0 == "#" || $0 == " " }).description, isHeading: true))
                continue
            }
            buf.append(line)
        }
        flush(code: inCode)
        return out.isEmpty ? [Block(text: text)] : out
    }

    private func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s,
                               options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
        ?? AttributedString(s)
    }
}

struct ModelPicker: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    let current: String
    let onPick: (ModelOption) -> Void

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.groups) { group in
                    Section(group.name) {
                        ForEach(group.models) { m in
                            Button {
                                onPick(m)
                                dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(m.name).foregroundStyle(.primary)
                                        Text(m.model).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if m.name == current || m.model == current {
                                        Image(systemName: "checkmark").foregroundStyle(.blue)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("选模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .task { if store.groups.isEmpty { await store.refreshCatalog() } }
        }
    }
}
