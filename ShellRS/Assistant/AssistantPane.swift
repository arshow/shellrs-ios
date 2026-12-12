import GameController
import ShellRSCore
import SwiftUI
import UIKit

/// The conversation beside a terminal, as the desktop's right sidebar has
/// it, or over the terminal where the two do not fit side by side: the
/// messages, the calls the model made and the ones it waits for the user
/// on, and the box to ask in, with the conversation's 批准方式, its model
/// and what it took. Its tools act on the terminal's host.
struct AssistantPane: View {
    let session: TerminalSession

    @Environment(AppModel.self) private var model
    @State private var showingHistory = false
    @State private var problem: String?
    @State private var link: URL?
    @FocusState private var typing: Bool

    var body: some View {
        let assistant = model.assistant
        let hosts = model.hosts
        let id = session.host.id
        let chat = session.openAssistant(assistant) { hosts.host(id) }
        let ready = assistant.enabled && !assistant.providers.isEmpty
        NavigationStack {
            Group {
                if !assistant.enabled {
                    ContentUnavailableView {
                        Label("AI 助手", systemImage: "sparkles")
                    } description: {
                        Text("AI 助手还没有启用。到「设置 › AI 助手」添加模型服务，再打开「启用 AI 助手」。")
                    } actions: {
                        Button("打开设置") {
                            model.openAssistantSettings()
                        }
                    }
                } else if assistant.providers.isEmpty {
                    ContentUnavailableView {
                        Label("AI 助手", systemImage: "sparkles")
                    } description: {
                        Text("还没有模型服务。添加一个，就能在这里问这台主机的事。")
                    } actions: {
                        Button("添加模型服务…") {
                            model.sheet = .aiProvider(.new)
                        }
                    }
                } else {
                    ConversationView(chat: chat, session: session) { problem = $0 }
                        // A tap on the conversation hides the keyboard, as
                        // dragging it down does; its buttons go first.
                        .contentShape(Rectangle())
                        .onTapGesture {
                            typing = false
                        }
                        .safeAreaInset(edge: .bottom, spacing: 0) {
                            Composer(chat: chat, connected: session.state == .connected, typing: $typing)
                        }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text(chat.title.isEmpty ? String(localized: "新对话") : chat.title)
                            .font(.headline)
                            .lineLimit(1)
                        Text(verbatim: session.host.title)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if ready {
                        Button("历史对话", systemImage: "clock.arrow.circlepath") {
                            showingHistory = true
                        }
                        Button("新建对话", systemImage: "square.and.pencil") {
                            chat.newConversation()
                        }
                        .disabled(chat.busy)
                    }
                    Button("完成") {
                        model.showsAssistant = false
                    }
                }
            }
        }
        // A link in an answer asks first: the model wrote it, maybe from
        // what is on the server.
        .environment(
            \.openURL,
            OpenURLAction { url in
                link = url
                return .handled
            }
        )
        .sheet(isPresented: $showingHistory) {
            HistorySheet(chat: chat)
        }
        .alert(
            "打开这个链接？", isPresented: Binding(get: { link != nil }, set: { if !$0 { link = nil } }),
            presenting: link
        ) { url in
            Button("打开") {
                UIApplication.shared.open(url)
            }
            Button("取消", role: .cancel) {}
        } message: { url in
            Text(verbatim: url.absoluteString)
        }
        .alert(
            "出错了", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } }),
            presenting: problem
        ) { _ in
            Button("好") {}
        } message: { problem in
            Text(verbatim: problem)
        }
    }
}

/// The messages, the answer streaming in, and how the turn stands; it
/// follows the latest until scrolled up.
private struct ConversationView: View {
    let chat: ChatModel
    let session: TerminalSession
    let onProblem: (String) -> Void
    @State private var follow = true

    private static let bottom = "bottom"

