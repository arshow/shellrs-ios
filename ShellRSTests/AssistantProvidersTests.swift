import Foundation
import ShellRSCore
import Testing

@testable import ShellRS

/// The model services of 设置 › AI 助手 and this device's choices, against
/// a real core and a model service on this computer.
@MainActor
struct AssistantProvidersTests {
    let test: TestCore
    let defaults: UserDefaults
    let model: AppModel
    let service: FakeModelService

    init() throws {
        test = try TestCore()
        defaults = try #require(
            UserDefaults(suiteName: "AssistantProvidersTests.\(UUID().uuidString)"))
        model = AppModel(core: test.core, deviceName: "Test", defaults: defaults)
        service = try FakeModelService()
    }

    private var assistant: AssistantModel {
        model.assistant
    }

    private func draft(name: String = "DeepSeek", models: [String] = ["deepseek-chat"])
        -> AiProviderDraft
    {
        AiProviderDraft(name: name, protocol: .openAi, baseUrl: service.baseUrl, models: models)
    }

    private func pair(_ choice: ModelChoice?) -> [String]? {
        choice.map { [$0.provider.name, $0.model] }
    }

    @Test func aKeyIsKeptInTheKeychainOnlyAndGoesWithItsService() async throws {
        let key = "sk-\(UUID().uuidString)"
        let id = try await assistant.save(publicId: nil, draft: draft(), apiKey: key)
        #expect(test.keychain.all["ai_key:\(id)"] == key)
        #expect(try test.storedBytes().range(of: Data(key.utf8)) == nil, "a key in the data folder")
        #expect(assistant.providers.map(\.models) == [["deepseek-chat"]])

        // Saved again with no key typed: the key stays.
        try await assistant.save(
            publicId: id, draft: draft(models: ["deepseek-reasoner", "deepseek-chat"]), apiKey: "")
        #expect(test.keychain.all["ai_key:\(id)"] == key)
        let provider = try #require(assistant.providers.first)
        #expect(provider.models == ["deepseek-reasoner", "deepseek-chat"])
        #expect(provider.summary == String(localized: "\("OpenAI") · \(2) 个模型 · \(service.baseUrl)"))

        try assistant.delete(provider)
        #expect(assistant.providers.isEmpty)
        try await waitUntil("the key deleted") { test.keychain.all["ai_key:\(id)"] == nil }
    }

    @Test func aFormThatCannotBeSavedSaysWhy() async throws {
        let wrong: [(AiProviderDraft, AiProviderProblem)] = [
            (draft(name: " "), .name),
            (AiProviderDraft(name: "x", protocol: .openAi, baseUrl: "ftp://example.com", models: ["m"]), .baseUrl),
            (draft(models: [" ", ""]), .model),
        ]
        for (draft, problem) in wrong {
            await #expect(throws: StoreError.AiProvider(problem: problem)) {
                try await assistant.save(publicId: nil, draft: draft, apiKey: nil)
            }
            #expect(Describe.store(StoreError.AiProvider(problem: problem)) == Describe.aiProvider(problem))
        }
        #expect(Describe.aiProvider(.name) == String(localized: "请填写名称"))
        #expect(assistant.providers.isEmpty)
    }

    @Test func newConversationsUseTheModelChosenElseTheFirstServicesFirst() async throws {
        #expect(assistant.defaultModel == nil)
        let first = try await assistant.save(
            publicId: nil, draft: draft(name: "A", models: ["a1", "a2"]), apiKey: nil)
        let second = try await assistant.save(
            publicId: nil, draft: draft(name: "B", models: ["b1", "b2"]), apiKey: nil)
        #expect(pair(assistant.defaultModel) == ["A", "a1"])

        assistant.setDefaultModel(ModelChoice(provider: try #require(assistant.provider(second)), model: "b2"))
        #expect(defaults.string(forKey: "assistantProvider") == second)
        #expect(defaults.string(forKey: "assistantModel") == "b2")
        #expect(pair(assistant.defaultModel) == ["B", "b2"])

        // The model gone from its list: the service's first.
        try await assistant.save(publicId: second, draft: draft(name: "B", models: ["b1"]), apiKey: nil)
        #expect(pair(assistant.defaultModel) == ["B", "b1"])
        // The service gone: the first's first.
        try assistant.delete(try #require(assistant.provider(second)))
        #expect(pair(assistant.defaultModel) == ["A", "a1"])
        // A conversation goes on with its own, and with the default once its
        // service is gone.
        #expect(assistant.model(provider: first, model: "a2")?.model == "a2")
        #expect(assistant.model(provider: second, model: "b2")?.model == "a1")
        #expect(assistant.choices.map { $0.models.map(\.model) } == [["a1", "a2"]])
    }

    @Test func theDevicesChoicesAreKeptAsTheDesktopWritesThem() throws {
        #expect(!assistant.enabled)
        #expect(assistant.approval == .approveForMe)
        assistant.enabled = true
        assistant.approval = .fullAccess
        #expect(defaults.bool(forKey: "assistantEnabled"))
        #expect(defaults.string(forKey: "assistantApproval") == "full_access")
        let again = AppModel(core: test.core, deviceName: "Test", defaults: defaults).assistant
        #expect(again.enabled)
        #expect(again.approval == .fullAccess)
    }

    @Test func aPresetFillsInTheFormAndTheAddressFindsItsPreset() {
        let form = ProviderForm(nil)
        #expect(form.name == "OpenAI")
        #expect(form.preset == .openAi)
        #expect(form.apiType == aiPresetService(preset: .openAi)?.protocol)

        form.choose(.deepSeek)
        #expect(form.name == "DeepSeek")
        #expect(form.apiType == .openAi)
        #expect(form.baseUrl == "https://api.deepseek.com/v1")
        // A name of the user's own stays.
        form.name = "公司的 DeepSeek"
        form.choose(.kimi)
        #expect(form.name == "公司的 DeepSeek")
        #expect(form.baseUrl == "https://api.moonshot.cn/v1")
        // A typed address shows its preset; 自定义 empties the address and a
        // preset's name.
        form.name = "Kimi"
        form.typeAddress("https://open.bigmodel.cn/api/paas/v4/")
        #expect(form.preset == .glm)
        #expect(form.name == AiPreset.glm.label)
        form.choose(.custom)
        #expect(form.baseUrl == "")
        #expect(form.name == "")
        #expect(form.preset == .custom)

        // Rows left empty are not saved.
        form.models += [.init(name: " gpt-6 "), .init(name: "")]
        #expect(form.draft.models == ["gpt-6"])
    }

    @Test func refreshingAddsTheNewestOfALongListAndAllOfAShortOne() async throws {
        let openAi = ProviderForm(nil)
        _ = openAi.addModel()
        openAi.models.append(.init(name: "gpt-6.2-sol"))
        service.models("gpt-4o", "gpt-6.2-sol", "gpt-6-luna", "gpt-6-realtime", "text-embedding-3-large")
        let listed = try await assistant.listModels(
            protocol: openAi.apiType, baseUrl: service.baseUrl, apiKey: "sk-test", publicId: nil)
        #expect(service.requests.last?.path == "/v1/models")
        #expect(service.requests.last?.headers["authorization"] == "Bearer sk-test")
        // The form's address is OpenAI's: only the newest generation, after
        // what it had.
        #expect(
            openAi.addListed(listed)
                == String(localized: "服务列出 \(5) 个模型，只加常用系列的最新一代：\(2) 个里新加了 \(1) 个"))
        #expect(openAi.models.map(\.name) == ["gpt-6.2-sol", "gpt-6-luna"])

        let local = ProviderForm(nil)
        local.choose(.ollama)
        #expect(local.addListed(["qwen3:32b", "llama4:8b"]) == String(localized: "服务列出 \(2) 个模型，新加了 \(2) 个"))
        #expect(local.addListed([]) == String(localized: "服务没有列出模型，请自己填写"))

        service.error(404, type: "not_found_error", message: "no such route")
        do {
            _ = try await assistant.listModels(
                protocol: .openAi, baseUrl: service.baseUrl, apiKey: nil, publicId: nil)
            Issue.record("a service without a list listed")
        } catch AssistantError.Provider(let kind, _, _) {
            #expect(kind == .notFound)
        }
    }

    @Test func testingAsksOneShortQuestionWithTheKeyTypedOrSaved() async throws {
        service.text("OK")
        try await assistant.check(
            protocol: .openAi, baseUrl: service.baseUrl, model: "deepseek-chat", apiKey: "sk-typed",
            publicId: nil)
        let asked = try #require(service.requests.first)
        #expect(asked.path == "/v1/chat/completions")
        #expect(asked.headers["authorization"] == "Bearer sk-typed")
        #expect(asked.body.contains("deepseek-chat"))

        // Nothing typed: the key saved for the service.
        let id = try await assistant.save(publicId: nil, draft: draft(), apiKey: "sk-saved")
        service.error(401, type: "authentication_error", message: "invalid api key")
        do {
            try await assistant.check(
                protocol: .openAi, baseUrl: service.baseUrl, model: "deepseek-chat", apiKey: "",
                publicId: id)
            Issue.record("a refused key passed")
        } catch {
            #expect(Describe.assistant(error) == Describe.provider(.keyRejected, serviceMessage: "invalid api key"))
            #expect(Describe.keyRejected(error))
        }
        #expect(service.requests.last?.headers["authorization"] == "Bearer sk-saved")
    }

    /// AI 助手's failures and notes in words of their own, as the desktop
    /// words them.
    @Test func everyFailureHasWords() {
        let kinds: [ProviderErrorKind] = [
            .keyRejected, .notFound, .quotaExhausted, .rateLimited, .overloaded, .contextTooLong,
            .badRequest, .serverError, .network, .timeout, .protocol,
        ]
        let ends: [TurnEnd] = [.done, .refused, .stopped, .stepLimit, .maxTokens, .contextFull]
        let said =
            kinds.map { Describe.provider($0, serviceMessage: nil) } + [
                Describe.assistant(AssistantFailure.store(detail: "disk full")),
                Describe.assistant(AssistantFailure.notFound),
                Describe.assistant(AssistantError.NoProvider),
                Describe.assistant(AssistantError.NotConnected),
                Describe.assistant(AssistantError.Unavailable(detail: "no file")),
            ] + ends.compactMap(Describe.turnEnd)
        #expect(Set(said).count == said.count, "\(said)")
        #expect(said.allSatisfy { !$0.isEmpty && !$0.contains("%") })
        #expect(Describe.turnEnd(.done) == nil)
        // What the service said comes after; nothing for an empty one.
        #expect(
            Describe.assistant(
                AssistantFailure.provider(kind: .quotaExhausted, status: 402, serviceMessage: "Insufficient Balance"))
                == String(localized: "\(Describe.provider(.quotaExhausted, serviceMessage: nil))（\("Insufficient Balance")）"))
        #expect(Describe.provider(.network, serviceMessage: " ") == Describe.provider(.network, serviceMessage: nil))
        #expect(!Describe.keyRejected(AssistantError.Provider(kind: .network, status: nil, serviceMessage: nil)))
    }
}
