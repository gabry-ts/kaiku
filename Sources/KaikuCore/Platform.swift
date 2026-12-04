import Foundation

/// What differs in wording between the platforms Kaiku runs on.
public enum KaikuPlatform {
    /// The computer as the user's texts call it.
    #if os(Windows)
    public static let computer = "PC"
    #else
    public static let computer = "Mac"
    #endif

    /// Whether calls can be searched by meaning: the embedding models come with macOS.
    #if canImport(NaturalLanguage)
    public static let hasSemanticSearch = true
    #else
    public static let hasSemanticSearch = false
    #endif
}
