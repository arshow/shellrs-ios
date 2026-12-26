import ShellRSCore
import SwiftUI

/// tmux beside a terminal or under it, as the desktop's right sidebar has
/// it: the host's sessions, a tap taking the terminal into one. Under the
/// terminal it goes then, for the session to have the screen.
struct TmuxPane: View {
    @Bindable var tmux: TmuxModel
    let session: TerminalSession
    let place: ToolPlace
    let close: () -> Void
    @State private var naming: Naming?
    @State private var asked: Asked?

    /// What the name form is for: a new session, or one to rename.
    private struct Naming: Identifiable {
        let session: TmuxSession?
        let read: TmuxModel.Read
        var id: String { session?.id ?? "" }
    }

    var body: some View {
        let connected = session.state == .connected
        ToolPage(title: SideTool.tmux.title, subtitle: tmux.read.map(Self.heading), notice: $tmux.notice, close: close) {
            Button("退出当前会话", systemImage: "rectangle.portrait.and.arrow.right", action: tmux.detach)
                .disabled(!connected || tmux.read?.client == nil)
            Button("新建 tmux 会话", systemImage: "plus") {
                if let read = tmux.read { naming = Naming(session: nil, read: read) }
            }
                .disabled(!connected || tmux.read == nil)
            RefreshButton(reading: tmux.reading) { tmux.refresh() }
        } content: {
            ToolContent(read: tmux.read, unread: tmux.unread, icon: SideTool.tmux.icon, words: Self.words) { read in
                if read.sessions.isEmpty {
                    ContentUnavailableView {
                        Label("没有 tmux 会话", systemImage: SideTool.tmux.icon)
                    } description: {
                        Text("会话里的程序在手机断线后继续运行，重新连接后可以接着用。")
                    }
                } else {
                    List(read.sessions, id: \.id) { each in
                        row(each, read: read)
                    }
                    .listStyle(.plain)
                }
            }
        }
        .task(id: connected) { tmux.refresh() }
        .sheet(item: $naming) { naming in
            NameForm(tmux: tmux, renaming: naming.session) { name in
                if let old = naming.session {
                    if name != old.name { tmux.rename(old, to: name, expected: naming.read) }
                } else {
                    tmux.start(name.isEmpty ? nil : name, expected: naming.read, entered: entered)
                }
            }
            .presentationDetents([.medium, .large])
        }
        .asks($asked)
        .problemAlert($tmux.problem)
    }

    /// The version, and whose sessions they are when not the login's.
    private static func heading(_ read: TmuxModel.Read) -> String {
        [read.version, read.user?.name].compactMap(\.self).joined(separator: " · ")
    }

    private func entered() {
        if place == .docked { close() }
    }

    static func words(_ problem: ToolProblem) -> String {
        switch problem {
        case .notConnected: String(localized: "终端没有连接。连接后这里显示主机上的 tmux 会话。")
        case .missing: String(localized: "远端未安装 tmux")
        case .unsupported: String(localized: "暂不支持这台主机上的 tmux。")
        case .failed(let why): why
        }
    }

    /// A session: its name, marked when the terminal is in it, over how many
    /// are attached, its windows and its folder.
    private func row(_ each: TmuxSession, read: TmuxModel.Read) -> some View {
        let current = each.id == read.current
        return HStack(spacing: 8) {
            Button {
                tmux.attach(each, expected: read, entered: entered)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(verbatim: each.name)
                            .lineLimit(1)
                        if current {
                            StateTag(String(localized: "当前"), .accentColor)
                        }
                    }
                    HStack(spacing: 8) {
                        if each.attached > 0 {
                            StateTag(String(localized: "已连接 \(Int(each.attached))"), .green)
                        } else {
                            StateTag(String(localized: "tmux.detached", defaultValue: "未连接"), .secondary)
                        }
                        Text(verbatim: Self.summary(each))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Menu {
                actions(each, read: read)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Text("更多"))
        }
        .contextMenu { actions(each, read: read) }
    }

    @ViewBuilder
    private func actions(_ each: TmuxSession, read: TmuxModel.Read) -> some View {
        let current = each.id == read.current
        if !current {
            Button(
                String(localized: "tmux.attach", defaultValue: "连接"),
                systemImage: "rectangle.portrait.and.arrow.forward"
            ) {
                tmux.attach(each, expected: read, entered: entered)
            }
        }
        Button("重命名", systemImage: "pencil") { naming = Naming(session: each, read: read) }
        Button("结束会话", systemImage: "xmark.circle", role: .destructive) {
            asked = Asked(
                title: String(localized: "结束 tmux 会话“\(each.name)”？"),
                message: current
                    ? String(localized: "终端正在这个会话里，结束后回到 shell。会话里运行的程序都会被结束。")
                    : String(localized: "会话里运行的程序都会被结束。"),
                button: String(localized: "结束会话")
            ) { tmux.kill(each, expected: read) }
        }
    }

    private static func summary(_ each: TmuxSession) -> String {
        [String(localized: "\(Int(each.windows)) 个窗口"), each.path]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// 新建 and 重命名: a session's name.
private struct NameForm: View {
    let tmux: TmuxModel
    let renaming: TmuxSession?
    let named: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var problem: String?
    @FocusState private var typing: Bool

    init(tmux: TmuxModel, renaming: TmuxSession?, named: @escaping (String) -> Void) {
        self.tmux = tmux
        self.renaming = renaming
        self.named = named
        _name = State(initialValue: renaming?.name ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledTextField("名称", text: $name, prompt: Text("例如 train"))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .focused($typing)
                        .onSubmit(confirm)
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if let problem {
                            Text(verbatim: problem).foregroundStyle(.red)
                        }
                        Text(
                            verbatim: renaming == nil
                                ? String(localized: "留空时由 tmux 编号。只能用字母、数字、- 和 _。")
                                : String(localized: "只能用字母、数字、- 和 _。"))
                    }
                }
            }
            .onChange(of: name) { problem = nil }
            .onAppear { typing = true }
            .navigationTitle(
                renaming == nil ? String(localized: "新建 tmux 会话") : String(localized: "重命名 tmux 会话"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(renaming == nil ? String(localized: "tmux.create", defaultValue: "新建") : String(localized: "保存"), action: confirm)
                }
            }
        }
    }

    private func confirm() {
        let typed = name.trimmingCharacters(in: .whitespaces)
        // Its own name, which may be one that could not be given here, stays.
        problem = typed == renaming?.name ? nil : tmux.nameProblem(typed, renaming: renaming)
        if problem == nil {
            dismiss()
            named(typed)
        }
    }
}
