import Foundation
import Observation
import ShellRSCore

/// AI 助手 beside one terminal, as the desktop's panel keeps a chat per
/// terminal: the conversation shown, the model and 批准方式 it goes on
/// with, and the session that runs it, started on the first message and
/// attached to the terminal's connection. A session is for one connection
/// and one model: changing either ends it, and the next message starts
/// another on the same conversation.
@MainActor
@Observable
final class ChatModel {
    /// A call the model made in this session, as the panel shows it until
    /// its result is in the conversation.
    struct LiveCall: Equatable {
        var call: AssistantCall
        var needsApproval: Bool
        var dangerous: Bool
        var phase: Phase
    }

    enum Phase: Equatable {
        case asking
        case running
        case done
    }

    /// What the panel says under the conversation.
    enum Status: Equatable {
        case retrying(attempt: UInt32, of: UInt32)
        /// How a turn ended that did not simply end.
        case ended(TurnEnd, String)
        /// `keyRejected`: the way out is the service's form.
        case failed(String, keyRejected: Bool)

        /// The user may say 继续.
        var canContinue: Bool {
            if case .ended(let end, _) = self {
                return end == .stepLimit || end == .maxTokens
            }
            return false
        }
    }

    /// The host as the terminal opened it.
    let host: Host
    @ObservationIgnored private let assistant: AssistantModel
    @ObservationIgnored private let core: Core
    /// The host as it is saved now, with the system it was last found to run.
    @ObservationIgnored private let savedHost: () -> Host?
    @ObservationIgnored private let surface: TerminalSurface
    /// The terminal's connection now; nil while it is not connected.
    @ObservationIgnored private let connection: () -> Connection?

    /// The conversation's messages: the user's, the model's answers and the
    /// tools' results.
    private(set) var messages: [AssistantMessage] = []
    /// The calls of this session, by id.
    private(set) var calls: [String: LiveCall] = [:]
    /// What streams of the answer being written, and of its reasoning.
    private(set) var streaming = ""
    private(set) var thinking = ""
    /// The list's id for the words streaming now, and later for the answer
    /// they became: one row, so a list scrolled up into the words keeps its
    /// place when the answer takes their place.
    private(set) var streamKey = "s0"
    @ObservationIgnored private var streams = 0
    @ObservationIgnored private var streamedKeys: [Int64: String] = [:]
    /// What is typed in the box to ask in, not sent yet: kept as the window
    /// changes shape and the panel is put away.
    var draft = ""
    /// A turn goes on: the composer's button stops it.
    private(set) var busy = false
    private(set) var status: Status?
    /// The conversation shown, once saved; nil for a new one.
    private(set) var conversation: String?
    private(set) var title = ""
    private var chosenProvider: String?
    private var chosenModel: String?
    private var ownApproval: Approval?
    /// What the conversation's requests took, and how much of the model's
    /// room the last one filled.
    private(set) var usage = AssistantUsage(input: 0, output: 0, cacheRead: 0, cacheWrite: 0)
    private(set) var context: (used: UInt64, window: UInt64)?
    /// The service answered without saying what it took.
    private(set) var usageUnknown = false

    @ObservationIgnored private var session: AssistantSession?
    @ObservationIgnored private var events: Task<Void, Never>?
    /// The session starting now, until it has; another start or its end
    /// makes this one's outcome stale.
    @ObservationIgnored private var starting: Int?
    @ObservationIgnored private var starts = 0
    /// An approval chosen before the session started, to give it once it has.
    @ObservationIgnored private var approvalToSet: Approval?
    /// Streamed words not shown yet, and the flush that shows them.
    @ObservationIgnored private var pendingText = ""
    @ObservationIgnored private var pendingThinking = ""
    @ObservationIgnored private var flush: Task<Void, Never>?

    init(
        assistant: AssistantModel, core: Core, host: Host, savedHost: @escaping () -> Host?,
        surface: TerminalSurface, connection: @escaping () -> Connection?
    ) {
        self.assistant = assistant
        self.core = core
        self.host = host
        self.savedHost = savedHost
        self.surface = surface
        self.connection = connection
    }

