import ShellRSCore
import SwiftUI

/// The snippet form, the desktop's fields: a name, the command, its
/// category, and whether a tap runs it.
struct SnippetEditor: View {
    enum Subject: Identifiable {
        /// In the category given, or at the top.
        case new(category: UInt64?)
        case edit(Snippet)

        var id: String {
            switch self {
            case .new(let category): "new-\(category.map(String.init) ?? "top")"
            case .edit(let snippet): "snippet-\(snippet.id)"
            }
        }
    }

    private let editing: Snippet?
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var command: String
    @State private var category: UInt64?
    @State private var runOnClick: Bool
    @State private var problem: String?

    init(subject: Subject) {
        switch subject {
        case .new(let category):
            editing = nil
            _category = State(initialValue: category)
        case .edit(let snippet):
            editing = snippet
            _category = State(initialValue: snippet.category)
        }
        _name = State(initialValue: editing?.name ?? "")
        _command = State(initialValue: editing?.command ?? "")
        _runOnClick = State(initialValue: editing?.runOnClick ?? false)
    }

    var body: some View {
        EditorForm(
            title: editing == nil ? String(localized: "新建命令片段") : String(localized: "编辑命令片段"),
            isNew: editing == nil, problem: $problem, save: save
        ) {
            Section {
                LabeledTextField("名称", text: $name, prompt: Text("例如 查看容器"))
            }
            Section {
                TextField("命令", text: $command, prompt: Text("例如 docker ps -a"), axis: .vertical)
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(3...12)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            } header: {
                Text("命令")
            } footer: {
                Text("可以有多行。")
            }
            Section {
                Picker("分类", selection: $category) {
                    Text("（无分类）").tag(UInt64?.none)
                    ForEach(model.snippets.categoryOptions()) { option in
                        Text(verbatim: option.path).tag(Optional(option.id))
                    }
                }
            }
            Section {
                Toggle("点击时自动执行", isOn: $runOnClick)
            } footer: {
                Text("启用后将自动执行命令，否则只将内容填入终端")
            }
        }
    }

    private func save() throws {
        try model.snippets.save(
            editing?.id,
            SnippetDraft(name: name, command: command, category: category, runOnClick: runOnClick))
    }
}

/// The category form: a new category, or a category's name and place.
struct SnippetCategoryEditor: View {
    enum Subject: Identifiable {
        /// In the category given, or at the top.
        case new(parent: UInt64?)
        case edit(SnippetCategory)

        var id: String {
            switch self {
            case .new(let parent): "new-\(parent.map(String.init) ?? "top")"
            case .edit(let category): "category-\(category.id)"
            }
        }
    }

    private let editing: SnippetCategory?
    @Environment(AppModel.self) private var model
    @State private var name: String
    @State private var parent: UInt64?
    @State private var problem: String?

    init(subject: Subject) {
        switch subject {
        case .new(let parent):
            editing = nil
            _parent = State(initialValue: parent)
        case .edit(let category):
            editing = category
            _parent = State(initialValue: category.parent)
        }
        _name = State(initialValue: editing?.name ?? "")
    }

    var body: some View {
        EditorForm(
            title: editing == nil ? String(localized: "新建分类") : String(localized: "重命名分类"),
            isNew: editing == nil, problem: $problem, save: save
        ) {
            LabeledTextField("名称", text: $name, prompt: Text(verbatim: String(localized: "例如 Docker")))
            Picker("上级分类", selection: $parent) {
                Text("（顶层）").tag(UInt64?.none)
                ForEach(model.snippets.categoryOptions(excluding: editing?.id)) { option in
                    Text(verbatim: option.path).tag(Optional(option.id))
                }
            }
        }
    }

    private func save() throws {
        try model.snippets.saveCategory(editing?.id, SnippetCategoryDraft(name: name, parent: parent))
    }
}

/// A form with 取消 and 创建 or 保存, which says why it could not save.
private struct EditorForm<Fields: View>: View {
    let title: String
    let isNew: Bool
    @Binding var problem: String?
    let save: () throws -> Void
    @ViewBuilder let fields: () -> Fields
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                fields()
            }
            .navigationTitle(Text(verbatim: title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? String(localized: "创建") : String(localized: "保存")) {
                        do {
                            try save()
                            dismiss()
                        } catch {
                            problem = Describe.store(error)
                        }
                    }
                }
            }
            .alert(
                "无法保存",
                isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })
            ) {
                Button("好") {}
            } message: {
                Text(verbatim: problem ?? "")
            }
        }
    }
}
