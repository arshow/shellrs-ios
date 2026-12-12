import Observation
import ShellRSCore
import SwiftUI

/// What the model service form holds, as the desktop's dialog does: a
/// preset only fills in the API type and the address, and which one the
/// form shows follows the address. A new service starts as OpenAI's.
@MainActor
@Observable
final class ProviderForm {
    var name: String
    /// 接口类型.
    var apiType: AiProtocol
    private(set) var baseUrl: String
    /// The key typed: empty keeps the one saved.
    var apiKey = ""
    /// In the user's order; empty rows are left out when saved.
    var models: [ModelRow]

    /// A row of the models, with an id of its own for the list.
    struct ModelRow: Identifiable, Equatable {
        let id = UUID()
        var name: String
    }

    init(_ provider: AiProvider?) {
        let openAi = aiPresetService(preset: .openAi)
        name = provider?.name ?? AiPreset.openAi.label
        apiType = provider?.protocol ?? openAi?.protocol ?? .openAi
        baseUrl = provider?.baseUrl ?? openAi?.baseUrl ?? ""
        models = (provider?.models ?? []).map { ModelRow(name: $0) }
    }

    /// The preset whose address this is, whatever the API type; else 自定义.
    var preset: AiPreset {
        aiPresetOf(baseUrl: baseUrl)
    }

    /// The address as typed: one a preset gives brings its name, while the
    /// name is none of the user's own.
    func typeAddress(_ value: String) {
        let before = preset
        baseUrl = value
        let now = preset
        if now != before, now != .custom {
            followName(now)
        }
    }

    /// A preset's API type, address and name; 自定义 empties the address, to
    /// be typed.
    func choose(_ preset: AiPreset) {
        followName(preset)
        if let service = aiPresetService(preset: preset) {
            apiType = service.protocol
            baseUrl = service.baseUrl
        } else {
            baseUrl = ""
        }
    }

    /// The preset's name, while the form's is empty or one a preset gave.
    /// 自定义 empties it.
    private func followName(_ preset: AiPreset) {
        let typed = name.trimmingCharacters(in: .whitespaces)
        let given = aiPresets().contains { $0 != .custom && $0.label == typed }
        if typed.isEmpty || given {
            name = preset == .custom ? "" : preset.label
        }
    }

    /// 添加模型: an empty row at the end; its id.
    func addModel() -> UUID {
        let row = ModelRow(name: "")
        models.append(row)
        return row.id
    }

    /// 刷新模型's result: of the models the service `listed`, those its
    /// preset adds (each common family's newest, for a service that lists a
    /// great many; else all), after the ones the form has; what came of it,
    /// in words.
    func addListed(_ listed: [String]) -> String {
        guard !listed.isEmpty else {
            return String(localized: "服务没有列出模型，请自己填写")
        }
        let common = aiCommonModels(preset: preset, listed: listed)
        models.removeAll { $0.name.trimmingCharacters(in: .whitespaces).isEmpty }
        var have = Set(models.map { $0.name.trimmingCharacters(in: .whitespaces) })
        var added = 0
        for model in common ?? listed where have.insert(model).inserted {
            models.append(ModelRow(name: model))
            added += 1
        }
        guard let common else {
            return String(localized: "服务列出 \(listed.count) 个模型，新加了 \(added) 个")
        }
        if common.isEmpty {
            return String(localized: "服务列出 \(listed.count) 个模型，没有常用系列的，请自己填写")
        }
        return String(
            localized: "服务列出 \(listed.count) 个模型，只加常用系列的最新一代：\(common.count) 个里新加了 \(added) 个")
    }

    /// The service as saving checks it: trimmed, the empty rows left out.
    var draft: AiProviderDraft {
        AiProviderDraft(
            name: name.trimmingCharacters(in: .whitespaces), protocol: apiType,
            baseUrl: baseUrl.trimmingCharacters(in: .whitespaces),
            models: models.map { $0.name.trimmingCharacters(in: .whitespaces) }.filter {
                !$0.isEmpty
            })
    }

    /// What 测试连接 tried: when it changes, the result is another service's.
    var tried: [String] {
        ["\(apiType)", baseUrl, apiKey, draft.models.first ?? ""]
    }
}

/// 新建模型服务 and its edit, as the desktop's dialog: its name, a preset
/// that fills in the API type and address, the key and the models; 刷新模型
/// reads the models the service lists, 测试连接 asks it one short question
/// with the first. Neither saves anything.
struct ProviderEditor: View {
    enum Subject {
        case new
        case edit(AiProvider)

        var id: String {
            switch self {
            case .new: "new"
            case .edit(let provider): provider.publicId
            }
        }

        var provider: AiProvider? {
            if case .edit(let provider) = self {
                return provider
            }
            return nil
        }
    }

    /// What 刷新模型 or 测试连接 came to.
    private enum Outcome: Equatable {
        case note(String)
        case passed(String)
        case failed(String)
    }

    let subject: Subject

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var form: ProviderForm
    @State private var fetching: Task<Void, Never>?
    @State private var fetched: Outcome?
    @State private var checking: Task<Void, Never>?
    @State private var checked: Outcome?
    @State private var saving = false
    @State private var problem: String?
    @FocusState private var focusedRow: UUID?

    init(subject: Subject) {
        self.subject = subject
        _form = State(initialValue: ProviderForm(subject.provider))
    }