    /// The list's id for a message: an answer that was streamed has the id
    /// its words had.
    func key(_ message: AssistantMessage) -> String {
        streamedKeys[message.seq] ?? "m\(message.seq)"
    }

    /// The model the next message goes to: the one chosen here or the
    /// conversation's, else the default.
    var model: ModelChoice? {
        assistant.model(provider: chosenProvider, model: chosenModel)
    }

    /// Each service and its models, for the menu that picks one.
    var choices: [(provider: AiProvider, models: [ModelChoice])] {
        assistant.choices
    }

    /// 批准方式 here: the conversation's own, else the settings'.
    var approval: Approval {
        ownApproval ?? assistant.approval
    }

    /// Whether a message can go now.
    var canSend: Bool {
        assistant.enabled && !busy && model != nil && connection() != nil
    }

    /// Asks `text`, starting the session the first time. False when it
    /// cannot go now.
    @discardableResult
    func send(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, assistant.enabled, !busy else {
            return false
        }
        guard let choice = model else {
            status = .failed(
                String(localized: "还没有模型服务。添加一个，就能在这里问这台主机的事。"), keyRejected: false)
            return false
        }
        guard let connection = connection() else {
            status = .failed(String(localized: "终端没有连接"), keyRejected: false)
            return false
        }
        status = nil
        busy = true
        if let session {
            session.send(text: text, context: hostContext())
        } else {
            start(choice, on: connection, asking: text)
        }
        return true
    }

    /// 继续, after a turn paused at its limit: the button's words are what
    /// the model is told.
    func goOn() {
        send(Self.goOnWords)
    }

    static var goOnWords: String {
        String(
            localized: "assistant.continue", defaultValue: "继续",
            comment: "The button after a turn paused at its limit, and what it tells the model")
    }

    private func start(_ choice: ModelChoice, on connection: Connection, asking text: String) {
        starts += 1
        let attempt = starts
        starting = attempt
        // Only one the store has goes on: a turn ended before it was saved
        // left nothing to go on with.
        let saved = conversation.flatMap { id in
            (try? core.assistantConversation(publicId: id)) != nil ? id : nil
        }
        let start = AssistantStart(
            providerPublicId: choice.provider.publicId, model: choice.model,
            hostPublicId: host.publicId, hostLabel: host.title, conversation: saved,
            approval: assistant.approval,
            language: String(
                localized: "Simplified Chinese",
                comment: "The language the model answers in, by its English name: not shown"))
        Task {
            do {
                let started = try await core.startAssistant(start: start, connection: connection)
                guard starting == attempt else {
                    // Ended while it started: another conversation, or the
                    // terminal went.
                    started.end()
                    return
                }
                starting = nil
                session = started
                if let approval = approvalToSet {
                    started.setApproval(approval: approval)
                    approvalToSet = nil
                }
                started.send(text: text, context: hostContext())
                events = pump(started)
            } catch {
                guard starting == attempt else { return }
                starting = nil
                busy = false
                status = .failed(Describe.assistant(error), keyRejected: Describe.keyRejected(error))
            }
        }
    }

    /// What happens in `running`, until it ends or another takes its place.
    private func pump(_ running: AssistantSession) -> Task<Void, Never> {
        Task { [weak self] in
            while let event = await running.nextEvent() {
                guard let self, self.session === running else {
                    return
                }
                self.handle(event, from: running)
            }
        }
    }

