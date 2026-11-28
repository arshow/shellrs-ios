import SwiftUI

/// The tmux sessions on the host of the terminal beside or under this pane.
struct TmuxPane: View {
    let session: TerminalSession
    @Environment(AppModel.self) private var model
    @State private var nameEditor: TmuxNameEditor.Kind?
    @State private var endingSession: TmuxSessionInfo?

    private var tmux: TmuxModel { session.tmux }
    private var connected: Bool { session.state == .connected }

    var body: some View {
        NavigationStack {
            List {
                if let error = tmux.actionError, connected {
                    HStack {
                        Label(error, systemImage: "exclamationmark.circle")
                            .foregroundStyle(.red)
                        Spacer()
                        Button("关闭", systemImage: "xmark") { tmux.clearActionError() }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                    }
                    .font(.callout)
                }
                content
            }
            .listStyle(.insetGrouped)
            .navigationTitle("tmux")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark") { model.showsTmux = false }
                        .labelStyle(.iconOnly)
                }
                ToolbarItem(placement: .primaryAction) {
                    if tmux.isBusy {
                        ProgressView()
                    } else {
                        Button("刷新", systemImage: "arrow.clockwise") {
                            Task { await tmux.refresh() }
                        }
                        .labelStyle(.iconOnly)
                        .disabled(!connected)
                    }
                }
            }
            .refreshable { if connected { await tmux.refresh() } }
        }
        .task(id: connected) {
            if connected { await tmux.refresh() }
        }
        .sheet(item: $nameEditor) { editor in
            TmuxNameEditor(kind: editor, names: sessionNames) { name in
                switch editor {
                case .create:
                    perform(.create(name), returnsToTerminal: true)
                case .rename(let entry):
                    if let name { perform(.rename(entry, to: name)) }
                }
            }
        }
        .confirmation(
            Text("结束 tmux 会话？"),
            isPresented: Binding(
                get: { endingSession != nil }, set: { if !$0 { endingSession = nil } }),
            presenting: endingSession
        ) { entry in
            Button("结束会话", role: .destructive) { perform(.kill(entry)) }
        } message: { entry in
            Text("“\(entry.name)”中的所有程序都会退出。")
        }
        .onChange(of: connected) { _, connected in
            if !connected {
                nameEditor = nil
                endingSession = nil
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch session.state {
        case .connecting:
            ProgressView("正在连接终端…")
        case .closed:
            Label("已断开连接", systemImage: "bolt.slash")
                .foregroundStyle(.secondary)
        case .connected:
            switch tmux.state {
            case .idle, .loading:
                ProgressView()
                    .frame(maxWidth: .infinity)
            case .ready(let snapshot):
                sessions(snapshot)
            case .missing:
                Label("主机未安装 tmux", systemImage: "terminal")
                    .foregroundStyle(.secondary)
            case .unsupported:
                Label("主机不支持 tmux 面板", systemImage: "terminal")
                    .foregroundStyle(.secondary)
            case .failed(let message):
                VStack(alignment: .leading, spacing: 5) {
                    Label("无法读取 tmux 会话", systemImage: "exclamationmark.circle")
                    Text(verbatim: message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func sessions(_ snapshot: TmuxSnapshot) -> some View {
        Group {
            Section {
                Text(verbatim: snapshot.version)
                    .font(.footnote.monospaced())
                    .foregroundStyle(.secondary)
                Button("新建会话", systemImage: "plus") {
                    session.surface.dismissInput()
                    nameEditor = .create
                }
                Button("退出当前", systemImage: "rectangle.portrait.and.arrow.right") {
                    perform(.detach)
                }
                .disabled(snapshot.client == nil)
            }
            .disabled(tmux.isBusy)
            Section {
                if snapshot.sessions.isEmpty {
                    Text("没有 tmux 会话")
                        .foregroundStyle(.secondary)
                }
                ForEach(snapshot.sessions) { entry in
                    row(entry, isCurrent: snapshot.current == entry.id)
                }
            }
            .disabled(tmux.isBusy)
        }
    }

    private func row(_ entry: TmuxSessionInfo, isCurrent: Bool) -> some View {
        HStack(spacing: 10) {
            Button {
                perform(.attach(entry), returnsToTerminal: true)
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: entry.name)
                            .font(.headline)
                            .foregroundStyle(.primary)
                        ViewThatFits(in: .horizontal) {
                            HStack { counts(entry) }
                            VStack(alignment: .leading) { counts(entry) }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        if !entry.path.isEmpty {
                            Text(verbatim: entry.path)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: isCurrent ? "checkmark.circle.fill" : "arrow.right.circle")
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(isCurrent)
            .accessibilityHint(isCurrent ? Text("当前会话") : Text("连接到 \(entry.name)"))
            Menu {
                Button("重命名", systemImage: "pencil") {
                    session.surface.dismissInput()
                    nameEditor = .rename(entry)
                }
                Button("结束会话", systemImage: "trash", role: .destructive) {
                    session.surface.dismissInput()
                    endingSession = entry
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .imageScale(.large)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Text("会话操作"))
        }
    }

    @ViewBuilder
    private func counts(_ entry: TmuxSessionInfo) -> some View {
        Label("\(entry.windows) 个窗口", systemImage: "rectangle.on.rectangle")
            .fixedSize()
        Label("\(entry.attached) 个客户端", systemImage: "person.2")
            .fixedSize()
    }

    private var sessionNames: [String] {
        guard case .ready(let snapshot) = tmux.state else { return [] }
        return snapshot.sessions.map(\.name)
    }

    private func perform(_ action: TmuxModel.Action, returnsToTerminal: Bool = false) {
        Task {
            guard await tmux.perform(action), returnsToTerminal,
                  model.shownSession === session, model.showsTmux
            else { return }
            if model.inspectorCoversTerminal {
                model.showsTmux = false
            }
            session.surface.focusForKeyboard()
        }
    }
}

private struct TmuxNameEditor: View {
    enum Kind: Identifiable {
        case create
        case rename(TmuxSessionInfo)

        var id: String {
            switch self {
            case .create: "new"
            case .rename(let session): session.id
            }
        }

        var existingName: String? {
            if case .rename(let session) = self { return session.name }
            return nil
        }
    }

    let kind: Kind
    let names: [String]
    let submit: (String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @FocusState private var editing: Bool

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var validation: LocalizedStringKey? {
        guard trimmedName != kind.existingName else { return nil }
        if !trimmedName.isEmpty, !TmuxCommand.validName(trimmedName) {
            return "名称最多 64 个字符，只能使用字母、数字、连字符和下划线，且不能以连字符开头"
        }
        return names.contains(trimmedName) ? "已有同名会话" : nil
    }

    private var canSubmit: Bool {
        validation == nil && (kind.existingName == nil || (!trimmedName.isEmpty && trimmedName != kind.existingName))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($editing)
                        .submitLabel(.done)
                        .onSubmit(save)
                } footer: {
                    if let validation {
                        Text(validation).foregroundStyle(.red)
                    } else if kind.existingName == nil {
                        Text("名称留空时由 tmux 自动编号")
                    }
                }
            }
            .navigationTitle(kind.existingName == nil ? Text("新建会话") : Text("重命名会话"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: save) {
                        if kind.existingName == nil { Text("新建") } else { Text("重命名") }
                    }
                    .disabled(!canSubmit)
                }
            }
            .onAppear {
                name = kind.existingName ?? ""
                editing = true
            }
        }
    }

    private func save() {
        guard canSubmit else { return }
        dismiss()
        submit(trimmedName.isEmpty ? nil : trimmedName)
    }
}
