#if !canImport(AVFoundation)
import Foundation

/// The bundled ffmpeg, which does the audio work AVFoundation does on the Mac.
public enum FFmpeg {
    /// ffmpeg.exe next to the app, else KAIKU_FFMPEG, else the first one on the PATH.
    public static var executable: URL? {
        let fm = FileManager.default
        if let dir = Bundle.main.executableURL?.deletingLastPathComponent() {
            let bundled = dir.appendingPathComponent(binaryName)
            if fm.isExecutableFile(atPath: bundled.path) { return bundled }
        }
        let env = ProcessInfo.processInfo.environment
        if let path = env["KAIKU_FFMPEG"], fm.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        let separator: Character = pathSeparator
        for dir in (env["PATH"] ?? env["Path"] ?? "").split(separator: separator) {
            let candidate = URL(fileURLWithPath: String(dir)).appendingPathComponent(binaryName)
            if fm.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    #if os(Windows)
    static let binaryName = "ffmpeg.exe"
    static let pathSeparator: Character = ";"
    #else
    static let binaryName = "ffmpeg"
    static let pathSeparator: Character = ":"
    #endif

    static func process(_ arguments: [String]) throws -> Process {
        guard let executable else { throw AudioCaptureError("ffmpeg is missing: reinstall Kaiku") }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["-hide_banner", "-nostdin", "-loglevel", "error"] + arguments
        return process
    }

    /// Runs ffmpeg to the end; throws with its last error line when it fails.
    static func run(_ arguments: [String]) throws {
        let process = try process(arguments)
        let errors = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let output = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw failure(output) }
    }

    static func failure(_ stderr: Data) -> AudioCaptureError {
        let line = String(decoding: stderr, as: UTF8.self)
            .split(whereSeparator: \.isNewline).last.map(String.init) ?? "unknown error"
        return AudioCaptureError("ffmpeg: \(line)")
    }

    /// Sample rate, channel count and duration of the first audio stream, from ffmpeg's banner.
    public struct Info: Sendable {
        public var sampleRate: Double
        public var channels: Int
        public var duration: Double?
    }

    public static func info(_ url: URL) throws -> Info? {
        guard let executable else { throw AudioCaptureError("ffmpeg is missing: reinstall Kaiku") }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["-hide_banner", "-nostdin", "-i", url.path]
        let errors = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return parseInfo(text)
    }

    /// Reads "Duration: 00:01:02.50" and the first "Audio: aac, 48000 Hz, stereo" line.
    static func parseInfo(_ text: String) -> Info? {
        var duration: Double?
        if let range = text.range(of: "Duration: ") {
            let value = text[range.upperBound...].prefix { $0 != "," }
            let parts = value.split(separator: ":").compactMap { Double($0) }
            if parts.count == 3 { duration = parts[0] * 3600 + parts[1] * 60 + parts[2] }
        }
        guard let line = text.split(whereSeparator: \.isNewline).first(where: { $0.contains("Audio:") }) else { return nil }
        let fields = line.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let rateField = fields.first(where: { $0.hasSuffix(" Hz") }),
              let rate = Double(rateField.dropLast(3)) else { return nil }
        return Info(sampleRate: rate, channels: channelCount(fields), duration: duration)
    }

    /// Channels of a layout field such as "mono", "stereo", "5.1(side)" or "4 channels"; 2 when unclear.
    static func channelCount(_ fields: [String]) -> Int {
        for field in fields {
            if field.hasPrefix("mono") { return 1 }
            if field.hasPrefix("stereo") { return 2 }
            if field.hasSuffix(" channels"), let n = Int(field.dropLast(9)) { return n }
            let parts = field.prefix { $0 != "(" }.split(separator: ".")
            if parts.count == 2, let main = Int(parts[0]), let lfe = Int(parts[1]) { return main + lfe }
        }
        return 2
    }
}

/// Decodes any audio or video file to interleaved Float32 at a given rate and channel count.
public final class PCMStream {
    public let sampleRate: Double
    public let channels: Int
    private let process: Process
    private let output: FileHandle
    private let errors: Pipe
    private var ended = false

    public init(url: URL, sampleRate: Double, channels: Int) throws {
        self.sampleRate = sampleRate
        self.channels = channels
        process = try FFmpeg.process(["-i", url.path, "-vn", "-f", "f32le", "-acodec", "pcm_f32le",
                                      "-ar", String(Int(sampleRate)), "-ac", String(channels), "pipe:1"])
        let pipe = Pipe()
        errors = Pipe()
        process.standardOutput = pipe
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        output = pipe.fileHandleForReading
        try process.run()
    }

    deinit {
        if process.isRunning { process.terminate() }
    }

