import Foundation
import Observation
import ShellRSCore

/// 历史命令 beside a terminal: the commands the login's shell (bash, zsh or
/// fish) kept in its history file on the host, read with the desktop's
/// command on a channel of the terminal's own connection, as the desktop's
/// right sidebar reads them. The file read is the one the user picked when
/// the host has several, kept with the host and synced; else the one the
/// core finds.
///
/// It reads once opened and on 刷新, not by itself; a terminal that
/// connects again reads again if the last reading failed. As Android's
/// `HistoryModel`.
@MainActor
@Observable
final class HistoryModel {
    enum State: Equatable {
        case reading
        case read(shell: HistoryShell, file: String, found: [HistoryFile], entries: [HistoryEntry], truncated: Bool)
        /// No history file, or not one the login can read.
        case missing
        /// Not bash, zsh or fish, or no `sh` there.
        case unsupported
        case notConnected
        /// Why it could not be read, in words.
        case failed(String)
    }

    private(set) var state = State.reading
    /// What the search box holds: every word of it, in any case, is in a
    /// command shown.
    var query = ""
    /// What picking a file could not keep, until the user has seen it.
    var problem: String?

    @ObservationIgnored private let host: Host
    @ObservationIgnored private let store: HostStore
    @ObservationIgnored private let exec: HostExec
    @ObservationIgnored private var reading: Task<Void, Never>?

    init(host: Host, store: HostStore, exec: @escaping HostExec) {
        self.host = host
        self.store = store
        self.exec = exec
        read()
    }

    /// The commands the search lets through, the newest first.
    var shown: [HistoryEntry] {
        guard case .read(_, _, _, let entries, _) = state else { return [] }
        return entries.filter { Self.matches($0.command, query) }
    }

    /// Reads the history again, from the file picked if there is one.
    func read() {
        reading?.cancel()
        state = .reading
        let command = historyCommand(picked: store.historyFile(host: host.id))
        reading = Task { [weak self, exec] in
            let state: State
            do {
                let output = try await exec(command)
                // A long file is some hundreds of KB to read.
                let parsed = await Task.detached { parseHistory(output: output) }.value
                switch parsed {
                case .history(let shell, let file, let found, let entries, let truncated):
                    state = .read(shell: shell, file: file, found: found, entries: entries, truncated: truncated)
                case .missing:
                    state = .missing
                case .unsupported:
                    state = .unsupported
                }
            } catch SshError.NotConnected {
                state = .notConnected
            } catch {
                state = .failed(Describe.ssh(error))
            }
            guard !Task.isCancelled else { return }
            self?.state = state
        }
    }

    /// Reads `file` from now on, one of those the host has; kept with the
    /// host and synced.
    func pick(_ file: String) {
        do {
            try store.setHistoryFile(host: host.id, file: file)
        } catch {
            problem = Describe.store(error)
            return
        }
        read()
    }

    /// The terminal connected again: a reading that could not be made is
    /// made now.
    func terminalConnected() {
        switch state {
        case .notConnected, .failed:
            read()
        default:
            break
        }
    }

    /// Whether `command` holds every word of `query`, regardless of case,
    /// as the desktop searches.
    nonisolated static func matches(_ command: String, _ query: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy {
            command.localizedCaseInsensitiveContains($0)
        }
    }

    /// 「3 分钟前 · 执行 5 次」, or without a time 「执行 5 次」, at `now`
    /// in seconds since 1970.
    nonisolated static func summary(_ entry: HistoryEntry, now: Int64, calendar: Calendar = .current) -> String {
        let runs =
            entry.runs == 1
            ? String(localized: "执行 1 次")
            : String(localized: "执行 \(Int(entry.runs)) 次")
        guard let at = entry.lastRun else { return runs }
        return "\(whenRan(at, now: now, calendar: calendar)) · \(runs)"
    }

    /// How long ago `at` was: 「刚刚」, 「5 分钟前」, 「3 小时前」, 「2 天前」,
    /// and further back the day.
    nonisolated static func whenRan(_ at: Int64, now: Int64, calendar: Calendar = .current) -> String {
        let minute: Int64 = 60
        let hour = 60 * minute
        let day = 24 * hour
        // A host whose clock runs ahead says its commands ran in the future.
        let ago = now - at
        if ago < minute {
            return String(localized: "刚刚")
        } else if ago < hour {
            return String(localized: "\(Int(ago / minute)) 分钟前")
        } else if ago < day {
            return String(localized: "\(Int(ago / hour)) 小时前")
        } else if ago <= 30 * day {
            return String(localized: "\(Int(ago / day)) 天前")
        }
        let date = Date(timeIntervalSince1970: TimeInterval(at))
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// A command of several lines on one, its line breaks as 「↵」, as the
    /// desktop lists it.
    nonisolated static func oneLine(_ command: String) -> String {
        command.replacingOccurrences(of: "\n", with: " ↵ ")
    }
}
