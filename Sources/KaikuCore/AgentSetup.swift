import Foundation

/// What the app and its MCP server (kaiku-mcp) share.
public enum KaikuAgents {
    /// The app's bundle id, also the domain of its preferences.
    public static let bundleID = "com.gabrielepartiti.kaiku"
    /// Name of the MCP server in the agents' configs.
    public static let serverName = "kaiku"
    public static let executableName = "kaiku-mcp"
    /// Preferences keys read by the server.
    public static let baseFolderKey = "baseFolder"
    public static let allowEditsKey = "agentsAllowEdits"
    public static let allowFilesKey = "agentsAllowFiles"
    /// Posted by the server after it changes a call, so the open library reloads.
    public static let libraryChangedNotification = "com.gabrielepartiti.kaiku.libraryChanged"

#if os(macOS) || os(Windows)
    /// The recordings folder saved in the app's preferences, ~/Documents/Kaiku when unset.
    public static func baseFolder(savedPath: String?, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        let path = (savedPath ?? "").trimmingCharacters(in: .whitespaces)
        return path.isEmpty ? home.appendingPathComponent("Documents/Kaiku", isDirectory: true)
            : URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
    }

    /// Where the app transcribes files for agents, one folder per job, outside the library.
    public static var jobsFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Kaiku/agent-jobs", isDirectory: true)
    }

    /// The folder of a job, or nil for an id that isn't one (it comes from a URL).
    public static func jobFolder(_ job: String) -> URL? {
        guard FileJob.isValidID(job) else { return nil }
        return jobsFolder.appendingPathComponent(job, isDirectory: true)
    }
#endif

#if os(Windows)
    /// Touched by the server after it changes a call, so the open library reloads
    /// (Windows has no distributed notifications).
    public static var libraryChangedFile: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Kaiku/library-changed")
    }

    /// The app's preferences, also read by the server: a named suite, since a Windows
    /// executable has no bundle id of its own.
    public static var preferences: UserDefaults { UserDefaults(suiteName: bundleID) ?? .standard }
#endif
}

/// A file an agent asked the app to transcribe, outside the library unless `save`.
public struct FileJob: Equatable, Sendable {
    /// Short hex id, also the job's folder name.
    public var id: String
    /// The audio or video file, an absolute path.
    public var path: String
    /// Keep it in the library as an imported call.
    public var save: Bool
    /// The language code to transcribe in; nil uses the app's setting.
    public var language: String?
    /// Also write a summary.
    public var summary: Bool

    public init(id: String = FileJob.newID(), path: String, save: Bool = false, language: String? = nil, summary: Bool = false) {
        self.id = id
        self.path = path
        self.save = save
        self.language = language
        self.summary = summary
    }

    public static func newID() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12))
    }

    public static func isValidID(_ id: String) -> Bool {
        (8...32).contains(id.count) && id.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }
}

/// Written last in a job's folder, once the app is done with it.
public struct FileJobResult: Codable, Equatable, Sendable {
    public static let fileName = "result.json"
    /// Why the file couldn't be transcribed.
    public var error: String?
    /// The transcript is there, but the summary asked for couldn't be written.
    public var summaryError: String?
    /// Where the call went in the library, when saved.
    public var savedFolder: String?

    public init(error: String? = nil, summaryError: String? = nil, savedFolder: String? = nil) {
        self.error = error
        self.summaryError = summaryError
        self.savedFolder = savedFolder
    }
}

/// Work only the app can do, asked for by the MCP server with a `kaiku://` URL.
public enum AgentRequest: Equatable, Sendable {
    case transcribe(folder: String)
    case summarize(folder: String)
    case transcribeFile(FileJob)

    public static let scheme = "kaiku"

    /// The call's folder; for a file, the file.
    public var folder: String {
        switch self {
        case .transcribe(let f), .summarize(let f): return f
        case .transcribeFile(let job): return job.path
        }
    }

