import Foundation
import ShellRSCore
import Testing

@testable import ShellRS

/// A conversation beside a terminal, against a real core and a model
/// service on this computer. Its connection goes nowhere: a session starts
/// without logging in, and what these conversations do needs none.
@MainActor
struct ChatModelTests {
    let test: TestCore
    let defaults: UserDefaults
    let service: FakeModelService
    let assistant: AssistantModel
    let surface = TerminalSurface(fontSize: 13)
    let host: Host
    let connection: Connection

    init() async throws {
        test = try TestCore()
        defaults = try #require(UserDefaults(suiteName: "ChatModelTests.\(UUID().uuidString)"))
        defaults.set(true, forKey: "assistantEnabled")
        service = try FakeModelService()
        let store = test.core.store()
        assistant = AssistantModel(core: test.core, store: store, defaults: defaults)
        let id = try await store.addHost(
            draft: draft(name: "web-01", port: try closedPort()), password: .keep,
            proxyPassword: .keep)
        host = try #require(store.host(id: id))
        connection = test.core.connect(
            login: Login(
                host: "127.0.0.1", port: try closedPort(), user: "root", method: .noPassword,
                keyPath: nil, password: .temporary(host: 1), route: .direct))
    }

    @discardableResult
    private func provider(_ models: String... ) async throws -> String {
        try await assistant.save(
            publicId: nil,
            draft: AiProviderDraft(
                name: "Fake", protocol: .openAi, baseUrl: service.baseUrl,
                models: models.isEmpty ? ["model-a"] : models),
            apiKey: "sk-test")
    }

    private func chat() -> ChatModel {
        ChatModel(
            assistant: assistant, core: test.core, host: host, savedHost: { nil }, surface: surface,
            connection: { [connection] in connection })
    }

    private func turn(_ chat: ChatModel, _ text: String) async throws {
        #expect(chat.send(text), "not sent: \(text)")
        try await waitUntil("the turn ends") { !chat.busy }
    }

    private func model(of request: FakeModelService.Request?) -> String? {
        request?.json["model"] as? String
    }

    @Test func anAnswerStreamsInAndIsSavedWithItsUsage() async throws {
        try await provider()
        let chat = chat()
        service.text("Disk **is** fine.")
        try await turn(chat, "How is the disk?")
        #expect(chat.messages.map(\.role) == [.user, .assistant])
        #expect(chat.messages.last?.text == "Disk **is** fine.")
        #expect(chat.streaming == "")
        #expect(chat.status == nil)
        #expect(chat.title == "How is the disk?")
        #expect(chat.usage.input == 50)
        #expect(chat.usage.output == 10)
        let sent = try #require(service.requests.first)
        #expect(service.requests.count == 1)
        #expect(model(of: sent) == "model-a")
        #expect(sent.headers["authorization"] == "Bearer sk-test")
        #expect(sent.sent.contains("How is the disk?"))
        // The model is told the language to answer in.
        #expect(sent.body.contains(String(localized: "Simplified Chinese")))
    }

    @Test func aStreamedAnswerTakesTheListItemItsWordsHad() async throws {
        try await provider()
        let chat = chat()
        let gate = FakeModelService.Gate()
        service.textHeld("Part one. ", "Part two.", until: gate)
        #expect(chat.send("Tell me a lot."))
        try await waitUntil("words stream") { !chat.streaming.isEmpty }
        let streamed = chat.streamKey
        gate.release()
        try await waitUntil("the turn ends") { !chat.busy }
        let answer = try #require(chat.messages.last)
        #expect(answer.text == "Part one. Part two.")
        // The same row: a list scrolled up into the words keeps its place
        // when the answer comes.
        #expect(chat.key(answer) == streamed)
        // Every message has a key of its own, and the next words another.
        let keys = chat.messages.map(chat.key)
        #expect(Set(keys).count == keys.count)
        #expect(!keys.contains(chat.streamKey))
    }

    @Test func theTerminalIsReadFromTheScreen() async throws {
        try await provider()
        let chat = chat()
        surface.feed(Data("$ uptime\r\n 10:00 up 3 days, load average: 0.42\r\n$ ".utf8))
        service.tool("call_1", "read_terminal", ["lines": 20])
        service.text("The load is low.")
        try await turn(chat, "Is it busy?")
        #expect(service.requests.count == 2)
        #expect(service.requests.last?.sent.contains("load average: 0.42") == true)
        let call = try #require(chat.messages[1].calls.first)
        #expect(call.name == "read_terminal")
        #expect(chat.results[call.id]?.status == .ok)
        #expect(chat.messages.last?.text == "The load is low.")
    }

    @Test func aCommandIsAskedAboutAndDeclined() async throws {
        try await provider()
        assistant.approval = .ask
        let chat = chat()
        service.tool("call_1", "run_command", ["command": "df -h"])
        service.text("Then I will not.")
        #expect(chat.send("disk?"))
        try await waitUntil("asked") { chat.calls.values.contains { $0.phase == .asking } }
        let (id, asking) = try #require(chat.calls.first)
        #expect(asking.needsApproval)
        #expect(!asking.dangerous)
        #expect(asking.call == .runCommand(command: "df -h", cwd: nil, timeoutSeconds: 60))
        #expect(chat.busy)
        chat.deny(id)
        try await waitUntil("the turn ends") { !chat.busy }
        #expect(chat.results[id]?.status == .denied)
        #expect(chat.messages.last?.text == "Then I will not.")
    }

