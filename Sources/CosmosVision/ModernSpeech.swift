import AVFoundation
import CoreMedia
import Speech

@available(macOS 26.0, *)
final class ModernSpeech {
    private var analyzer: SpeechAnalyzer?
    private var transcriber: SpeechTranscriber?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private var format: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?
    private var framesFed: AVAudioFramePosition = 0
    private var cutoff = CMTime.zero
    private var finalized = ""
    private var volatile = ""
    private let lock = NSLock()
    var onText: ((String) -> Void)?

    var text: String {
        lock.lock(); defer { lock.unlock() }
        return [finalized, volatile].filter { !$0.isEmpty }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func locale() async -> Locale? {
        for candidate in SpokenLanguage.current.speechLocales {
            if let supported = await SpeechTranscriber.supportedLocale(equivalentTo: candidate) { return supported }
        }
        return nil
    }

    static func makeTranscriber(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
    }

    static func ensureAssets(_ transcriber: SpeechTranscriber) async throws {
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
    }

    static func context(_ words: [String]) -> AnalysisContext {
        let context = AnalysisContext()
        if !words.isEmpty { context.contextualStrings[.general] = words }
        return context
    }

    func start(words: [String]) async throws {
        guard let locale = await ModernSpeech.locale() else { throw SpeechError.unsupported }
        let transcriber = ModernSpeech.makeTranscriber(locale)
        try await ModernSpeech.ensureAssets(transcriber)
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
        let analyzer = SpeechAnalyzer(inputSequence: stream, modules: [transcriber], analysisContext: ModernSpeech.context(words))
        self.transcriber = transcriber
        self.analyzer = analyzer
        self.continuation = continuation
        self.format = format
        framesFed = 0
        cutoff = .zero
        clear()
        resultsTask = Task { [weak self] in
            do {
                for try await result in transcriber.results { self?.handle(result) }
            } catch {}
        }
    }

    private func clear() {
        lock.lock(); finalized = ""; volatile = ""; lock.unlock()
    }

    func setWords(_ words: [String]) {
        guard let analyzer else { return }
        Task { try? await analyzer.setContext(ModernSpeech.context(words)) }
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        guard let continuation, let format else { return }
        guard let converted = convert(buffer, to: format) else { return }
        continuation.yield(AnalyzerInput(buffer: converted))
        lock.lock(); framesFed += AVAudioFramePosition(converted.frameLength); lock.unlock()
    }

    func finish(_ done: @escaping (String, Double) -> Void) {
        let started = now()
        lock.lock()
        let until = CMTime(value: framesFed, timescale: CMTimeScale(format?.sampleRate ?? 16000))
        lock.unlock()
        var delivered = false
        let deliver = { [weak self] in
            guard let self, !delivered else { return }
            delivered = true
            let text = self.text
            self.lock.lock()
            self.cutoff = until
            self.finalized = ""
            self.volatile = ""
            self.lock.unlock()
            done(text, now() - started)
        }
        let analyzer = self.analyzer
        Task {
            try? await analyzer?.finalize(through: until)
            try? await Task.sleep(nanoseconds: 40_000_000)
            await MainActor.run { deliver() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { deliver() }
    }

    func stop() {
        continuation?.finish()
        continuation = nil
        resultsTask?.cancel()
        resultsTask = nil
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        analyzer = nil
        transcriber = nil
        converter = nil
        sourceFormat = nil
    }

    private func handle(_ result: SpeechTranscriber.Result) {
        let piece = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        lock.lock()
        let current = CMTimeCompare(CMTimeRangeGetEnd(result.range), cutoff) > 0
        if current {
            if result.isFinal {
                if !piece.isEmpty { finalized = finalized.isEmpty ? piece : finalized + " " + piece }
                volatile = ""
            } else {
                volatile = piece
            }
        }
        lock.unlock()
        guard current else { return }
        let snapshot = text
        DispatchQueue.main.async { [weak self] in self?.onText?(snapshot) }
    }

    private func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        if buffer.format == format { return buffer }
        if converter == nil || sourceFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: format)
            sourceFormat = buffer.format
        }
        guard let converter else { return nil }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if consumed { status.pointee = .noDataNow; return nil }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil && output.frameLength > 0 ? output : nil
    }

    static func transcribe(file url: URL, words: [String]) async throws -> String {
        guard let locale = await locale() else { throw SpeechError.unsupported }
        let transcriber = makeTranscriber(locale)
        try await ensureAssets(transcriber)
        let audio = try AVAudioFile(forReading: url)
        let collector = Task { () -> String in
            var parts: [String] = []
            for try await result in transcriber.results where result.isFinal {
                parts.append(String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return parts.filter { !$0.isEmpty }.joined(separator: " ")
        }
        let analyzer = try await SpeechAnalyzer(inputAudioFile: audio, modules: [transcriber], analysisContext: context(words), finishAfterFile: true)
        _ = analyzer
        return try await collector.value
    }

    enum SpeechError: LocalizedError {
        case unsupported
        var errorDescription: String? { localized("O motor novo de fala não tem este idioma neste Mac.", "The new speech engine does not support this language on this Mac.", "El motor de voz nuevo no tiene este idioma en este Mac.") }
    }
}
