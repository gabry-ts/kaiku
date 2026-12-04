#if canImport(os)
import os
#else
import Foundation
#endif

/// Unified logging, same subsystem as the app so both show up in one log stream.
enum Log {
    static let transcription = Logger(subsystem: "com.gabrielepartiti.kaiku", category: "transcription")
    static let app = Logger(subsystem: "com.gabrielepartiti.kaiku", category: "app")
}

#if !canImport(os)
/// Where `os.Logger` is missing, lines go to standard error with the same call syntax.
public struct LogPrivacy: Sendable {
    public static let `public` = LogPrivacy()
    public static let `private` = LogPrivacy()
    public static let auto = LogPrivacy()
}

public struct LogMessage: ExpressibleByStringInterpolation, Sendable {
    public struct StringInterpolation: StringInterpolationProtocol {
        var text = ""
        public init(literalCapacity: Int, interpolationCount: Int) {}
        public mutating func appendLiteral(_ literal: String) { text += literal }
        public mutating func appendInterpolation<T>(_ value: T, privacy: LogPrivacy = .auto) { text += "\(value)" }
    }

    let text: String
    public init(stringLiteral value: String) { text = value }
    public init(stringInterpolation: StringInterpolation) { text = stringInterpolation.text }
}

public struct Logger: Sendable {
    let label: String

    public init(subsystem: String, category: String) { label = "\(subsystem) [\(category)]" }

    private func write(_ level: String, _ message: LogMessage) {
        FileHandle.standardError.write(Data("\(level) \(label) \(message.text)\n".utf8))
    }

    public func debug(_ message: LogMessage) { write("debug", message) }
    public func info(_ message: LogMessage) { write("info", message) }
    public func notice(_ message: LogMessage) { write("notice", message) }
    public func warning(_ message: LogMessage) { write("warning", message) }
    public func error(_ message: LogMessage) { write("error", message) }
    public func fault(_ message: LogMessage) { write("fault", message) }
}
#endif
