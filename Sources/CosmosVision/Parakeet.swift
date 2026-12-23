import FluidAudio
import Foundation

final class Parakeet {
    static let shared = Parakeet()

    private var manager: AsrManager?
    private var loading = false
    private(set) var failure = ""

    var ready: Bool { manager != nil }

    func load(onFailure: @escaping () -> Void) {
        guard manager == nil, !loading else { return }
        loading = true
        Task {
            do {
                let models = try await AsrModels.downloadAndLoad(version: .ultra)
                let manager = AsrManager(config: .default, models: models)
                _ = try await Parakeet.text(of: [Float](repeating: 0, count: 16000), with: manager)
                await MainActor.run {
                    self.manager = manager
                    self.loading = false
                    self.failure = ""
                }
            } catch {
                await MainActor.run {
                    self.loading = false
                    self.failure = error.localizedDescription
                    onFailure()
                }
            }
        }
    }

    func transcribe(_ clip: [Float], done: @escaping (String?, Double) -> Void) {
        let started = now()
        guard let manager, clip.count > Int(Whisper.sampleRate * 0.3) else { done(nil, 0); return }
        Task {
            let text = try? await Parakeet.text(of: clip, with: manager)
            await MainActor.run { done(text?.isEmpty == false ? text : nil, now() - started) }
        }
    }

    private static func text(of clip: [Float], with manager: AsrManager) async throws -> String {
        var state = TdtDecoderState.make()
        let missing = max(0, Int(Whisper.sampleRate) - clip.count)
        let padded = clip + [Float](repeating: 0, count: missing)
        return try await manager.transcribe(padded, decoderState: &state, language: .portuguese).text
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct LiveCaption {
    private var previous: [String] = []
    private(set) var shown = ""
    private(set) var lastChange = 0.0

    mutating func add(_ text: String) -> String {
        let words = text.split(separator: " ").map(String.init)
        let agreed = zip(words, previous).prefix { Voice.normalize($0) == Voice.normalize($1) }.count
        if Voice.normalize(previous.joined(separator: " ")) != Voice.normalize(text) { lastChange = now() }
        previous = words
        let stable = words.prefix(agreed).joined(separator: " ")
        if !Voice.normalize(shown).hasPrefix(Voice.normalize(stable)) { shown = stable }
        return shown
    }
}