    /// Up to `frames` frames, interleaved; nil at the end. Throws when ffmpeg failed.
    public func read(frames: Int = 16_384) throws -> [Float]? {
        guard !ended else { return nil }
        let data = output.readData(ofLength: frames * channels * MemoryLayout<Float>.size)
        if data.isEmpty {
            ended = true
            let stderr = errors.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            if process.terminationStatus != 0 { throw FFmpeg.failure(stderr) }
            return nil
        }
        let count = data.count / MemoryLayout<Float>.size
        return data.withUnsafeBytes { raw in Array(raw.bindMemory(to: Float.self).prefix(count)) }
    }
}

/// Encodes interleaved Float32 samples written to it, through ffmpeg.
public final class PCMEncoder {
    public enum Codec {
        /// AAC in .m4a, at `bitRate` or ffmpeg's default for the layout.
        case aac(bitRate: Int?)
        /// 16-bit PCM WAV.
        case wav16
    }

    private let process: Process
    private let input: FileHandle
    private let errors: Pipe

    public init(output: URL, sampleRate: Double, channels: Int, codec: Codec) throws {
        var arguments = ["-y", "-f", "f32le", "-ar", String(Int(sampleRate)), "-ac", String(channels), "-i", "pipe:0"]
        switch codec {
        case .aac(let bitRate):
            arguments += ["-c:a", "aac"] + (bitRate.map { ["-b:a", String($0)] } ?? []) + ["-f", "ipod"]
        case .wav16:
            arguments += ["-c:a", "pcm_s16le", "-f", "wav"]
        }
        process = try FFmpeg.process(arguments + [output.path])
        let pipe = Pipe()
        errors = Pipe()
        process.standardInput = pipe
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        input = pipe.fileHandleForWriting
        try process.run()
    }

    deinit {
        if process.isRunning { process.terminate() }
    }

    public func write(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        samples.withUnsafeBufferPointer { input.write(Data(buffer: $0)) }
    }

    /// Closes the input and waits for the file to be written.
    public func finish() throws {
        try input.close()
        let stderr = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus != 0 { throw FFmpeg.failure(stderr) }
    }
}

/// Offline audio file work done with ffmpeg.
public enum AudioFiles {
    /// Converts a (possibly unfinished) PCM file to AAC .m4a, keeping at most `maxSeconds`.
    /// Returns the duration in seconds. The source is left in place; the caller removes it
    /// once the result is verified.
    @discardableResult
    public static func convertToM4A(_ source: URL, output: URL, maxSeconds: Double? = nil) throws -> Double {
        guard let info = try FFmpeg.info(source), let length = info.duration, length > 0 else {
            throw AudioCaptureError("\(source.lastPathComponent) has no audio")
        }
        let expected = maxSeconds.map { min(length, $0) } ?? length
        let partial = output.deletingPathExtension().appendingPathExtension("partial.m4a")
        try? FileManager.default.removeItem(at: partial)
        var arguments = ["-y", "-i", source.path, "-vn"]
        if let maxSeconds { arguments += ["-t", String(maxSeconds)] }
        try FFmpeg.run(arguments + ["-ac", String(min(info.channels, 2)), "-c:a", "aac", "-f", "ipod", partial.path])
        if FileManager.default.fileExists(atPath: output.path) {
            _ = try FileManager.default.replaceItemAt(output, withItemAt: partial)
        } else {
            try FileManager.default.moveItem(at: partial, to: output)
        }
        let got = duration(output) ?? 0
        guard got >= expected - 1 else {
            throw AudioCaptureError("Converted \(output.lastPathComponent) is shorter than the recording (\(Int(got)) s of \(Int(expected)) s)")
        }
        return expected
    }

    public static func duration(_ url: URL) -> Double? {
        (try? FFmpeg.info(url))?.duration
    }

    /// Peak level per window of `window` seconds, and the total duration.
    public static func peaks(_ url: URL, window: Double) throws -> (peaks: [Float], duration: Double) {
        guard let info = try FFmpeg.info(url) else { throw AudioCaptureError("Unsupported format for silence detection") }
        let stream = try PCMStream(url: url, sampleRate: info.sampleRate, channels: info.channels)
        let windowFrames = max(1, Int(info.sampleRate * window))
        var peaks: [Float] = []
        var current: Float = 0
        var inWindow = 0
        var frames = 0
        while let samples = try stream.read(frames: windowFrames * 40) {
            try Task.checkCancellation()
            for frame in 0..<(samples.count / info.channels) {
                for c in 0..<info.channels { current = max(current, abs(samples[frame * info.channels + c])) }
                inWindow += 1
                frames += 1
                if inWindow == windowFrames {
                    peaks.append(current)
                    current = 0
                    inWindow = 0
                }
            }
        }
        if inWindow > 0 { peaks.append(current) }
        return (peaks, Double(frames) / info.sampleRate)
    }

