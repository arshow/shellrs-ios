import Foundation
import ShellRSCore
import Testing

@testable import ShellRS

// The tools beside a terminal, on a host that prints what the test says; as
// Android's `TmuxModelTest`, `ServicesModelTest` and the others. The
// commands and their parsing are tested in shell-rs.
//
// A `World` and its closures hold each other on purpose: a reading may still
// be on its way as the test ends.

/// The row of tools over the sidebar beside a terminal.
@MainActor
struct ToolStripTests {
    @Test func everyToolIsInSightOrTheEdgeSaysThereAreMore() {
        #expect(ToolStrip.iconWidth(room: 312, count: 4) == 44)
        #expect(ToolStrip.iconWidth(room: 312, count: 9) < 35)
        for count in 10...12 {
            let width = ToolStrip.iconWidth(room: 312, count: count)
            #expect(width >= 44)
            #expect(abs((312 / width).truncatingRemainder(dividingBy: 1) - 0.5) < 0.01, "half of one at the edge")
        }
    }
}

@MainActor
struct TmuxModelTests {
    private static let listed =
        "@@version\ntmux 3.4\n@@tty\npts/3\n@@clients\n@@sessions\n$1:1:2:train:/root\n$2:0:1:my job:/srv\n@@status 0\n"

    @MainActor
    private final class World {
        var sessions = TmuxModelTests.listed
        var told = "@@status 0\n"
        var typed: [String] = []
        var whyNot: String?
        var processes = "1000\n40 1 1000 Ss+ -bash"
        private(set) var host: FakeHost!
        private(set) var model: TmuxModel!

        init() {
            host = FakeHost { [self] command in
                if command == tmuxCommand() { return sessions }
                if command.contains("ps -t") { return processes }
                return told
            }
            model = TmuxModel(exec: host.exec) { [self] in
                typed.append($0)
                return whyNot
            }
        }

        func read() async throws -> [TmuxSession] {
            model.refresh()
            try await waitUntil("read") { !self.model.reading }
            return try #require(model.read).sessions
        }
    }

    @Test func aTerminalNotInTmuxTypesTheCommand() async throws {
        let world = World()
        let model = world.model!
        let sessions = try await world.read()
        let expected = try #require(model.read)
        var entered = 0
        model.attach(sessions[1], expected: expected) { entered += 1 }
        try await waitUntil("typed") { !world.typed.isEmpty }
        #expect(world.typed == ["tmux attach -t '$2'"])
        #expect(entered == 0)
        world.sessions = Self.listed.replacingOccurrences(
            of: "@@clients\n", with: "@@clients\n/dev/pts/3 $2\n")
        try await waitUntil("attachment confirmed") { entered == 1 && !model.reading }

        world.sessions = Self.listed
        world.processes = "1000\n40 1 1000 Ss -bash\n41 40 1000 S+ vim"
        model.start("build", expected: expected) { entered += 1 }
        try await waitUntil("foreground program refused") { model.problem != nil && !model.reading }
        #expect(world.typed.count == 1)
        #expect(entered == 1)
    }

    @Test func aForegroundShellMustBelongToTheSelectedUserAndNotBeRunningAScript() {
        #expect(TmuxModel.shellInForeground(Data("1000\n40 1 0 Ss+ -bash".utf8), uid: 0))
        #expect(!TmuxModel.shellInForeground(Data("1000\n40 1 0 Ss+ -bash".utf8), uid: nil))
        #expect(!TmuxModel.shellInForeground(Data("1000\n40 1 1000 Ss+ bash -c work".utf8), uid: nil))
    }

    @Test func changedUserOrSessionIsNotModified() async throws {
        let world = World()
        let model = world.model!
        let sessions = try await world.read()
        let expected = try #require(model.read)
        world.sessions = "@@user\n0 root\n" + Self.listed
        model.kill(sessions[0], expected: expected)
        try await waitUntil("changed user refused") { model.problem != nil && !model.reading }
        #expect(!world.host.commands.contains { $0.contains("kill-session") })
        #expect(model.read?.user?.name == "root")

        let root = try #require(model.read)
        world.sessions = world.sessions.replacingOccurrences(of: ":train:", with: ":different:")
        model.rename(sessions[0], to: "renamed", expected: root)
        try await waitUntil("changed name refused") { model.problem != nil && !model.reading }
        #expect(!world.host.commands.contains { $0.contains("rename-session") })
    }

