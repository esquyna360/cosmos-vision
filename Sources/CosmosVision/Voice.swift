import AVFoundation
import AppKit
import Speech
import CoreAudio
import AudioToolbox

final class Voice {
    static let shared = Voice()

    private lazy var recognizer = Voice.makeRecognizer()
    private var engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var partial = ""
    private var lastChange = 0.0
    private var silenceTimer: Timer?
    private var generation = 0
    private let lock = NSLock()
    private var queue: [JSON] = []
    private let available = DispatchSemaphore(value: 0)
    private(set) var listening = false
    private(set) var engineRunning = "nenhum"
    private var modern: AnyObject?
    private var words: [String] = []
    private var lastNormalized = ""
    private(set) var level: Float = 0
    private(set) var peak: Float = 0
    var onChange: (() -> Void)?

    static let silence = 0.85
    static let captionSettleMs = 550.0
    static let voiceTailMs = 350.0
    static let stopWords: Set<String> = ["para", "pare", "parar", "cancela", "cancelar", "chega"]
    static let shortStopWords: Set<String> = ["stop", "cancel", "basta", "detente", "detén", "deten"]
    static let afterShortStop: Set<String> = ["it", "that", "this", "now", "please", "everything", "all", "eso", "esto", "todo", "ya", "ahora", "por"]
    static let pointingWords: Set<String> = ["click", "press", "tap", "clica", "clicar", "clique", "aperta", "aperte", "haz", "clic", "pulsa", "presiona"]

    private static func makeRecognizer() -> SFSpeechRecognizer? {
        SpokenLanguage.current.speechLocales.lazy.compactMap(SFSpeechRecognizer.init(locale:)).first
    }

    func languageChanged() {
        recognizer = Voice.makeRecognizer()
        restartIfListening()
        onChange?()
    }

    static let handOnly = "o microfone só liga pela mão do usuário: ⌃⌥Espaço, clique no ícone ou menu do app"
    private var wanted = false
    private var restarting = false

    func toggle() { wanted ? stop() : start() }

    func iconClicked() {
        if !wanted, Settings.voiceMode == "segurar" {
            Overlay.shared.say(localized("Segure ⌃⌥Espaço para falar.", "Hold ⌃⌥Space to talk.", "Mantén ⌃⌥Espacio para hablar."), status: localized("voz desligada", "voice off", "voz apagada"))
            return
        }
        toggle()
    }

    var hasPendingSpeech: Bool {
        lock.lock(); defer { lock.unlock() }
        return !queue.isEmpty || hearing || finishing
    }

    func dropEverything() {
        lock.lock()
        queue = [["text": "Esc Esc", "interrupt": true, "at": Date().timeIntervalSince1970]]
        lock.unlock()
        available.signal()
        if listening, !finishing, hearing { finish(discarding: true) }
    }

    private var hearing: Bool { !partial.isEmpty || !caption.shown.isEmpty }

    private var holding = false

    func holdBegan() {
        guard !holding else { return }
        holding = true
        if listening { return }
        start()
    }

