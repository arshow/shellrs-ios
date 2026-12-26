import ShellRSCore
import SwiftUI
import UIKit

/// 历史命令 beside a terminal or under it, as the desktop's right sidebar has
/// it: the commands the host's shell kept, the newest first and each once.
/// A tap types one into the terminal, a long press runs or copies it; the
/// file read can be changed when the host has several.
struct HistoryPane: View {
    @Bindable var history: HistoryModel
    let session: TerminalSession
    let close: () -> Void
    @State private var searching = false
    @State private var notice: String?

    var body: some View {
        ToolPage(
            title: SideTool.history.title, subtitle: file, notice: $notice, close: close
        ) {
            if case .read(_, let file, let found, let entries, _) = history.state {
                if !entries.isEmpty {
                    SearchButton(searching: $searching, query: $history.query)
                }
                if found.count > 1 {
                    Menu("选择读取哪个历史文件", systemImage: "doc.text") {
                        Picker(
                            "选择读取哪个历史文件",
                            selection: Binding(get: { file }, set: { if $0 != file { history.pick($0) } })
                        ) {
                            ForEach(found, id: \.file) { Text(verbatim: $0.file).tag($0.file) }
                        }
                    }
                }
            }
            RefreshButton(reading: history.state == .reading, action: history.read)
        } content: {
            VStack(spacing: 0) {
                if searching {
                    ToolSearchField(prompt: String(localized: "搜索命令"), query: $history.query)
                }
                content
            }
        }
        .problemAlert($history.problem)
    }

    private var file: String? {
        if case .read(_, let file, _, _, _) = history.state { return file }
        return nil
    }

    @ViewBuilder
    private var content: some View {
        switch history.state {
        case .reading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .notConnected:
            nothing("bolt.horizontal", String(localized: "终端没有连接。连接后这里显示主机上的历史命令。"))
        case .missing:
            nothing(
                SideTool.history.icon,
                String(localized: "这台主机上还没有历史命令：没有找到 bash、zsh 或 fish 的历史文件。bash 和 zsh 一般在退出时才写入。"))
        case .unsupported:
            nothing(
                SideTool.history.icon, String(localized: "暂不支持读取这台主机的历史命令，只支持 bash、zsh 和 fish。"))
        case .failed(let why):
            nothing(SideTool.history.icon, String(localized: "读取失败：\(why)"))
        case .read(let shell, _, _, let entries, let truncated):
            if entries.isEmpty {
                nothing(
                    SideTool.history.icon,
                    [String(localized: "没有历史命令"), Self.note(shell)].compactMap(\.self).joined(separator: "\n"))
            } else {
                list(shell, truncated: truncated)
            }
        }
    }

    private func nothing(_ icon: String, _ words: String) -> some View {
        ContentUnavailableView {
            Label {
                Text(verbatim: words).font(.callout)
            } icon: {
                Image(systemName: icon)
            }
        }
    }

    private func list(_ shell: HistoryShell, truncated: Bool) -> some View {
        let shown = history.shown
        let now = Int64(Date().timeIntervalSince1970)
        return List {
            if shown.isEmpty {
                ToolNote(text: String(localized: "没有符合条件的命令"))
            }
            // The core lists each command once.
            ForEach(shown, id: \.command) { entry in
                Button {
                    enter(entry, run: false)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: HistoryModel.oneLine(entry.command))
                            .font(.system(.subheadline, design: .monospaced))
                            .lineLimit(2)
                        Text(verbatim: HistoryModel.summary(entry, now: now))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("输入到终端", systemImage: "return") { enter(entry, run: false) }
                    Button("执行", systemImage: "play") { enter(entry, run: true) }
                    Button("复制", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = entry.command
                        notice = String(localized: "已复制")
                    }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                if truncated {
                    Text("历史文件太长，只读了最后 \(Int(historyLimit() / 1024)) KB。")
                }
                if let note = Self.note(shell) {
                    Text(verbatim: note)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
    }

    private func enter(_ entry: HistoryEntry, run: Bool) {
        notice = session.enterCommand(entry.command, run: run)
    }

    /// Why a command just run may not be listed yet, for the shells that
    /// write their file on exit.
    private static func note(_ shell: HistoryShell) -> String? {
        switch shell {
        case .bash: String(localized: "这个终端里执行的命令，bash 退出后才会出现在这里。")
        case .zsh:
            String(
                localized:
                    "这个终端里执行的命令，zsh 退出后才会出现在这里；开了 SHARE_HISTORY 或 INC_APPEND_HISTORY 时（oh-my-zsh 默认开），刷新就能看到。"
            )
        case .fish: nil
        }
    }
}
