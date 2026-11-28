import Foundation

struct TmuxSessionInfo: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let path: String
    let attached: Int
    let windows: Int
}

struct TmuxSnapshot: Equatable, Sendable {
    let version: String
    let sessions: [TmuxSessionInfo]
    let tty: String?
    let current: String?
    /// The login shell's process group owns the terminal, if ps reported it.
    let shellInForeground: Bool?

    init(
        version: String, sessions: [TmuxSessionInfo], tty: String?, current: String?,
        shellInForeground: Bool? = nil
    ) {
        self.version = version
        self.sessions = sessions
        self.tty = tty
        self.current = current
        self.shellInForeground = shellInForeground
    }

    var client: String? { current == nil ? nil : tty }
}

enum TmuxRead: Equatable, Sendable {
    case available(TmuxSnapshot)
    case missing
    case unsupported
    case failed(String)
}

enum TmuxCommand {
    /// The shell and this exec channel were started by the same sshd. Find
    /// its child with a terminal, then match that TTY against tmux clients.
    static let read = shell([
        #"if command -v tmux >/dev/null 2>&1; then echo @@version; tmux -V 2>&1;"#,
        #"p=$$; while test "$p" -gt 1 2>/dev/null; do"#,
        #"case $(ps -o comm= -p "$p" 2>/dev/null) in *sshd*|*dropbear*) break;; esac;"#,
        #"p=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d " "); done;"#,
        #"echo @@tty; if test "$p" -gt 1 2>/dev/null; then"#,
        #"ps -e -o pid= -o ppid= -o tty= 2>/dev/null | while read q parent t; do"#,
        #"if test "$parent" = "$p"; then case $t in "?"*|-|"") ;; *)"#,
        #"echo "$t"; echo @@foreground;"#,
        #"ps -p "$q" -o pgid= -o tpgid= 2>/dev/null | while read g f; do"#,
        #"if test "$g" -gt 0 2>/dev/null && test "$f" -gt 0 2>/dev/null; then"#,
        #"if test "$g" = "$f"; then echo yes; else echo no; fi; fi; done;"#,
        #"break;; esac; fi; done; fi;"#,
        ##"echo @@clients; tmux -u list-clients -F "#{client_tty} #{session_id}" 2>/dev/null;"##,
        #"echo @@sessions; tmux -u list-sessions"#,
        ##"-F "#{session_id}:#{session_attached}:#{session_windows}:#{session_name}:#{session_path}" 2>&1;"##,
        #"echo "@@status $?"; else echo @@missing; fi"#,
    ].joined(separator: " "))

    static func parse(_ output: String) -> TmuxRead {
        var sections: [Substring: [Substring]] = [:]
        var section: Substring?
        var status: Int?
        for line in output.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("@@status ") {
                status = exitStatus(line)
                section = nil
            } else if line.hasPrefix("@@") {
                let marker = line.dropFirst(2)
                sections[marker] = []
                section = marker
            } else if let section {
                sections[section, default: []].append(line)
            }
        }
        if sections["missing"] != nil {
            return .missing
        }
        guard let lines = sections["sessions"], let status else {
            return .unsupported
        }

        let sessions: [TmuxSessionInfo]
        if status == 0 {
            var seenIDs: Set<String> = []
            sessions = lines.compactMap(parseSession).filter { seenIDs.insert($0.id).inserted }
        } else {
            let error = lines.joined(separator: "\n")
            guard noServer(error) else {
                return .failed(firstLine(lines) ?? statusMessage(status))
            }
            sessions = []
        }

        let tty = firstLine(sections["tty"]).map { $0.hasPrefix("/dev/") ? $0 : "/dev/\($0)" }
            .flatMap { validTTY($0) ? $0 : nil }
        let clients = sections["clients"] ?? []
        let current = tty.flatMap { tty in
            clients.lazy.compactMap { line -> String? in
                let fields = line.split(whereSeparator: \.isWhitespace)
                guard fields.count == 2, fields[0] == tty else { return nil }
                let id = String(fields[1])
                return sessions.contains { $0.id == id } ? id : nil
            }.first
        }
        let shellInForeground: Bool?
        switch firstLine(sections["foreground"]) {
        case "yes" where tty != nil: shellInForeground = true
        case "no" where tty != nil: shellInForeground = false
        default: shellInForeground = nil
        }