    var body: some View {
        let shown = chat.messages.filter { $0.role != .toolResults }
        let results = chat.results
        let asked = shown.filter { $0.role == .user }.count
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(shown, id: \.seq) { message in
                        switch message.role {
                        case .user:
                            UserBubble(text: message.text)
                        case .assistant:
                            Answer(
                                chat: chat, session: session, message: message, results: results,
                                onProblem: onProblem)
                        case .toolResults:
                            EmptyView()
                        }
                    }
                    if chat.busy, !chat.streaming.isEmpty || !chat.thinking.isEmpty {
                        Streaming(chat: chat)
                            .id(chat.streamKey)
                    }
                    Now(chat: chat)
                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottom)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .modifier(FollowsLatest(follow: $follow))
            // What the user just asked, or another conversation, is shown at
            // the bottom.
            .onChange(of: asked) { follow = true }
            .onChange(of: chat.conversation) { follow = true }
            // Following, whatever made the list longer: streamed words, a
            // call's card, a finished answer.
            .onChange(of: Growth(chat: chat, shown: shown.count), initial: true) {
                if follow {
                    proxy.scrollTo(Self.bottom, anchor: .bottom)
                }
            }
            .onChange(of: follow) {
                if follow {
                    withAnimation {
                        proxy.scrollTo(Self.bottom, anchor: .bottom)
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !follow {
                    Button("跳到最新", systemImage: "arrow.down") {
                        follow = true
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.circle)
                    .padding(12)
                }
            }
        }
    }

    /// What makes the conversation longer.
    private struct Growth: Equatable {
        let shown: Int
        let streaming: Int
        let thinking: Int
        let calls: [String]
        let busy: Bool
        let status: ChatModel.Status?

        @MainActor
        init(chat: ChatModel, shown: Int) {
            self.shown = shown
            streaming = chat.streaming.count
            thinking = chat.thinking.count
            calls = chat.calls.map { "\($0.key):\($0.value.phase)" }.sorted()
            busy = chat.busy
            status = chat.status
        }
    }
}

/// Stops following the latest once the user scrolls, and follows again
/// back at the bottom. iOS 17 has no way to tell, and always follows.
private struct FollowsLatest: ViewModifier {
    @Binding var follow: Bool

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content
                .onScrollPhaseChange { _, phase in
                    if phase == .interacting {
                        follow = false
                    }
                }
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentOffset.y + geometry.containerSize.height
                        >= geometry.contentSize.height - 24
                } action: { _, atBottom in
                    if atBottom {
                        follow = true
                    }
                }
        } else {
            content
        }
    }
}

/// What the user asked.
private struct UserBubble: View {
    let text: String

    var body: some View {
        HStack {
            Spacer(minLength: 40)
            Text(verbatim: text)
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 16))
        }
    }
}

/// A model's answer: its words, then the calls it made, each with how it
/// went.
private struct Answer: View {
    let chat: ChatModel
    let session: TerminalSession
    let message: AssistantMessage
    let results: [String: AssistantToolResult]
    let onProblem: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                MarkdownText(text: message.text)
            }
            ForEach(message.calls, id: \.id) { call in
                CallRow(
                    chat: chat, session: session, tool: call, result: results[call.id],
                    onProblem: onProblem)
            }
        }
    }
}

/// A call the model made: what it does in a line, how it went; tapped, the
/// command and what came back. Asked about, its card.
private struct CallRow: View {
    let chat: ChatModel
    let session: TerminalSession
    let tool: AssistantToolCall
    let result: AssistantToolResult?
    let onProblem: (String) -> Void
    @State private var expanded = false

