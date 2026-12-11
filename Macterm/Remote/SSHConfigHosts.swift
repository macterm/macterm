import Darwin
import Foundation

/// A host of the user's ssh config: the name of a `Host` line, and the
/// `HostName` and `User` that ssh gives it.
struct SSHConfigHost: Equatable {
    let alias: String
    let hostName: String?
    let user: String?

    /// Where the alias goes, as a row's subtitle: `user@hostname`, the
    /// hostname, or `user@alias`. Nil when the config says neither.
    var detail: String? {
        switch (user, hostName) {
        case let (user?, hostName?): "\(user)@\(hostName)"
        case let (nil, hostName?): hostName == alias ? nil : hostName
        case let (user?, nil): "\(user)@\(alias)"
        case (nil, nil): nil
        }
    }
}

/// The hosts of the user's ssh config (`~/.ssh/config`), for the New Remote
/// Project screen (`RemoteHostsPaletteScope`). Each name of a `Host` line
/// that has no wildcard is a host, in the order of the file, one time each.
///
/// - `Include` is followed as ssh follows it: a relative path is under
///   `~/.ssh`, `~` is the home folder, a glob reads each match in order, and
///   the depth stops at 16 (and the count at `maxFiles`). The lines of an included file before its first
///   `Host` line belong to the block of the `Include`.
/// - `HostName` and `User` are the first value of each key whose block
///   matches the alias (ssh's rule: the first value wins). A `Host` block
///   matches when one of its patterns matches the alias and no `!` pattern
///   does. A `Match` block is not read: its condition needs a connection.
/// - A file that is missing or not readable gives no hosts. Nothing is
///   cached: the screen reads the file again at each open.
enum SSHConfigHosts {
    /// ssh's own limit (`READCONF_MAX_DEPTH`).
    static let maxIncludeDepth = 16
    /// The most files that one load reads. A file that includes itself two
    /// times would otherwise read 2^16 files before the depth stops it.
    static let maxFiles = 256

    /// The ssh config of this run: `.ssh/config` under `$HOME`
    /// (`ProjectPath.currentHome`). The list reads it, and every ssh that
    /// Macterm runs reads it (`sshOptions`), so the two always agree.
    static func configFile(home: String = ProjectPath.currentHome) -> URL {
        URL(fileURLWithPath: home).appendingPathComponent(".ssh/config")
    }