    @Test func aTerminalInTmuxHasItsClientToldBesideTheShell() async throws {
        let world = World()
        world.sessions = Self.listed.replacingOccurrences(
            of: "@@clients\n", with: "@@clients\n/dev/pts/3 $1\n")
        let model = world.model!
        let sessions = try await world.read()
        #expect(model.read?.current == "$1")
        world.host.forget()
        var entered = 0
        let expected = try #require(model.read)
        model.attach(sessions[0], expected: expected) { entered += 1 }
        try await waitUntil("already attached") { entered == 1 && !model.reading }
        #expect(!world.host.commands.contains { $0.contains("switch-client") })
        model.attach(sessions[1], expected: expected) { entered += 1 }
        try await waitUntil("switched") { entered == 2 }
        #expect(world.host.commands.contains { $0.contains("switch-client") })
        #expect(world.typed.isEmpty)
        try await waitUntil("read again") { world.host.commands.contains(tmuxCommand()) && !model.reading }

        world.told = "can't find session: $1\n@@status 1\n"
        model.kill(sessions[0], expected: try #require(model.read))
        try await waitUntil("refused") { model.problem != nil && !model.reading }
        #expect(model.problem == String(localized: "无法结束 tmux 会话“\("train")”：\("can't find session: $1")"))
        #expect(model.notice == nil)
        world.told = "@@status 0\n"
        model.kill(sessions[0], expected: try #require(model.read))
        try await waitUntil("ended") { model.notice != nil }
        #expect(model.notice == String(localized: "tmux 会话“\("train")”已结束"))
    }

    @Test func aTerminalThatSwitchedUserHasThatUsersSessions() async throws {
        let world = World()
        let model = world.model!
        _ = try await world.read()
        #expect(model.read?.user == nil)
        // `sudo -i` in the terminal, then 刷新.
        world.sessions =
            "@@user\n0 root\n"
            + Self.listed.replacingOccurrences(of: "@@clients\n", with: "@@clients\n/dev/pts/3 $1\n")
        let sessions = try await world.read()
        #expect(model.read?.user?.name == "root")
        model.kill(sessions[0], expected: try #require(model.read))
        try await waitUntil("ended") { model.notice != nil }
        let told = world.host.commands.first { $0.contains("tmux kill-session") }
        #expect(told?.contains("sudo -n -u \"#0\"") == true)

        // Where `sudo` asks for a password: whose they are, and none of them.
        world.sessions = "@@user\n0 root\n@@denied\n"
        model.refresh()
        try await waitUntil("denied") { !model.reading && model.read == nil }
        #expect(model.unread == .failed(String(localized: "终端当前是 \("root")，登录用户无权查看它的 tmux 会话。")))
    }

    @Test func aNameIsOneTmuxTakesAndNoOtherSessionHas() async throws {
        let world = World()
        let model = world.model!
        let sessions = try await world.read()
        let taken = String(localized: "已有名为“\("train")”的会话")
        #expect(model.nameProblem("build") == nil)
        #expect(model.nameProblem("") == nil, "tmux numbers it")
        #expect(model.nameProblem("", renaming: sessions[0]) == String(localized: "请输入会话名称"))
        #expect(model.nameProblem("train") == taken)
        #expect(model.nameProblem("train", renaming: sessions[0]) == nil)
        #expect(model.nameProblem("train", renaming: sessions[1]) == taken)
        #expect(model.nameProblem("a b") == String(localized: "名称只能用字母、数字、- 和 _，且不能以 - 开头"))
    }

    @Test func aFailedReadingKeepsTheListAndSaysWhy() async throws {
        let world = World()
        let model = world.model!
        _ = try await world.read()
        world.host.answer = { _ in throw SshError.NotConnected }
        model.refresh()
        try await waitUntil("not connected") { !model.reading }
        #expect(model.unread == .notConnected)
        #expect(model.read?.sessions.count == 2)
        world.host.answer = { _ in "@@missing\n" }
        model.refresh()
        try await waitUntil("no tmux") { !model.reading }
        #expect(model.unread == .missing)
        #expect(model.read == nil)
    }
}

@MainActor
struct ServicesModelTests {
    private static func unit(_ name: String, _ description: String, _ state: String, _ folder: String) -> String {
        "Id=\(name)\nDescription=\(description)\nActiveState=\(state)\nUnitFileState=enabled\nFragmentPath=\(folder)/\(name)\nLoadState=loaded\n"
    }

    private static let listed =
        "@@version\nsystemd 249 (249.11)\n@@state\ndegraded\n@@units\n"
        + [
            unit("cron.service", "Regular jobs", "inactive", "/lib/systemd/system"),
            unit("ssh.service", "OpenBSD Secure Shell server", "active", "/lib/systemd/system"),
            unit("web.service", "Web", "failed", "/etc/systemd/system"),
        ].joined(separator: "\n")

    private let host = FakeHost { $0 == servicesCommand() ? Self.listed : "@@status 0\n" }

    private func read() async throws -> ServicesModel {
        let model = ServicesModel(exec: host.exec)
        model.refresh()
        try await waitUntil("read") { !model.reading }
        return model
    }

    private func names(_ model: ServicesModel) -> [[String]] {
        model.shown.map { [$0.custom ? "own" : "rest"] + $0.services.map(\.name) }
    }

    @Test func theAdministratorsOwnComeFirstUnderEachTabAndSearch() async throws {
        let model = try await read()
        #expect(model.summary == "systemd 249 · \(String(localized: "降级运行"))")
        #expect(model.degraded)
        #expect(names(model) == [["own", "web.service"], ["rest", "cron.service", "ssh.service"]])
        #expect(ServiceFilter.allCases.map(model.count) == [3, 1, 1, 1])
        model.filter = .failed
        #expect(names(model) == [["own", "web.service"]])
        model.filter = .all
        // In the description too, in any case; the tabs count what the
        // search finds.
        model.query = " SECURE "
        #expect(names(model) == [["rest", "ssh.service"]])
        #expect(ServiceFilter.allCases.map(model.count) == [1, 1, 0, 0])
    }

    @Test func stoppingAndRestartingAskFirst() async throws {
        let services = try #require(try await read().read).services
        let cron = services[0]
        for command in [ServiceCommand.start, .enable, .disable] {
            #expect(ServicesModel.question(cron, command) == nil)
        }
        #expect(
            ServicesModel.question(cron, .stop)?.title == String(localized: "停止服务“\("cron.service")”？"))
        #expect(
            ServicesModel.question(services[1], .stop)?.message
                == String(localized: "这是 SSH 服务：停止后新的连接都连不上这台主机，直到它再次启动。"))
        #expect(ServicesModel.question(cron, .restart) != nil)
    }

    @Test func aCommandSaysWhatItDidAndTheListIsReadAgain() async throws {
        let model = try await read()
        let cron = try #require(model.read).services[0]
        host.forget()
        var done = 0
        model.control(cron, .start) { done += 1 }
        #expect(model.busy == "cron.service")
        // One at a time.
        model.control(cron, .enable) { done += 10 }
        try await waitUntil("started") { done == 1 && !model.reading }
        #expect(model.busy == nil)
        #expect(model.notice == String(localized: "\("cron.service") 已启动"))
        #expect(host.commands.last == servicesCommand())
        #expect(host.commands.count == 2)

        host.answer = { _ in "sudo: a password is required\n@@status 1\n" }
        model.control(cron, .stop)
        try await waitUntil("refused") { model.problem != nil && !model.reading }
        let why = String(localized: "需要 root 权限：以 root 登录，或给这个用户配置免密码的 sudo")
        #expect(model.problem == String(localized: "无法停止 \("cron.service")：\(why)"))

        host.answer = { _ in "" }
        #expect(await model.journal(cron) == .failure(Unread(words: String(localized: "没有日志"))))
        #expect(await model.status(cron) == .failure(Unread(words: String(localized: "读不到这个服务的状态"))))
        host.answer = { _ in "@@unsupported\nLinux\n" }
        model.refresh()
        try await waitUntil("no systemd") { model.unread != nil && !model.reading }
        #expect(model.unread == .unsupported("Linux"))
    }
}

@MainActor
struct ProcessesModelTests {
    @MainActor
    private final class World {
        var uptime = 1000
        var ticks = 100
        var told = "@@status 0\n"
        private(set) var host: FakeHost!
        private(set) var model: ProcessesModel!

