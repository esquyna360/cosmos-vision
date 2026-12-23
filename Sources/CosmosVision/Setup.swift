import AVFoundation
import AppKit
import Speech

enum Setup {
    static let screenCheckFlag = "--screen-permitted"

    static func answerScreenCheckIfAsked() {
        guard CommandLine.arguments.contains(screenCheckFlag) else { return }
        exit(ScreenReader.permitted ? 0 : 1)
    }

    static func report() -> JSON {
        ["accessibility": Accessibility.trusted ? "granted" : "missing",
         "screen_recording": screenRecording(),
         "microphone": describe(AVCaptureDevice.authorizationStatus(for: .audio).rawValue),
         "speech_recognition": describe(speechStatus()),
         "voice_model": voiceModel(),
         "language": SpokenLanguage.current.rawValue,
         "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?",
         "folder": Brain.project.path]
    }

    static func ask(_ permission: String) throws {
        switch permission {
        case "accessibility":
            Accessibility.requestTrust()
            openPane("Privacy_Accessibility")
        case "screen_recording":
            ScreenReader.requestPermission()
            openPane("Privacy_ScreenCapture")
        case "microphone":
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined else { return openPane("Privacy_Microphone") }
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
        case "speech_recognition":
            guard SFSpeechRecognizer.authorizationStatus() == .notDetermined else { return openPane("Privacy_SpeechRecognition") }
            SFSpeechRecognizer.requestAuthorization { _ in }
        case "voice_model":
            DispatchQueue.main.async { Parakeet.shared.load { _ in } }
        default:
            throw AgentError("ask: accessibility, screen_recording, microphone, speech_recognition, voice_model")
        }
    }

    private static func openPane(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }

    private static func screenRecording() -> String {
        if ScreenReader.permitted { return "granted" }
        return freshProcessSeesScreen() ? "needs_restart" : "missing"
    }

    private static func freshProcessSeesScreen() -> Bool {
        let probe = Process()
        probe.executableURL = Bundle.main.executableURL
        probe.arguments = [screenCheckFlag]
        do { try probe.run() } catch { return false }
        probe.waitUntilExit()
        return probe.terminationStatus == 0
    }

    private static func speechStatus() -> Int {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .notDetermined: return AVAuthorizationStatus.notDetermined.rawValue
        case .authorized: return AVAuthorizationStatus.authorized.rawValue
        default: return AVAuthorizationStatus.denied.rawValue
        }
    }

    private static func describe(_ status: Int) -> String {
        switch AVAuthorizationStatus(rawValue: status) {
        case .authorized: return "granted"
        case .notDetermined: return "not_asked"
        default: return "denied"
        }
    }

    private static func voiceModel() -> String {
        if Parakeet.shared.ready { return "ready" }
        if Parakeet.shared.loading { return "downloading" }
        return Parakeet.shared.failure.isEmpty ? "not_loaded" : "failed: \(Parakeet.shared.failure)"
    }
}
