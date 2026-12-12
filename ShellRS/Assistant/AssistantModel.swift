import Foundation
import Observation
import ShellRSCore

/// One of a model service's models, as the menus pick it.
struct ModelChoice: Hashable {
    let provider: AiProvider
    let model: String

    /// The same model of the same service, whatever else of the service
    /// changed.
    func isSame(as other: ModelChoice?) -> Bool {
        provider.publicId == other?.provider.publicId && model == other?.model
    }
}

/// AI 助手 for the whole app: the model services, which are in the store
/// with the hosts and sync with them, and this device's own choices
/// (whether it is on, the model new conversations use, 批准方式), which do
/// not.
@MainActor
@Observable
final class AssistantModel {
    @ObservationIgnored let core: Core
    @ObservationIgnored private let store: HostStore
    @ObservationIgnored private let defaults: UserDefaults

    /// The model services, in list order.
    private(set) var providers: [AiProvider]

    /// 启用 AI 助手: off, the panel beside a terminal only says where to
    /// turn it on. Off from the factory, as on the desktop.
    var enabled: Bool {
        didSet { defaults.set(enabled, forKey: Self.enabledKey) }
    }

    /// 批准方式 for new conversations: 帮我批准 from the factory, as on the
    /// desktop.
    var approval: Approval {
        didSet { defaults.set(approval.key, forKey: Self.approvalKey) }
    }

    private var defaultProvider: String?
    private var defaultModelName: String?

    /// Told when a conversation was deleted, or all of them (nil): the
    /// panels showing one start over.
    @ObservationIgnored var onConversationDeleted: (String?) -> Void = { _ in }

    init(core: Core, store: HostStore, defaults: UserDefaults) {
        self.core = core
        self.store = store
        self.defaults = defaults
        providers = store.aiProviders()
        enabled = defaults.bool(forKey: Self.enabledKey)
        approval = defaults.string(forKey: Self.approvalKey).flatMap(Approval.init(key:)) ?? .approveForMe
        defaultProvider = defaults.string(forKey: Self.providerKey)
        defaultModelName = defaults.string(forKey: Self.modelKey)
    }

    /// Read again when the store changed, here or through sync.
    func reload() {
        providers = store.aiProviders()
    }

    func provider(_ publicId: String?) -> AiProvider? {
        providers.first { $0.publicId == publicId }
    }

    /// The model new conversations use: the one chosen, else the first
    /// service's first.
    var defaultModel: ModelChoice? {
        guard let named = provider(defaultProvider) ?? providers.first else {
            return nil
        }
        return ModelChoice(
            provider: named,
            model: named.modelOrFirst(named.publicId == defaultProvider ? defaultModelName : nil))
    }

    func setDefaultModel(_ choice: ModelChoice) {
        defaultProvider = choice.provider.publicId
        defaultModelName = choice.model
        defaults.set(choice.provider.publicId, forKey: Self.providerKey)
        defaults.set(choice.model, forKey: Self.modelKey)
    }

    /// The model a conversation goes on with: the one it used, or its
    /// service's first when the service no longer lists it; the default
    /// when the service is gone.
    func model(provider publicId: String?, model: String?) -> ModelChoice? {
        guard let named = provider(publicId) else {
            return defaultModel
        }
        return ModelChoice(provider: named, model: named.modelOrFirst(model))
    }

    /// Each service and its models, as the menus list them.
    var choices: [(provider: AiProvider, models: [ModelChoice])] {
        providers.map { provider in
            (provider, provider.models.map { ModelChoice(provider: provider, model: $0) })
        }
    }

    /// Saves a new service, or the changes to `publicId`, with `apiKey`
    /// when one is typed; returns its public id.
    @discardableResult
    func save(publicId: String?, draft: AiProviderDraft, apiKey: String?) async throws -> String {
        let saved = try await store.saveAiProvider(
            publicId: publicId, draft: draft, apiKey: apiKey.nonBlank)
        reload()
        return saved
    }

    /// Deletes a service and its key; the conversations that used it stay.
    func delete(_ provider: AiProvider) throws {
        try store.deleteAiProvider(publicId: provider.publicId)
        reload()
    }