    @Test func underApproveForMeOnlyADangerousCommandIsAsked() async throws {
        try await provider()
        let chat = chat()
        service.tool("call_1", "run_command", ["command": "rm -rf /tmp/x"])
        service.text("ok")
        #expect(chat.send("clean up"))
        try await waitUntil("asked") { !chat.calls.isEmpty }
        let asking = try #require(chat.calls.values.first)
        #expect(asking.phase == .asking)
        #expect(asking.dangerous)
        chat.stop()
        try await waitUntil("stopped") { !chat.busy }
        #expect(chat.status == .ended(.stopped, String(localized: "已停止。")))
    }

    @Test func aCommandGoesOnTheShellsLineForTheUserToRun() async throws {
        try await provider()
        assistant.approval = .ask
        let chat = chat()
        var typed = Data()
        surface.onInput = { typed.append($0) }
        service.tool("call_1", "run_command", ["command": "df -h"])
        service.text("It is on your line.")
        #expect(chat.send("disk?"))
        try await waitUntil("asked") { !chat.calls.isEmpty }
        let id = try #require(chat.calls.keys.first)
        #expect(chat.insert(id) == nil)
        // What was typed there goes (Ctrl+E, Ctrl+U), the command takes its
        // place, and nothing runs it.
        #expect(typed == Data("\u{05}\u{15}df -h".utf8))
        try await waitUntil("the turn ends") { !chat.busy }
        #expect(chat.messages.last?.text == "It is on your line.")
        #expect(service.requests.last?.sent.contains("df -h") == true)
    }

    @Test func aSavedConversationComesBackAsItWasLeft() async throws {
        let id = try await provider("model-a", "model-b")
        let chat = chat()
        chat.choose(ModelChoice(provider: try #require(assistant.provider(id)), model: "model-b"))
        chat.setApproval(.fullAccess)
        service.text("first")
        try await turn(chat, "one")
        #expect(model(of: service.requests.last) == "model-b")
        // The settings' 批准方式 stays as it was.
        #expect(assistant.approval == .approveForMe)

        // Another terminal on the host: its history has it.
        let other = self.chat()
        #expect(other.approval == .approveForMe)
        let saved = try #require(other.history().first)
        #expect(other.history().count == 1)
        other.open(saved)
        #expect(other.messages.map(\.text) == ["one", "first"])
        #expect(other.model?.model == "model-b")
        #expect(other.approval == .fullAccess)
        #expect(other.usage == chat.usage)
        // Going on with it on another model: the same conversation, the new
        // model asked.
        other.choose(ModelChoice(provider: try #require(assistant.provider(id)), model: "model-a"))
        service.text("second")
        try await turn(other, "two")
        #expect(model(of: service.requests.last) == "model-a")
        #expect(service.requests.last?.sent.contains("first") == true)
        #expect(other.history().count == 1)
        #expect(other.messages.count == 4)
    }

    @Test func aRefusedKeyLeadsToItsService() async throws {
        try await provider()
        let chat = chat()
        service.error(401, type: "authentication_error", message: "invalid api key")
        try await turn(chat, "hello")
        guard case .failed(let text, let keyRejected) = chat.status else {
            Issue.record("not failed: \(String(describing: chat.status))")
            return
        }
        #expect(keyRejected)
        #expect(text == Describe.provider(.keyRejected, serviceMessage: "invalid api key"))
        // The question stays; another can be asked.
        #expect(chat.messages.first?.text == "hello")
        service.text("hi")
        try await turn(chat, "again")
        #expect(chat.status == nil)
    }

    @Test func nothingGoesWhileOffOrWithoutAService() async throws {
        let chat = chat()
        #expect(!chat.send("hello"))
        #expect(
            chat.status
                == .failed(
                    String(localized: "还没有模型服务。添加一个，就能在这里问这台主机的事。"), keyRejected: false))
        try await provider()
        assistant.enabled = false
        #expect(!chat.canSend)
        #expect(!chat.send("hello"))
        assistant.enabled = true
        #expect(chat.canSend)
        #expect(service.requests.isEmpty)
    }

    @Test func deletedConversationsStartOver() async throws {
        try await provider()
        let chat = chat()
        // As the app does: every panel hears of a deletion.
        assistant.onConversationDeleted = { [chat] in chat.conversationGone($0) }
        service.text("answer")
        try await turn(chat, "question")
        #expect(chat.messages.count == 2)
        try assistant.deleteAllConversations()
        #expect(chat.messages.isEmpty)
        #expect(chat.conversation == nil)
        #expect(chat.history().isEmpty)
        // What goes next is a new conversation.
        service.text("again")
        try await turn(chat, "new question")
        #expect(chat.history().count == 1)
    }

    @Test func endingLetsTheSessionGo() async throws {
        try await provider()
        let chat = chat()
        let held = FakeModelService.Gate()
        service.push(.hang(held))
        #expect(chat.send("slow"))
        try await waitUntil("asked") { !service.requests.isEmpty }
        chat.end()
        #expect(!chat.busy)
        held.release()
        // A new session afterwards, on the same conversation.
        service.text("fast")
        try await turn(chat, "again")
        #expect(chat.messages.last?.text == "fast")
    }
}
