#if !canImport(Darwin)
import Foundation
import FoundationNetworking

/// The lines of a streamed HTTP response as they arrive, where `URLSession.bytes` is missing.
final class HTTPLineStream: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private var buffer = Data()
    private var continuation: AsyncThrowingStream<String, Error>.Continuation?
    private var responseContinuation: CheckedContinuation<URLResponse, Error>?
    let lines: AsyncThrowingStream<String, Error>

    private override init() {
        var continuation: AsyncThrowingStream<String, Error>.Continuation?
        lines = AsyncThrowingStream { continuation = $0 }
        self.continuation = continuation
        super.init()
    }

    /// Sends `request` and returns once the response headers are in; lines follow as they come.
    static func open(_ request: URLRequest) async throws -> (URLResponse, AsyncThrowingStream<String, Error>) {
        let stream = HTTPLineStream()
        let session = URLSession(configuration: .default, delegate: stream, delegateQueue: nil)
        let response: URLResponse = try await withCheckedThrowingContinuation { c in
            stream.responseContinuation = c
            session.dataTask(with: request).resume()
        }
        session.finishTasksAndInvalidate()
        return (response, stream.lines)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        responseContinuation?.resume(returning: response)
        responseContinuation = nil
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        buffer.append(data)
        while let end = buffer.firstIndex(of: 0x0A) {
            var line = buffer[buffer.startIndex..<end]
            buffer.removeSubrange(buffer.startIndex...end)
            if line.last == 0x0D { line = line.dropLast() }
            if !line.isEmpty { continuation?.yield(String(decoding: line, as: UTF8.self)) }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            responseContinuation?.resume(throwing: error)
            responseContinuation = nil
            continuation?.finish(throwing: error)
            return
        }
        if !buffer.isEmpty { continuation?.yield(String(decoding: buffer, as: UTF8.self)) }
        buffer.removeAll()
        continuation?.finish()
    }
}
#endif
