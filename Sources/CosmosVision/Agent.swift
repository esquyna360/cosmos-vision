import AppKit

final class Agent {
    let ax = Accessibility()
    let screen = ScreenReader()
    var paused = false
    let overlay = Overlay.shared
    var onActivity: ((String) -> Void)?

    func handle(_ cmd: String, _ args: JSON) throws -> Any {
        switch cmd {
        case "status": return status()
        case "setup":
            if let permission = args["ask"] as? String { try Setup.ask(permission) }
            return Setup.report()
        case "apps": return ax.listApps()
        case "read": return try read(args)
        case "look": return try look(args)
        case "settle": return settle(args)
        case "find": return try find(args)
        case "ocr": return try ocr(args)
        case "screenshot": return try screenshot(args)
        case "act": return try act(args)
        case "say":
            if let label = args["status"] as? String { overlay.status(label) }
            overlay.say((args["text"] as? String) ?? "")
            return ["ok": true]
        case "screens": return overlay.screens()
        case "windows": return try ax.windowList(args["app"] as? String)
        case "utterance":
            let timeout = (args["timeout"] as? Double) ?? 25
            return Voice.shared.next(timeout: timeout) ?? ["text": NSNull()]
        case "listen":
            guard (args["on"] as? Bool) == false else { throw AgentError(Voice.handOnly) }
            DispatchQueue.main.async { Voice.shared.stop() }
            usleep(300_000)
            return Voice.shared.status()
        case "voice":
            var status = Voice.shared.status()
            status["engine"] = Voice.shared.engineRunning
            status["vocabulary"] = Voice.shared.vocabulary.count
            return status
        case "vocab":
            Voice.shared.setWords(args["words"] as? [String] ?? [])
            return ["count": Voice.shared.vocabulary.count]
        case "transcribe":
            guard let path = args["path"] as? String else { throw AgentError("transcribe precisa de path") }
            return Voice.shared.transcribe(file: path, engine: args["engine"] as? String ?? Settings.speechEngine, words: args["words"] as? [String] ?? [])
        case "replay":
            guard let path = args["path"] as? String else { throw AgentError("replay precisa de path") }
            return try Voice.shared.replay(file: path)
        case "halt":
            DispatchQueue.main.async { Halt.everything() }
            return ["halted": true]
        case "busy":
            overlay.busy(args["label"] as? String)
            return ["busy": args["label"] ?? NSNull()]
        case "config":
            if let changes = args["set"] as? JSON, !changes.isEmpty { try Settings.apply(changes); usleep(150_000) }
            return Settings.snapshot()
        case "microphone":
            let name = (args["name"] as? String)?.lowercased()
            let uid = name.flatMap { n in Voice.inputs().first(where: { $0.name.lowercased().contains(n) })?.uid }
            if name != nil && uid == nil { throw AgentError("microfone não encontrado. Opções: \(Voice.inputs().map(\.name).joined(separator: ", "))") }
            DispatchQueue.main.async { Voice.shared.choose(uid: uid) }
            usleep(800_000)
            return Voice.shared.status()
        case "inject":
            guard let text = args["text"] as? String else { throw AgentError("inject precisa de text") }
            Voice.shared.inject(text)
            return ["queued": text]
        case "menus": return ["items": try ax.menuItems(app: args["app"] as? String, path: (args["path"] as? [String]) ?? [])]
        case "demo":
            DispatchQueue.main.async { (NSApp.delegate as? AppDelegate)?.demo() }
            return ["ok": true]
        case "overlay":
            if let enabled = args["enabled"] as? Bool { overlay.enabled = enabled; if !enabled { overlay.stop() }; overlay.refreshPanel() }
            return ["enabled": overlay.enabled]
        case "enhanced":
            let app = try ax.resolveApp(args["app"] as? String)
            let status = (args["on"] as? Bool).map { ax.setEnhancedInterface(app, $0) } ?? 0
            return ["app": app.localizedName ?? "?", "status": status, "enhanced": ax.enhancedInterface(app).map { $0 as Any } ?? "sem valor"]
        case "debug": return ["roles": try ax.debugRoles(appQuery: args["app"] as? String, maxDepth: (args["depth"] as? Int) ?? 8, enhanced: (args["enhanced"] as? Bool) ?? false)]
        default: throw AgentError("comando desconhecido: \(cmd)")
        }
    }

