import Foundation
import Testing

@testable import ShellRS

struct TmuxCommandTests {
    @Test func findsOnlyTheActiveTerminalsClient() throws {
        let reading = """
            SSH banner
            @@version
            tmux 3.4
            @@tty
            pts/3
            @@foreground
            no
            @@clients
            /dev/pts/9 $1
            /dev/pts/3 $2
            @@sessions
            $1:0:2:my job:/srv/a:b
            $2:1:1:训练:/home/user
            $2:9:9:duplicate:/tmp
            invalid:1:1:malformed:/tmp
            @@status 0
            """
        guard case .available(let snapshot) = TmuxCommand.parse(reading) else {
            Issue.record("Expected a tmux session list")
            return
        }
        #expect(snapshot.version == "tmux 3.4")
        #expect(snapshot.sessions.map(\.id) == ["$1", "$2"])
        try #require(snapshot.sessions.count == 2)
        #expect(snapshot.sessions[0].name == "my job")
        #expect(snapshot.sessions[0].path == "/srv/a:b")
        #expect(snapshot.sessions[0].windows == 2)
        #expect(snapshot.sessions[1].attached == 1)
        #expect(snapshot.current == "$2")
        #expect(snapshot.client == "/dev/pts/3")
        #expect(snapshot.shellInForeground == false)
    }

    @Test func distinguishesMissingEmptyAndFailedListings() {
        #expect(TmuxCommand.parse("@@missing\n") == .missing)
        #expect(TmuxCommand.parse("sh: command not found\n") == .unsupported)
        #expect(TmuxCommand.parse("@@sessions\n$1:1:1:work:/tmp\n") == .unsupported)
        #expect(TmuxCommand.parse("""
            @@version
            tmux 3.4
            @@tty
            ttys001
            @@foreground
            yes
            @@sessions
            error connecting to /tmp/tmux-501/default (No such file or directory)
            @@status 1
            """) == .available(TmuxSnapshot(
                version: "tmux 3.4", sessions: [], tty: "/dev/ttys001", current: nil,
                shellInForeground: true
            )))
        #expect(TmuxCommand.parse("""
            @@sessions
            error connecting to /tmp/tmux-501/default (Permission denied)
            @@status 1
            """) == .failed("error connecting to /tmp/tmux-501/default (Permission denied)"))
    }

    @Test func invalidTTYAndMissingSessionNeverProduceAClient() {
        let available = """
            @@version
            tmux 3.4
            @@tty
            {TTY}
            @@foreground
            no
            @@clients
            /dev/pts/3 $9
            @@sessions
            $1:1:1:work:/tmp
            @@status 0
            """
        let unmatched = TmuxCommand.parse(available.replacingOccurrences(of: "{TTY}", with: "pts/3"))
        #expect(unmatched == .available(TmuxSnapshot(
            version: "tmux 3.4",
            sessions: [TmuxSessionInfo(id: "$1", name: "work", path: "/tmp", attached: 1, windows: 1)],
            tty: "/dev/pts/3", current: nil, shellInForeground: false
        )))
        let invalid = TmuxCommand.parse(available.replacingOccurrences(of: "{TTY}", with: "pts/3; id"))
        guard case .available(let snapshot) = invalid else {
            Issue.record("Expected a tmux session list")
            return
        }
        #expect(snapshot.tty == nil)
        #expect(snapshot.client == nil)
        #expect(snapshot.shellInForeground == nil)
    }

    @Test func choosesTheAppropriateCommandAndEscapesSessionIDs() throws {
        let attach = try #require(TmuxCommand.attach("$2", client: nil))
        #expect(attach.contains(#"tmux -u attach-session -t \$2"#))
        #expect(!attach.contains("@@status"))
        let switchClient = try #require(TmuxCommand.attach("$2", client: "/dev/pts/3"))
        #expect(switchClient.contains(#"tmux -u switch-client -c /dev/pts/3 -t \$2"#))
        #expect(switchClient.contains("@@status"))
        let new = try #require(TmuxCommand.create("训练_1", client: nil))
        #expect(new.contains("tmux -u new-session -s 训练_1"))
        let newAndSwitch = try #require(TmuxCommand.create(nil, client: "/dev/pts/3"))
        #expect(newAndSwitch.contains("tmux -u new-session -d -P"))
        #expect(newAndSwitch.contains(#"tmux -u switch-client -c /dev/pts/3 -t "$id""#))
        #expect(TmuxCommand.detach("/dev/pts/3")?.contains("detach-client -t /dev/pts/3") == true)
        #expect(TmuxCommand.rename("$2", to: "new-1")?.contains(#"rename-session -t \$2 new-1"#) == true)
        #expect(TmuxCommand.kill("$2")?.contains(#"kill-session -t \$2"#) == true)
    }

    @Test func rejectsShellMetacharactersAndInvalidTargets() {
        for name in ["", "-work", "my job", "x;id", "a.b", "'x'", "a\nb", String(repeating: "a", count: 65)] {
            #expect(!TmuxCommand.validName(name))
            #expect(TmuxCommand.create(name, client: nil) == nil)
            #expect(TmuxCommand.rename("$1", to: name) == nil)
        }
        #expect(TmuxCommand.validName(String(repeating: "训", count: 64)))
        #expect(TmuxCommand.attach("$١", client: nil) == nil)
        #expect(TmuxCommand.kill("$1;id") == nil)
        #expect(TmuxCommand.detach("/dev/pts/3\nid") == nil)
        #expect(TmuxCommand.attach("$1", client: "/dev/pts/3;id") == nil)
    }

    @Test func failedCommandsUseTheStatusAndFirstDiagnosticLine() {
        #expect(TmuxCommand.failure(in: "notice\n@@status 0\n") == nil)
        #expect(TmuxCommand.failure(in: "  duplicate session\nsecond line\n@@status 1\n") == "duplicate session")
        #expect(TmuxCommand.failure(in: "@@status 2\n")?.contains("2") == true)
        #expect(TmuxCommand.failure(in: "connection stopped") != nil)
    }
}