    func holdEnded() {
        guard holding else { return }
        holding = false
        guard listening else { return stop() }
        finish()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self, !self.holding, Settings.voiceMode == "segurar" else { return }
            self.stop()
        }
    }

    static let wakeWords = ["cosmos", "cosmo", "cosmus", "kosmos", "cosmo's"]

    static func stripWakeWord(_ text: String) -> String? {
        let parts = text.split(separator: " ", maxSplits: 1).map(String.init)
        guard let first = parts.first else { return nil }
        let word = first.lowercased().folding(options: .diacriticInsensitive, locale: nil).trimmingCharacters(in: .punctuationCharacters)
        guard wakeWords.contains(word) else { return nil }
        return parts.count > 1 ? parts[1].trimmingCharacters(in: CharacterSet.whitespaces.union(.punctuationCharacters)) : ""
    }

    func start() {
        guard !listening, !wanted else { return }
        wanted = true
        chooseEngine { [weak self] in
            guard let self, self.wanted else { return }
            self.requestPermissions { granted in
                guard self.wanted else { return }
                guard granted else {
                    self.wanted = false
                    Overlay.shared.say(localized("Preciso de acesso ao microfone.", "I need access to the microphone.", "Necesito acceso al micrófono."), status: localized("voz", "voice", "voz"))
                    return
                }
                Task { @MainActor in await self.open() }
            }
        }
    }

    private func chooseEngine(_ done: @escaping () -> Void) {
        guard Settings.whisper, !Parakeet.shared.ready else { return done() }
        Overlay.shared.say(localized("Preparando a voz. Na primeira vez, baixa ~600 MB.", "Preparing the voice. The first time it downloads ~600 MB.", "Preparando la voz. La primera vez descarga ~600 MB."), status: localized("voz", "voice", "voz"))
        Parakeet.shared.load { ready in
            if !ready { Whisper.shared.ensureServer() }
            done()
        }
    }

    @MainActor private func open() async {
        let modern = !captioning && Settings.speechEngine == "novo" ? await makeModern() : nil
        guard !listening else { return }
        self.modern = modern
        guard wanted else { return stopModern() }
        do {
            engineRunning = captioning ? "parakeet" : modern == nil ? "antigo" : "novo"
            try beginAudio()
            listening = true
            if !captioning && modern == nil { beginRecognition() }
            silenceTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.checkSilence() }
            Overlay.shared.say(localized("Pode falar. Estou ouvindo pelo \(Voice.inputName()).", "Go ahead. Listening on \(Voice.inputName()).", "Puedes hablar. Escucho por \(Voice.inputName())."), status: localized("ouvindo", "listening", "escuchando"))
            onChange?()
        } catch {
            wanted = false
            lastError = "\(error)"
            stopModern()
            Overlay.shared.say(localized("Não consegui abrir o microfone: \(error.localizedDescription)", "Could not open the microphone: \(error.localizedDescription)", "No pude abrir el micrófono: \(error.localizedDescription)"), status: localized("voz", "voice", "voz"))
        }
    }

    func stop() {
        wanted = false
        restarting = false
        guard listening else { return }
        listening = false
        forgetSpeech()
        silenceTimer?.invalidate()
        silenceTimer = nil
        task?.cancel()
        request?.endAudio()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        stopModern()
        engineRunning = "nenhum"
        partial = ""
        Overlay.shared.say(localized("Parei de ouvir.", "Stopped listening.", "Dejé de escuchar."), status: localized("voz desligada", "voice off", "voz apagada"))
        onChange?()
    }

    func restartIfListening() {
        guard listening else { return }
        stop()
        restarting = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            guard self.restarting else { return }
            self.restarting = false
            self.start()
        }
    }

    func setWords(_ list: [String]) {
        var seen = Set<String>()
        words = list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.count <= 48 && seen.insert($0.lowercased()).inserted }
            .prefix(150).map { $0 }
        if #available(macOS 26.0, *), let modern = modern as? ModernSpeech { modern.setWords(words) }
    }

    var vocabulary: [String] { words }

    private func makeModern() async -> AnyObject? {
        guard #available(macOS 26.0, *) else { return nil }
        let modern = ModernSpeech()
        modern.onText = { [weak self] text in self?.update(text) }
        do {
            try await modern.start(words: words)
            return modern
        } catch {
            Overlay.shared.say(localized("Motor novo indisponível (\(error.localizedDescription)). Usando o antigo.", "New engine unavailable (\(error.localizedDescription)). Using the old one.", "Motor nuevo no disponible (\(error.localizedDescription)). Uso el antiguo."), status: localized("voz", "voice", "voz"))
            return nil
        }
    }

    private func stopModern() {
        if #available(macOS 26.0, *), let modern = modern as? ModernSpeech { modern.stop() }
        modern = nil
    }

    private func update(_ text: String) {
        guard listening else { return }
        let normalized = Voice.normalize(text)
        if normalized != lastNormalized {
            lastNormalized = normalized
            lastChange = now()
        }
        partial = text
        if !normalized.isEmpty && !appleHeardSpeech {
            appleHeardSpeech = true
            Whisper.shared.speechBegan(lookback: 3)
        }
        show(text)
    }

    private var captioning: Bool { Settings.whisper && Parakeet.shared.ready }
    private var appleHeardSpeech = false
    private var noiseFloor: Float = 0.01
    private var loudTicks = 0
    private var lastLoud = 0.0
    private var caption = LiveCaption()
    private var captionRound = 0
    private var captionBusy = false
    private var captionAt = 0.0

    private func show(_ text: String) {
        replay?.captions.append((now(), text))
        Overlay.shared.hear(text)
    }

    private func forgetSpeech() {
        Whisper.shared.forgetSpeech()
        resetCaption()
    }

    private func resetCaption() {
        caption = LiveCaption()
        captionRound += 1
        appleHeardSpeech = false
        loudTicks = 0
    }

    private func trackVoice() {
        guard VoiceDetector.shared.ready else { return trackLoudness() }
        guard VoiceDetector.shared.lastVoice > lastLoud else { return }
        lastLoud = VoiceDetector.shared.lastVoice
        loudTicks = 2
    }

    private func trackLoudness() {
        noiseFloor = level < noiseFloor ? max(level, 0.0005) : noiseFloor * 1.01
        guard level > max(0.003, noiseFloor * 1.8) else { loudTicks = 0; return }
        loudTicks += 1
        lastLoud = now()
    }

    private func updateCaption() {
        guard captioning, !finishing else { return }
        trackVoice()
        if loudTicks >= 2 && !Whisper.shared.hearingSpeech { Whisper.shared.speechBegan(lookback: 1) }
        guard Whisper.shared.hearingSpeech else { return }
        let quiet = now() - lastLoud
        if caption.shown.isEmpty && quiet > 2000 { return forgetSpeech() }
        guard quiet < 700, !captionBusy, now() - captionAt >= 240 else { return }
        captionBusy = true
        captionAt = now()
        let round = captionRound
        Parakeet.shared.transcribe(Whisper.shared.peekUtterance(maxSeconds: 40)) { [weak self] text, _ in
            guard let self else { return }
            self.captionBusy = false
            guard round == self.captionRound, let text else { return }
            let before = self.caption.shown
            let after = self.caption.add(text)
            if after != before { self.show(after) }
        }
    }

    static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }

    static let dangling: Set<String> = ["o", "a", "os", "as", "do", "da", "dos", "das", "no", "na", "nos", "nas", "de", "em", "pro", "pra", "para", "com", "e", "que", "um", "uma", "ao", "pelo", "pela", "canal", "conversa", "aba", "pasta", "arquivo", "tipo", "mais", "menos",
                                       "the", "to", "of", "and", "with", "my", "for", "el", "la", "los", "las", "del", "al", "y", "en", "con", "por", "una", "mi"]

    static func silenceLimit(_ text: String) -> Double {
        let base = Double(Settings.silenceMs)
        guard Settings.adaptiveSilence else { return base }
        let words = normalize(text).split(separator: " ").map(String.init)
        if let last = words.last, dangling.contains(last) { return base * 1.5 }
        if words.count >= 2 { return max(450, base * 0.6) }
        return base
    }

    func next(timeout: Double) -> JSON? {
        if available.wait(timeout: .now() + timeout) == .timedOut { return nil }
        lock.lock(); defer { lock.unlock() }
        return queue.isEmpty ? nil : queue.removeFirst()
    }

    func inject(_ text: String) {
        lock.lock()
        queue.append(["text": text, "interrupt": false, "at": Date().timeIntervalSince1970])
        lock.unlock()
        available.signal()
        Overlay.shared.heard(text)
    }

    struct Input { let id: AudioDeviceID; let uid: String; let name: String }

    static var chosenUID: String? {
        get { UserDefaults.standard.string(forKey: "microphoneUID") }
        set { UserDefaults.standard.set(newValue, forKey: "microphoneUID") }
    }

    static func inputs() -> [Input] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamSize) == noErr, streamSize > 0 else { return nil }
            let name = stringProperty(id, kAudioObjectPropertyName) ?? "?"
            let uid = stringProperty(id, kAudioDevicePropertyDeviceUID) ?? ""
            guard !name.hasPrefix("CADefaultDeviceAggregate") else { return nil }
            return Input(id: id, uid: uid, name: name)
        }
    }

    static func defaultInputID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr else { return nil }
        return id
    }

    static func activeInput() -> Input? {
        let all = inputs()
        if let uid = chosenUID, let chosen = all.first(where: { $0.uid == uid }) { return chosen }
        let fallback = defaultInputID()
        return all.first(where: { $0.id == fallback }) ?? all.first
    }

    static func inputName() -> String {
        activeInput()?.name ?? "nenhum"
    }

    private static func stringProperty(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    func choose(uid: String?) {
        Voice.chosenUID = uid
        restartIfListening()
        onChange?()
    }

    func status() -> JSON {
        ["last_error": lastError, "buffers": buffersSeen, "max_gap_ms": Int(maxGap), "config_changes": configChanges, "sample_info": sampleInfo, "raw_peak": rawPeak, "tap_format": tapFormat, "engine_running": engine.isRunning, "input": Voice.inputName(), "inputs": Voice.inputs().map(\.name), "chosen": Voice.chosenUID ?? "padrão", "level": Double(level), "peak": Double(peak), "listening": listening, "voice_detector": VoiceDetector.shared.ready, "voice_probability": Double(VoiceDetector.shared.probability), "speech": SFSpeechRecognizer.authorizationStatus().rawValue,
         "microphone": AVCaptureDevice.authorizationStatus(for: .audio).rawValue,
         "on_device": recognizer?.supportsOnDeviceRecognition ?? false]
    }

    private func requestPermissions(_ done: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { mic in
            DispatchQueue.main.async {
                guard mic, !self.captioning else { return done(mic) }
                SFSpeechRecognizer.requestAuthorization { speech in
                    DispatchQueue.main.async { done(speech == .authorized) }
                }
            }
        }
    }

    private var buffersSeen = 0
    private var lastBufferAt = 0.0
    private var maxGap = 0.0
    private var configChanges = 0
    private var configObserver: NSObjectProtocol?
    private var sampleInfo = ""
    private var rawPeak = 0.0
    private var tapFormat = ""

    private var reopening = false
    private var lastError = ""

    private func reopenAudio() {
        guard listening, !reopening, !engine.isRunning else { return }
        reopening = true
        defer { reopening = false }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        do { try beginAudio() } catch {
            self.lastError = "\(error)"
            Overlay.shared.say(localized("Não consegui reabrir o microfone: \(error.localizedDescription)", "Could not reopen the microphone: \(error.localizedDescription)", "No pude reabrir el micrófono: \(error.localizedDescription)"), status: localized("voz", "voice", "voz"))
        }
    }

    private func ingest(_ buffer: AVAudioPCMBuffer) {
        Whisper.shared.record(buffer)
        if #available(macOS 26.0, *), let modern = modern as? ModernSpeech {
            modern.feed(buffer)
        } else {
            request?.append(buffer)
        }
        guard let data = buffer.floatChannelData?[0] else { return }
        var sum: Float = 0
        let count = Int(buffer.frameLength)
        for i in 0..<count { sum += data[i] * data[i] }
        let rms = count > 0 ? (sum / Float(count)).squareRoot() : 0
        level = rms
        peak = max(peak * 0.995, rms)
    }

    private func beginAudio() throws {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        engine = AVAudioEngine()
        let input = engine.inputNode
        if var device = Voice.activeInput()?.id, let unit = input.audioUnit {
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, UInt32(MemoryLayout<AudioDeviceID>.size))
        }
        let hardware = input.inputFormat(forBus: 0)
        let format = AVAudioFormat(standardFormatWithSampleRate: hardware.sampleRate, channels: 1) ?? input.outputFormat(forBus: 0)
        tapFormat = "\(Int(format.sampleRate)) Hz, \(format.channelCount) ch (hardware \(Int(hardware.sampleRate)))"
        buffersSeen = 0
        VoiceDetector.shared.reset()
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.buffersSeen += 1
            let arrived = now()
            if self.lastBufferAt > 0 { self.maxGap = max(self.maxGap * 0.995, arrived - self.lastBufferAt) }
            self.lastBufferAt = arrived
            self.sampleInfo = "\(buffer.format.commonFormat.rawValue)/\(buffer.format.isInterleaved ? "i" : "n")/\(buffer.frameLength)"
            if let ints = buffer.int16ChannelData?[0] {
                var top: Int16 = 0
                for i in 0..<Int(buffer.frameLength) { top = max(top, abs(ints[i])) }
                self.rawPeak = max(self.rawPeak * 0.99, Double(top) / 32768)
            } else if let floats = buffer.floatChannelData?[0] {
                var top: Float = 0
                for i in 0..<Int(buffer.frameLength) { top = max(top, abs(floats[i])) }
                self.rawPeak = max(self.rawPeak * 0.99, Double(top))
            }
            self.ingest(buffer)
        }
        if configObserver == nil {
            configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.configChanges += 1
                guard self.listening else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.reopenAudio() }
            }
        }
        engine.prepare()
        try engine.start()
    }

    private func beginRecognition() {
        generation += 1
        let current = generation
        task?.cancel()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer?.supportsOnDeviceRecognition == true { request.requiresOnDeviceRecognition = true }
        request.addsPunctuation = true
        request.contextualStrings = words
        self.request = request
        partial = ""
        task = recognizer?.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, current == self.generation, self.listening else { return }
                if let result {
                    self.update(result.bestTranscription.formattedString)
                    if result.isFinal { self.finish() }
                } else if error != nil {
                    self.finish()
                }
            }
        }
    }

    private struct Guess {
        let changedAt: Double
        var text: String?
        var ms = 0.0
        var done = false
        var waiting: ((String?, Double) -> Void)?
    }
    private var guess: Guess?

    private func releaseIfKeyIsUp() {
        guard holding, !CGEventSource.keyState(.hidSystemState, key: 49) else { return }
        holdEnded()
    }

    private func checkSilence() {
        releaseIfKeyIsUp()
        if captioning { return finishCaptionWhenQuiet() }
        guard listening, !finishing, !partial.isEmpty else { return }
        let quiet = now() - lastChange
        if quiet > 450, guess?.changedAt != lastChange { startGuess() }
        guard quiet > Voice.silenceLimit(partial) else { return }
        finish()
    }

    private func finishCaptionWhenQuiet() {
        updateCaption()
        guard listening, !finishing, !caption.shown.isEmpty else { return }
        let quiet = now() - caption.lastChange
        let limit = max(Voice.silenceLimit(caption.latest), Voice.captionSettleMs)
        let stillTalking = now() - lastLoud < Voice.voiceTailMs
        guard quiet > (stillTalking ? limit * 3 : limit) else { return }
        finish()
    }

    private func startGuess() {
        guard Settings.whisper, Whisper.shared.running else { return }
        let clip = Whisper.shared.peekUtterance()
        guard !clip.isEmpty else { return }
        let changedAt = lastChange
        guess = Guess(changedAt: changedAt)
        Whisper.shared.transcribe(clip) { [weak self] text, ms in
            guard let self, self.guess?.changedAt == changedAt else { return }
            self.guess?.text = text
            self.guess?.ms = ms
            self.guess?.done = true
            if let waiting = self.guess?.waiting {
                self.guess = nil
                waiting(text, ms)
            }
        }
    }

    private var finishing = false

    private func finish(discarding: Bool = false) {
        let turn = discarding ? nil : Halt.generation
        let live = caption.latest
        let waited = now() - (captioning ? caption.lastChange : lastChange)
        if guess?.changedAt != lastChange { guess = nil }
        let careful = CarefulTranscript(clip: Whisper.shared.takeUtterance(), enabled: captioning)
        resetCaption()
        if captioning { return refine(live, turn: turn, with: careful, engine: "parakeet", silenceMs: waited, finalizeMs: 0) }
        if #available(macOS 26.0, *), let modern = modern as? ModernSpeech {
            finishing = true
            modern.finish { [weak self] text, finalizeMs in
                guard let self else { return }
                self.finishing = false
                self.partial = ""
                self.lastNormalized = ""
                self.refine(text, turn: turn, with: careful, engine: "novo", silenceMs: waited, finalizeMs: finalizeMs)
            }
            return
        }
        let text = partial
        partial = ""
        lastNormalized = ""
        request?.endAudio()
        beginRecognition()
        refine(text, turn: turn, with: careful, engine: "antigo", silenceMs: waited, finalizeMs: 0)
    }

    private func refine(_ text: String, turn: Int?, with careful: CarefulTranscript, engine: String, silenceMs: Double, finalizeMs: Double) {
        if careful.enabled {
            careful.whenDone { [weak self] better in
                guard turn == Halt.generation else { return }
                self?.enqueue(better ?? text, engine: engine, silenceMs: silenceMs, finalizeMs: finalizeMs)
            }
            return
        }
        let ready = guess
        guess = nil
        guard turn == Halt.generation else { return }
        if let ready, ready.done, let better = ready.text, !better.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            enqueue(better, engine: "whisper", silenceMs: silenceMs, finalizeMs: finalizeMs, apple: text)
            return
        }
        enqueue(text, engine: engine, silenceMs: silenceMs, finalizeMs: finalizeMs)
    }

    private func enqueue(_ raw: String, engine: String, silenceMs: Double, finalizeMs: Double, apple: String? = nil) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.contains(where: { $0.isLetter }) else { return }
        let interrupt = Voice.isStopCommand(text)
        if Settings.voiceMode == "palavra" && !interrupt {
            guard let rest = Voice.stripWakeWord(text), !rest.isEmpty else { return }
            text = rest
        }
        if replay != nil {
            replay?.finals.append((now(), text, apple ?? ""))
            return
        }
        lock.lock()
        queue.append(["text": text, "interrupt": interrupt, "at": Date().timeIntervalSince1970, "engine": engine,
                      "silence_ms": Int(silenceMs), "finalize_ms": Int(finalizeMs), "apple": apple ?? ""])
        lock.unlock()
        available.signal()
        Overlay.shared.heard(text)
    }

    static let destinations: Set<String> = ["baixo", "cima", "direita", "esquerda", "o", "a", "os", "as", "ele", "ela", "eles", "elas", "mim"]

    static func isStopCommand(_ text: String) -> Bool {
        let words = text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        guard words.count <= 3, pointingWords.isDisjoint(with: words) else { return false }
        if let index = words.firstIndex(where: shortStopWords.contains) {
            return index == words.count - 1 || (index == 0 && afterShortStop.contains(words[1]))
        }
        return words.indices.contains { index in
            guard stopWords.contains(words[index]) else { return false }
            guard words[index] == "para" else { return true }
            if index == words.count - 1 { return true }
            return index == 0 && !destinations.contains(words[1])
        }
    }

    private struct Replay {
        var captions: [(Double, String)] = []
        var finals: [(Double, String, String)] = []
    }
    private var replay: Replay?

    func replay(file path: String) throws -> JSON {
        guard !listening else { throw AgentError("replay exige o microfone desligado") }
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path), commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let size = AVAudioFrameCount(format.sampleRate / 10)
        let opened = DispatchSemaphore(value: 0)
        Task { @MainActor in
            self.replay = Replay()
            if Settings.whisper { await withCheckedContinuation { go in Parakeet.shared.load { _ in go.resume() } } }
            self.modern = self.captioning ? nil : await self.makeModern()
            VoiceDetector.shared.reset()
            self.listening = true
            self.silenceTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.checkSilence() }
            opened.signal()
        }
        opened.wait()
        let started = now()
        let seconds = Double(file.length) / format.sampleRate
        for tick in 0..<Int((seconds + 3) * 10) {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: size) else { break }
            if file.framePosition < file.length { try file.read(into: buffer, frameCount: size) } else {
                buffer.frameLength = size
                memset(buffer.floatChannelData![0], 0, Int(size) * MemoryLayout<Float>.size)
            }
            ingest(buffer)
            usleep(useconds_t(max(0, started + Double(tick + 1) * 100 - now()) * 1000))
        }
        return DispatchQueue.main.sync {
            let result = self.replay ?? Replay()
            self.replay = nil
            self.listening = false
            self.silenceTimer?.invalidate()
            self.stopModern()
            self.partial = ""
            _ = Whisper.shared.takeUtterance()
            self.resetCaption()
            return ["seconds": seconds,
                    "captions": result.captions.map { ["ms": Int($0.0 - started), "text": $0.1] },
                    "finals": result.finals.map { ["ms": Int($0.0 - started), "text": $0.1, "apple": $0.2] }]
        }
    }

    func transcribe(file path: String, engine: String, words: [String]) -> JSON {
        let url = URL(fileURLWithPath: path)
        let started = now()
        let done = DispatchSemaphore(value: 0)
        var text = ""
        var failure: String?
        if engine == "novo" {
            guard #available(macOS 26.0, *) else { return ["error": "motor novo exige macOS 26"] }
            Task.detached {
                do {
                    text = try await ModernSpeech.transcribe(file: url, words: words)
                } catch { failure = error.localizedDescription }
                done.signal()
            }
        } else {
            let request = SFSpeechURLRecognitionRequest(url: url)
            if recognizer?.supportsOnDeviceRecognition == true { request.requiresOnDeviceRecognition = true }
            request.addsPunctuation = true
            request.shouldReportPartialResults = false
            request.contextualStrings = words
            DispatchQueue.main.async {
                _ = self.recognizer?.recognitionTask(with: request) { result, error in
                    if let result, result.isFinal { text = result.bestTranscription.formattedString; done.signal() }
                    else if let error { failure = error.localizedDescription; done.signal() }
                }
            }
        }
        if done.wait(timeout: .now() + 60) == .timedOut { return ["error": "tempo esgotado"] }
        if let failure { return ["error": failure] }
        return ["text": text, "ms": Int(now() - started)]
    }
}

private final class CarefulTranscript {
    let enabled: Bool
    private var finished = false
    private var text: String?
    private var waiting: ((String?) -> Void)?

    init(clip: [Float], enabled: Bool) {
        self.enabled = enabled
        guard enabled else { return }
        Parakeet.shared.transcribe(clip) { text, _ in self.finish(text) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { self.finish(nil) }
    }

    func whenDone(_ done: @escaping (String?) -> Void) {
        if finished { done(text) } else { waiting = done }
    }

    private func finish(_ result: String?) {
        guard !finished else { return }
        finished = true
        text = result
        waiting?(result)
        waiting = nil
    }
}
