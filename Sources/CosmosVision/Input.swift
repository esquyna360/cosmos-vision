import AppKit
import CoreGraphics

enum Input {
    private static let source = CGEventSource(stateID: .hidSystemState)
    private static let gesture = NSRecursiveLock()
    private static var heldButton: CGMouseButton?

    private static func exclusively<T>(_ body: () throws -> T) rethrows -> T {
        gesture.lock()
        defer { gesture.unlock() }
        return try body()
    }

    static func releaseHeldButton() {
        guard let button = heldButton else { return }
        heldButton = nil
        postRelease(button)
    }

    static func releaseLeftButton() {
        exclusively {
            heldButton = nil
            postRelease(.left)
        }
    }

    private static func postRelease(_ button: CGMouseButton) {
        let type: CGEventType = button == .right ? .rightMouseUp : .leftMouseUp
        CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: location, mouseButton: button)?.post(tap: .cghidEventTap)
    }

    static func releaseHeldButtonOnTermination() {
        for number in [SIGTERM, SIGINT, SIGHUP] {
            signal(number, SIG_IGN)
            let watcher = DispatchSource.makeSignalSource(signal: number, queue: .global(qos: .userInteractive))
            watcher.setEventHandler {
                releaseHeldButton()
                exit(0)
            }
            watcher.resume()
            terminationWatchers.append(watcher)
        }
    }

    private static var terminationWatchers: [DispatchSourceSignal] = []

    static func click(at point: CGPoint, button: String = "left", count: Int = 1) {
        exclusively {
            let (down, up, mouseButton): (CGEventType, CGEventType, CGMouseButton) = button == "right"
                ? (.rightMouseDown, .rightMouseUp, .right)
                : (.leftMouseDown, .leftMouseUp, .left)
            CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: mouseButton)?.post(tap: .cghidEventTap)
            usleep(8_000)
            for clickIndex in 1...max(1, count) {
                if Halt.requested { return }
                let pressed = CGEvent(mouseEventSource: source, mouseType: down, mouseCursorPosition: point, mouseButton: mouseButton)
                let released = CGEvent(mouseEventSource: source, mouseType: up, mouseCursorPosition: point, mouseButton: mouseButton)
                pressed?.setIntegerValueField(.mouseEventClickState, value: Int64(clickIndex))
                released?.setIntegerValueField(.mouseEventClickState, value: Int64(clickIndex))
                heldButton = mouseButton
                pressed?.post(tap: .cghidEventTap)
                usleep(12_000)
                released?.post(tap: .cghidEventTap)
                heldButton = nil
                usleep(12_000)
            }
        }
    }

    static var location: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    static func glide(to target: CGPoint, duration: Double? = nil) {
        let start = location
        let distance = hypot(target.x - start.x, target.y - start.y)
        if distance < 2 { return }
        let total = duration ?? min(0.75, 0.18 + Double(distance) / 2600)
        let steps = max(8, Int(total / 0.007))
        let normal = CGPoint(x: -(target.y - start.y) / distance, y: (target.x - start.x) / distance)
        let bend = min(90, distance * 0.12) * (Bool.random() ? 1 : -1)
        for step in 1...steps {
            let t = Double(step) / Double(steps)
            let eased = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
            let arc = sin(Double.pi * eased) * Double(bend)
            let point = CGPoint(
                x: start.x + (target.x - start.x) * eased + normal.x * arc,
                y: start.y + (target.y - start.y) * eased + normal.y * arc
            )
            CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
            usleep(useconds_t(total / Double(steps) * 1_000_000))
        }
    }

    static func hover(at point: CGPoint) {
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    static func drag(from start: CGPoint, to end: CGPoint) {
        exclusively {
            CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: start, mouseButton: .left)?.post(tap: .cghidEventTap)
            usleep(15_000)
            heldButton = .left
            CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left)?.post(tap: .cghidEventTap)
            usleep(120_000)
            let steps = 40
            var reached = start
            for step in 1...steps {
                if Halt.requested { break }
                let t = Double(step) / Double(steps)
                let eased = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
                let point = CGPoint(x: start.x + (end.x - start.x) * eased, y: start.y + (end.y - start.y) * eased)
                reached = point
                CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
                usleep(12_000)
            }
            Halt.sleep(ms: 150)
            CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: reached, mouseButton: .left)?.post(tap: .cghidEventTap)
            heldButton = nil
        }
    }

    static func stroke(_ points: [CGPoint]) {
        exclusively {
            guard let first = points.first else { return }
            CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: first, mouseButton: .left)?.post(tap: .cghidEventTap)
            usleep(15_000)
            heldButton = .left
            CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: first, mouseButton: .left)?.post(tap: .cghidEventTap)
            usleep(40_000)
            var previous = first
            for point in points.dropFirst() where !Halt.requested {
                let distance = hypot(point.x - previous.x, point.y - previous.y)
                let steps = max(1, Int(distance / 4))
                for step in 1...steps {
                    let t = CGFloat(step) / CGFloat(steps)
                    let p = CGPoint(x: previous.x + (point.x - previous.x) * t, y: previous.y + (point.y - previous.y) * t)
                    CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
                    usleep(4_000)
                }
                previous = point
            }
            usleep(40_000)
            CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: previous, mouseButton: .left)?.post(tap: .cghidEventTap)
            heldButton = nil
        }
    }

    static func type(_ text: String, delayMicros: useconds_t = 9_000) {
        usleep(70_000)
        for character in text {
            if Halt.requested { return }
            if character == "\n" || character == "\r" {
                post(keyCode: 36, flags: [])
            } else if character == "\t" {
                post(keyCode: 48, flags: [])
            } else if let (code, shift) = physicalKey(for: character) {
                post(keyCode: code, flags: shift ? .maskShift : [])
            } else {
                let units = Array(String(character).utf16)
                for keyDown in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: keyDown)
                    event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                    event?.post(tap: .cghidEventTap)
                }
            }
            usleep(delayMicros)
        }
    }

    static func paste(_ text: String) throws {
        let board = NSPasteboard.general
        let previous = board.pasteboardItems?.compactMap { item -> [NSPasteboard.PasteboardType: Data]? in
            var data: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types { data[type] = item.data(forType: type) }
            return data
        } ?? []
        board.clearContents()
        board.setString(text, forType: .string)
        try key("cmd+v")
        usleep(250_000)
        board.clearContents()
        let restored = previous.map { entry -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in entry { item.setData(data, forType: type) }
            return item
        }
        if !restored.isEmpty { board.writeObjects(restored) }
    }

    private static func post(keyCode: CGKeyCode, flags: CGEventFlags) {
        for keyDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: keyDown)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }

    private static func physicalKey(for character: Character) -> (CGKeyCode, Bool)? {
        if character == " " { return (49, false) }
        guard character.isASCII, character.isLetter || character.isNumber else { return nil }
        let text = String(character)
        if let code = keyCodes[text] { return (code, false) }
        if character.isUppercase, let code = keyCodes[text.lowercased()] { return (code, true) }
        return nil
    }

    static func key(_ combo: String) throws {
        try exclusively {
            let parts = combo.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let keyName = parts.last, let code = keyCodes[keyName] else { throw AgentError("tecla desconhecida: \(combo)") }
            var flags: CGEventFlags = []
            for modifier in parts.dropLast() {
                switch modifier {
                case "cmd", "command", "meta": flags.insert(.maskCommand)
                case "shift": flags.insert(.maskShift)
                case "alt", "option", "opt": flags.insert(.maskAlternate)
                case "ctrl", "control": flags.insert(.maskControl)
                case "fn": flags.insert(.maskSecondaryFn)
                default: throw AgentError("modificador desconhecido: \(modifier)")
                }
            }
            if [123, 124, 125, 126, 115, 116, 119, 121, 117].contains(code) { flags.insert(.maskSecondaryFn) }
            if [123, 124, 125, 126].contains(code) { flags.insert(.maskNumericPad) }
            let held = modifierKeys.filter { flags.contains($0.flag) }
            var active: CGEventFlags = []
            for modifier in held {
                active.insert(modifier.flag)
                postModifier(modifier.code, flags: active)
            }
            for keyDown in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: keyDown)
                event?.flags = flags
                event?.post(tap: .cghidEventTap)
                usleep(6_000)
            }
            for modifier in held.reversed() {
                active.remove(modifier.flag)
                postModifier(modifier.code, flags: active)
            }
        }
    }

    private static let modifierKeys: [(code: CGKeyCode, flag: CGEventFlags)] = [(59, .maskControl), (58, .maskAlternate), (56, .maskShift), (55, .maskCommand)]

    private static func postModifier(_ code: CGKeyCode, flags: CGEventFlags) {
        let event = CGEvent(source: source)
        event?.type = .flagsChanged
        event?.setIntegerValueField(.keyboardEventKeycode, value: Int64(code))
        event?.flags = flags
        event?.post(tap: .cghidEventTap)
        usleep(4_000)
    }

    static func scroll(at point: CGPoint?, dx: Int, dy: Int) {
        if let point {
            CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
            usleep(8_000)
        }
        CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: Int32(-dy), wheel2: Int32(-dx), wheel3: 0)?.post(tap: .cghidEventTap)
    }

    private static let keyCodes: [String: CGKeyCode] = {
        var map: [String: CGKeyCode] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
            "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
            "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34,
            "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46,
            ".": 47, "`": 50,
            "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
            "forwarddelete": 117, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
            "left": 123, "right": 124, "down": 125, "up": 126
        ]
        let functionKeys: [CGKeyCode] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        for (index, code) in functionKeys.enumerated() { map["f\(index + 1)"] = code }
        return map
    }()
}