    /// Writes only the `keep` ranges of `source`, back to back, as AAC.
    public static func writeRanges(_ source: URL, keep: [TimeRange], output: URL) throws {
        guard let info = try FFmpeg.info(source) else { throw AudioCaptureError("\(source.lastPathComponent) has no audio") }
        let channels = min(info.channels, 2)
        let stream = try PCMStream(url: source, sampleRate: info.sampleRate, channels: channels)
        let encoder = try PCMEncoder(output: output, sampleRate: info.sampleRate, channels: channels, codec: .aac(bitRate: nil))
        let ranges = keep.map { (Int($0.start * info.sampleRate), Int($0.end * info.sampleRate)) }.filter { $0.1 > $0.0 }
        var position = 0
        while let samples = try stream.read() {
            try Task.checkCancellation()
            let count = samples.count / channels
            var kept: [Float] = []
            for (start, end) in ranges where end > position && start < position + count {
                let from = max(start, position) - position, to = min(end, position + count) - position
                kept += samples[(from * channels)..<(to * channels)]
            }
            encoder.write(kept)
            position += count
        }
        try encoder.finish()
    }
}

/// Audio of any file ffmpeg can read, saved as AAC .m4a.
public enum MediaAudio {
    public static func extract(from source: URL, to output: URL) async throws {
        try await Task.detached {
            guard let info = try FFmpeg.info(source) else {
                throw ImportError(message: "The file has no audio track Kaiku can read.")
            }
            do {
                try FFmpeg.run(["-y", "-i", source.path, "-vn", "-ac", String(min(info.channels, 2)),
                                "-c:a", "aac", "-b:a", "128000", "-f", "ipod", output.path])
            } catch {
                try? FileManager.default.removeItem(at: output)
                throw ImportError(message: "The audio can't be converted.")
            }
        }.value
    }
}

/// Offline conversions for the transcription providers, done with ffmpeg.
public enum AudioTools {
    /// Sample rate used for everything sent to speech-to-text.
    public static let speechRate: Double = 16_000

    /// 16 kHz mono 16-bit WAV, as required by whisper.cpp.
    public static func toWhisperWav(_ input: URL, output: URL) async throws {
        try await detached {
            try FFmpeg.run(["-y", "-i", input.path, "-vn", "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", "-f", "wav", output.path])
        }
    }

    /// Mono 16 kHz low-bitrate AAC (.m4a), small enough for upload APIs.
    public static func compress(_ input: URL, output: URL) async throws {
        try await detached { try speechFile(from: input, to: output) }
    }

    /// Splits into compressed mono 16 kHz AAC chunks of `seconds` length.
    /// Returns chunk URLs with their start offsets and durations.
    public static func chunks(_ input: URL, seconds: Int, dir: URL) async throws -> [(url: URL, offset: Double, duration: Double)] {
        try await detached {
            guard let total = AudioFiles.duration(input), total > 0 else { throw AudioCaptureError("\(input.lastPathComponent) has no audio") }
            var result: [(url: URL, offset: Double, duration: Double)] = []
            var offset = 0.0
            while offset < total {
                try Task.checkCancellation()
                var length = min(Double(seconds), total - offset)
                // A last part under a second stays with the one before: providers reject very short audio.
                if total - (offset + length) < 1 { length = total - offset }
                let url = dir.appendingPathComponent(String(format: "chunk_%03d.m4a", result.count))
                try speechFile(from: input, to: url, start: offset, length: length)
                result.append((url, offset, length))
                offset += length
            }
            return result
        }
    }

    /// Mixes mic and system tracks into one AAC file for listening. The result is as
    /// long as the longer track. Each track is first brought to the same loudness (measured
    /// on its voiced parts), and the mix is scaled down if it would peak above the ceiling.
    /// Three streaming passes over the files: loudness, mix peak, write.
    public static func mix(mic: URL, system: URL, output: URL) async throws {
        try await detached {
            guard let a = try FFmpeg.info(mic), let b = try FFmpeg.info(system) else {
                throw AudioCaptureError("Cannot read the tracks to mix")
            }
            let rate = max(a.sampleRate, b.sampleRate)
            let channels = min(max(a.channels, b.channels), 2)
            let partial = output.deletingPathExtension().appendingPathExtension("partial.m4a")
            try? FileManager.default.removeItem(at: partial)
            do {
                // Pass 1: loudness of each track.
                var micMeter = LoudnessMeter(sampleRate: rate), systemMeter = LoudnessMeter(sampleRate: rate)
                try forEachBlock(mic: mic, system: system, rate: rate, channels: channels) { m, s in
                    if let m { measure(m, channels: channels, into: &micMeter) }
                    if let s { measure(s, channels: channels, into: &systemMeter) }
                }
                let micGain = LoudnessMatch.gain(forLoudness: micMeter.loudness)
                let systemGain = LoudnessMatch.gain(forLoudness: systemMeter.loudness)

                // Pass 2: peak of the gained mix.
                var peak: Float = 0
                try forEachBlock(mic: mic, system: system, rate: rate, channels: channels) { m, s in
                    for v in sum(m, s, gainA: micGain, gainB: systemGain) { peak = max(peak, abs(v)) }
                }
                let scale = LoudnessMatch.limiterScale(peak: peak)

                // Pass 3: write.
                let encoder = try PCMEncoder(output: partial, sampleRate: rate, channels: channels, codec: .aac(bitRate: 128_000))
                try forEachBlock(mic: mic, system: system, rate: rate, channels: channels) { m, s in
                    encoder.write(sum(m, s, gainA: micGain * scale, gainB: systemGain * scale))
                }
                try encoder.finish()
            } catch {
                try? FileManager.default.removeItem(at: partial)
                throw error
            }
            if FileManager.default.fileExists(atPath: output.path) {
                _ = try FileManager.default.replaceItemAt(output, withItemAt: partial)
            } else {
                try FileManager.default.moveItem(at: partial, to: output)
            }
        }
    }

