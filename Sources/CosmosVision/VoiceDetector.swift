import FluidAudio
import Foundation

final class VoiceDetector {
    static let shared = VoiceDetector()
    static let threshold: Float = 0.5

    private var manager: VadManager?
    private var state = VadStreamState.initial()
    private var pending: [Float] = []
    private var busy = false
    private var round = 0
    private(set) var probability: Float = 0
    private(set) var lastVoice = 0.0

    var ready: Bool { manager != nil }

    func load() async {
        guard manager == nil, let loaded = try? await VadManager() else { return }
        await MainActor.run { self.manager = loaded }
    }

    func reset() {
        round += 1
        state = .initial()
        pending = []
        busy = false
        probability = 0
        lastVoice = 0
    }

    func feed(_ samples: [Float]) {
        DispatchQueue.main.async {
            guard self.ready else { return }
            self.pending.append(contentsOf: samples)
            self.listenToNextChunk()
        }
    }

    private func listenToNextChunk() {
        guard let manager, !busy, pending.count >= VadManager.chunkSize else { return }
        busy = true
        let chunk = Array(pending.prefix(VadManager.chunkSize))
        pending.removeFirst(VadManager.chunkSize)
        let before = state
        let current = round
        Task {
            let result = try? await manager.processStreamingChunk(chunk, state: before)
            await MainActor.run {
                guard current == self.round else { return }
                self.busy = false
                if let result {
                    self.state = result.state
                    self.probability = result.probability
                    if result.probability >= VoiceDetector.threshold { self.lastVoice = now() }
                }
                self.listenToNextChunk()
            }
        }
    }
}