        init() {
            host = FakeHost { [self] in $0 == processesCommand() ? reading : told }
            model = ProcessesModel(exec: host.exec, now: { 5000 })
        }

        private var reading: String {
            "@@uptime\n\(uptime).0 1.0\n@@memory\n2000000\n@@clock\n100\n@@page\n4096\n@@users\n0 root\n@@processes\n"
                + "0 1 (systemd) S 0 1 1 0 -1 4194560 0 0 0 0 150 80 0 0 20 0 1 0 5 1000 3000 0\n"
                + "0 70 (node) R 1 70 70 0 -1 4194560 0 0 0 0 \(ticks) 0 0 0 20 0 11 0 9000 1000 25 0\n"
        }
    }

    @Test func itReadsWhileWatchedAndSortsAndSearches() async throws {
        let world = World()
        let model = world.model!
        let watching = Task { await model.watch() }
        try await waitUntil("read") { model.read != nil && !model.reading }
        #expect(model.read?.processes[0].cpu == nil, "one reading has no CPU")
        #expect(model.shown.map(\.name) == ["systemd", "node"])
        world.uptime += 10
        world.ticks += 500
        // The second reading comes by itself, soon.
        try await waitUntil("a second reading") { model.read?.processes.contains { $0.cpu != nil } == true }
        model.order = .cpu
        #expect(model.shown.map(\.name) == ["node", "systemd"])
        model.query = "70"
        #expect(model.shown.map(\.name) == ["node"])
        model.query = "ROOT"
        #expect(model.shown.count == 2)
        #expect(model.details(70)?.parentName == "systemd")

        // The next is 15 seconds off, unless asked for.
        let before = world.host.commands.count
        model.refresh()
        try await waitUntil("read when asked", timeout: .seconds(10)) { world.host.commands.count > before }
        world.host.answer = { _ in throw SshError.NotConnected }
        model.refresh()
        try await waitUntil("not connected") { model.unread == .notConnected }
        watching.cancel()
        await watching.value
        #expect(!model.reading)
        let after = world.host.commands.count
        model.refresh()
        try await Task.sleep(for: .milliseconds(50))
        #expect(world.host.commands.count == after)
    }

