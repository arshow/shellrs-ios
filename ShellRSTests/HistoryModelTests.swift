import Foundation
import ShellRSCore
import Testing

@testable import ShellRS

/// 历史命令's wording and search, as the desktop's. As Android's
/// `HistoryModelTest`.
@MainActor
struct HistoryModelTests {
    private let now: Int64 = 1_700_000_000
    private let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    @Test func whenItRanIsHowLongAgoThenTheDay() {
        func ran(_ ago: Int64) -> String { HistoryModel.whenRan(now - ago, now: now, calendar: utc) }
        #expect(ran(59) == String(localized: "刚刚"))
        // A host whose clock runs ahead.
        #expect(ran(-300) == String(localized: "刚刚"))
        #expect(ran(5 * 60) == String(localized: "\(5) 分钟前"))
        #expect(ran(3 * 3600 + 59) == String(localized: "\(3) 小时前"))
        #expect(ran(30 * 86400) == String(localized: "\(30) 天前"))
        #expect(ran(31 * 86400) == "2023-10-14")
        #expect(
            HistoryModel.summary(HistoryEntry(command: "ls", lastRun: nil, runs: 1), now: now)
                == String(localized: "执行 1 次"))
        #expect(
            HistoryModel.summary(HistoryEntry(command: "ls", lastRun: now, runs: 3), now: now)
                == "\(String(localized: "刚刚")) · \(String(localized: "执行 \(3) 次"))")
    }

    @Test func aSearchWantsEveryWordInAnyCase() {
        #expect(HistoryModel.matches("docker compose up -d", ""))
        #expect(HistoryModel.matches("docker compose up -d", "UP  docker"))
        #expect(!HistoryModel.matches("docker compose up -d", "docker down"))
        #expect(HistoryModel.oneLine("cd /tmp\nls") == "cd /tmp ↵ ls")
    }

    /// Read when opened; one that could not be is read once the terminal
    /// connects.
    @Test func itReadsAgainOnceTheTerminalConnects() async throws {
        let test = try TestCore()
        let store = test.core.store()
        let id = try await store.addHost(draft: draft(), password: .keep, proxyPassword: .keep)
        let host = FakeHost { _ in throw SshError.NotConnected }
        let history = HistoryModel(host: try #require(store.host(id: id)), store: store, exec: host.exec)
        try await waitUntil("not connected") { history.state == .notConnected }
        host.answer = { _ in "" }
        history.terminalConnected()
        try await waitUntil("read") { history.state == .unsupported }
        #expect(host.commands.count == 2)
        // Read already: connecting again changes nothing.
        history.terminalConnected()
        #expect(host.commands.count == 2)
    }
}