    private var action: String {
        switch self {
        case .transcribe: return "transcribe"
        case .summarize: return "summarize"
        case .transcribeFile: return "transcribe-file"
        }
    }

    /// `kaiku://transcribe?folder=%2FUsers%2F…`, `kaiku://transcribe-file?path=…&job=…&save=1`
    public var url: URL {
        let allowed = CharacterSet(charactersIn: AgentConfig.asciiAlphanumerics + "-._~")
        func encode(_ v: String) -> String { v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v }
        guard case .transcribeFile(let job) = self else {
            return URL(string: "\(Self.scheme)://\(action)?folder=\(encode(folder))")!
        }
        var query = "path=\(encode(job.path))&job=\(encode(job.id))&save=\(job.save ? 1 : 0)&summary=\(job.summary ? 1 : 0)"
        if let language = job.language { query += "&language=\(encode(language))" }
        return URL(string: "\(Self.scheme)://\(action)?\(query)")!
    }

    public init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        func value(_ name: String) -> String? {
            parts.queryItems?.first(where: { $0.name == name })?.value.flatMap { $0.isEmpty ? nil : $0 }
        }
        switch url.host?.lowercased() {
        case "transcribe":
            guard let folder = value("folder") else { return nil }
            self = .transcribe(folder: folder)
        case "summarize":
            guard let folder = value("folder") else { return nil }
            self = .summarize(folder: folder)
        case "transcribe-file":
            guard let path = value("path"), let id = value("job"), FileJob.isValidID(id) else { return nil }
            self = .transcribeFile(FileJob(id: id, path: path, save: value("save") == "1",
                                           language: value("language"), summary: value("summary") == "1"))
        default: return nil
        }
    }
}

/// Commands from other tools (the Raycast extension) with a `kaiku://` URL. None of them
/// changes a saved call, so they don't depend on the setting for agents to edit calls.
public enum ControlRequest: Equatable, Sendable {
    case startRecording(title: String?)
    case stopRecording
    case togglePause
    case addBookmark
    case toggleMute
    /// Selects a call, by its folder, in the Library.
    case openCall(folder: String)
    case chat(question: String, tag: String?, source: String?, days: Int?)
    /// Opens Settings on a pane (the last one when nil), at a row: `kaiku://settings/ai#chat`
    /// or `kaiku://settings/ai/chat`. Pane names of earlier versions lead to their new place.
    case openSettings(pane: String?, anchor: String?)

    /// Panes that were merged into others, by their old name.
    static let legacyPanes: [String: (pane: String, anchor: String?)] = [
        "popover": ("menuBar", "panel"),
        "shortcuts": ("menuBar", "shortcuts"),
        "sources": ("callDetection", "sources"),
        "live": ("transcription", "live"),
        "chat": ("ai", "chat"),
        "agents": ("integrations", "agents"),
        "webhook": ("integrations", "webhook"),
    ]

    public init?(url: URL) {
        guard url.scheme?.lowercased() == AgentRequest.scheme,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        func value(_ name: String) -> String? {
            let v = parts.queryItems?.first(where: { $0.name == name })?.value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (v ?? "").isEmpty ? nil : v
        }
        let rawPath = parts.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if parts.host?.lowercased() == "settings" {
            let segments = rawPath.split(separator: "/").map(String.init)
            var pane = segments.first
            var anchor = parts.fragment.flatMap { $0.isEmpty ? nil : $0 } ?? (segments.count > 1 ? segments[1] : nil)
            if let old = pane, let moved = Self.legacyPanes[old.lowercased()] {
                pane = moved.pane
                anchor = anchor ?? moved.anchor
            }
            self = .openSettings(pane: pane, anchor: anchor)
            return
        }
        let path = rawPath.lowercased()
        switch (parts.host?.lowercased(), path) {
        case ("record", "start"): self = .startRecording(title: value("title"))
        case ("record", "stop"): self = .stopRecording
        case ("record", "pause"): self = .togglePause
        case ("record", "bookmark"): self = .addBookmark
        case ("mute", "toggle"): self = .toggleMute
        case ("open", ""):
            guard let folder = value("folder") else { return nil }
            self = .openCall(folder: folder)
        case ("chat", ""):
            guard let question = value("q") else { return nil }
            self = .chat(question: question, tag: value("tag"), source: value("source"),
                         days: value("days").flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil })
        default: return nil
        }
    }
}

