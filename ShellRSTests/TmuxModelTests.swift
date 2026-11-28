import Testing

@testable import ShellRS

@MainActor
struct TmuxModelTests {
    @Test func attachingUsesTheClientFromTheFreshReading() async throws {
        let host = HostReplies([
            reading(), reading(current: "$2"), "@@status 0", reading(current: "$1"),
        ])
        let model = host.model()
        await model.refresh()
        let session = try session(in: model)

        #expect(await model.perform(.attach(session)))
        #expect(host.typed.isEmpty)
        #expect(host.commands.count == 4)
        #expect(host.commands.contains { $0.contains("switch-client -c /dev/pts/3 -t \\$1") })
        if case .ready(let snapshot) = model.state {
            #expect(snapshot.current == "$1")
        } else {
            Issue.record("Expected the refreshed tmux snapshot")
        }
    }

    @Test func attachingFromTheShellWaitsForTheRightClient() async throws {
        let host = HostReplies([reading(), reading(), reading(current: "$1")])
        let model = host.model()
        await model.refresh()
        let session = try session(in: model)
        let command = try #require(TmuxCommand.attach("$1", client: nil))

        #expect(await model.perform(.attach(session)))
        #expect(host.typed == [command])
        #expect(host.commands == Array(repeating: TmuxCommand.read, count: 3))
    }

    @Test func attachingDoesNotTypeIntoAForegroundProcess() async throws {
        let host = HostReplies([reading(), reading(shell: "no")])
        let model = host.model()
        await model.refresh()
        let session = try session(in: model)

        #expect(await !model.perform(.attach(session)))
        #expect(host.typed.isEmpty)
        #expect(host.commands == [TmuxCommand.read, TmuxCommand.read])
        #expect(model.actionError == TmuxProblem.shellUnavailable.message)
    }

    @Test func endingAChangedSessionRequiresChoosingItAgain() async throws {
        let host = HostReplies([reading(), reading(firstName: "replacement")])
        let model = host.model()
        await model.refresh()
        let session = try session(in: model)

        #expect(await !model.perform(.kill(session)))
        #expect(host.commands == [TmuxCommand.read, TmuxCommand.read])
        #expect(model.actionError == TmuxProblem.sessionChanged.message)
    }

    private func session(in model: TmuxModel) throws -> TmuxSessionInfo {
        guard case .ready(let snapshot) = model.state else {
            throw TestError.unexpectedReply
        }
        return try #require(snapshot.sessions.first)
    }

    private func reading(current: String? = nil, shell: String = "yes", firstName: String = "first") -> String {
        """
        @@version
        tmux 3.5
        @@tty
        pts/3
        @@foreground
        \(shell)
        @@clients
        \(current.map { "/dev/pts/3 \($0)" } ?? "")
        @@sessions
        $1:0:1:\(firstName):/home
        $2:0:1:second:/tmp
        @@status 0
        """
    }

    private enum TestError: Error { case unexpectedReply }

    @MainActor
    private final class HostReplies {
        private var replies: [String]
        private(set) var commands: [String] = []
        private(set) var typed: [String] = []

        init(_ replies: [String]) { self.replies = replies }

        func model() -> TmuxModel {
            TmuxModel(execute: { command in
                self.commands.append(command)
                guard !self.replies.isEmpty else { throw TestError.unexpectedReply }
                return self.replies.removeFirst()
            }, enter: { self.typed.append($0) })
        }
    }
}