    /// 删除全部对话.
    func deleteAllConversations() throws {
        try core.deleteAllAssistantConversations()
        onConversationDeleted(nil)
    }

    func conversationDeleted(_ publicId: String) {
        onConversationDeleted(publicId)
    }

    /// 测试连接: one short question to the service the form describes, with
    /// the key typed or the one saved.
    func check(
        protocol: AiProtocol, baseUrl: String, model: String, apiKey: String?, publicId: String?
    ) async throws {
        try await core.checkAiProvider(
            protocol: `protocol`, baseUrl: baseUrl.trimmingCharacters(in: .whitespaces),
            model: model, apiKey: apiKey.nonBlank, publicId: publicId)
    }

    /// 刷新模型: the models the service lists.
    func listModels(
        protocol: AiProtocol, baseUrl: String, apiKey: String?, publicId: String?
    ) async throws -> [String] {
        try await core.aiProviderModels(
            protocol: `protocol`, baseUrl: baseUrl.trimmingCharacters(in: .whitespaces),
            apiKey: apiKey.nonBlank, publicId: publicId)
    }

    private static let enabledKey = "assistantEnabled"
    private static let providerKey = "assistantProvider"
    private static let modelKey = "assistantModel"
    private static let approvalKey = "assistantApproval"
}

extension AiProvider {
    /// `model` when the service lists it, else its first: a service always
    /// has one.
    func modelOrFirst(_ model: String?) -> String {
        models.first { $0 == model } ?? models.first ?? ""
    }

    /// `type · N models · address`, as the settings sum a service up.
    var summary: String {
        String(localized: "\(`protocol`.label) · \(models.count) 个模型 · \(baseUrl)")
    }
}

extension Approval {
    /// How the desktop writes 批准方式 in its settings; never changes.
    var key: String {
        switch self {
        case .ask: "ask"
        case .approveForMe: "approve_for_me"
        case .fullAccess: "full_access"
        }
    }

    init?(key: String) {
        guard let approval = Self.all.first(where: { $0.key == key }) else {
            return nil
        }
        self = approval
    }

    static let all: [Approval] = [.ask, .approveForMe, .fullAccess]

    var label: String {
        switch self {
        case .ask: String(localized: "请求批准")
        case .approveForMe: String(localized: "帮我批准")
        case .fullAccess: String(localized: "完全访问权限")
        }
    }

    var note: String {
        switch self {
        case .ask: String(localized: "执行每条命令、读取每个文件前都先问。")
        case .approveForMe: String(localized: "直接执行，只有删除、改写、停止、重启这类危险的命令才问。")
        case .fullAccess: String(localized: "什么都不问，危险的命令也直接执行。")
        }
    }

    var symbol: String {
        switch self {
        case .ask: "hand.raised"
        case .approveForMe: "checkmark.shield"
        case .fullAccess: "exclamationmark.shield"
        }
    }
}

extension AiProtocol {
    static let all: [AiProtocol] = [.anthropic, .openAi, .openAiResponses]

    /// Product names are the same in every language.
    var label: String {
        switch self {
        case .anthropic: "Anthropic"
        case .openAi: "OpenAI"
        case .openAiResponses: "OpenAI Responses"
        }
    }

    /// Where a protocol's requests go, after the address: for a form whose
    /// address is empty.
    var path: String {
        switch self {
        case .anthropic: "/v1/messages"
        case .openAi: "/v1/chat/completions"
        case .openAiResponses: "/v1/responses"
        }
    }
}

extension AiPreset {
    /// A preset's name: product names are the same in every language.
    var label: String {
        switch self {
        case .anthropic: "Anthropic"
        case .openAi: "OpenAI"
        case .deepSeek: "DeepSeek"
        case .qwen: String(localized: "通义千问")
        case .kimi: "Kimi"
        case .glm: String(localized: "智谱 GLM")
        case .doubao: String(localized: "豆包")
        case .siliconFlow: String(localized: "硅基流动")
        case .openRouter: "OpenRouter"
        case .ollama: "Ollama"
        case .lmStudio: "LM Studio"
        case .custom: String(localized: "自定义")
        }
    }
}

extension Optional where Wrapped == String {
    /// The text, unless it is empty or only spaces.
    var nonBlank: String? {
        guard let self, !self.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return self
    }
}
