import Foundation
import Observation
import ShellRSCore

/// 命令片段: the commands kept for every host, in categories that nest as
/// host groups do, as the desktop's right sidebar has them. They are the
/// desktop's own, in the same database and synced with it: a copy of the
/// store's here, read again whenever the store says it changed. As
/// Android's `SnippetsModel`.
@MainActor
@Observable
final class SnippetsModel {
    private(set) var snippets: [Snippet] = []
    private(set) var categories: [SnippetCategory] = []
    /// The categories folded away, while the app runs: all are open at
    /// first, as on the desktop.
    private(set) var folded: Set<UInt64> = []

    @ObservationIgnored private let store: HostStore

    init(store: HostStore) {
        self.store = store
        reload()
    }

    func reload() {
        snippets = store.snippets()
        categories = store.snippetCategories()
        folded.formIntersection(categories.map(\.id))
    }

    func toggleFolded(_ category: UInt64) {
        folded.formSymmetricDifference([category])
    }

    /// A line of the list. `depth` is how many categories it is in.
    enum Row: Identifiable, Equatable {
        /// A category's heading, what is in it after it unless `folded`;
        /// `count` the snippets in it and in those inside it, the matching
        /// ones while searching.
        case category(SnippetCategory, depth: Int, count: Int, folded: Bool)
        case snippet(Snippet, depth: Int)

        var id: String {
            switch self {
            case .category(let category, _, _, _): "c\(category.id)"
            case .snippet(let snippet, _): "s\(snippet.id)"
            }
        }
    }

    /// The list, as the desktop's: at each level its categories, then its
    /// snippets, each in the desktop's order; the snippets of no category
    /// last, at the top. A search lists what matches, folded or not, with
    /// the categories it is in, and leaves out the categories with nothing
    /// that does.
    func rows(_ query: String) -> [Row] {
        let searching = !query.allSatisfy(\.isWhitespace)
        var rows: [Row] = []
        func list(_ parent: UInt64?, depth: Int, into: inout [Row]) -> Int {
            // Deeper than there are categories only through a cycle: stop
            // rather than go on for ever.
            guard depth <= categories.count else { return 0 }
            var count = 0
            for category in categories where category.parent == parent {
                var inside: [Row] = []
                let held = list(category.id, depth: depth + 1, into: &inside)
                // A new category shows, empty, until something goes in it.
                if searching, held == 0 { continue }
                let isFolded = !searching && folded.contains(category.id)
                into.append(.category(category, depth: depth, count: held, folded: isFolded))
                if !isFolded {
                    into += inside
                }
                count += held
            }
            let own = snippets.filter { $0.category == parent && Self.matches($0, query) }
            into += own.map { .snippet($0, depth: depth) }
            return count + own.count
        }
        _ = list(nil, depth: 0, into: &rows)
        return rows
    }

    struct CategoryOption: Identifiable, Equatable {
        let id: UInt64
        let path: String
    }

    /// Every category with its whole path (「Docker / compose」), depth first
    /// in the list's order, for the forms' pickers. `excluded` is left out
    /// with everything in it: a category cannot move into itself.
    func categoryOptions(excluding excluded: UInt64? = nil) -> [CategoryOption] {
        var options: [CategoryOption] = []
        func collect(_ parent: UInt64?, prefix: String, depth: Int) {
            guard depth <= categories.count else { return }
            for category in categories where category.parent == parent && category.id != excluded {
                let path = prefix.isEmpty ? category.name : "\(prefix) / \(category.name)"
                options.append(CategoryOption(id: category.id, path: path))
                collect(category.id, prefix: path, depth: depth + 1)
            }
        }
        collect(nil, prefix: "", depth: 0)
        return options
    }

    /// Saves a new snippet, or the changes to `id`; its id. Throws the
    /// store's error, nothing changed.
    @discardableResult
    func save(_ id: UInt64?, _ draft: SnippetDraft) throws -> UInt64 {
        defer { reload() }
        if let id {
            try store.updateSnippet(id: id, draft: draft)
            return id
        }
        return try store.addSnippet(draft: draft)
    }

    func delete(_ snippet: Snippet) throws {
        defer { reload() }
        try store.deleteSnippet(id: snippet.id)
    }

    /// Saves a new category, or the changes to `id`; its id. A new one shows
    /// where it went, open.
    @discardableResult
    func saveCategory(_ id: UInt64?, _ draft: SnippetCategoryDraft) throws -> UInt64 {
        defer { reload() }
        let saved: UInt64
        if let id {
            try store.updateSnippetCategory(id: id, draft: draft)
            saved = id
        } else {
            saved = try store.addSnippetCategory(draft: draft)
        }
        if let parent = draft.parent {
            folded.remove(parent)
        }
        return saved
    }

    /// How many snippets deleting `category` takes with it.
    func snippetsIn(_ category: SnippetCategory) -> Int {
        Int(store.snippetsInCategory(id: category.id))
    }

    func deleteCategory(_ category: SnippetCategory) throws {
        defer { reload() }
        try store.deleteSnippetCategory(id: category.id)
    }

    /// Whether every word of `query`, in any case, is in the snippet's name
    /// or its command, as the desktop searches.
    nonisolated static func matches(_ snippet: Snippet, _ query: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy {
            snippet.name.localizedCaseInsensitiveContains($0)
                || snippet.command.localizedCaseInsensitiveContains($0)
        }
    }
}
