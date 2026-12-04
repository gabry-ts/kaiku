import Foundation

/// What differs in wording between the platforms Kaiku runs on.
public enum KaikuPlatform {
    /// The computer as the user's texts call it.
    #if os(Windows)
    public static let computer = "PC"
    #else
    public static let computer = "Mac"
    #endif

    /// Whether `path` is absolute: "/…" everywhere, and also "C:\\…", "C:/…" or "\\\\server\\…" on Windows.
    public static func isAbsolutePath(_ path: String) -> Bool {
        if path.hasPrefix("/") { return true }
        #if os(Windows)
        if path.hasPrefix("\\\\") { return true }
        let chars = Array(path.prefix(3))
        return chars.count == 3 && chars[0].isLetter && chars[1] == ":" && (chars[2] == "\\" || chars[2] == "/")
        #else
        return false
        #endif
    }

    /// Whether two folder paths name the same folder: trailing separators ignored, and case
    /// and separator style too on Windows.
    public static func samePath(_ a: String, _ b: String) -> Bool {
        func normal(_ p: String) -> String {
            #if os(Windows)
            var s = p.replacingOccurrences(of: "\\", with: "/").lowercased()
            #else
            var s = p
            #endif
            while s.count > 1 && s.hasSuffix("/") { s.removeLast() }
            return s
        }
        return normal(a) == normal(b)
    }

    /// Whether calls can be searched by meaning: the embedding models come with macOS.
    #if canImport(NaturalLanguage)
    public static let hasSemanticSearch = true
    #else
    public static let hasSemanticSearch = false
    #endif
}