    @Test func endingOneSaysSoAndReadsAgain() async throws {
        let world = World()
        let model = world.model!
        let watching = Task { await model.watch() }
        defer { watching.cancel() }
        try await waitUntil("read") { model.read != nil && !model.reading }
        let node = try #require(model.read?.processes.first { $0.name == "node" })
        var ended = 0
        model.end(node, force: false) { ended += 1 }
        try await waitUntil("ended") { ended == 1 }
        #expect(model.notice == String(localized: "已向 \("node")（PID \("70")）发送结束信号"))
        #expect(world.host.commands.contains { $0.contains("kill -TERM 70") })
        world.told = "kill: Operation not permitted\n@@status 1\n"
        model.end(node, force: true) { ended += 1 }
        try await waitUntil("refused") { model.problem != nil && !model.reading }
        let why = String(localized: "没有权限：只能结束自己的进程，root 才能结束所有进程")
        #expect(model.problem == String(localized: "无法结束 \("node")（PID \("70")）：\(why)"))
        #expect(ended == 1)
    }
}

@MainActor
struct ConnectionsModelTests {
    private static let listed = """
        @@uid
        0
        @@users
        0 root
        @@ss
        tcp ESTAB 0 0 10.0.0.5:22 203.0.113.7:51234 ino:5 sk:9 <->
        tcp LISTEN 0 4096 0.0.0.0:22 0.0.0.0:* users:(("sshd",pid=891,fd=3)) ino:4 sk:5 <->
        tcp LISTEN 0 511 0.0.0.0:80 0.0.0.0:* users:(("nginx",pid=70,fd=6),("nginx",pid=71,fd=6)) ino:6 sk:6 <->
        tcp TIME-WAIT 0 0 10.0.0.5:80 203.0.113.7:50000 ino:0 sk:7 <->
        tcp SYN-SENT 0 1 10.0.0.5:40000 198.51.100.9:443 ino:9 sk:10 <->
        udp UNCONN 0 0 127.0.0.1:323 0.0.0.0:* ino:8 sk:8 <->

        """
    private let host = FakeHost { _ in Self.listed }

