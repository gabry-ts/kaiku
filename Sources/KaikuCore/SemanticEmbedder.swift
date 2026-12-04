import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage

/// Sentence embeddings from the NaturalLanguage framework, computed on this Mac.
public final class NLSentenceEmbedder: TextEmbedder, @unchecked Sendable {
    private let lock = NSLock()
    private var models: [String: NLEmbedding?] = [:]

    public init() {}

    private func model(_ language: String) -> NLEmbedding? {
        lock.lock()
        defer { lock.unlock() }
        if let cached = models[language] { return cached }
        let loaded = NLEmbedding.sentenceEmbedding(for: NLLanguage(rawValue: language))
        models[language] = .some(loaded)
        return loaded
    }

    public func supports(language: String) -> Bool { model(language) != nil }

    public func embed(_ text: String, language: String) -> [Float]? {
        guard let vector = model(language)?.vector(for: text) else { return nil }
        return vector.map { Float($0) }
    }
}
#endif

/// An embedder with no models, where the system has none: nothing gets indexed.
public struct NoTextEmbedder: TextEmbedder {
    public init() {}
    public func supports(language: String) -> Bool { false }
    public func embed(_ text: String, language: String) -> [Float]? { nil }
}

public enum TextEmbedders {
    /// The embedder of this system.
    public static func system() -> TextEmbedder {
        #if canImport(NaturalLanguage)
        return NLSentenceEmbedder()
        #else
        return NoTextEmbedder()
        #endif
    }
}