    private func handle(_ event: AssistantEvent, from running: AssistantSession) {
        switch event {
        case .opened(let publicId, let title, let messages):
            conversation = publicId
            self.title = title
            self.messages = messages
        case .messageAdded(let message):
            if message.role == .assistant {
                streamedKeys[message.seq] = streamKey
                dropStreamed()
            }
            messages.append(message)
        case .requestStarted:
            dropStreamed()
        case .textDelta(let text):
            if case .retrying = status {
                status = nil
            }
            pendingText += text
            publishSoon()
        case .thinkingDelta(let text):
            pendingThinking += text
            publishSoon()
        case .toolCall(let id, let call, let needsApproval, let dangerous):
            self.call(id, call, needsApproval: needsApproval, dangerous: dangerous, on: running)
        case .toolFinished(let id, _):
            calls[id]?.phase = .done
        case .retrying(let attempt, let of, _):
            dropStreamed()
            status = .retrying(attempt: attempt, of: of)
        case .usage(let input, let output, let cacheRead, let cacheWrite, let context, let window):
            usage = AssistantUsage(
                input: input, output: output, cacheRead: cacheRead, cacheWrite: cacheWrite)
            self.context = (context, window)
            usageUnknown = false
        case .trimmed:
            break
        case .approvalChanged(let approval):
            ownApproval = approval
        case .turnEnded(let end):
            dropStreamed()
            turnOver()
            status = Describe.turnEnd(end).map { .ended(end, $0) }
            let answered = messages.last { $0.role == .assistant }
            usageUnknown = answered != nil && answered?.usage == nil && context == nil
            // The turn saved it, and named it the first time.
            if let conversation,
                let saved = try? core.assistantConversation(publicId: conversation)
            {
                title = saved.title
            }
        case .failed(let failure):
            dropStreamed()
            turnOver()
            var keyRejected = false
            if case .provider(.keyRejected, _, _) = failure {
                keyRejected = true
            }
            status = .failed(Describe.assistant(failure), keyRejected: keyRejected)
        }
    }

    /// The model called a tool: the terminal's text is answered here; the
    /// rest run on the connection, asked first when the policy says.
    private func call(
        _ id: String, _ call: AssistantCall, needsApproval: Bool, dangerous: Bool,
        on running: AssistantSession
    ) {
        switch call {
        case .readTerminal(let lines):
            let recent = surface.recentText(lines: Int(lines))
            calls[id] = LiveCall(call: call, needsApproval: false, dangerous: false, phase: .running)
            running.answerTerminal(id: id, text: recent.text, fullScreen: recent.fullScreen)
        case .runCommand, .readFile:
            if needsApproval {
                calls[id] = LiveCall(
                    call: call, needsApproval: true, dangerous: dangerous, phase: .asking)
            } else {
                calls[id] = LiveCall(
                    call: call, needsApproval: false, dangerous: dangerous, phase: .running)
                running.runCall(id: id, remember: false)
            }
        }
    }

    /// 执行: the call runs on the connection; with `remember`, its kind is not
    /// asked about again in this conversation.
    func approve(_ id: String, remember: Bool) {
        guard calls[id]?.phase == .asking, let session else { return }
        calls[id]?.phase = .running
        session.runCall(id: id, remember: remember)
    }

    /// 拒绝.
    func deny(_ id: String) {
        guard calls[id]?.phase == .asking, let session else { return }
        calls[id]?.phase = .running
        session.deny(id: id)
    }

    /// 插入终端: the command goes on the shell's line for the user to run,
    /// and the model hears so. Nil when it went in, else why not.
    func insert(_ id: String) -> String? {
        guard let live = calls[id], live.phase == .asking,
            case .runCommand(let command, _, _) = live.call, let session
        else {
            return nil
        }
        guard connection() != nil else {
            return String(localized: "终端没有连接")
        }
        switch surface.insertCommand(command) {
        case .fullScreen:
            return String(localized: "终端里正在运行全屏程序，先退出它")
        case .multiline:
            return String(localized: "这是一条多行命令，在这个终端里不能插入，只能执行")
        case nil:
            break
        }
        calls[id]?.phase = .running
        session.answerInserted(id: id, command: command)
        return nil
    }

    /// Stops the turn going on and the commands it runs.
    func stop() {
        session?.stop()
        if starting != nil {
            starting = nil
            busy = false
        }
    }

    /// 批准方式 for this conversation only; the settings' stays as it is.
    func setApproval(_ approval: Approval) {
        ownApproval = approval
        if let session {
            session.setApproval(approval: approval)
        } else {
            approvalToSet = approval
        }
    }