        return .available(TmuxSnapshot(
            version: firstLine(sections["version"]) ?? "tmux", sessions: sessions,
            tty: tty, current: current, shellInForeground: shellInForeground
        ))
    }

    static func validName(_ name: String) -> Bool {
        let scalars = name.unicodeScalars
        return !scalars.isEmpty && scalars.count <= 64 && scalars.first != "-"
            && scalars.allSatisfy {
                $0.properties.isAlphabetic || $0.properties.numericType != nil || $0 == "-" || $0 == "_"
            }
    }

    static func attach(_ id: String, client: String?) -> String? {
        guard validID(id) else { return nil }
        if let client {
            guard validTTY(client) else { return nil }
            return withStatus("tmux -u switch-client -c \(client) -t \\\(id)")
        }
        return shell("tmux -u attach-session -t \\\(id)")
    }

    static func create(_ name: String?, client: String?) -> String? {
        let nameOption: String
        if let name {
            guard validName(name) else { return nil }
            nameOption = " -s \(name)"
        } else {
            nameOption = ""
        }
        guard let client else { return shell("tmux -u new-session\(nameOption)") }
        guard validTTY(client) else { return nil }
        return withStatus(
            ##"if id=$(tmux -u new-session -d\##(nameOption) -P -F "#{session_id}" 2>&1); then tmux -u switch-client -c \##(client) -t "$id"; else printf "%s\n" "$id"; false; fi"##
        )
    }

    static func detach(_ client: String) -> String? {
        guard validTTY(client) else { return nil }
        return withStatus("tmux -u detach-client -t \(client)")
    }

    static func rename(_ id: String, to name: String) -> String? {
        guard validID(id), validName(name) else { return nil }
        return withStatus("tmux -u rename-session -t \\\(id) \(name)")
    }

    static func kill(_ id: String) -> String? {
        guard validID(id) else { return nil }
        return withStatus("tmux -u kill-session -t \\\(id)")
    }

    static func failure(in output: String) -> String? {
        let lines = output.split(whereSeparator: \.isNewline)
        guard let index = lines.lastIndex(where: { $0.hasPrefix("@@status ") }),
              let status = exitStatus(lines[index])
        else { return String(localized: "tmux 没有返回结果") }
        return status == 0 ? nil : firstLine(Array(lines[..<index])) ?? statusMessage(status)
    }

    private static func shell(_ script: String) -> String {
        "sh -c 'export PATH=$PATH:/usr/local/bin:/opt/homebrew/bin; \(script)'"
    }

    private static func withStatus(_ script: String) -> String {
        shell("{ \(script); } 2>&1; echo \"@@status $?\"")
    }

    private static func validID(_ id: String) -> Bool {
        id.utf8.first == 36 && id.utf8.count > 1 && id.utf8.dropFirst().allSatisfy { (48...57).contains($0) }
    }

    private static func validTTY(_ tty: String) -> Bool {
        tty.hasPrefix("/dev/") && tty.utf8.count > 5 && tty.utf8.dropFirst(5).allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 47
        }
    }

    private static func parseSession(_ line: Substring) -> TmuxSessionInfo? {
        // tmux replaces colons in names, but the start directory may contain them.
        let fields = line.split(separator: ":", maxSplits: 4, omittingEmptySubsequences: false)
        guard fields.count >= 4, !fields[3].isEmpty else { return nil }
        let id = String(fields[0])
        guard validID(id), let attached = Int(fields[1]), attached >= 0,
              let windows = Int(fields[2]), windows >= 0
        else { return nil }
        return TmuxSessionInfo(
            id: id, name: String(fields[3]), path: fields.count == 5 ? String(fields[4]) : "",
            attached: attached, windows: windows
        )
    }

    private static func exitStatus(_ line: Substring) -> Int? {
        Int(line.dropFirst("@@status ".count).trimmingCharacters(in: .whitespaces))
    }

    private static func firstLine(_ lines: [Substring]?) -> String? {
        lines?.lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
    }

    private static func noServer(_ error: String) -> Bool {
        if error.contains("no server running") || error.contains("failed to connect to server") {
            return true
        }
        return error.contains("error connecting to")
            && (error.contains("No such file or directory") || error.contains("Connection refused"))
    }

    private static func statusMessage(_ status: Int) -> String {
        String(localized: "tmux 返回状态码 \(status)")
    }
}