    /// Writes a sine tone (or silence with `amplitude` 0) as AAC .m4a.
    public static func writeTone(_ output: URL, seconds: Double, frequency: Double = 440, amplitude: Float = 0.3,
                                 sampleRate: Double = 48_000, channels: Int = 1) throws {
        let encoder = try PCMEncoder(output: output, sampleRate: sampleRate, channels: channels, codec: .aac(bitRate: nil))
        let total = Int(seconds * sampleRate)
        let block = 32_768
        var position = 0
        while position < total {
            let n = min(block, total - position)
            var samples = [Float](repeating: 0, count: n * channels)
            for i in 0..<n {
                let v = amplitude * Float(sin(2 * Double.pi * frequency * Double(position + i) / sampleRate))
                for c in 0..<channels { samples[i * channels + c] = v }
            }
            encoder.write(samples)
            position += n
        }
        try encoder.finish()
    }

    public static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kaiku-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Helpers

    /// Runs `work` off the caller's actor; cancelling the caller cancels it too.
    private static func detached<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        let task = Task.detached(priority: .userInitiated) { try work() }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    /// Mono 16 kHz AAC at 32 kbps, optionally only `length` seconds from `start`.
    private static func speechFile(from input: URL, to output: URL, start: Double? = nil, length: Double? = nil) throws {
        var arguments = ["-y"]
        if let start { arguments += ["-ss", String(start)] }
        if let length { arguments += ["-t", String(length)] }
        try FFmpeg.run(arguments + ["-i", input.path, "-vn", "-ar", "16000", "-ac", "1",
                                    "-c:a", "aac", "-b:a", "32000", "-f", "ipod", output.path])
    }

    /// Reads both tracks in lockstep, calling `body` per block (nil for a track that has ended).
    private static func forEachBlock(mic: URL, system: URL, rate: Double, channels: Int,
                                     _ body: ([Float]?, [Float]?) throws -> Void) throws {
        let micStream = try PCMStream(url: mic, sampleRate: rate, channels: channels)
        let systemStream = try PCMStream(url: system, sampleRate: rate, channels: channels)
        var micDone = false, systemDone = false
        while !(micDone && systemDone) {
            try Task.checkCancellation()
            let m = micDone ? nil : try micStream.read()
            let s = systemDone ? nil : try systemStream.read()
            if m == nil { micDone = true }
            if s == nil { systemDone = true }
            if m == nil && s == nil { break }
            try body(m, s)
        }
    }

    private static func measure(_ samples: [Float], channels: Int, into meter: inout LoudnessMeter) {
        let frames = samples.count / channels
        var planes = [[Float]](repeating: [Float](repeating: 0, count: frames), count: channels)
        for i in 0..<frames { for c in 0..<channels { planes[c][i] = samples[i * channels + c] } }
        withPointers(planes) { meter.add(channels: $0, count: frames) }
    }

    private static func withPointers(_ planes: [[Float]], _ body: ([UnsafePointer<Float>]) -> Void, collected: [UnsafePointer<Float>] = []) {
        guard let first = planes.first else { return body(collected) }
        first.withUnsafeBufferPointer { p in
            withPointers(Array(planes.dropFirst()), body, collected: collected + [p.baseAddress!])
        }
    }

    /// Sample-wise sum of two interleaved blocks, each scaled by its gain; as long as the longer one.
    static func sum(_ a: [Float]?, _ b: [Float]?, gainA: Float, gainB: Float) -> [Float] {
        let a: [Float] = a ?? [], b: [Float] = b ?? []
        var out = [Float](repeating: 0, count: max(a.count, b.count))
        for i in 0..<a.count { out[i] += a[i] * gainA }
        for i in 0..<b.count { out[i] += b[i] * gainB }
        return out
    }
}
#endif