    var body: some View {
        @Bindable var form = form
        NavigationStack {
            Form {
                Section {
                    LabeledTextField("名称", text: $form.name, prompt: Text("如 DeepSeek"))
                    Picker(
                        "预设",
                        selection: Binding(get: { form.preset }, set: { form.choose($0) })
                    ) {
                        ForEach(aiPresets(), id: \.self) { preset in
                            Text(verbatim: preset.label).tag(preset)
                        }
                    }
                    Picker("接口类型", selection: $form.apiType) {
                        ForEach(AiProtocol.all, id: \.self) { kind in
                            Text(verbatim: kind.label).tag(kind)
                        }
                    }
                    LabeledTextField(
                        "地址",
                        text: Binding(get: { form.baseUrl }, set: { form.typeAddress($0) }),
                        prompt: Text(verbatim: "https://")
                    )
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    LabeledTextField(
                        "API Key", text: $form.apiKey,
                        prompt: Text(
                            subject.provider == nil
                                ? String(localized: "本地服务可以不填")
                                : String(localized: "留空则保持原来的 API Key")),
                        secure: true)
                } footer: {
                    let address = form.baseUrl.trimmingCharacters(in: .whitespaces)
                    if address.isEmpty {
                        Text("请求发到地址后面加 \(form.apiType.path)；地址里已有版本号（如 /v1、/v4）时不再加 /v1")
                    } else {
                        Text("请求发到 \(aiEndpoint(protocol: form.apiType, baseUrl: address))")
                    }
                }

                Section {
                    ForEach($form.models) { $row in
                        TextField("模型名称", text: $row.name)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focusedRow, equals: row.id)
                    }
                    .onDelete { form.models.remove(atOffsets: $0) }
                    .onMove { form.models.move(fromOffsets: $0, toOffset: $1) }
                    if fetching != nil {
                        HStack {
                            ProgressView()
                            Text("正在读取模型…")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("停止") {
                                fetching?.cancel()
                                fetching = nil
                            }
                        }
                    } else {
                        Button("刷新模型", systemImage: "arrow.clockwise", action: fetch)
                        Button("添加模型", systemImage: "plus") {
                            focusedRow = form.addModel()
                        }
                    }
                } header: {
                    Text("模型")
                } footer: {
                    if let fetched {
                        outcome(fetched)
                    } else if form.models.isEmpty {
                        Text("还没有模型。点「添加模型」填写，或点「刷新模型」从服务读取。")
                    }
                }

                Section {
                    if checking != nil {
                        HStack {
                            ProgressView()
                            Text("正在测试…")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("停止") {
                                checking?.cancel()
                                checking = nil
                            }
                        }
                    } else {
                        Button("测试连接", systemImage: "network", action: check)
                    }
                    if let checked {
                        outcome(checked)
                    }
                } footer: {
                    Text("用第一个模型发一次简短的请求，不保存。")
                }
            }
            .navigationTitle(
                subject.provider == nil
                    ? String(localized: "新建模型服务") : String(localized: "编辑模型服务"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(subject.provider == nil ? String(localized: "创建") : String(localized: "保存")) {
                        save()
                    }
                    .disabled(saving)
                }
            }
            .alert(
                "无法保存", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } }),
                presenting: problem
            ) { _ in
                Button("好") {}
            } message: { problem in
                Text(verbatim: problem)
            }
        }
        .interactiveDismissDisabled()
        // What was tried is not what the form holds any more.
        .onChange(of: form.tried) {
            checking?.cancel()
            checking = nil
            checked = nil
        }
        .onDisappear {
            fetching?.cancel()
            checking?.cancel()
        }
    }

    @ViewBuilder
    private func outcome(_ outcome: Outcome) -> some View {
        switch outcome {
        case .note(let text):
            Text(verbatim: text)
        case .passed(let model):
            Label {
                Text("连接成功，\(model) 可以使用")
            } icon: {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
        case .failed(let text):
            Label {
                Text(verbatim: text)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            } icon: {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
            }
        }
    }

    private func fetch() {
        fetched = nil
        let form = form
        let publicId = subject.provider?.publicId
        fetching = Task {
            defer { if !Task.isCancelled { fetching = nil } }
            do {
                let listed = try await model.assistant.listModels(
                    protocol: form.apiType, baseUrl: form.baseUrl, apiKey: form.apiKey,
                    publicId: publicId)
                guard !Task.isCancelled else { return }
                fetched = .note(form.addListed(listed))
            } catch {
                guard !Task.isCancelled else { return }
                // A service without a list is no failure: its models are typed.
                if case .Provider(.notFound, _, _) = error as? AssistantError {
                    fetched = .note(String(localized: "这个服务不提供模型列表，请自己填写"))
                } else {
                    fetched = .failed(Describe.assistant(error))
                }
            }
        }
    }

    private func check() {
        guard let first = form.draft.models.first else {
            checked = .failed(Describe.aiProvider(.model))
            return
        }
        checked = nil
        let form = form
        let publicId = subject.provider?.publicId
        checking = Task {
            defer { if !Task.isCancelled { checking = nil } }
            do {
                try await model.assistant.check(
                    protocol: form.apiType, baseUrl: form.baseUrl, model: first,
                    apiKey: form.apiKey, publicId: publicId)
                guard !Task.isCancelled else { return }
                checked = .passed(first)
            } catch {
                guard !Task.isCancelled else { return }
                checked = .failed(Describe.assistant(error))
            }
        }
    }

    private func save() {
        saving = true
        Task {
            defer { saving = false }
            do {
                try await model.assistant.save(
                    publicId: subject.provider?.publicId, draft: form.draft, apiKey: form.apiKey)
                dismiss()
            } catch {
                problem = Describe.store(error)
            }
        }
    }
}
