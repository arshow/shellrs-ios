import Foundation
import ShellRSCore

/// Runs a command on a channel of the terminal's connection, beside the
/// shell: what it printed.
typealias HostExec = @MainActor (String) async throws -> Data

/// Why a tool has nothing to show of its host. Each words it its own way.
enum ToolProblem: Equatable {
    case notConnected
    /// The program it is about is not there.
    case missing
    /// A host it cannot read: `uname -s` when it has one.
    case unsupported(String?)
    /// Why it could not be read, in words.
    case failed(String)

    /// Why a command gave nothing.
    init(_ error: Error) {
        if case SshError.NotConnected = error {
            self = .notConnected
        } else {
            self = .failed(String(localized: "读取失败：\(Describe.ssh(error))"))
        }
    }
}

/// Why something could not be read from the host, in words.
struct Unread: Error, Equatable {
    let words: String
}

/// What `command` printed on the host, as `parse` reads it, or why not:
/// `unreadable` when there is no command for it, as for a name that is none.
@MainActor
func askHost<T>(
    _ exec: HostExec, _ command: String?, unreadable: String, _ parse: (Data) throws(Unread) -> T
) async -> Result<T, Unread> {
    guard let command else { return .failure(Unread(words: unreadable)) }
    let output: Data
    do {
        output = try await exec(command)
    } catch {
        switch ToolProblem(error) {
        case .failed(let words): return .failure(Unread(words: words))
        default: return .failure(Unread(words: String(localized: "终端没有连接")))
        }
    }
    do {
        return .success(try parse(output))
    } catch {
        return .failure(error)
    }
}

/// The pause between a tool's readings, which 刷新 or a command cuts short.
@MainActor
final class Pause {
    private var asked: Duration?
    private var sleep: Task<Void, Never>?

    /// Ends the pause, `after` a while: what a command did shows a moment
    /// later.
    func end(after: Duration = .zero) {
        asked = after
        sleep?.cancel()
    }

    /// Forgets an `end` nobody was waiting for.
    func reset() {
        asked = nil
    }

    /// Waits `time`, or with none until ended; whether it was.
    func wait(_ time: Duration?) async -> Bool {
        if asked == nil {
            let sleep = Task { _ = try? await Task.sleep(for: time ?? .seconds(365 * 86_400)) }
            self.sleep = sleep
            await withTaskCancellationHandler {
                await sleep.value
            } onCancel: {
                sleep.cancel()
            }
            self.sleep = nil
        }
        guard let after = asked else { return false }
        asked = nil
        try? await Task.sleep(for: after)
        return true
    }
}
