import Foundation
import ShellRSCore
import Testing

@testable import ShellRS

/// 命令片段 kept in the core's store, listed and searched as the desktop's
/// sidebar lists them. As Android's `SnippetsModelTest`.
@MainActor
struct SnippetsModelTests {
    let test: TestCore
    let model: SnippetsModel

    init() throws {
        test = try TestCore()
        model = SnippetsModel(store: test.core.store())
    }

    @discardableResult
    private func snippet(
        _ name: String, _ command: String, _ category: UInt64? = nil, run: Bool = false
    ) throws -> UInt64 {
        try model.save(nil, SnippetDraft(name: name, command: command, category: category, runOnClick: run))
    }

    @discardableResult
    private func category(_ name: String, _ parent: UInt64? = nil) throws -> UInt64 {
        try model.saveCategory(nil, SnippetCategoryDraft(name: name, parent: parent))
    }

    /// The list as text: a category as 「▸ name (count)」 or 「▾ name (count)」,
    /// a snippet by name, indented by depth.
    private func shown(_ query: String = "") -> [String] {
        model.rows(query).map { row in
            switch row {
            case .category(let category, let depth, let count, let folded):
                String(repeating: "  ", count: depth) + "\(folded ? "▸" : "▾") \(category.name) (\(count))"
            case .snippet(let snippet, let depth):
                String(repeating: "  ", count: depth) + snippet.name
            }
        }
    }

    @Test func theListIsTheDesktopsCategoriesFirstAtEachLevel() throws {
        #expect(shown().isEmpty)
        let ops = try category("运维")
        let docker = try category("Docker", ops)
        try category("Web")
        try snippet("磁盘", "df -h")
        try snippet("容器", "docker ps", docker)
        try snippet("重启 nginx", "systemctl restart nginx", ops, run: true)
        #expect(
            shown() == ["▾ 运维 (2)", "  ▾ Docker (1)", "    容器", "  重启 nginx", "▾ Web (0)", "磁盘"])
        model.toggleFolded(ops)
        #expect(shown() == ["▸ 运维 (2)", "▾ Web (0)", "磁盘"])
        // A search looks in folded ones and leaves out the categories with
        // nothing that matches.
        #expect(shown("DOCKER") == ["▾ 运维 (1)", "  ▾ Docker (1)", "    容器"])
        #expect(shown("restart  ngi") == ["▾ 运维 (1)", "  重启 nginx"])
        #expect(shown("nothing").isEmpty)

        // A category saved into a folded one opens it.
        try category("日志", ops)
        #expect(shown().first == "▾ 运维 (2)")
        #expect(model.categoryOptions().map(\.path) == ["运维", "运维 / Docker", "运维 / 日志", "Web"])
        // A category cannot go into itself, nor into what is in it.
        #expect(model.categoryOptions(excluding: ops).map(\.path) == ["Web"])
    }

    @Test func editingKeepsWhatTheStoreAllows() throws {
        let ops = try category("运维")
        let id = try snippet("磁盘", "df -h", ops)
        try model.save(
            id, SnippetDraft(name: "磁盘用量", command: "df -h\ndu -sh *", category: nil, runOnClick: true))
        #expect(
            model.snippets == [
                Snippet(id: id, name: "磁盘用量", command: "df -h\ndu -sh *", category: nil, runOnClick: true)
            ])

        #expect(throws: StoreError.SnippetName) { try snippet(" ", "ls") }
        #expect(throws: StoreError.SnippetCommand) { try snippet("ls", "  ") }
        #expect(throws: StoreError.SnippetCategoryNameTaken) { try category("运维") }
        let inside = try category("Docker", ops)
        #expect(throws: StoreError.SnippetCategoryIntoItself) {
            try model.saveCategory(ops, SnippetCategoryDraft(name: "运维", parent: inside))
        }
        #expect(model.snippets.count == 1)
    }

    @Test func deletingACategoryTakesWhatIsInIt() throws {
        let ops = try category("运维")
        let docker = try category("Docker", ops)
        try snippet("容器", "docker ps", docker)
        try snippet("磁盘", "df -h", ops)
        try snippet("时间", "date")
        let whole = try #require(model.categories.first { $0.id == ops })
        #expect(model.snippetsIn(whole) == 2)
        model.toggleFolded(ops)
        try model.deleteCategory(whole)
        #expect(shown() == ["时间"])
        #expect(model.categories.isEmpty)
        // What it remembered of the folded one goes with it.
        #expect(model.folded.isEmpty)
        try model.delete(try #require(model.snippets.first))
        #expect(model.snippets.isEmpty)
    }

    @Test func theStoreChangingElsewhereIsReadAgain() throws {
        // As sync or another page saves.
        _ = try test.core.store().addSnippet(
            draft: SnippetDraft(name: "磁盘", command: "df -h", category: nil, runOnClick: false))
        #expect(model.snippets.isEmpty)
        model.reload()
        #expect(shown() == ["磁盘"])
    }
}
