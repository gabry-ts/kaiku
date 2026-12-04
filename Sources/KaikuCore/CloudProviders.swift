import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// OpenAI `/audio/transcriptions` and compatible APIs (Groq).
///
/// Response format is picked from the model name:
/// - `*diarize*` models: `diarized_json` (speaker labels + timestamps)
/// - `whisper*` models: `verbose_json` (segment and word timestamps + language)
/// - anything else (e.g. `gpt-4o-transcribe`): `json` (text only, no timestamps),
///   so audio is sent in short chunks to keep the transcript roughly time-aligned.
public struct OpenAICompatibleProvider: TranscriptionProvider {
    public let label: String
    public let baseURL: URL
    public let apiKey: String
    public let model: String

    public init(label: String, baseURL: URL, apiKey: String, model: String) {
        self.label = label
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
    }

    public var name: String { "\(label) (\(model))" }

    private var isDiarizeModel: Bool { model.lowercased().contains("diarize") }
    private var isWhisperModel: Bool { model.lowercased().hasPrefix("whisper") }
    public var supportsDiarization: Bool { isDiarizeModel }

    private var responseFormat: String {
        isDiarizeModel ? "diarized_json" : (isWhisperModel ? "verbose_json" : "json")
    }

    /// Chunk length in seconds. Upload limit is 25 MB; at 32 kbps mono AAC 10 min is ~2.4 MB.
    private var chunkSeconds: Int { (isDiarizeModel || isWhisperModel) ? 600 : 60 }

    public func transcribe(fileURL: URL, language: String?, diarize: Bool) async throws -> TranscriptionResult {
        let dir = try AudioTools.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let chunks = try await AudioTools.chunks(fileURL, seconds: chunkSeconds, dir: dir)
        var segments: [Segment] = []
        var detected: String?
        let cache = ChunkCache.current
        for (index, chunk) in chunks.enumerated() {
            if let saved = cache?.result(index: index, offset: chunk.offset) {
                segments += saved.segments
                detected = detected ?? saved.detectedLanguage
                continue
            }
            var form = MultipartForm()
            form.field("model", model)
            form.field("response_format", responseFormat)
            if isDiarizeModel { form.field("chunking_strategy", "auto") }
            if responseFormat == "verbose_json" {
                // Word times for the playback highlight; segments must be asked for too.
                form.field("timestamp_granularities[]", "word")
                form.field("timestamp_granularities[]", "segment")
            }
            if let language { form.field("language", language) }
            try form.file("file", url: chunk.url, mime: "audio/mp4")

            let data = try await HTTP.postMultipart(
                baseURL.appendingPathComponent("audio/transcriptions"),
                form: form, headers: apiKey.isEmpty ? [:] : ["Authorization": "Bearer \(apiKey)"])
            var result = try ResponseParsers.openAI(data, offset: chunk.offset, chunkDuration: chunk.duration)
            if isDiarizeModel {
                // Speaker ids are only consistent within one request.
                result.segments = result.segments.map { s in
                    var c = s
                    if let sp = s.speaker { c.speaker = "\(index)-\(sp)" }
                    return c
                }
            }
            if !diarize { result.segments = result.segments.map { var c = $0; c.speaker = nil; return c } }
            cache?.save(result, index: index, offset: chunk.offset)
            segments += result.segments
            detected = detected ?? result.detectedLanguage
        }
        return TranscriptionResult(segments: segments, detectedLanguage: detected)
    }
}

/// ElevenLabs Scribe: POST https://api.elevenlabs.io/v1/speech-to-text
public struct ElevenLabsProvider: TranscriptionProvider {
    public let apiKey: String
    public let model: String

    public init(apiKey: String, model: String) {
        self.apiKey = apiKey
        self.model = model
    }

    public var name: String { "ElevenLabs (\(model))" }
    public var supportsDiarization: Bool { true }

    public func transcribe(fileURL: URL, language: String?, diarize: Bool) async throws -> TranscriptionResult {
        let dir = try AudioTools.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let audio = dir.appendingPathComponent("audio.m4a")
        try await AudioTools.compress(fileURL, output: audio)

        var form = MultipartForm()
        form.field("model_id", model)
        form.field("diarize", diarize ? "true" : "false")
        form.field("timestamps_granularity", "word")
        form.field("tag_audio_events", "false")
        if let language { form.field("language_code", language) }
        try form.file("file", url: audio, mime: "audio/mp4")

        let data = try await HTTP.postMultipart(
            URL(string: "https://api.elevenlabs.io/v1/speech-to-text")!,
            form: form, headers: ["xi-api-key": apiKey])
        return try ResponseParsers.elevenLabs(data, diarized: diarize)
    }
}

/// Alibaba Cloud Model Studio (DashScope). The flow is picked from the model name:
/// - `qwen3-asr-flash*`: OpenAI-compatible `chat/completions`, text only and at most
///   5 minutes per request, so audio is sent in parts.
/// - every other model (`*-filetrans`, `fun-asr*`, `paraformer-*`): the recording is uploaded
///   to DashScope's temporary storage and transcribed by an asynchronous task, with sentence
///   timestamps.
public struct AlibabaProvider: TranscriptionProvider {
    public let region: AlibabaRegion
    public let apiKey: String
    public let model: String

