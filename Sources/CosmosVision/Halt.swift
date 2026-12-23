import AppKit

struct HaltError: Error, CustomStringConvertible {
    let description = "interrompido pelo usuário (Esc duas vezes). Pare a tarefa agora e não tente de novo. Só volte a agir se ele fizer um pedido novo depois disto."
}

struct DoubleEscape {
    static let intervalMs = 450.0
    private var previous: Double?

    mutating func pressed(at moment: Double) -> Bool {
        defer { previous = moment }
        guard let previous, moment - previous <= DoubleEscape.intervalMs else { return false }
        return true
    }

    mutating func reset() { previous = nil }
}

enum Halt {
    private static let lock = NSLock()
    private static var count = 0
    private static var running: Int?
    private static var haltedAt = -Double.infinity
    private static var workedAt = -Double.infinity
    private static let refusalWindowMs = 120_000.0
    private static let activeWindowMs = 30_000.0
    private static let workCommands: Set<String> = ["act", "look", "read", "find", "ocr", "settle", "screenshot"]

    private static func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    static var generation: Int { locked { count } }
    static var requested: Bool { locked { running.map { $0 != count } ?? false } }
    static var recent: Bool { locked { now() - haltedAt < refusalWindowMs } }
    static var working: Bool { locked { running != nil || now() - workedAt < activeWindowMs } }

    static func begin(_ command: String, generation: Int) {
        locked {
            if command == "act" { running = generation }
            if workCommands.contains(command) { workedAt = now() }
        }
    }

    static func end(_ command: String) {
        locked {
            running = nil
            if workCommands.contains(command) { workedAt = now() }
        }
    }

    static func check() throws {
        if requested { throw HaltError() }
    }

    static func sleep(ms: Int) {
        let deadline = now() + Double(ms)
        while !requested, now() < deadline {
            usleep(useconds_t(max(1, min(20, deadline - now())) * 1000))
        }
    }

    static func everything() {
        locked {
            count += 1
            haltedAt = now()
            workedAt = -Double.infinity
        }
        Voice.shared.dropEverything()
        Overlay.shared.stop()
        Overlay.shared.say(localized("Parei.", "Stopped.", "Me detuve."), status: localized("parado", "stopped", "detenido"))
    }

    static func everythingIfActive() {
        guard working || Overlay.shared.isBusy || Voice.shared.hasPendingSpeech else { return }
        everything()
    }
}