    var body: some View {
        let live = chat.calls[tool.id]
        if let call = live?.call ?? callOf(tool) {
            let asking = live?.phase == .asking ? live : nil
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    expanded.toggle()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: call.symbol)
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                        Text(verbatim: call.summary)
                            .font(call.isCommand ? Self.mono : .footnote)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 4)
                        CallState(live: live, result: result)
                        if asking == nil {
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .allowsHitTesting(asking == nil)
                if let asking {
                    ApprovalCard(
                        chat: chat, session: session, id: tool.id, live: asking, onProblem: onProblem)
                } else if expanded {
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        switch call {
                        case .runCommand(let command, let cwd, _):
                            Text(verbatim: "$ " + (cwd.map { "cd -- '\($0)' && " } ?? "") + command)
                                .font(Self.mono)
                        case .readFile(let path):
                            Text(verbatim: path)
                                .font(Self.mono)
                        case .readTerminal:
                            EmptyView()
                        }
                        if let output = result?.output.trimmingTrailingWhitespace, !output.isEmpty {
                            ScrollView(.horizontal) {
                                Text(verbatim: output)
                                    .font(Self.mono)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .textSelection(.enabled)
                    .padding(10)
                }
            }
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    static let mono = Font.system(.footnote, design: .monospaced)
}

/// How a call stands, in a word or a spinner.
private struct CallState: View {
    let live: ChatModel.LiveCall?
    let result: AssistantToolResult?

    var body: some View {
        if let status = result?.status {
            switch status {
            case .ok:
                Text("完成").font(.caption).foregroundStyle(.secondary)
            case .error:
                Text("失败").font(.caption).foregroundStyle(.red)
            case .denied:
                Text("已拒绝").font(.caption).foregroundStyle(.secondary)
            case .cancelled:
                Text("已取消").font(.caption).foregroundStyle(.secondary)
            }
        } else if live?.phase == .asking {
            Text("等你确认").font(.caption).foregroundStyle(.orange)
        } else if live?.phase == .running {
            ProgressView()
                .controlSize(.mini)
        }
    }
}

/// What the model would run or read, asked about: where, what, whether it
/// may do harm, and the user's answers.
private struct ApprovalCard: View {
    let chat: ChatModel
    let session: TerminalSession
    let id: String
    let live: ChatModel.LiveCall
    let onProblem: (String) -> Void

    var body: some View {
        let call = live.call
        let kinds: [String]? =
            if case .runCommand(let command, _, _) = call {
                assistantCommandKinds(command: command)
            } else {
                nil
            }
        VStack(alignment: .leading, spacing: 8) {
            Text("\(session.host.title) · 后台执行，另开一个通道，不打扰终端")
                .font(.caption)
                .foregroundStyle(.secondary)
            if case .runCommand(_, let cwd?, _) = call {
                Text("目录：\(cwd)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(verbatim: call.subject)
                .font(CallRow.mono)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 8))
            if live.dangerous {
                Label {
                    Text(
                        call.isFile
                            ? String(localized: "这个文件可能有密码、密钥这类机密，请看清再读取。")
                            : String(localized: "这条命令可能删除、改写或停止服务器上的东西，请看清再执行。"))
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .font(.footnote)
                .foregroundStyle(.orange)
            }
            HStack {
                Button(call.isFile ? String(localized: "读取") : String(localized: "执行")) {
                    chat.approve(id, remember: false)
                }
                .buttonStyle(.borderedProminent)
                Button("拒绝", role: .destructive) {
                    chat.deny(id)
                }
                .buttonStyle(.bordered)
            }
            Button {
                chat.approve(id, remember: true)
            } label: {
                Text(
                    call.isFile
                        ? String(localized: "读取，本对话不再问这个文件")
                        : kinds != nil
                            ? String(localized: "执行，本对话不再问相似命令")
                            : String(localized: "执行，本对话不再问这条命令")
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            if call.isCommand {
                Button {
                    if let problem = chat.insert(id) {
                        onProblem(problem)
                    }
                } label: {
                    Text("插入终端")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(session.state != .connected)
            }
            if let kinds, !kinds.isEmpty {
                Text("之后本对话里的 \(kinds.joined(separator: String(localized: "、"))) 命令都直接执行")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding([.horizontal, .bottom], 10)
    }
}

/// The answer streaming in, and its reasoning folded.
private struct Streaming: View {
    let chat: ChatModel
    @State private var reasoning = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !chat.thinking.isEmpty {
                DisclosureGroup("推理过程", isExpanded: $reasoning) {
                    Text(verbatim: chat.thinking)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            if !chat.streaming.isEmpty {
                MarkdownText(text: chat.streaming)
            }
        }
    }
}

/// How the turn stands: waiting for words, retrying, ended or failed.
private struct Now: View {
    let chat: ChatModel
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if chat.busy, chat.streaming.isEmpty, !chat.calls.values.contains(where: { $0.phase == .asking })
            {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在思考…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            switch chat.status {
            case .retrying(let attempt, let of):
                Text("重试中（\(String(attempt))/\(String(of))）…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            case .ended(_, let text):
                Text(verbatim: text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if chat.status?.canContinue == true {
                    Button(ChatModel.goOnWords) {
                        chat.goOn()
                    }
                    .buttonStyle(.bordered)
                    .disabled(!chat.canSend)
                }
            case .failed(let text, let keyRejected):
                Text(verbatim: text)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                if keyRejected, let provider = chat.model?.provider {
                    Button("编辑模型服务") {
                        model.sheet = .aiProvider(.edit(provider))
                    }
                    .buttonStyle(.bordered)
                }
            case nil:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The box to ask in, as the desktop's (after Codex's): 批准方式 and the
/// model under it, then what the conversation took.
private struct Composer: View {
    let chat: ChatModel
    let connected: Bool
    let typing: FocusState<Bool>.Binding
    @State private var askingFullAccess = false
    @State private var showingUsage = false

    var body: some View {
        @Bindable var chat = chat
        let usage = chat.usage
        let total = usage.input + usage.output + usage.cacheRead + usage.cacheWrite
        VStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 8) {
                TextField("问问这台主机的事…", text: $chat.draft, axis: .vertical)
                    .lineLimit(1...6)
                    .focused(typing)
                    .disabled(!connected)
                HStack(spacing: 8) {
                    approvalMenu
                    Spacer(minLength: 4)
                    modelMenu
                    if chat.busy {
                        Button("停止", systemImage: "stop.fill") {
                            chat.stop()
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.circle)
                        .controlSize(.small)
                    } else {
                        Button(
                            String(localized: "assistant.send", defaultValue: "发送", comment: "Sends the question"),
                            systemImage: "arrow.up"
                        ) {
                            if chat.send(chat.draft) {
                                chat.draft = ""
                                // The answer gets the room; typing on a
                                // keyboard attached goes on.
                                if GCKeyboard.coalesced == nil {
                                    typing.wrappedValue = false
                                }
                            }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.circle)
                        .controlSize(.small)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(
                            chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || !connected || !chat.canSend)
                    }
                }
            }
            .padding(10)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
            HStack {
                if !connected {
                    Text("终端没有连接，连上后才能问")
                        .lineLimit(1)
                }
                Spacer()
                if total > 0 || chat.usageUnknown {
                    Button {
                        showingUsage = true
                    } label: {
                        Text(
                            chat.usageUnknown && total == 0
                                ? String(localized: "这个模型服务没有返回用量")
                                : String(localized: "\(tokens(total)) tokens"))
                    }
                    .buttonStyle(.plain)
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 6)
        .background(.bar)
        .alert("改为完全访问权限？", isPresented: $askingFullAccess) {
            Button("改为完全访问权限", role: .destructive) {
                chat.setApproval(.fullAccess)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("模型执行任何命令、读取任何文件都不再询问，包括删除文件、停止服务和重启。服务器上的内容可能诱导模型做这些事。")
        }
        .alert("用量", isPresented: $showingUsage) {
            Button("好") {}
        } message: {
            Text(verbatim: usageLines.joined(separator: "\n"))
        }
    }

    /// 批准方式's three, each with what it means, 完全访问权限 in the colour
    /// of harm.
    private var approvalMenu: some View {
        Menu {
            Picker(
                "应如何批准 AI 助手的操作？",
                selection: Binding(
                    get: { chat.approval },
                    set: { approval in
                        if approval == .fullAccess, chat.approval != .fullAccess {
                            askingFullAccess = true
                        } else {
                            chat.setApproval(approval)
                        }
                    })
            ) {
                ForEach(Approval.all, id: \.self) { approval in
                    Label {
                        Text(verbatim: approval.label)
                        Text(verbatim: approval.note)
                    } icon: {
                        Image(systemName: approval.symbol)
                    }
                    .tag(approval)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label(chat.approval.label, systemImage: chat.approval.symbol)
                .font(.caption)
                .foregroundStyle(chat.approval == .fullAccess ? Color.red : Color.secondary)
                .lineLimit(1)
        }
    }

    /// Each model service's models under its name, the one used checked.
    private var modelMenu: some View {
        let chosen = chat.model
        return Menu {
            ForEach(chat.choices, id: \.provider.publicId) { group in
                Section(group.provider.name) {
                    ForEach(group.models, id: \.model) { choice in
                        Button {
                            chat.choose(choice)
                        } label: {
                            if choice.isSame(as: chosen) {
                                Label(choice.model, systemImage: "checkmark")
                            } else {
                                Text(verbatim: choice.model)
                            }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 2) {
                Text(verbatim: chosen?.model ?? "")
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .imageScale(.small)
            }
            .font(.caption)
            .frame(maxWidth: 180, alignment: .trailing)
        }
        .disabled(chat.busy)
    }

    private var usageLines: [String] {
        let usage = chat.usage
        var lines: [String] = []
        if chat.usageUnknown {
            lines.append(String(localized: "这个模型服务没有返回用量"))
        }
        lines.append(
            String(
                localized:
                    "输入 \(tokens(usage.input)) · 输出 \(tokens(usage.output)) · 缓存读取 \(tokens(usage.cacheRead)) · 缓存写入 \(tokens(usage.cacheWrite))"
            ))
        if let context = chat.context {
            lines.append(String(localized: "上下文 \(tokens(context.used)) / \(tokens(context.window))"))
        }
        return lines
    }
}

/// This host's saved conversations: tap one to go on with it.
private struct HistorySheet: View {
    let chat: ChatModel
    @Environment(\.dismiss) private var dismiss
    @State private var conversations: [ConversationInfo] = []
    @State private var deleting: ConversationInfo?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            List {
                ForEach(conversations, id: \.publicId) { info in
                    Button {
                        chat.open(info)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(info.title.isEmpty ? String(localized: "（未命名）") : info.title)
                                .foregroundStyle(Color.primary)
                                .lineLimit(2)
                            Text(verbatim: "\(info.model) · \(Self.date(info.updatedMs))")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .disabled(chat.busy)
                    .swipeActions {
                        Button("删除", role: .destructive) {
                            deleting = info
                        }
                    }
                }
            }
            .overlay {
                if conversations.isEmpty {
                    ContentUnavailableView("这台主机还没有对话", systemImage: "bubble.left.and.bubble.right")
                }
            }
            .navigationTitle("历史对话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
            .confirmation(
                Text(
                    "删除对话「\(deleting.map { $0.title.isEmpty ? String(localized: "（未命名）") : $0.title } ?? "")」？"
                ),
                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                presenting: deleting
            ) { info in
                Button("删除", role: .destructive) {
                    do {
                        try chat.delete(info)
                    } catch {
                        failure = Describe.assistant(error)
                    }
                    conversations = chat.history()
                }
            } message: { _ in
                Text("只删除这台设备上的这个对话，不能恢复。")
            }
            .alert(
                "出错了", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }),
                presenting: failure
            ) { _ in
                Button("好") {}
            } message: { failure in
                Text(verbatim: failure)
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            conversations = chat.history()
        }
    }

    private static func date(_ milliseconds: Int64) -> String {
        Date(timeIntervalSince1970: Double(milliseconds) / 1000)
            .formatted(date: .abbreviated, time: .shortened)
    }
}

extension AssistantCall {
    var isCommand: Bool {
        if case .runCommand = self { return true }
        return false
    }

    var isFile: Bool {
        if case .readFile = self { return true }
        return false
    }

    var symbol: String {
        switch self {
        case .readTerminal: "terminal"
        case .runCommand: "chevron.left.forwardslash.chevron.right"
        case .readFile: "doc.text"
        }
    }

    /// What it does, in a line.
    var summary: String {
        switch self {
        case .readTerminal(let lines):
            String(localized: "读取终端最后 \(Int(lines)) 行")
        case .runCommand(let command, _, _):
            "$ " + (command.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? "")
        case .readFile(let path):
            String(localized: "读取文件 \(path)")
        }
    }

    /// The command it runs or the file it reads, whole.
    var subject: String {
        switch self {
        case .readTerminal: ""
        case .runCommand(let command, _, _): command
        case .readFile(let path): path
        }
    }
}

/// A call as the conversation saved it: its input is the model's JSON.
func callOf(_ tool: AssistantToolCall) -> AssistantCall? {
    guard let data = tool.input.data(using: .utf8),
        let input = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    else {
        return nil
    }
    func number(_ key: String) -> Int? {
        (input[key] as? NSNumber)?.intValue
    }
    switch tool.name {
    case "read_terminal":
        return .readTerminal(lines: UInt32(clamping: number("lines") ?? 200))
    case "run_command":
        guard let command = input["command"] as? String else { return nil }
        return .runCommand(
            command: command, cwd: input["cwd"] as? String,
            timeoutSeconds: UInt64(clamping: number("timeout") ?? 60))
    case "read_file":
        guard let path = input["path"] as? String else { return nil }
        return .readFile(path: path)
    default:
        return nil
    }
}

/// Tokens as the desktop counts them: 950, 12.3K, 1.2M.
func tokens(_ count: UInt64) -> String {
    func short(_ value: Double, _ unit: String) -> String {
        let text = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value)
        return (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + unit
    }
    if count < 1_000 {
        return String(count)
    }
    if count < 1_000_000 {
        return short(Double(count) / 1_000, "K")
    }
    return short(Double(count) / 1_000_000, "M")
}