    private func status() -> JSON {
        [
            "accessibility": Accessibility.trusted,
            "screenRecording": ScreenReader.permitted,
            "paused": paused,
            "frontmost": NSWorkspace.shared.frontmostApplication?.localizedName ?? "",
            "pid": ProcessInfo.processInfo.processIdentifier
        ]
    }

    private func treeOptions(_ args: JSON) -> TreeOptions {
        var options = TreeOptions()
        if let all = args["all_windows"] as? Bool { options.allWindows = all }
        if let visible = args["visible_only"] as? Bool { options.visibleOnly = visible }
        if let max = args["max_nodes"] as? Int { options.maxNodes = max }
        if let max = args["max_value"] as? Int { options.maxValue = max }
        return options
    }

    private func read(_ args: JSON) throws -> JSON {
        let mode = (args["mode"] as? String) ?? "auto"
        let frames = (args["frames"] as? Bool) ?? false
        var out: JSON = [:]
        var timings: JSON = [:]
        var treeText = ""
        var snapshot: Snapshot?

        if mode != "ocr" {
            let started = now()
            let snap = try ax.snapshot(appQuery: args["app"] as? String, options: treeOptions(args))
            snapshot = snap
            treeText = ax.render(snap, frames: frames)
            timings["tree_ms"] = round((now() - started) * 10) / 10
            out["app"] = snap.app.localizedName ?? ""
            out["window"] = snap.windowTitle
            out["tree"] = treeText
            out["nodes"] = snap.nodes.count
            out["visited"] = snap.elementsVisited
            out["text_chars"] = snap.textChars
        }

        let thin = (snapshot?.textChars ?? 0) < 120
        if mode == "ocr" || mode == "both" || (mode == "auto" && thin && ScreenReader.permitted) {
            let started = now()
            let app = try snapshot?.app ?? ax.resolveApp(args["app"] as? String)
            let prefer = snapshot.map { $0.windowFrame } ?? ax.focusedWindowFrame(app)
            let capture = try screen.capture(app: app, region: nil, prefer: prefer)
            timings["capture_ms"] = round((now() - started) * 10) / 10
            let recognized = now()
            let boxes = try screen.recognize(capture, accurate: (args["ocr"] as? String) != "fast")
            timings["ocr_ms"] = round((now() - recognized) * 10) / 10
            out["app"] = app.localizedName ?? ""
            out["ocr"] = screen.render(boxes)
            out["ocr_boxes"] = boxes.count
            if mode == "auto" { out["note"] = "árvore de acessibilidade com pouco texto; OCR incluído" }
        }
        out["timings"] = timings
        return out
    }