    private func read() async throws -> ConnectionsModel {
        let model = ConnectionsModel(exec: host.exec)
        model.refresh()
        try await waitUntil("read") { !model.reading }
        return model
    }

    @Test func theListNarrowsByProtocolStateAndSearch() async throws {
        let model = try await read()
        #expect(
            model.summary
                == [
                    String(localized: "共 \(6) 条"), String(localized: "\(3) 个监听端口"),
                    String(localized: "\(1) 条已连接"),
                ].joined(separator: " · "))
        #expect(!model.filtered)
        func locals() -> [String] { model.shown.map(\.local) }

        model.protocols = .udp
        #expect(model.filtered)
        #expect(locals() == ["127.0.0.1:323"])
        // A UDP socket with no peer waits for whoever comes: it listens.
        model.states = .listen
        #expect(locals().count == 1)
        model.protocols = .all
        #expect(Set(locals()) == ["0.0.0.0:22", "0.0.0.0:80", "127.0.0.1:323"])
        model.states = .timeWait
        #expect(locals() == ["10.0.0.5:80"])
        // Whatever has no filter of its own: here one still connecting.
        model.states = .other
        #expect(locals() == ["10.0.0.5:40000"])
        model.states = .all

        // The process, its PID, and the state as worded here or as TCP
        // names it.
        let listening = String(localized: "监听")
        for (query, found) in [
            (" NGINX ", 1), ("891", 1), (listening, 3), ("time_wait", 1), ("203.0.113", 2), ("none", 0),
        ] {
            model.query = query
            #expect(model.shown.count == found, "\(query)")
        }
    }

    @Test func aSocketSaysWhatHoldsIt() async throws {
        let sockets = try #require(try await read().read).sockets
        func held(_ local: String) -> String? {
            sockets.first { $0.local == local }.flatMap(Describe.socketProcesses)
        }
        #expect(held("0.0.0.0:22") == "sshd (PID 891)")
        #expect(held("0.0.0.0:80") == String(localized: "\("nginx") (PID \("70") 等 \(2) 个)"))
        #expect(held("10.0.0.5:80") == nil)
    }

    @Test func aHostThatCannotBeReadSaysWhy() async throws {
        host.answer = { _ in "@@unsupported\nDarwin\n" }
        let model = try await read()
        #expect(model.unread == .unsupported("Darwin"))
        #expect(model.summary == nil)
        host.answer = { _ in throw SshError.NotConnected }
        model.refresh()
        try await waitUntil("read") { !model.reading }
        #expect(model.unread == .notConnected)
    }
}

@MainActor
struct DockerModelTests {
    private static let labels =
        "com.docker.compose.project=shop,com.docker.compose.project.working_dir=/srv/shop"
    private static let listed = """
        @@version
        26.0.0
        @@compose
        2.25.0
        @@containers
        {"ID":"aaa111","Image":"nginx","Labels":"\(labels)","Mounts":"www","Names":"shop-web","Networks":"shop_default","Ports":"0.0.0.0:80->80/tcp","State":"running"}
        {"ID":"bbb222","Image":"redis","Labels":"\(labels)","Names":"shop-cache","Networks":"shop_default","State":"exited"}
        {"ID":"ccc333","Image":"hello-world","Labels":"","Names":"tesla","Networks":"bridge","State":"exited"}
        @@volumes
        {"Driver":"local","Name":"www"}
        {"Driver":"local","Name":"old"}
        @@images
        {"ID":"0f0f0f0f0f0f","Repository":"nginx","Size":"187MB","Tag":"latest"}
        @@networks
        {"Driver":"bridge","ID":"n1","Name":"bridge","Scope":"local"}

        """

