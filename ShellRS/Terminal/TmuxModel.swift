import Foundation
import Observation

/// The tmux sessions seen from one SSH terminal. In particular, the current
/// client belongs to the terminal's PTY, even when two terminals use one host.
@MainActor
@Observable
final class TmuxModel {
    enum State: Equatable {
        case idle
        case loading
        case ready(TmuxSnapshot)
        case missing
        case unsupported
        case failed(String)
    }

    enum Action {
        case create(String?)
        case attach(TmuxSessionInfo)
        case detach
        case rename(TmuxSessionInfo, to: String)
        case kill(TmuxSessionInfo)
    }

    private(set) var state = State.idle
    private(set) var isBusy = false
    private(set) var actionError: String?

    private let execute: @MainActor (String) async throws -> String
    private let enter: @MainActor (String) throws -> Void
    @ObservationIgnored private var generation = 0

    init(
        execute: @escaping @MainActor (String) async throws -> String,
        enter: @escaping @MainActor (String) throws -> Void
    ) {
        self.execute = execute
        self.enter = enter
    }

    func reset() {
        generation += 1
        state = .idle
        isBusy = false
        actionError = nil
    }

    func clearActionError() {
        actionError = nil
    }

    func refresh() async {
        guard !isBusy else { return }
        let generation = generation
        isBusy = true
        clearActionError()
        if case .ready = state {} else { state = .loading }
        // The reading is cached on the session and can finish if the user
        // closes or switches panes while SwiftUI's appearance task is running.
        await Task { await reload(generation) }.value
        if self.generation == generation { isBusy = false }
    }

    @discardableResult
    func perform(_ action: Action) async -> Bool {
        guard !isBusy, case .ready = state else { return false }
        let generation = generation
        isBusy = true
        clearActionError()
        defer { if self.generation == generation { isBusy = false } }

        do {
            // The user can enter or leave tmux in the terminal while the pane
            // is open. Choose the command route using a new server reading.
            guard let snapshot = apply(try await read(generation)) else { return false }
            let command: String?
            let interactive: Bool
            switch action {
            case .create(let name):
                try checkName(name, in: snapshot)
                interactive = snapshot.client == nil
                command = TmuxCommand.create(name, client: snapshot.client)
            case .attach(let session):
                try checkSession(session, in: snapshot)
                if snapshot.current == session.id { return true }
                interactive = snapshot.client == nil
                command = TmuxCommand.attach(session.id, client: snapshot.client)
            case .detach:
                guard let client = snapshot.client else { throw TmuxProblem.clientUnavailable }
                interactive = false
                command = TmuxCommand.detach(client)
            case .rename(let session, to: let name):
                try checkSession(session, in: snapshot)
                if name == session.name { return true }
                try checkName(name, in: snapshot)
                interactive = false
                command = TmuxCommand.rename(session.id, to: name)
            case .kill(let session):
                try checkSession(session, in: snapshot)
                interactive = false
                command = TmuxCommand.kill(session.id)
            }
            guard let command else { throw TmuxProblem.sessionChanged }

            if interactive {
                guard snapshot.tty != nil, snapshot.shellInForeground != false else {
                    throw TmuxProblem.shellUnavailable
                }
                try enter(command)
                try await confirmAttachment(action, generation: generation)
            } else {
                let failure = TmuxCommand.failure(in: try await execute(command))
                // A create can succeed before a switch-client fails, so read the
                // table even when tmux returned an error for the combined command.
                await reload(generation)
                try checkGeneration(generation)
                if let failure { throw TmuxProblem.remote(failure) }
            }
            return true
        } catch {
            guard self.generation == generation, !Task.isCancelled else { return false }
            actionError = message(for: error)
            return false
        }
    }

    private func confirmAttachment(_ action: Action, generation: Int) async throws {
        // A typed command has no exit status on the exec channel. Keep the
        // pane open until a probe sees the selected tmux client on this PTY.
        for delay in [300, 650, 1_000] {
            try await Task.sleep(for: .milliseconds(delay))
            guard let snapshot = apply(try await read(generation)) else { continue }
            switch action {
            case .attach(let session) where snapshot.current == session.id:
                return
            case .create(let name):
                if let current = snapshot.current,
                    snapshot.sessions.contains(where: { $0.id == current && (name == nil || $0.name == name) })
                {
                    return
                }
            default:
                break
            }
        }
        throw TmuxProblem.attachmentUnconfirmed
    }

    private func read(_ generation: Int) async throws -> TmuxRead {
        try checkGeneration(generation)
        let output = try await execute(TmuxCommand.read)
        try checkGeneration(generation)
        return TmuxCommand.parse(output)
    }

    private func reload(_ generation: Int) async {
        do {
            apply(try await read(generation))
        } catch {
            if self.generation == generation { state = .failed(message(for: error)) }
        }
    }

    @discardableResult
    private func apply(_ result: TmuxRead) -> TmuxSnapshot? {
        switch result {
        case .available(let snapshot):
            state = .ready(snapshot)
            return snapshot
        case .missing:
            state = .missing
        case .unsupported:
            state = .unsupported
        case .failed(let reason):
            state = .failed(reason)
        }
        return nil
    }

    private func checkGeneration(_ generation: Int) throws {
        guard self.generation == generation else { throw CancellationError() }
        try Task.checkCancellation()
    }

    private func checkSession(_ session: TmuxSessionInfo, in snapshot: TmuxSnapshot) throws {
        guard snapshot.sessions.contains(where: { $0.id == session.id && $0.name == session.name }) else {
            throw TmuxProblem.sessionChanged
        }
    }

    private func checkName(_ name: String?, in snapshot: TmuxSnapshot) throws {
        guard let name else { return }
        guard TmuxCommand.validName(name) else { throw TmuxProblem.invalidName }
        if snapshot.sessions.contains(where: { $0.name == name }) {
            throw TmuxProblem.nameTaken(name)
        }
    }

    private func message(for error: Error) -> String {
        (error as? TmuxProblem)?.message ?? Describe.ssh(error)
    }
}

enum TmuxProblem: Error {
    case shellUnavailable
    case clientUnavailable
    case attachmentUnconfirmed
    case sessionChanged
    case invalidName
    case nameTaken(String)
    case remote(String)

    var message: String {
        switch self {
        case .shellUnavailable:
            String(localized: "请先让终端回到 shell 提示符，再试一次。")
        case .clientUnavailable:
            String(localized: "此终端未连接到 tmux 会话。")
        case .attachmentUnconfirmed:
            String(localized: "未检测到此终端进入 tmux 会话，请查看终端输出。")
        case .sessionChanged:
            String(localized: "tmux 会话已变化，请重新选择。")
        case .invalidName:
            String(localized: "名称最多 64 个字符，只能使用字母、数字、连字符和下划线，且不能以连字符开头")
        case .nameTaken(let name):
            String(localized: "已有名为“\(name)”的会话")
        case .remote(let message):
            message
        }
    }
}