    private func look(_ args: JSON) throws -> JSON {
        let started = now()
        let app = try ax.resolveApp(args["app"] as? String)
        let picture = (args["image"] as? Bool) ?? true ? startPicture(app, maxWidth: (args["max_width"] as? Int) ?? 1280) : nil
        var options = treeOptions(args)
        options.alwaysKeep = (args["menus"] as? Bool) == true ? ["tab", "menuitem"] : ["tab"]
        let snap = try ax.snapshot(appQuery: String(app.processIdentifier), options: options)
        let treeMs = now() - started
        var out: JSON = [
            "app": app.localizedName ?? "",
            "window": snap.windowTitle,
            "tree": ax.render(snap, frames: false),
            "windows": try ax.windowList(nil),
            "apps": NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.localizedName)
        ]
        if let image = picture?.finish() { out["image"] = image }
        out["timings"] = ["tree_ms": round(treeMs), "total_ms": round(now() - started)]
        return out
    }

    private func startPicture(_ app: NSRunningApplication, maxWidth: Int) -> PendingPicture? {
        guard ScreenReader.permitted else { return nil }
        let windowFrame = ax.focusedWindowFrame(app)
        return PendingPicture { [screen] in
            let capture = try screen.capture(app: app, region: nil, prefer: windowFrame)
            let (data, width, height) = try screen.jpeg(capture, maxWidth: maxWidth, quality: 0.7)
            let rect = capture.screenRect
            let sameSize = windowFrame.map { abs($0.width - rect.width) < 3 && abs($0.height - rect.height) < 3 } ?? false
            let origin = sameSize ? windowFrame!.origin : rect.origin
            return [
                "jpeg_base64": data.base64EncodedString(), "width": width, "height": height,
                "origin": [Double(origin.x), Double(origin.y)],
                "points_per_pixel": Double(rect.width) / Double(width)
            ]
        }
    }

    private func settle(_ args: JSON) -> JSON {
        let started = now()
        let before = (args["app"] as? String ?? "") + "|" + (args["window"] as? String ?? "")
        let deadline = started + Double((args["max_ms"] as? Int) ?? 350)
        let quiet = Double((args["quiet_ms"] as? Int) ?? 120)
        var last = before
        var changedAt: Double?
        while now() < deadline {
            let current = ax.frontSignature()
            if current != last {
                last = current
                changedAt = now()
            } else if let changedAt, now() - changedAt >= quiet {
                break
            }
            usleep(25_000)
        }
        return ["changed": last != before, "waited_ms": round(now() - started)]
    }

    private func find(_ args: JSON) throws -> JSON {
        guard let query = (args["text"] as? String)?.lowercased(), !query.isEmpty else { throw AgentError("informe text") }
        let role = (args["role"] as? String)?.lowercased()
        var options = treeOptions(args)
        options.visibleOnly = (args["visible_only"] as? Bool) ?? false
        options.maxNodes = (args["max_nodes"] as? Int) ?? 5000
        let snap = try ax.snapshot(appQuery: args["app"] as? String, options: options)
        let matches = snap.nodes.enumerated().filter { _, node in
            (role == nil || node.role == role) && (node.label.lowercased().contains(query) || node.value.lowercased().contains(query))
        }.prefix(40).map { index, node -> String in
            var line = "[e\(index)] \(node.role) \"\(node.label)\""
            if !node.value.isEmpty && node.value != node.label { line += " = \"\(node.value.prefix(200))\"" }
            return line + " @\(Int(node.frame.midX)),\(Int(node.frame.midY))"
        }
        return ["app": snap.app.localizedName ?? "", "matches": matches.joined(separator: "\n"), "count": matches.count]
    }

    private func ocr(_ args: JSON) throws -> JSON {
        let started = now()
        var region: CGRect?
        if let r = args["region"] as? [Double], r.count == 4 { region = CGRect(x: r[0], y: r[1], width: r[2], height: r[3]) }
        let display = args["display"] as? Int
        let app = region == nil && display == nil && (args["full_screen"] as? Bool) != true ? try ax.resolveApp(args["app"] as? String) : nil
        let capture = try screen.capture(app: app, region: region, prefer: app.flatMap { ax.focusedWindowFrame($0) }, displayIndex: display)
        let captured = now()
        let boxes = try screen.recognize(capture, accurate: (args["ocr"] as? String) != "fast")
        return [
            "ocr": screen.render(boxes),
            "boxes": boxes.count,
            "timings": ["capture_ms": round((captured - started) * 10) / 10, "ocr_ms": round((now() - captured) * 10) / 10]
        ]
    }

    private func screenshot(_ args: JSON) throws -> JSON {
        let display = args["display"] as? Int
        let full = ((args["full_screen"] as? Bool) ?? false) || display != nil
        let app = full ? nil : try ax.resolveApp(args["app"] as? String)
        let capture = try screen.capture(app: app, region: nil, prefer: app.flatMap { ax.focusedWindowFrame($0) }, displayIndex: display, includeSelf: (args["include_overlay"] as? Bool) == true)
        let (data, width, height) = try screen.jpeg(capture, maxWidth: (args["max_width"] as? Int) ?? 1280, quality: 0.7)
        let rect = capture.screenRect
        return [
            "jpeg_base64": data.base64EncodedString(),
            "width": width,
            "height": height,
            "screen_origin": [Int(rect.minX), Int(rect.minY)],
            "points_per_pixel": Double(rect.width) / Double(width)
        ]
    }

    private func act(_ args: JSON) throws -> JSON {
        if paused { throw AgentError("agente pausado no menu do Cosmos Vision") }
        guard Accessibility.trusted else { throw AgentError("sem permissão de Acessibilidade") }
        guard let steps = args["actions"] as? [JSON], !steps.isEmpty else { throw AgentError("informe actions") }
        overlay.touchForAction()
        overlay.status((args["status"] as? String) ?? localized("agente no controle", "agent in control", "agente en control"))
        if let line = args["say"] as? String { overlay.say(line) }
        if let appQuery = args["app"] as? String {
            let app = try ax.resolveApp(appQuery)
            try activate(app)
        }
        var log: [String] = []
        for (index, step) in steps.enumerated() {
            if paused { throw AgentError("pausado no passo \(index)") }
            try Halt.check()
            let started = now()
            do {
                let detail = try perform(step)
                try Halt.check()
                log.append("\(index) \(step["do"] as? String ?? "?") ok \(detail) (\(Int(now() - started))ms)")
            } catch {
                try Halt.check()
                log.append("\(index) \(step["do"] as? String ?? "?") ERRO: \(error)")
                return ["log": log.joined(separator: "\n"), "ok": false, "failed_at": index]
            }
        }
        onActivity?(log.last ?? "")
        var out: JSON = ["log": log.joined(separator: "\n"), "ok": true]
        if (args["read_after"] as? Bool) == true {
            Thread.sleep(forTimeInterval: 0.15)
            var readArgs: JSON = ["mode": args["read_mode"] ?? "auto"]
            if let app = args["app"] { readArgs["app"] = app }
            out["after"] = try read(readArgs)
        }
        return out
    }

    private func perform(_ step: JSON) throws -> String {
        guard let action = step["do"] as? String else { throw AgentError("passo sem 'do'") }
        if let line = step["say"] as? String { overlay.say(line) }
        overlay.touchForAction()
        switch action {
        case "say":
            overlay.say((step["text"] as? String) ?? "")
            return "falou"
        case "press":
            let node = try ax.element(try target(step))
            try ax.checkExpected(node, step)
            let frame = ax.currentFrame(node)
            approach(frame, label: node.label.isEmpty ? node.role : node.label)
            if ax.press(node) {
                if frame.width > 0 { overlay.click(at: CGPoint(x: frame.midX, y: frame.midY)) }
                return "AXPress"
            }
            guard frame.width > 0 else { throw AgentError("elemento sem ação nem posição") }
            overlay.click(at: CGPoint(x: frame.midX, y: frame.midY))
            Input.click(at: CGPoint(x: frame.midX, y: frame.midY))
            return "clique em \(Int(frame.midX)),\(Int(frame.midY))"
        case "click":
            if let ref = step["target"] as? String, ref.hasPrefix("e"), let node = try? ax.element(ref) { try ax.checkExpected(node, step) }
            let point = try point(step)
            if let ref = step["target"] as? String, ref.hasPrefix("e"), let node = try? ax.element(ref) {
                approach(ax.currentFrame(node), label: node.label.isEmpty ? node.role : node.label)
            }
            overlay.click(at: point)
            Input.click(at: point, button: (step["button"] as? String) ?? "left", count: (step["count"] as? Int) ?? 1)
            return "\(Int(point.x)),\(Int(point.y))"
        case "focus":
            let node = try ax.element(try target(step))
            approach(ax.currentFrame(node), label: node.label.isEmpty ? node.role : node.label)
            if ax.focus(node) { return "AXFocused" }
            let frame = ax.currentFrame(node)
            Input.click(at: CGPoint(x: frame.midX, y: frame.midY))
            return "clique"
        case "set":
            let node = try ax.element(try target(step))
            guard let text = step["text"] as? String else { throw AgentError("set precisa de text") }
            approach(ax.currentFrame(node), label: node.label.isEmpty ? node.role : node.label)
            overlay.keys(node.role == "password" || (step["secret"] as? Bool) == true ? String(repeating: "•", count: min(text.count, 12)) : text, near: nil)
            if ax.setValue(node, text) { return "AXValue" }
            _ = ax.focus(node)
            try Halt.check()
            try Input.key("cmd+a")
            Input.type(text)
            return "digitado (AXValue recusado)"
        case "type":
            guard let text = step["text"] as? String else { throw AgentError("type precisa de text") }
            var hidden = (step["secret"] as? Bool) == true
            if step["target"] != nil {
                let node = try ax.element(try target(step))
                hidden = hidden || node.role == "password"
                approach(ax.currentFrame(node), label: node.label.isEmpty ? node.role : node.label)
                if !ax.focus(node) {
                    let frame = ax.currentFrame(node)
                    Input.click(at: CGPoint(x: frame.midX, y: frame.midY))
                }
                usleep(30_000)
                try Halt.check()
            }
            overlay.keys(hidden ? String(repeating: "•", count: min(text.count, 12)) : text, near: nil)
            Input.type(text)
            return "\(text.count) caracteres"
        case "paste":
            guard let text = step["text"] as? String else { throw AgentError("paste precisa de text") }
            if step["target"] != nil {
                let node = try ax.element(try target(step))
                if !ax.focus(node) {
                    let frame = ax.currentFrame(node)
                    Input.click(at: CGPoint(x: frame.midX, y: frame.midY))
                }
                usleep(30_000)
                try Halt.check()
            }
            try Input.paste(text)
            return "\(text.count) caracteres colados"
        case "key":
            guard let keys = step["keys"] as? String else { throw AgentError("key precisa de keys") }
            overlay.keys(keys, near: nil)
            for combo in keys.split(separator: " ") {
                try Halt.check()
                try Input.key(String(combo))
            }
            return keys
        case "hover":
            let target = try point(step)
            Input.hover(at: target)
            return "\(Int(target.x)),\(Int(target.y))"
        case "drag":
            let from = try point(step)
            var destination = step
            destination["target"] = step["to"]
            destination["x"] = step["to_x"]
            destination["y"] = step["to_y"]
            let to = try point(destination)
            if let ref = step["to"] as? String, ref.hasPrefix("e"), let node = try? ax.element(ref) {
                overlay.highlight(ax.currentFrame(node), label: node.label.isEmpty ? node.role : node.label)
            }
            Input.drag(from: from, to: to)
            overlay.click(at: to)
            return "\(Int(from.x)),\(Int(from.y)) → \(Int(to.x)),\(Int(to.y))"
        case "release":
            Input.releaseLeftButton()
            return "botão solto"
        case "stroke":
            guard let raw = step["points"] as? [[Double]], raw.count >= 2 else { throw AgentError("stroke precisa de points: [[x,y],...] com 2 ou mais pontos") }
            let points = raw.compactMap { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil }
            Input.stroke(points)
            return "\(points.count) pontos"
        case "window":
            let target = try windowFrame(step)
            overlay.highlight(target, label: (step["app"] as? String) ?? "janela")
            let result = try ax.placeWindow(app: step["app"] as? String, index: (step["index"] as? Int) ?? 0, frame: target)
            return "\(Int(result.minX)),\(Int(result.minY)) \(Int(result.width))x\(Int(result.height))"
        case "scroll":
            let at = step["target"] != nil || step["x"] != nil ? try point(step) : nil
            Input.scroll(at: at, dx: (step["dx"] as? Int) ?? 0, dy: (step["dy"] as? Int) ?? 0)
            return "dx \((step["dx"] as? Int) ?? 0) dy \((step["dy"] as? Int) ?? 0)"
        case "menu" where step["path"] != nil:
            let path = (step["path"] as? [String]) ?? []
            try ax.pressMenu(app: step["app"] as? String, path: path)
            return path.joined(separator: " > ")
        case "menu":
            let node = try ax.element(try target(step))
            guard ax.showMenu(node) else { throw AgentError("elemento sem menu") }
            return "AXShowMenu"
        case "wait":
            let ms = (step["ms"] as? Int) ?? 300
            Halt.sleep(ms: min(ms, 10_000))
            return "\(ms)ms"
        case "activate":
            guard let name = step["app"] as? String else { throw AgentError("activate precisa de app") }
            try activate(try ax.resolveApp(name))
            return name
        case "reveal":
            guard let path = step["path"] as? String else { throw AgentError("reveal precisa de path") }
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            guard FileManager.default.fileExists(atPath: url.path) else { throw AgentError("não existe: \(url.path)") }
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return url.lastPathComponent
        case "open":
            guard let what = step["app"] as? String ?? step["url"] as? String else { throw AgentError("open precisa de app ou url") }
            try open(what, isURL: step["url"] != nil)
            return what
        default:
            throw AgentError("ação desconhecida: \(action)")
        }
    }

    private func windowFrame(_ step: JSON) throws -> CGRect {
        if let x = step["x"] as? Double, let y = step["y"] as? Double, let w = step["width"] as? Double, let h = step["height"] as? Double {
            return CGRect(x: x, y: y, width: w, height: h)
        }
        let screens = overlay.screens()
        let index = (step["display"] as? Int) ?? 0
        guard let screen = screens.first(where: { ($0["index"] as? Int) == index }),
              let sx = screen["x"] as? Int, let sy = screen["y"] as? Int, let sw = screen["width"] as? Int, let sh = screen["height"] as? Int else {
            throw AgentError("monitor \(index) não existe")
        }
        let top = Double(sy) + (index == 0 || sy == 0 ? 33 : 25)
        let height = Double(sy + sh) - top
        let full = CGRect(x: Double(sx), y: top, width: Double(sw), height: height)
        switch (step["region"] as? String) ?? "full" {
        case "left": return CGRect(x: full.minX, y: full.minY, width: full.width / 2, height: full.height)
        case "right": return CGRect(x: full.midX, y: full.minY, width: full.width / 2, height: full.height)
        case "top": return CGRect(x: full.minX, y: full.minY, width: full.width, height: full.height / 2)
        case "bottom": return CGRect(x: full.minX, y: full.midY, width: full.width, height: full.height / 2)
        default: return full
        }
    }

    private func approach(_ frame: CGRect, label: String) {
        guard frame.width > 0 else { return }
        overlay.highlight(frame, label: label)
    }

    private func target(_ step: JSON) throws -> String {
        guard let ref = step["target"] as? String else { throw AgentError("passo precisa de target (e12 ou o3)") }
        return ref
    }

    private func point(_ step: JSON) throws -> CGPoint {
        if let x = step["x"] as? Double, let y = step["y"] as? Double { return CGPoint(x: x, y: y) }
        let ref = try target(step)
        if ref.hasPrefix("o") {
            let box = try screen.box(ref)
            return CGPoint(x: box.frame.midX, y: box.frame.midY)
        }
        let frame = ax.currentFrame(try ax.element(ref))
        guard frame.width > 0 else { throw AgentError("\(ref) não tem posição na tela") }
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    private func openInFinder(_ path: String) throws {
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else {
            throw AgentError("Finder não está rodando")
        }
        try activate(finder)
        let root = AXUIElementCreateApplication(finder.processIdentifier)
        if elementAttr(root, kAXFocusedWindowAttribute) == nil {
            try Input.key("cmd+n")
            usleep(500_000)
        }
        try Input.key("cmd+shift+g")
        var field: AXUIElement?
        let deadline = now() + 2000
        while now() < deadline {
            try Halt.check()
            usleep(80_000)
            if let focused = elementAttr(root, kAXFocusedUIElementAttribute),
               let role = stringAttr(focused, kAXRoleAttribute), role == kAXTextFieldRole || role == kAXComboBoxRole {
                field = focused
                break
            }
        }
        guard let field else { throw AgentError("o Finder não abriu o Ir para a pasta") }
        if AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, path as CFString) != .success {
            try Input.key("cmd+a")
            Input.type(path, delayMicros: 6_000)
        }
        usleep(120_000)
        try Halt.check()
        try Input.key("return")
        usleep(200_000)
    }

    private func activate(_ app: NSRunningApplication) throws {
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier { return }
        app.activate()
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(app.processIdentifier), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        ax.raise(app)
        let deadline = now() + 1500
        while now() < deadline {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier { return }
            usleep(20_000)
        }
        throw AgentError("não consegui trazer \(app.localizedName ?? "o app") para frente")
    }

    private func open(_ what: String, isURL: Bool) throws {
        let path = what.hasPrefix("file://") ? (URL(string: what)?.path ?? what) : what
        if path.hasPrefix("/") || path.hasPrefix("~") {
            let full = (path as NSString).expandingTildeInPath
            let protected = ["Desktop", "Documents", "Downloads", "Library/Mobile Documents"].map { NSHomeDirectory() + "/" + $0 }
            if protected.contains(where: { full == $0 || full.hasPrefix($0 + "/") }) {
                try openInFinder(full)
            } else {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                process.arguments = [full]
                try process.run()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { throw AgentError("open falhou para \(full)") }
            }
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = isURL ? [what] : ["-a", what]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw AgentError("open falhou para \(what)") }
        usleep(100_000)
    }
}

private final class PendingPicture: @unchecked Sendable {
    private let ready = DispatchSemaphore(value: 0)
    private var picture: JSON?

    init(_ work: @escaping () throws -> JSON) {
        Thread.detachNewThread { [self] in
            picture = try? work()
            ready.signal()
        }
    }

    func finish() -> JSON? {
        ready.wait(timeout: .now() + 2) == .success ? picture : nil
    }
}
