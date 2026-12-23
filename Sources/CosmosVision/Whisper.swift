import AVFoundation
import Foundation

final class Whisper {
    static let shared = Whisper()
    static let port = 8178
    static let sampleRate = 16000.0
    static let maxSeconds = 15.0
    static let binary = "/opt/homebrew/bin/whisper-server"
    static var model: String {
        Brain.project.appendingPathComponent("models/ggml-large-v3-turbo-q5_0.bin").path
    }
    static let hallucinations: Set<String> = ["obrigado", "obrigada", "legendas pela comunidade amara org", "tchau", "e ai", "valeu", "thank you", "you", "gracias", "thanks for watching", "subtitulos realizados por la comunidad de amara org"]

    private var process: Process?
    private var samples: [Float] = []
    private var speechStart: Int?
    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Whisper.sampleRate, channels: 1, interleaved: false)!
    private let lock = NSLock()

    var available: Bool {
        FileManager.default.isExecutableFile(atPath: Whisper.binary) && FileManager.default.fileExists(atPath: Whisper.model)
    }

    var running: Bool { process?.isRunning == true }

    func ensureServer() {
        guard Settings.whisper, available, !running else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Whisper.binary)
        process.arguments = ["-m", Whisper.model, "-l", Settings.language, "--port", String(Whisper.port), "-t", "4",
                             "-bs", "1", "-bo", "1", "-fa", "-nf", "-ac", "768", "-mc", "0"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            self.process = process
            warm(attempt: 0)
        } catch {
            self.process = nil
        }
    }

    private func warm(attempt: Int) {
        guard attempt < 20, running else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            let noise = (0..<Int(Whisper.sampleRate)).map { _ in Float.random(in: -0.001...0.001) }
            var body = Data()
            let boundary = "cvwarm"
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"w.wav\"\r\nContent-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
            body.append(Whisper.wav(noise))
            body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(Whisper.port)/inference")!, timeoutInterval: 30)
            request.httpMethod = "POST"
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
            URLSession.shared.dataTask(with: request) { [weak self] data, _, _ in
                if data == nil { self?.warm(attempt: attempt + 1) }
            }.resume()
        }
    }

    func stopServer() {
        process?.terminate()
        process = nil
    }

    func record(_ buffer: AVAudioPCMBuffer) {
        guard Settings.whisper, let converted = convert(buffer), let data = converted.floatChannelData?[0] else { return }
        let count = Int(converted.frameLength)
        VoiceDetector.shared.feed(Array(UnsafeBufferPointer(start: data, count: count)))
        lock.lock()
        samples.append(contentsOf: UnsafeBufferPointer(start: data, count: count))
        let limit = Int(Whisper.sampleRate * 40)
        if samples.count > limit {
            let drop = samples.count - limit
            samples.removeFirst(drop)
            if let start = speechStart { speechStart = max(0, start - drop) }
        }
        lock.unlock()
    }

    var hearingSpeech: Bool {
        lock.lock(); defer { lock.unlock() }
        return speechStart != nil
    }

    func speechBegan(lookback: Double) {
        lock.lock()
        let earliest = max(0, samples.count - Int(Whisper.sampleRate * lookback))
        speechStart = max(speechStart ?? 0, earliest)
        lock.unlock()
    }

    func forgetSpeech() {
        lock.lock()
        speechStart = nil
        lock.unlock()
    }

    func peekUtterance(maxSeconds: Double = Whisper.maxSeconds) -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        guard let start = speechStart, start < samples.count else { return [] }
        var clip = Array(samples[start...])
        if clip.count > Int(Whisper.sampleRate * maxSeconds) { return [] }
        clip.append(contentsOf: [Float](repeating: 0, count: Int(Whisper.sampleRate * 0.3)))
        return clip
    }

    func takeUtterance() -> [Float] {
        lock.lock()
        defer { samples.removeAll(keepingCapacity: true); speechStart = nil; lock.unlock() }
        guard let start = speechStart, start < samples.count else { return [] }
        var clip = Array(samples[start...])
        clip.append(contentsOf: [Float](repeating: 0, count: Int(Whisper.sampleRate * 0.3)))
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Cosmos Vision")
        try? Whisper.wav(clip).write(to: folder.appendingPathComponent("last-utterance.wav"))
        return clip
    }

    func transcribe(_ clip: [Float], timeout: TimeInterval = 3, done: @escaping (String?, Double) -> Void) {
        let started = now()
        guard running, clip.count <= Int(Whisper.sampleRate * Whisper.maxSeconds), clip.count > Int(Whisper.sampleRate * 0.3) else { done(nil, 0); return }
        let boundary = "cv\(UUID().uuidString)"
        var body = Data()
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"u.wav\"\r\nContent-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(Whisper.wav(clip))
        body.append("\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"response_format\"\r\n\r\njson\r\n".data(using: .utf8)!)
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"temperature\"\r\n\r\n0\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(Whisper.port)/inference")!, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        URLSession.shared.dataTask(with: request) { data, _, _ in
            let raw = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["text"] as? String
            let text = raw.map(Whisper.clean)
            DispatchQueue.main.async { done(text?.isEmpty == false ? text : nil, now() - started) }
        }.resume()
    }

    static func clean(_ raw: String) -> String {
        var lines: [String] = []
        for line in raw.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) where !line.isEmpty {
            if lines.last != line { lines.append(line) }
        }
        let text = lines.joined(separator: " ").replacingOccurrences(of: #"\[[^\]]*\]|\([^)]*\)"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        return hallucinations.contains(Voice.normalize(text).lowercased()) ? "" : text
    }

    static func wav(_ samples: [Float]) -> Data {
        var pcm = Data(capacity: samples.count * 2)
        for sample in samples {
            var value = Int16(max(-1, min(1, sample)) * 32767).littleEndian
            withUnsafeBytes(of: &value) { pcm.append(contentsOf: $0) }
        }
        var header = Data()
        func append<T>(_ value: T) { var copy = value; withUnsafeBytes(of: &copy) { header.append(contentsOf: $0) } }
        header.append("RIFF".data(using: .ascii)!)
        append(UInt32(36 + pcm.count).littleEndian)
        header.append("WAVEfmt ".data(using: .ascii)!)
        append(UInt32(16).littleEndian)
        append(UInt16(1).littleEndian)
        append(UInt16(1).littleEndian)
        append(UInt32(16000).littleEndian)
        append(UInt32(32000).littleEndian)
        append(UInt16(2).littleEndian)
        append(UInt16(16).littleEndian)
        header.append("data".data(using: .ascii)!)
        append(UInt32(pcm.count).littleEndian)
        return header + pcm
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if converter == nil || sourceFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: target)
            sourceFormat = buffer.format
        }
        guard let converter else { return nil }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * Whisper.sampleRate / buffer.format.sampleRate) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var error: NSError?
        var consumed = false
        converter.convert(to: output, error: &error) { _, status in
            if consumed { status.pointee = .noDataNow; return nil }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil ? output : nil
    }
}