    /// The model the next message goes to; a session on another ends.
    func choose(_ choice: ModelChoice) {
        guard !busy, !choice.isSame(as: model) else { return }
        chosenProvider = choice.provider.publicId
        chosenModel = choice.model
        endSession()
    }

    /// 新建对话: the same model, the settings' 批准方式.
    func newConversation() {
        let choice = model
        endSession()
        reset()
        chosenProvider = choice?.provider.publicId
        chosenModel = choice?.model
    }

    /// A saved conversation, shown as it was left, to go on with.
    func open(_ info: ConversationInfo) {
        let shown: [AssistantMessage]
        do {
            shown = try core.assistantMessages(publicId: info.publicId)
        } catch {
            status = .failed(Describe.assistant(error), keyRejected: false)
            return
        }
        endSession()
        reset()
        conversation = info.publicId
        title = info.title
        chosenProvider = info.providerPublicId
        chosenModel = info.model.isEmpty ? nil : info.model
        ownApproval = info.approval
        messages = shown
        if let saved = try? core.assistantUsage(publicId: info.publicId) {
            usage = saved
        }
    }

    /// The saved conversations about this host, the latest first.
    func history() -> [ConversationInfo] {
        (try? core.assistantConversations(hostPublicId: host.publicId)) ?? []
    }

    /// Deletes a saved conversation; every panel showing it starts over.
    func delete(_ info: ConversationInfo) throws {
        try core.deleteAssistantConversation(publicId: info.publicId)
        assistant.conversationDeleted(info.publicId)
    }

    /// `publicId` was deleted, or every conversation when nil: shown here,
    /// this starts over.
    func conversationGone(_ publicId: String?) {
        guard let shown = conversation else { return }
        if publicId == nil || publicId == shown {
            newConversation()
        }
    }

    /// The terminal connected again: its session was on the connection that
    /// went, the conversation goes on.
    func terminalConnected() {
        endSession()
    }

    /// The terminal closed: the turn stops, its commands with it.
    func terminalClosed() {
        stop()
    }

    /// The terminal is gone for good.
    func end() {
        endSession()
    }

    /// What the calls of the conversation came to, by id, from the tools'
    /// messages.
    var results: [String: AssistantToolResult] {
        var results: [String: AssistantToolResult] = [:]
        for message in messages where message.role == .toolResults {
            for result in message.results {
                results[result.callId] = result
            }
        }
        return results
    }

    private func turnOver() {
        busy = false
        // Calls not answered were cancelled with the turn: their results say so.
        for id in calls.keys where calls[id]?.phase != .done {
            calls[id]?.phase = .done
        }
    }

    private func endSession() {
        starting = nil
        guard let running = session else {
            busy = false
            return
        }
        session = nil
        events?.cancel()
        events = nil
        running.end()
        busy = false
        flush?.cancel()
        pendingText = ""
        pendingThinking = ""
        streaming = ""
        thinking = ""
        calls = [:]
    }

    private func reset() {
        messages = []
        streamedKeys = [:]
        calls = [:]
        status = nil
        conversation = nil
        title = ""
        ownApproval = nil
        approvalToSet = nil
        usage = AssistantUsage(input: 0, output: 0, cacheRead: 0, cacheWrite: 0)
        context = nil
        usageUnknown = false
    }

    /// Streamed words show a step at a time: Markdown is laid out again
    /// each time.
    private func publishSoon() {
        guard flush == nil else { return }
        flush = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard let self, !Task.isCancelled else { return }
            streaming += pendingText
            thinking += pendingThinking
            pendingText = ""
            pendingThinking = ""
            flush = nil
        }
    }

    private func dropStreamed() {
        flush?.cancel()
        flush = nil
        pendingText = ""
        pendingThinking = ""
        streaming = ""
        thinking = ""
        streams += 1
        streamKey = "s\(streams)"
    }

    private func hostContext() -> AssistantContext {
        let saved = savedHost()
        let user = saved?.user ?? host.user
        return AssistantContext(
            os: (saved?.os ?? host.os)?.name, user: user.isEmpty ? nil : user, cwd: nil)
    }
}