    @MainActor
    private final class World {
        /// What starts, stops and removes goes over the slow way, which
        /// waits for it.
        let host = FakeHost { _ in DockerModelTests.listed }
        let slow = FakeHost { _ in "@@status 0\n" }
        var patience: [UInt32] = []
        private(set) var model: DockerModel!

        init() {
            model = DockerModel(exec: host.exec) { [self] command, seconds in
                patience.append(seconds)
                return try await slow.exec(command)
            }
        }

        func read() async throws {
            model.refresh()
            try await waitUntil("read") { !self.model.reading }
        }
    }

    @Test func theHostsListsAreCountedAndProjectsFold() async throws {
        let world = World()
        let model = world.model!
        try await world.read()
        #expect(model.unread == nil)
        #expect(model.summary == "Docker 26.0.0 · Compose 2.25.0")
        #expect(DockerTab.allCases.map(model.count) == [3, 2, 1, 1])
        let shop = try #require(model.read?.projects.first)
        // Several containers would push the rest of the list down.
        #expect(!model.isUnfolded(shop))
        model.toggle(shop)
        #expect(model.isUnfolded(shop))
        // Kept over the next reading.
        try await world.read()
        #expect(model.isUnfolded(try #require(model.read?.projects.first)))
        #expect(model.container("ccc333")?.name == "tesla")
        #expect(model.container("gone") == nil)
        #expect(model.item(.volume, "www")?.usedBy == ["shop-web"])
    }

    @Test func whatTakesSomethingAwayAsksFirst() async throws {
        let world = World()
        try await world.read()
        let read = try #require(world.model.read)
        let one = Containers(read.standalone[0])
        let all = Containers(read.projects[0])
        #expect(DockerModel.question(one, .start) == nil)
        #expect(DockerModel.question(all, .start) == nil)
        #expect(DockerModel.question(one, .stop)?.title == String(localized: "停止容器“\("tesla")”？"))
        #expect(DockerModel.question(all, .stop)?.title == String(localized: "停止项目“\("shop")”？"))
        #expect(DockerModel.question(all, .restart)?.title == String(localized: "重启项目“\("shop")”？"))
        let volume = DockerModel.question(DockerRemoval(object: .volume, id: "old", name: "old"))
        #expect(volume.title == String(localized: "删除卷“\("old")”？"))
        #expect(volume.message == String(localized: "卷里的数据会一起删除，不能恢复。"))
    }

