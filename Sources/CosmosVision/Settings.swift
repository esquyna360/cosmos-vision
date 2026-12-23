import Foundation

enum Settings {
    static let models = ["auto", "haiku", "sonnet", "opus"]
    static let efforts = ["low", "medium", "high"]
    private static let store = UserDefaults.standard

    static var hudScale: Double {
        get { store.object(forKey: "hudScale") as? Double ?? 0.8 }
        set { store.set(min(1.4, max(0.55, newValue)), forKey: "hudScale") }
    }

    static var silenceMs: Int {
        get { store.object(forKey: "silenceMs") as? Int ?? 2000 }
        set { store.set(min(2500, max(500, newValue)), forKey: "silenceMs") }
    }

    static var model: String {
        get { store.string(forKey: "model") ?? "sonnet" }
        set { if models.contains(newValue) { store.set(newValue, forKey: "model") } }
    }

    static var effort: String {
        get { store.string(forKey: "effort") ?? "low" }
        set { if efforts.contains(newValue) { store.set(newValue, forKey: "effort") } }
    }

    static var language: String {
        get { store.string(forKey: "language") ?? "auto" }
        set { if SpokenLanguage.choices.contains(newValue) { store.set(newValue, forKey: "language") } }
    }

    static var effects: Bool {
        get { store.object(forKey: "effects") as? Bool ?? true }
        set { store.set(newValue, forKey: "effects") }
    }

    static let panels = ["icone", "completo"]

    static var panel: String {
        get { store.string(forKey: "panel") ?? "icone" }
        set { if panels.contains(newValue) { store.set(newValue, forKey: "panel") } }
    }

    static let engines = ["novo", "antigo"]

    static var speechEngine: String {
        get { store.string(forKey: "speechEngine") ?? "novo" }
        set { if engines.contains(newValue) { store.set(newValue, forKey: "speechEngine") } }
    }

    static let voiceModes = ["continuo", "palavra", "segurar"]

    static var voiceMode: String {
        get { store.string(forKey: "voiceMode") ?? "continuo" }
        set { if voiceModes.contains(newValue) { store.set(newValue, forKey: "voiceMode") } }
    }

    static var whisper: Bool {
        get { store.object(forKey: "whisper") as? Bool ?? true }
        set { store.set(newValue, forKey: "whisper") }
    }

    static var adaptiveSilence: Bool {
        get { store.object(forKey: "adaptiveSilence") as? Bool ?? true }
        set { store.set(newValue, forKey: "adaptiveSilence") }
    }

    static var speakReplies: Bool {
        get { store.object(forKey: "speakReplies") as? Bool ?? false }
        set { store.set(newValue, forKey: "speakReplies") }
    }

    static func snapshot() -> JSON {
        ["language": language, "language_in_use": SpokenLanguage.current.rawValue, "panel": panel, "hud_scale": hudScale, "silence_ms": silenceMs, "model": model, "effort": effort, "effects": effects,
         "speech_engine": speechEngine, "engine_running": Voice.shared.engineRunning, "adaptive_silence": adaptiveSilence, "whisper": whisper, "whisper_running": Whisper.shared.running, "parakeet_ready": Parakeet.shared.ready, "voice_mode": voiceMode,
         "listening": Voice.shared.listening, "microphone": Voice.inputName(), "microphones": Voice.inputs().map(\.name)]
    }

    static func apply(_ changes: JSON) throws {
        for (key, value) in changes {
            switch key {
            case "hud_scale":
                guard let number = (value as? Double) ?? (value as? Int).map(Double.init) else { throw AgentError("hud_scale precisa ser número (0.55 a 1.4)") }
                hudScale = number
                Overlay.shared.refreshScale()
            case "panel":
                guard let name = (value as? String)?.lowercased().replacingOccurrences(of: "í", with: "i"), panels.contains(name) else { throw AgentError("panel: icone ou completo") }
                panel = name
                Overlay.shared.refreshPanel()
            case "language":
                guard let name = (value as? String)?.lowercased(), SpokenLanguage.choices.contains(name) else { throw AgentError("language: \(SpokenLanguage.choices.joined(separator: ", "))") }
                language = name
                DispatchQueue.main.async {
                    Whisper.shared.stopServer()
                    Voice.shared.languageChanged()
                }
            case "voice_mode":
                guard let name = (value as? String)?.lowercased(), voiceModes.contains(name) else { throw AgentError("voice_mode: \(voiceModes.joined(separator: ", "))") }
                voiceMode = name
                if name == "segurar" { Voice.shared.stop() }
            case "silence_ms":
                guard let number = (value as? Int) ?? (value as? Double).map({ Int($0) }) else { throw AgentError("silence_ms precisa ser número") }
                silenceMs = number
            case "model":
                guard let name = (value as? String)?.lowercased(), models.contains(name) else { throw AgentError("model: \(models.joined(separator: ", "))") }
                model = name
            case "effort":
                guard let name = (value as? String)?.lowercased(), efforts.contains(name) else { throw AgentError("effort: \(efforts.joined(separator: ", "))") }
                effort = name
            case "effects":
                guard let on = value as? Bool else { throw AgentError("effects precisa ser true/false") }
                effects = on
                Overlay.shared.enabled = on
                if !on { Overlay.shared.stop() }
                Overlay.shared.refreshPanel()
            case "speech_engine":
                guard let name = (value as? String)?.lowercased(), engines.contains(name) else { throw AgentError("speech_engine: novo ou antigo") }
                speechEngine = name
                DispatchQueue.main.async { Voice.shared.restartIfListening() }
            case "whisper":
                guard let on = value as? Bool else { throw AgentError("whisper precisa ser true/false") }
                whisper = on
                if !on { DispatchQueue.main.async { Whisper.shared.stopServer() } }
                DispatchQueue.main.async { Voice.shared.restartIfListening() }
            case "adaptive_silence":
                guard let on = value as? Bool else { throw AgentError("adaptive_silence precisa ser true/false") }
                adaptiveSilence = on
            case "listening":
                guard let on = value as? Bool else { throw AgentError("listening precisa ser true/false") }
                guard !on || Voice.shared.listening else { throw AgentError(Voice.handOnly) }
                if !on { DispatchQueue.main.async { Voice.shared.stop() } }
            case "microphone":
                let query = (value as? String)?.lowercased() ?? ""
                if query.isEmpty || query == "padrão" || query == "padrao" || query == "default" {
                    DispatchQueue.main.async { Voice.shared.choose(uid: nil) }
                } else {
                    guard let input = Voice.inputs().first(where: { $0.name.lowercased().contains(query) }) else {
                        throw AgentError("microfone não encontrado. Opções: \(Voice.inputs().map(\.name).joined(separator: ", "))")
                    }
                    DispatchQueue.main.async { Voice.shared.choose(uid: input.uid) }
                }
            default:
                throw AgentError("configuração desconhecida: \(key). Opções: language, panel, hud_scale, silence_ms, model, effort, effects, listening, microphone, speech_engine, adaptive_silence")
            }
        }
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
    }
}

extension Notification.Name {
    static let settingsChanged = Notification.Name("CosmosVisionSettingsChanged")
}