/// Adds the MCP server to the configuration of Claude Code, Codex and Claude Desktop.
public enum AgentConfig {
    public enum Change: Equatable, Sendable {
        case added, updated, unchanged
    }

    /// `claude mcp add` arguments, for the user's own settings.
    public static func claudeAddArguments(path: String) -> [String] {
        ["mcp", "add", "--scope", "user", KaikuAgents.serverName, "--", path]
    }

    public static func claudeRemoveArguments() -> [String] {
        ["mcp", "remove", "--scope", "user", KaikuAgents.serverName]
    }

    /// The command to paste in a terminal.
    public static func claudeCommandLine(path: String) -> String {
        (["claude"] + claudeAddArguments(path: path)).map(shellQuoted).joined(separator: " ")
    }

    /// Quoted for a POSIX shell when it needs to be.
    public static func shellQuoted(_ s: String) -> String {
        let plain = CharacterSet(charactersIn: asciiAlphanumerics + "-_./=:@%+,")
        if !s.isEmpty, s.unicodeScalars.allSatisfy({ plain.contains($0) }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static let asciiAlphanumerics = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"

    // MARK: Codex

    static let codexTable = "mcp_servers.\(KaikuAgents.serverName)"

    /// The `[mcp_servers.kaiku]` table for ~/.codex/config.toml.
    public static func codexSnippet(path: String) -> String {
        "[\(codexTable)]\ncommand = \(tomlString(path))\n"
    }

    /// `config` (the text of ~/.codex/config.toml, empty when missing) with the server
    /// added at the end, or its command changed when the table is already there. Everything
    /// else is kept as is. Throws when kaiku is defined in a form other than its own table
    /// (dotted keys or an inline table), since adding the table would duplicate it.
    public static func codex(_ config: String, path: String) throws -> (text: String, change: Change) {
        var lines = config.components(separatedBy: "\n")
        if definesServerOutsideTable(lines) {
            throw ConfigError(message: "~/.codex/config.toml defines mcp_servers.kaiku with dotted keys or an inline table; change it to a [mcp_servers.kaiku] table or remove it first.")
        }
        guard let header = lines.firstIndex(where: { isCodexHeader($0) }) else {
            var text = config
            if !text.isEmpty {
                if !text.hasSuffix("\n") { text += "\n" }
                if !text.hasSuffix("\n\n") { text += "\n" }
            }
            return (text + codexSnippet(path: path), .added)
        }
        let end = lines[(header + 1)...].firstIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix("[") } ?? lines.count
        let command = "command = \(tomlString(path))"
        if let i = lines[(header + 1)..<end].firstIndex(where: { tomlKey($0) == "command" }) {
            guard tomlValue(lines[i]) != path else { return (config, .unchanged) }
            lines[i] = command
        } else {
            lines.insert(command, at: header + 1)
        }
        return (lines.joined(separator: "\n"), .updated)
    }

    /// True when a line outside the `[mcp_servers.kaiku]` tables sets mcp_servers.kaiku, as
    /// dotted keys (`mcp_servers.kaiku.command = …`) or inline (`kaiku = { … }`).
    private static func definesServerOutsideTable(_ lines: [String]) -> Bool {
        func bare(_ s: Substring) -> String { s.filter { $0 != " " && $0 != "\t" && $0 != "\"" && $0 != "'" } }
        let target = codexTable
        var table = ""
        for line in lines {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("[") {
                table = bare(Substring(t)).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                continue
            }
            guard !t.hasPrefix("#"), let eq = t.firstIndex(of: "=") else { continue }
            if table == target || table.hasPrefix(target + ".") { continue }
            let key = bare(t[..<eq])
            let full = table.isEmpty ? key : table + "." + key
            if full == target || full.hasPrefix(target + ".") { return true }
            if full == "mcp_servers", bare(t[t.index(after: eq)...]).contains("\(KaikuAgents.serverName)=") { return true }
        }
        return false
    }

    private static func isCodexHeader(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        let name = KaikuAgents.serverName
        return t.hasPrefix("[") && !t.hasPrefix("[[")
            && ["[mcp_servers.\(name)]", "[mcp_servers.\"\(name)\"]", "[ mcp_servers.\(name) ]"].contains(where: { t.hasPrefix($0) })
    }

    /// The key of a `key = value` line.
    private static func tomlKey(_ line: String) -> String? {
        guard let eq = line.firstIndex(of: "=") else { return nil }
        return line[..<eq].trimmingCharacters(in: .whitespaces)
    }

    /// The value of a `key = "value"` line, for comparing; nil when it isn't a plain string.
    private static func tomlValue(_ line: String) -> String? {
        guard let eq = line.firstIndex(of: "=") else { return nil }
        let v = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        if v.count >= 2, v.hasPrefix("'"), let close = v.dropFirst().firstIndex(of: "'") {
            return String(v[v.index(after: v.startIndex)..<close])
        }
        guard v.count >= 2, v.hasPrefix("\"") else { return nil }
        var out = ""
        var escaped = false
        for c in v.dropFirst() {
            if escaped {
                out.append(c == "n" ? "\n" : c == "t" ? "\t" : c)
                escaped = false
            } else if c == "\\" {
                escaped = true
            } else if c == "\"" {
                return out
            } else {
                out.append(c)
            }
        }
        return nil
    }

    /// A TOML basic string.
    static func tomlString(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    // MARK: Claude Desktop

    /// The `mcpServers` entry for claude_desktop_config.json.
    public static func claudeDesktopSnippet(path: String) -> String {
        """
        {
          "mcpServers": {
            "\(KaikuAgents.serverName)": {
              "command": \(jsonString(path)),
              "args": []
            }
          }
        }
        """
    }

    private static func jsonString(_ s: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [s], options: [.withoutEscapingSlashes])
        let array = data.map { String(decoding: $0, as: UTF8.self) } ?? "[\"\(s)\"]"
        return String(array.dropFirst().dropLast())
    }

    public struct ConfigError: LocalizedError, Sendable {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// claude_desktop_config.json (nil or empty when missing) with `mcpServers.kaiku` set
    /// to the server. The other keys and servers are kept; the file is pretty-printed.
    public static func claudeDesktop(_ data: Data?, path: String) throws -> (data: Data, change: Change) {
        var root: [String: Any] = [:]
        if let data, !data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) {
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw ConfigError(message: "claude_desktop_config.json isn't a JSON object; fix it or remove it first.")
            }
            root = object
        }
        var servers: [String: Any] = [:]
        if let existing = root["mcpServers"] {
            guard let dict = existing as? [String: Any] else {
                throw ConfigError(message: "mcpServers in claude_desktop_config.json isn't an object.")
            }
            servers = dict
        }
        let current = servers[KaikuAgents.serverName] as? [String: Any]
        let change: Change
        if current == nil {
            change = .added
        } else if current?["command"] as? String == path, (current?["args"] as? [Any])?.isEmpty ?? true {
            change = .unchanged
        } else {
            change = .updated
        }
        var entry = current ?? [:]
        entry["command"] = path
        entry["args"] = [String]()
        servers[KaikuAgents.serverName] = entry
        root["mcpServers"] = servers
        let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return (out + Data("\n".utf8), change)
    }
}