    public init(region: AlibabaRegion, apiKey: String, model: String) {
        self.region = region
        self.apiKey = apiKey
        self.model = model
    }

    public var name: String { "Alibaba Cloud (\(model))" }

    /// Models that take short base64 parts instead of an uploaded file.
    public static func isChunked(_ model: String) -> Bool {
        let m = model.lowercased()
        return m.hasPrefix("qwen3-asr-flash") && !m.contains("filetrans")
    }

    /// Qwen3 file transcription takes one `file_url` and a `language`; the other file models
    /// take `file_urls` and `language_hints`, and can tell speakers apart.
    private var isQwen3File: Bool { model.lowercased().hasPrefix("qwen3-asr") }

    public var supportsDiarization: Bool { !Self.isChunked(model) && !isQwen3File }

    /// Stays under the 5-minute limit of a single request.
    private static let chunkSeconds = 280

    private var api: URL { URL(string: "https://\(region.host)/api/v1")! }
    private var auth: [String: String] { ["Authorization": "Bearer \(apiKey)"] }

    public func transcribe(fileURL: URL, language: String?, diarize: Bool) async throws -> TranscriptionResult {
        let dir = try AudioTools.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        if Self.isChunked(model) {
            return try await transcribeChunks(fileURL, language: language, dir: dir)
        }
        let audio = dir.appendingPathComponent(UUID().uuidString + ".m4a")
        try await AudioTools.compress(fileURL, output: audio)
        let diarized = diarize && supportsDiarization
        let stored = try await upload(audio)
        let resultURL = try await runTask(fileURL: stored, language: language, diarize: diarized)
        return try ResponseParsers.alibabaFile(try await get(resultURL, headers: [:]), diarized: diarized)
    }

    // MARK: Short requests

    private func transcribeChunks(_ fileURL: URL, language: String?, dir: URL) async throws -> TranscriptionResult {
        let chunks = try await AudioTools.chunks(fileURL, seconds: Self.chunkSeconds, dir: dir)
        let url = URL(string: "https://\(region.host)/compatible-mode/v1/chat/completions")!
        var segments: [Segment] = []
        var detected: String?
        let cache = ChunkCache.current
        for (index, chunk) in chunks.enumerated() {
            if let saved = cache?.result(index: index, offset: chunk.offset) {
                segments += saved.segments
                detected = detected ?? saved.detectedLanguage
                continue
            }
            let audio = "data:audio/mp4;base64," + (try Data(contentsOf: chunk.url)).base64EncodedString()
            var body: [String: Any] = [
                "model": model,
                "messages": [["role": "user", "content": [["type": "input_audio", "input_audio": ["data": audio]]]]],
                "stream": false,
            ]
            if let language { body["asr_options"] = ["language": language] }
            let data = try await HTTP.post(url, body: try JSONSerialization.data(withJSONObject: body),
                                           contentType: "application/json", headers: auth)
            let result = try ResponseParsers.alibabaChat(data, offset: chunk.offset, chunkDuration: chunk.duration)
            cache?.save(result, index: index, offset: chunk.offset)
            segments += result.segments
            detected = detected ?? result.detectedLanguage
        }
        return TranscriptionResult(segments: segments, detectedLanguage: detected)
    }

    // MARK: File transcription

    private struct Policy: Decodable {
        struct Body: Decodable {
            let policy: String
            let signature: String
            let upload_dir: String
            let upload_host: String
            let oss_access_key_id: String
            let x_oss_object_acl: String
            let x_oss_forbid_overwrite: String
        }
        let data: Body
    }

    /// Uploads to DashScope's temporary storage (deleted after 48 hours) and returns the
    /// `oss://` URL, usable only with this model and this API key.
    private func upload(_ file: URL) async throws -> String {
        var components = URLComponents(url: api.appendingPathComponent("uploads"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "action", value: "getPolicy"), URLQueryItem(name: "model", value: model)]
        let policy = try decode(Policy.self, try await get(components.url!, headers: auth)).data
        guard let host = URL(string: policy.upload_host) else {
            throw ProviderError(message: "Alibaba Cloud returned an invalid upload address.")
        }
        let key = "\(policy.upload_dir)/\(file.lastPathComponent)"
        var form = MultipartForm()
        form.field("OSSAccessKeyId", policy.oss_access_key_id)
        form.field("Signature", policy.signature)
        form.field("policy", policy.policy)
        form.field("x-oss-object-acl", policy.x_oss_object_acl)
        form.field("x-oss-forbid-overwrite", policy.x_oss_forbid_overwrite)
        form.field("key", key)
        form.field("success_action_status", "200")
        try form.file("file", url: file, mime: "audio/mp4")
        _ = try await HTTP.postMultipart(host, form: form, headers: [:])
        return "oss://\(key)"
    }

