import ShellRSCore
import SwiftUI
import UIKit

/// 命令片段 beside a terminal or under it, as the desktop's right sidebar has
/// them: the categories and the snippets in them, a tap typing one into the
/// terminal (and running it, for one that runs on a tap), a long press for
/// the rest. They are every host's, so editing one here edits it everywhere
/// sync goes.
struct SnippetsPane: View {
    let session: TerminalSession
    let close: () -> Void

    @Environment(AppModel.self) private var model
    @State private var searching = false
    @State private var query = ""
    @State private var notice: String?
    @State private var problem: String?
    @State private var asked: Asked?

    var body: some View {
        let snippets = model.snippets
        let rows = snippets.rows(query)
        ToolPage(title: SideTool.snippets.title, notice: $notice, close: close) {
            SearchButton(searching: $searching, query: $query)
            Menu("新建", systemImage: "plus") {
                Button("新建片段", systemImage: "plus") { model.sheet = .snippet(.new(category: nil)) }
                Button("新建分类", systemImage: "folder.badge.plus") {
                    model.sheet = .snippetCategory(.new(parent: nil))
                }
            }
        } content: {
            VStack(spacing: 0) {
                if searching {
                    ToolSearchField(prompt: String(localized: "搜索名称或命令"), query: $query)
                }
                if snippets.snippets.isEmpty, snippets.categories.isEmpty {
                    ContentUnavailableView {
                        Label("还没有命令片段", systemImage: SideTool.snippets.icon)
                    } description: {
                        Text("把常用的命令存成片段，点一下就输入到当前终端。电脑版的片段开了云同步也会出现在这里。")
                    } actions: {
                        Button("新建片段") { model.sheet = .snippet(.new(category: nil)) }
                    }
                } else {
                    List {
                        if rows.isEmpty {
                            ToolNote(text: String(localized: "没有符合条件的片段"))
                        }
                        ForEach(rows) { row in
                            switch row {
                            case .category(let category, let depth, let count, let folded):
                                self.row(category, depth: depth, count: count, folded: folded)
                            case .snippet(let snippet, let depth):
                                self.row(snippet, depth: depth)
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
        }
        .asks($asked)
        .problemAlert($problem)
    }

    /// A category's heading: a tap folds it, a long press for what to do
    /// with it.
    private func row(_ category: SnippetCategory, depth: Int, count: Int, folded: Bool) -> some View {
        Button {
            withAnimation { model.snippets.toggleFolded(category.id) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .rotationEffect(.degrees(folded ? 0 : 90))
                    .foregroundStyle(.secondary)
                Image(systemName: "folder")
                    .foregroundStyle(.secondary)
                Text(verbatim: category.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(verbatim: "\(count)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, CGFloat(depth) * 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(folded ? Text("已折叠") : Text("已展开"))
        .contextMenu {
            Button("新建片段", systemImage: "plus") { model.sheet = .snippet(.new(category: category.id)) }
            Button("新建子分类", systemImage: "folder.badge.plus") {
                model.sheet = .snippetCategory(.new(parent: category.id))
            }
            Button("重命名分类", systemImage: "pencil") { model.sheet = .snippetCategory(.edit(category)) }
            Button("删除分类", systemImage: "trash", role: .destructive) { delete(category) }
        }
    }

    /// A snippet: its name over its command on one line, as there is no
    /// pointer to hover it.
    private func row(_ snippet: Snippet, depth: Int) -> some View {
        Button {
            enter(snippet, run: snippet.runOnClick)
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: snippet.name)
                        .lineLimit(1)
                    Text(verbatim: HistoryModel.oneLine(snippet.command))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if snippet.runOnClick {
                    Image(systemName: "play.fill")
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                        .accessibilityLabel(Text(verbatim: String(localized: "snippet.runs_on_tap", defaultValue: "点击时自动执行")))
                }
            }
            .padding(.leading, CGFloat(depth) * 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("输入到终端", systemImage: "return") { enter(snippet, run: false) }
            Button("执行", systemImage: "play") { enter(snippet, run: true) }
            Button("复制命令", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = snippet.command
                notice = String(localized: "已复制")
            }
            Button("编辑", systemImage: "pencil") { model.sheet = .snippet(.edit(snippet)) }
            Button("删除", systemImage: "trash", role: .destructive) { delete(snippet) }
        }
    }

    private func enter(_ snippet: Snippet, run: Bool) {
        notice = session.enterCommand(snippet.command, run: run)
    }

    private func delete(_ snippet: Snippet) {
        asked = Asked(
            title: String(localized: "删除“\(snippet.name)”？"),
            message: String(localized: "删除后，同步的其他设备上也会删除。"),
            button: String(localized: "删除")
        ) {
            attempt { try model.snippets.delete(snippet) }
        }
    }

    private func delete(_ category: SnippetCategory) {
        let count = model.snippets.snippetsIn(category)
        asked = Asked(
            title: String(localized: "删除“\(category.name)”？"),
            message: count > 0
                ? String(localized: "分类里的子分类和 \(count) 个片段会一起删除，同步的其他设备上也会删除。")
                : String(localized: "同步的其他设备上也会删除。"),
            button: String(localized: "删除")
        ) {
            attempt { try model.snippets.deleteCategory(category) }
        }
    }

    private func attempt(_ change: () throws -> Void) {
        do {
            try change()
        } catch {
            problem = Describe.store(error)
        }
    }
}
