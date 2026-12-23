import Foundation

final class Brain {
    static let shared = Brain()

    private var process: Process?
    private var lifeline: Pipe?
    private var stopping = false

    static var project: URL { Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent() }
    private var script: URL { Brain.project.appendingPathComponent("voice/brain.mjs") }

    func start() {
        guard FileManager.default.fileExists(atPath: script.path) else { return }
        stopStrays()
        launch()
    }

    func stop() {
        stopping = true
        process?.terminate()
    }

    private func stopStrays() {
        let stray = Process()
        stray.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        stray.arguments = ["-f", "node .*voice/brain.mjs"]
        try? stray.run()
        stray.waitUntilExit()
    }

    private func launch() {
        let child = Process()
        let pipe = Pipe()
        child.executableURL = URL(fileURLWithPath: "/bin/zsh")
        child.arguments = ["-lic", "export PATH=\"$PWD/.runtime/node/bin:$PATH:$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin\"; exec node voice/brain.mjs"]
        child.currentDirectoryURL = Brain.project
        child.environment = ProcessInfo.processInfo.environment.merging(["COSMOS_VISION_OWNED": "1"]) { $1 }
        child.standardInput = pipe
        if let log = openLog() {
            child.standardOutput = log
            child.standardError = log
        }
        child.terminationHandler = { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self?.relaunch() }
        }
        do { try child.run() } catch { NSLog("Cosmos Vision: cérebro não abriu: \(error)") }
        process = child
        lifeline = pipe
    }

    private func relaunch() {
        guard !stopping else { return }
        launch()
    }

    private func openLog() -> FileHandle? {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/CosmosVision")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("brain.log")
        if !FileManager.default.fileExists(atPath: file.path) { FileManager.default.createFile(atPath: file.path, contents: nil) }
        let handle = try? FileHandle(forWritingTo: file)
        _ = try? handle?.seekToEnd()
        return handle
    }
}