    @Test func aCommandSaysWhatItDidAndTheListsAreReadAgain() async throws {
        let world = World()
        let model = world.model!
        try await world.read()
        let shop = Containers(try #require(model.read?.projects.first))
        var done = 0
        model.control(shop, .stop) { done += 1 }
        #expect(model.busy == "shop")
        // One at a time.
        model.control(shop, .start) { done += 10 }
        try await waitUntil("stopped") { done == 1 && !model.reading }
        #expect(model.busy == nil)
        #expect(model.notice == String(localized: "项目“\("shop")”已停止"))
        #expect(world.slow.commands == [dockerControlCommand(ids: shop.ids, command: .stop)], "all of it at once")
        #expect(world.host.commands.count == 2, "read before and after")

        // Refused: said why, and what is open stays open.
        let old = DockerRemoval(object: .volume, id: "old", name: "old")
        world.slow.answer = { _ in "Error response from daemon: volume is in use\n@@status 1\n" }
        var removed = false
        model.remove(old) { removed = true }
        try await waitUntil("refused") { model.problem != nil && !model.reading }
        #expect(model.problem == String(localized: "无法删除卷“\("old")”：\("volume is in use")"))
        #expect(!removed)
        world.slow.answer = { _ in "old\n@@status 0\n" }
        model.remove(old) { removed = true }
        try await waitUntil("removed") { removed && !model.reading }
        #expect(model.notice == String(localized: "卷“\("old")”已删除"))
        #expect(world.slow.commands.last == dockerRemoveCommand(object: .volume, id: "old"))
        #expect(world.patience == [50, 30, 30], "longer for each container to stop")
    }

    @Test func oneThatOutlastsTheWaitIsNotSaidToHaveFailed() async throws {
        let world = World()
        let model = world.model!
        try await world.read()
        let tesla = Containers(try #require(model.read?.standalone.first))
        world.slow.answer = { _ in
            throw SshError.Failed(failure: Failure(links: [.channel(error: .execTimeout)], network: false))
        }
        model.control(tesla, .restart)
        try await waitUntil("given up on") { model.problem != nil && !model.reading }
        #expect(model.problem == String(localized: "还没有等到“\("tesla")”的结果，操作可能仍在进行，请稍后刷新查看。"))
        #expect(model.busy == nil)
        #expect(model.notice == nil)
        #expect(world.host.commands.count == 2, "read again all the same")

        let lost = SshError.Failed(failure: Failure(links: [.channel(error: .execLost)], network: true))
        world.slow.answer = { _ in throw lost }
        model.problem = nil
        model.control(tesla, .restart)
        try await waitUntil("lost") { model.problem != nil && !model.reading }
        #expect(model.problem == String(localized: "无法重启容器“\("tesla")”：\(Describe.ssh(lost))"))
    }

    @Test func detailsAndLogsSayWhyThereAreNone() async throws {
        let world = World()
        let model = world.model!
        world.host.answer = { _ in #"[{"Name":"www","Driver":"local"}]"# }
        let details = try await model.details(.volume, "www", usedBy: ["shop-web"]).get()
        #expect(details.first { $0.section == .users }?.body == .names(names: ["shop-web"]))
        world.host.answer = { _ in "[]" }
        #expect(
            await model.details(.volume, "www")
                == .failure(Unread(words: String(localized: "读不到这个卷：它可能已经被删除"))))
        // A name that could be a command is never sent.
        world.host.forget()
        #expect(
            await model.logs("$(reboot)")
                == .failure(Unread(words: String(localized: "读不到这个容器：它可能已经被删除"))))
        #expect(world.host.commands.isEmpty)
        world.host.answer = { _ in "\n" }
        #expect(await model.logs("aaa111") == .failure(Unread(words: String(localized: "没有输出"))))
        world.host.answer = { _ in "one\ntwo\n" }
        #expect(await model.logs("aaa111") == .success("one\ntwo"))
    }

    @Test func aHostWithoutDockerOrWithoutLeaveSaysSo() async throws {
        let world = World()
        let model = world.model!
        let refused = String(localized: "没有权限：以 root 登录、把这个用户加入 docker 组，或给它配置免密码的 sudo")
        for (printed, why) in [
            ("@@missing\nLinux\n", ToolProblem.missing),
            ("", .unsupported(nil)),
            (
                "@@version\nsudo: a password is required\n",
                .failed(String(localized: "无法读取 Docker：\(refused)"))
            ),
        ] {
            world.host.answer = { _ in printed }
            try await world.read()
            #expect(model.unread == why)
        }
        world.host.answer = { _ in throw SshError.NotConnected }
        try await world.read()
        #expect(model.unread == .notConnected)
        world.host.answer = { _ in Self.listed }
        try await world.read()
        #expect(model.unread == nil)
    }
}

@MainActor
struct GpuModelTests {
    private nonisolated static func listed(_ count: Int) -> String {
        "@@uptime\n3600.5\n@@nvidia\n"
            + (0..<count).map {
                "\($0), GPU-\($0), NVIDIA H100, 00000000:1\($0):00.0, 550.54, P0, 97, 62668, 81559, 65, 512.3, 700.00, [N/A], 0\n"
            }.joined()
            + "@@status 0\n@@nvidia-apps\nGPU-0, 4242, 60000, /usr/bin/python3\n@@status 0\n"
    }

    private let host = FakeHost { $0 == gpuCommand() ? listed(1) : "@@status 0\n" }

    @Test func itReadsOnWhileWatched() async throws {
        let model = GpuModel(exec: host.exec, interval: .milliseconds(10))
        let watching = Task { await model.watch() }
        try await waitUntil("three readings") { host.commands.count >= 3 }
        #expect(model.read?.model == "NVIDIA H100")
        #expect(!model.reading)
        watching.cancel()
        await watching.value
        let read = host.commands.count
        try await Task.sleep(for: .milliseconds(100))
        #expect(host.commands.count == read, "nothing is read out of sight")
    }