    private struct TaskResponse: Decodable {
        struct Output: Decodable {
            struct Result: Decodable {
                let transcription_url: String?
                let subtask_status: String?
                let message: String?
            }
            let task_id: String
            let task_status: String
            let result: Result?
            let results: [Result]?
            let code: String?
            let message: String?
        }
        let output: Output
    }

    /// Submits the task, waits for it and returns the address of the result file.
    private func runTask(fileURL: String, language: String?, diarize: Bool) async throws -> URL {
        var input: [String: Any] = [:]
        var parameters: [String: Any] = [:]
        if isQwen3File {
            input["file_url"] = fileURL
            if let language { parameters["language"] = language }
        } else {
            input["file_urls"] = [fileURL]
            if let language { parameters["language_hints"] = [language] }
            parameters["diarization_enabled"] = diarize
        }
        let body = try JSONSerialization.data(withJSONObject: ["model": model, "input": input, "parameters": parameters])
        let headers = auth.merging(["X-DashScope-Async": "enable", "X-DashScope-OssResourceResolve": "enable"]) { $1 }
        let submitted = try decode(TaskResponse.self, try await HTTP.post(
            api.appendingPathComponent("services/audio/asr/transcription"),
            body: body, contentType: "application/json", headers: headers))

        let taskURL = api.appendingPathComponent("tasks/\(submitted.output.task_id)")
        let deadline = Date().addingTimeInterval(Self.taskTimeout)
        var unknownPolls = 0
        while true {
            try await Task.sleep(nanoseconds: 3_000_000_000)
            guard Date() < deadline else {
                throw ProviderError(message: "Alibaba Cloud task \(submitted.output.task_id) didn't finish in \(Int(Self.taskTimeout / 60)) minutes.")
            }
            // A network blip while polling must not throw away a task already paid for.
            let output = try decode(TaskResponse.self, try await get(taskURL, headers: auth, retries: 3)).output
            switch output.task_status {
            case "SUCCEEDED":
                let result = output.result ?? output.results?.first
                // Result files may be linked over plain http, which App Transport Security blocks.
                guard let link = result?.transcription_url?.replacingOccurrences(of: "http://", with: "https://"),
                      let url = URL(string: link) else {
                    throw ProviderError(message: "Alibaba Cloud returned no transcript: \(result?.message ?? result?.subtask_status ?? "no details")")
                }
                return url
            case "FAILED", "CANCELED", "UNKNOWN":
                throw ProviderError(message: "Alibaba Cloud task \(output.task_status.lowercased()): \(output.message ?? output.code ?? "no details")")
            case "PENDING", "RUNNING":
                unknownPolls = 0
            default:
                // A status we don't know (e.g. SUSPENDED): give it a minute, then give up.
                unknownPolls += 1
                if unknownPolls >= 20 {
                    throw ProviderError(message: "Alibaba Cloud task stuck in status \(output.task_status): \(output.message ?? output.code ?? "no details")")
                }
            }
        }
    }

    /// Longest wait for a file transcription task.
    private static let taskTimeout: Double = 2 * 60 * 60

    // MARK: Helpers

    /// GET, retrying network errors, 429 and 5xx up to `retries` times (2 s, 4 s, 8 s…).
    private func get(_ url: URL, headers: [String: String], retries: Int) async throws -> Data {
        var attempt = 0
        while true {
            do {
                return try await get(url, headers: headers)
            } catch {
                attempt += 1
                guard attempt <= retries, Self.isTransient(error) else { throw error }
                Log.transcription.info("Retrying \(url.lastPathComponent, privacy: .public) after: \(error.diagnosticDescription, privacy: .public)")
                try await Task.sleep(nanoseconds: UInt64(1 << attempt) * 1_000_000_000)
            }
        }
    }

    private static func isTransient(_ error: Error) -> Bool {
        if let e = error as? URLError { return e.code != .cancelled }
        if let e = error as? ProviderError, let status = e.httpStatus { return status == 429 || (500...599).contains(status) }
        return false
    }

    private func get(_ url: URL, headers: [String: String]) async throws -> Data {
        var req = URLRequest(url: url, timeoutInterval: 60)
        headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let text = String(data: data.prefix(600), encoding: .utf8) ?? ""
            throw ProviderError(message: "HTTP \(status) from \(url.host ?? ""): \(text)", httpStatus: status)
        }
        return data
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw ParseError.invalid("Alibaba Cloud JSON: \(error)") }
    }
}

/// Alibaba Cloud Model Studio region. API keys are issued per region.
public enum AlibabaRegion: String, CaseIterable, Identifiable {
    case singapore, beijing
    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .singapore: return "Singapore (international)"
        case .beijing: return "Beijing (China)"
        }
    }

    public var host: String {
        switch self {
        case .singapore: return "dashscope-intl.aliyuncs.com"
        case .beijing: return "dashscope.aliyuncs.com"
        }
    }
}