    /// The options that make ssh read `configFile`. ssh reads the config of
    /// the account's home (the user record), not of `$HOME`. In a normal run
    /// the two are the same folder, and the options are empty: the argv does
    /// not change. Only a run with a `$HOME` of its own (the e2e harness, a
    /// demo take) gets `-F`: the file, or `/dev/null` when it is missing, so
    /// that ssh never reads the account's config there. Fail closed.
    ///
    /// A relative `Include` in that file is still under the account's
    /// `~/.ssh` for ssh (ssh's rule), and under `$HOME/.ssh` for the list.
    ///
    /// The local server's `ssh -G` for the input to a remote pane has the
    /// same rule (`configFile` in `ssh_master.zig`), so it finds the master
    /// that this config gives: `server/src/fixtures/ssh_master.json` holds
    /// the cases of the two sides.
    static func sshOptions(
        home: String = ProjectPath.currentHome,
        accountHome: String? = accountHome(),
        exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> [String] {
        func trimmed(_ path: String) -> Substring {
            path[..<(path.lastIndex { $0 != "/" }.map { path.index(after: $0) } ?? path.startIndex)]
        }
        guard !home.isEmpty else { return [] }
        if let accountHome, trimmed(home) == trimmed(accountHome) { return [] }
        let file = String(trimmed(home)) + "/.ssh/config"
        return ["-F", exists(file) ? file : "/dev/null"]
    }

    /// The home folder of the user record, which ssh reads. nil when the
    /// record has none.
    static func accountHome() -> String? {
        guard let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir else { return nil }
        return String(cString: dir)
    }

    static func load(home: String = ProjectPath.currentHome) -> [SSHConfigHost] {
        load(
            config: configFile(home: home),
            sshDirectory: URL(fileURLWithPath: home).appendingPathComponent(".ssh"),
            home: home
        )
    }

    static func load(config: URL, sshDirectory: URL, home: String) -> [SSHConfigHost] {
        var reader = Reader(sshDirectory: sshDirectory, home: home)
        reader.read(config, condition: .always, depth: 0)
        return reader.aliases.map { alias in
            SSHConfigHost(
                alias: alias,
                hostName: reader.value("hostname", for: alias)?.replacingOccurrences(of: "%h", with: alias),
                user: reader.value("user", for: alias)
            )
        }
    }

    /// The keyword in lower case and the arguments of one line, nil for a
    /// blank line or a comment. `Key value`, `Key=value` and `Key = value`
    /// are the same. An argument in double quotes can have spaces.
    static func tokens(_ line: String) -> (key: String, args: [String])? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }
        guard let end = trimmed.firstIndex(where: { $0.isWhitespace || $0 == "=" }) else {
            return (trimmed.lowercased(), [])
        }
        let key = trimmed[..<end].lowercased()
        var rest = trimmed[end...].drop { $0.isWhitespace }
        if rest.first == "=" { rest = rest.dropFirst().drop { $0.isWhitespace } }
        var args: [String] = []
        var current = ""
        var quoted = false
        var hasToken = false
        for character in rest {
            // A `#` that starts a token ends the line (OpenSSH 8.7 and later).
            if character == "#", !quoted, !hasToken { break }
            if character == "\"" {
                quoted.toggle()
                hasToken = true
            } else if character.isWhitespace, !quoted {
                if hasToken { args.append(current) }
                current = ""
                hasToken = false
            } else {
                current.append(character)
                hasToken = true
            }
        }
        if hasToken { args.append(current) }
        return (key, args)
    }

    /// Whether `pattern` names one host: no `*` or `?`, and not a `!`
    /// negation.
    static func isLiteral(_ pattern: String) -> Bool {
        !pattern.contains("*") && !pattern.contains("?") && !pattern.hasPrefix("!")
    }

    /// ssh's `match_pattern`: `*` is any text, `?` is one character, and
    /// every other character is itself. Unlike `fnmatch`, `[` and `\` have
    /// no meaning.
    static func matches(_ pattern: String, _ text: String) -> Bool {
        let pattern = Array(pattern)
        let text = Array(text)
        var p = 0
        var t = 0
        var star: Int?
        var mark = 0
        while t < text.count {
            if p < pattern.count, pattern[p] == "?" || pattern[p] == text[t] {
                p += 1
                t += 1
            } else if p < pattern.count, pattern[p] == "*" {
                star = p
                mark = t
                p += 1
            } else if let star {
                p = star + 1
                mark += 1
                t = mark
            } else {
                return false
            }
        }
        while p < pattern.count, pattern[p] == "*" {
            p += 1
        }
        return p == pattern.count
    }

    /// The block that a line is in.
    enum Condition: Equatable {
        /// Before the first `Host` or `Match` line: every host.
        case always
        case host([String])
        /// A `Match` block, which is not read.
        case never

        func matches(_ alias: String) -> Bool {
            switch self {
            case .always: return true
            case .never: return false
            case let .host(patterns):
                var matched = false
                for pattern in patterns {
                    if pattern.hasPrefix("!") {
                        if SSHConfigHosts.matches(String(pattern.dropFirst()), alias) { return false }
                    } else if SSHConfigHosts.matches(pattern, alias) {
                        matched = true
                    }
                }
                return matched
            }
        }
    }

    private struct Entry {
        let condition: Condition
        let key: String
        let value: String
    }

    private struct Reader {
        let sshDirectory: URL
        let home: String
        var aliases: [String] = []
        var entries: [Entry] = []
        var filesRead = 0

        mutating func read(_ url: URL, condition start: Condition, depth: Int) {
            guard depth <= SSHConfigHosts.maxIncludeDepth, filesRead < SSHConfigHosts.maxFiles else { return }
            filesRead += 1
            guard let text = try? String(contentsOf: url, encoding: .utf8)
            else { return }
            var condition = start
            for line in text.split(whereSeparator: \.isNewline) {
                guard let (key, args) = SSHConfigHosts.tokens(String(line)) else { continue }
                switch key {
                case "host":
                    condition = .host(args)
                    for alias in args where SSHConfigHosts.isLiteral(alias) && !aliases.contains(alias) {
                        aliases.append(alias)
                    }
                case "match":
                    condition = .never
                case "include":
                    for path in args.flatMap(expand) {
                        read(URL(fileURLWithPath: path), condition: condition, depth: depth + 1)
                    }
                case "hostname",
                     "user":
                    if let value = args.first { entries.append(Entry(condition: condition, key: key, value: value)) }
                default:
                    break
                }
            }
        }

        func value(_ key: String, for alias: String) -> String? {
            entries.first { $0.key == key && $0.condition.matches(alias) }?.value
        }

        /// The files of one `Include` argument, in glob order.
        private func expand(_ argument: String) -> [String] {
            var path = argument
            if path == "~" || path.hasPrefix("~/") {
                path = home + path.dropFirst()
            } else if !path.hasPrefix("/") {
                path = sshDirectory.appendingPathComponent(path).path
            }
            var matches = glob_t()
            defer { globfree(&matches) }
            guard glob(path, 0, nil, &matches) == 0 else { return [] }
            return (0 ..< Int(matches.gl_pathc)).compactMap { index in
                matches.gl_pathv[index].map { String(cString: $0) }
            }
        }
    }
}