    @Test func aStuckToolOrAFailureStopsTheReadingsUntilAskedFor() async throws {
        let model = GpuModel(exec: host.exec, interval: .milliseconds(10))
        host.answer = { _ in "@@nvidia\n\n@@status 124\n" }
        let watching = Task { await model.watch() }
        defer { watching.cancel() }
        try await waitUntil("stuck") { model.paused }
        try await Task.sleep(for: .milliseconds(100))
        #expect(host.commands.count == 1, "not one more stuck")

        host.answer = { _ in Self.listed(1) }
        model.refresh()
        try await waitUntil("reads on") { host.commands.count >= 3 }
        #expect(!model.paused)

        host.answer = { _ in throw SshError.NotConnected }
        try await waitUntil("the connection went") { model.unread == .notConnected }
        let read = host.commands.count
        try await Task.sleep(for: .milliseconds(100))
        #expect(host.commands.count == read)
        // Neither tool there: said so, and not asked again and again.
        host.answer = { _ in "@@uptime\n3600.5\n" }
        model.refresh()
        try await waitUntil("no tools") { model.unread == .missing }
        try await Task.sleep(for: .milliseconds(100))
        #expect(host.commands.count == read + 1)
        #expect(model.read == nil)
    }

    @Test func oneDeviceShowsUnfoldedAndSeveralFolded() async throws {
        let model = GpuModel(exec: host.exec)
        var watching = Task { await model.watch() }
        try await waitUntil("read") { model.read != nil }
        let only = try #require(model.read?.devices.first)
        #expect(model.isUnfolded(only))
        model.toggle(only)
        #expect(!model.isUnfolded(only))
        model.toggle(only)
        watching.cancel()
        await watching.value

        host.answer = { _ in Self.listed(2) }
        model.terminalConnected()
        #expect(model.read == nil)
        watching = Task { await model.watch() }
        defer { watching.cancel() }
        try await waitUntil("two") { model.read != nil }
        let devices = try #require(model.read).devices
        #expect(devices.map(model.isUnfolded) == [false, false])
        model.toggle(devices[0])
        #expect(devices.map(model.isUnfolded) == [true, false])
        #expect(!model.everyUnfolded)
        model.toggleAll()
        #expect(devices.map(model.isUnfolded) == [true, true])
        model.toggleAll()
        #expect(devices.map(model.isUnfolded) == [false, false])
    }

    @Test func aProcessIsEndedOrSaysWhyNot() async throws {
        let model = GpuModel(exec: host.exec)
        let watching = Task { await model.watch() }
        defer { watching.cancel() }
        try await waitUntil("read") { model.read != nil }
        let process = try #require(model.read?.processes.first)
        var done = 0
        model.end(process, force: false) { done += 1 }
        try await waitUntil("ended") { done == 1 }
        #expect(model.notice?.contains("python3") == true)
        host.answer = { $0 == gpuCommand() ? Self.listed(1) : "kill: Operation not permitted\n@@status 1\n" }
        model.end(process, force: true) { done += 1 }
        try await waitUntil("refused") { model.problem != nil && !model.reading }
        #expect(done == 1, "its details stay open")
    }

    @Test func figuresReadAsCardsAreSold() {
        let gib: UInt64 = 1 << 30
        #expect(GpuFormat.memory(62668 << 20, 81559 << 20) == "61.2 / 80 GB")
        #expect(GpuFormat.memory(512 << 20, 24 * gib) == "512 MB / 24 GB")
        #expect(GpuFormat.memory(nil, 8 * gib) == "— / 8.0 GB")
        #expect(GpuFormat.memory(nil, nil) == "—")
        #expect(GpuFormat.amount(12 * gib) == "12.0 GB")
        #expect(GpuFormat.temperature(65) == "65 °C")
        #expect(GpuFormat.power(512.3, limit: 700) == "512 / 700 W")
        #expect(GpuFormat.power(512.3) == "512 W")
        #expect(GpuFormat.share(97) == "97%")
        #expect(GpuFormat.share(nil) == "—")
    }
}
