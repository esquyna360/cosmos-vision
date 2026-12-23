import AppKit
import ApplicationServices

struct Node {
    let element: AXUIElement
    let role: String
    let label: String
    let value: String
    let frame: CGRect
    let depth: Int
    let focused: Bool
    let enabled: Bool
}

struct TreeOptions {
    var allWindows = false
    var visibleOnly = true
    var maxNodes = 1500
    var maxDepth = 60
    var maxValue = 1500
    var alwaysKeep: Set<String> = []
}

struct Snapshot {
    let app: NSRunningApplication
    let windowTitle: String
    let windowFrame: CGRect
    let nodes: [Node]
    let truncated: Bool
    let textChars: Int
    let elementsVisited: Int
}

private let attributeNames: [String] = [
    kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
    kAXValueAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute,
    kAXEnabledAttribute, kAXFocusedAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute,
    "AXURL"
]

private enum A: Int { case role, subrole, title, description, value, position, size, children, enabled, focused, placeholder, help, url }

private let actionableRoles: Set<String> = [
    "button", "link", "textfield", "textarea", "password", "searchfield", "checkbox", "radio",
    "popupbutton", "combobox", "menuitem", "menubutton", "tab", "slider", "disclosure", "cell",
    "incrementor", "colorwell", "switch", "menubaritem", "dockitem", "row"
]

private let textRoles: Set<String> = ["text", "heading", "image", "valueindicator", "progress", "list", "table", "webarea", "window", "sheet", "dialog", "toolbar", "tabgroup", "scrollarea", "outline", "statictext"]

private let editableRoles: Set<String> = ["textfield", "textarea", "searchfield", "combobox"]

final class Accessibility {
    private struct Enabled { let at: Double; var needsTime: Bool }
    private var enabledAt: [pid_t: Enabled] = [:]
    private let enabledLock = NSLock()
    private(set) var lastSnapshot: Snapshot?

    static var trusted: Bool { AXIsProcessTrusted() }

    static func requestTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func resolveApp(_ query: String?) throws -> NSRunningApplication {
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        guard let query, !query.isEmpty else {
            if let front = NSWorkspace.shared.frontmostApplication { return front }
            throw AgentError("nenhum app em primeiro plano")
        }
        if let pid = Int32(query), let app = apps.first(where: { $0.processIdentifier == pid }) { return app }
        let q = query.lowercased()
        if let app = apps.first(where: { $0.bundleIdentifier?.lowercased() == q }) { return app }
        if let app = apps.first(where: { $0.localizedName?.lowercased() == q }) { return app }
        if let app = apps.first(where: { ($0.localizedName?.lowercased().contains(q) ?? false) || ($0.bundleIdentifier?.lowercased().contains(q) ?? false) }) { return app }
        if let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName?.lowercased() == q || $0.bundleIdentifier?.lowercased() == q }) { return app }
        throw AgentError("app não encontrado entre os abertos: \(query)")
    }

    func listApps() -> [JSON] {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .map { app in
                var entry: JSON = [
                    "name": app.localizedName ?? "?",
                    "bundle": app.bundleIdentifier ?? "",
                    "pid": app.processIdentifier,
                    "frontmost": app.processIdentifier == front
                ]
                if Accessibility.trusted {
                    let root = AXUIElementCreateApplication(app.processIdentifier)
                    AXUIElementSetMessagingTimeout(root, 0.5)
                    entry["windows"] = windows(of: root).compactMap { stringAttr($0, kAXTitleAttribute) }
                }
                return entry
            }
    }

    func snapshot(appQuery: String?, options: TreeOptions) throws -> Snapshot {
        guard Accessibility.trusted else { throw AgentError("sem permissão de Acessibilidade: libere o Cosmos Vision em Ajustes > Privacidade e Segurança > Acessibilidade") }
        let app = try resolveApp(appQuery)
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 1.5)
        let justEnabled = enableManualAccessibility(root, pid: app.processIdentifier)

        var result = walk(app: app, root: root, options: options)
        if justEnabled {
            for _ in 0..<6 {
                Thread.sleep(forTimeInterval: 0.5)
                let again = walk(app: app, root: root, options: options)
                let grew = again.textChars > result.textChars + 50
                result = again
                if !grew && result.textChars > 400 { break }
            }
            markEnabled(app.processIdentifier, needsTime: false)
        }
        lastSnapshot = result
        return result
    }

    func prepare(_ app: NSRunningApplication) {
        guard Accessibility.trusted, app.activationPolicy == .regular else { return }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.5)
        _ = enableManualAccessibility(root, pid: app.processIdentifier)
    }

    private func enableManualAccessibility(_ root: AXUIElement, pid: pid_t) -> Bool {
        enabledLock.lock()
        let known = enabledAt[pid]
        if known == nil { enabledAt[pid] = Enabled(at: now(), needsTime: true) }
        enabledLock.unlock()
        if let known { return known.needsTime && now() - known.at < 3000 }
        let manual = AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        let chromium = app(pid).map { isChromium($0) } ?? false
        if chromium { AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) }
        let needsTime = manual == .success || chromium
        markEnabled(pid, needsTime: needsTime)
        return needsTime
    }

    func setEnhancedInterface(_ app: NSRunningApplication, _ on: Bool) -> Int32 {
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(app.processIdentifier), "AXEnhancedUserInterface" as CFString, on ? kCFBooleanTrue : kCFBooleanFalse).rawValue
    }

    func enhancedInterface(_ app: NSRunningApplication) -> Bool? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(AXUIElementCreateApplication(app.processIdentifier), "AXEnhancedUserInterface" as CFString, &value)
        return value as? Bool
    }

    private func markEnabled(_ pid: pid_t, needsTime: Bool) {
        enabledLock.lock()
        enabledAt[pid]?.needsTime = needsTime
        enabledLock.unlock()
    }

    private func app(_ pid: pid_t) -> NSRunningApplication? { NSRunningApplication(processIdentifier: pid) }

    private func isChromium(_ app: NSRunningApplication) -> Bool {
        guard let url = app.bundleURL else { return false }
        let frameworks = url.appendingPathComponent("Contents/Frameworks")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: frameworks.path)) ?? []
        return names.contains { $0.contains("Framework.framework") && ($0.contains("Chrome") || $0.contains("Brave") || $0.contains("Edge") || $0.contains("Electron") || $0.contains("Opera")) }
    }

    func debugRoles(appQuery: String?, maxDepth: Int, enhanced: Bool) throws -> String {
        let app = try resolveApp(appQuery)
        let root = AXUIElementCreateApplication(app.processIdentifier)
        var lines: [String] = []
        if enhanced {
            let status = AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            lines.append("AXEnhancedUserInterface: \(status.rawValue)")
        }
        let manual = AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        lines.append("AXManualAccessibility: \(manual.rawValue)")
        guard let window = elementAttr(root, kAXFocusedWindowAttribute) else { return lines.joined(separator: "\n") + "\nsem janela" }
        func go(_ element: AXUIElement, _ depth: Int) {
            if depth > maxDepth || lines.count > 400 { return }
            let values = fetch(element)
            let role = (values[A.role.rawValue] as? String) ?? "?"
            let frame = rect(position: values[A.position.rawValue], size: values[A.size.rawValue])
            let children = (values[A.children.rawValue] as? [AXUIElement]) ?? []
            lines.append(String(repeating: " ", count: depth) + "\(role) \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height)) kids=\(children.count)")
            for child in children { go(child, depth + 1) }
        }
        go(window, 0)
        return lines.joined(separator: "\n")
    }

    private func walk(app: NSRunningApplication, root: AXUIElement, options: TreeOptions) -> Snapshot {
        var targets: [AXUIElement] = []
        if options.allWindows {
            targets = windows(of: root)
        } else if let focused = elementAttr(root, kAXFocusedWindowAttribute) {
            targets = [focused]
        } else if let main = elementAttr(root, kAXMainWindowAttribute) {
            targets = [main]
        } else {
            targets = Array(windows(of: root).prefix(1))
        }

        var nodes: [Node] = []
        var visited = 0
        var textChars = 0
        var truncated = false
        var seen = Set<AXUIElement>()
        let firstFrame = targets.first.flatMap { frameOf($0) } ?? .zero
        let windowTitle = targets.first.flatMap { stringAttr($0, kAXTitleAttribute) } ?? ""

        func visit(_ element: AXUIElement, depth: Int, clip: CGRect, labelledBy ancestorLabelled: Bool) {
            if nodes.count >= options.maxNodes || depth > options.maxDepth { truncated = true; return }
            if !seen.insert(element).inserted { return }
            visited += 1
            let values = fetch(element)
            let rawRole = (values[A.role.rawValue] as? String) ?? ""
            let subrole = (values[A.subrole.rawValue] as? String) ?? ""
            let role = shortRole(rawRole, subrole: subrole)
            let frame = rect(position: values[A.position.rawValue], size: values[A.size.rawValue])
            if options.visibleOnly && frame.width > 0 && frame.height > 0 && !clip.isNull && !frame.intersects(clip) && role != "window" && !options.alwaysKeep.contains(role) {
                return
            }
            var nextClip = clip
            if ["scrollarea", "webarea"].contains(role) && frame.width > 0 {
                nextClip = clip.isNull ? frame : clip.intersection(frame)
            }

            let title = clean(values[A.title.rawValue] as? String)
            let desc = clean(values[A.description.rawValue] as? String)
            let placeholder = clean(values[A.placeholder.rawValue] as? String)
            let help = clean(values[A.help.rawValue] as? String)
            var value = role == "password" ? (hasValue(values[A.value.rawValue]) ? "[oculto]" : "") : describeValue(values[A.value.rawValue], role: role, max: options.maxValue)
            if role == "link", value.isEmpty, let url = values[A.url.rawValue].flatMap(urlString) { value = url }
            let children = (values[A.children.rawValue] as? [AXUIElement]) ?? []

            var label = title.isEmpty ? desc : title
            if label.isEmpty && editableRoles.contains(role) { label = placeholder }
            if label.isEmpty && actionableRoles.contains(role) && !help.isEmpty { label = help }
            if label.isEmpty && actionableRoles.contains(role) && !children.isEmpty {
                label = collectText(children, budget: 25, limit: 120)
            }

            let isActionable = actionableRoles.contains(role)
            let isText = (role == "text" || role == "heading") && !(value.isEmpty && label.isEmpty)
            let hasContent = !label.isEmpty || !value.isEmpty
            let shouldPrint = role == "window" || isActionable || (isText && !ancestorLabelled) || (textRoles.contains(role) && hasContent && role != "text")

            var childDepth = depth
            if shouldPrint {
                let focused = (values[A.focused.rawValue] as? Bool) ?? false
                let enabled = (values[A.enabled.rawValue] as? Bool) ?? true
                nodes.append(Node(element: element, role: role, label: label, value: value, frame: frame, depth: depth, focused: focused, enabled: enabled))
                textChars += label.count + value.count
                childDepth = depth + 1
            }
            if role == "textarea" || role == "password" { return }
            let labelled = ancestorLabelled || (isActionable && !label.isEmpty)
            for child in children { visit(child, depth: childDepth, clip: nextClip, labelledBy: labelled) }
        }

        for window in targets {
            visit(window, depth: 0, clip: .null, labelledBy: false)
        }
        return Snapshot(app: app, windowTitle: windowTitle, windowFrame: firstFrame, nodes: nodes, truncated: truncated, textChars: textChars, elementsVisited: visited)
    }

    func render(_ snapshot: Snapshot, frames: Bool) -> String {
        var lines: [String] = []
        lines.reserveCapacity(snapshot.nodes.count + 2)
        for (index, node) in snapshot.nodes.enumerated() {
            var line = String(repeating: "  ", count: min(node.depth, 20)) + "[e\(index)] \(node.role)"
            if !node.label.isEmpty { line += " \"\(node.label)\"" }
            if !node.value.isEmpty && node.value != node.label { line += " = \"\(node.value)\"" }
            if node.focused { line += " *foco*" }
            if !node.enabled { line += " (desabilitado)" }
            if frames && node.frame.width > 0 { line += " @\(Int(node.frame.midX)),\(Int(node.frame.midY))" }
            lines.append(line)
        }
        if snapshot.truncated { lines.append("… árvore cortada no limite de nós; use max_nodes ou leia uma parte com find") }
        return lines.joined(separator: "\n")
    }

    func element(_ ref: String) throws -> Node {
        guard let snapshot = lastSnapshot else { throw AgentError("nenhuma leitura feita ainda: chame read antes") }
        guard ref.hasPrefix("e"), let index = Int(ref.dropFirst()), snapshot.nodes.indices.contains(index) else {
            throw AgentError("elemento \(ref) não existe na última leitura")
        }
        return snapshot.nodes[index]
    }

    func windowList(_ appQuery: String?) throws -> [JSON] {
        let apps = appQuery == nil ? NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular } : [try resolveApp(appQuery)]
        var out: [JSON] = []
        for app in apps {
            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 0.5)
            for (index, window) in windows(of: root).enumerated() {
                guard let frame = frameOf(window) else { continue }
                out.append([
                    "app": app.localizedName ?? "?",
                    "index": index,
                    "title": stringAttr(window, kAXTitleAttribute) ?? "",
                    "x": Int(frame.minX), "y": Int(frame.minY), "width": Int(frame.width), "height": Int(frame.height),
                    "minimized": (attrBool(window, kAXMinimizedAttribute) ?? false)
                ])
            }
        }
        return out
    }

    func placeWindow(app appQuery: String?, index: Int, frame: CGRect) throws -> CGRect {
        let app = try resolveApp(appQuery)
        let root = AXUIElementCreateApplication(app.processIdentifier)
        let list = windows(of: root)
        guard list.indices.contains(index) else { throw AgentError("\(app.localizedName ?? "app") não tem janela \(index)") }
        let window = list[index]
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanFalse)
        var origin = frame.origin
        var size = frame.size
        for _ in 0..<5 {
            if let extent = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, extent) }
            usleep(80_000)
            if let position = AXValueCreate(.cgPoint, &origin) { AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position) }
            usleep(150_000)
            if let extent = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, extent) }
            usleep(120_000)
            if let current = frameOf(window), abs(current.minX - frame.minX) < 4, abs(current.minY - frame.minY) < 4,
               abs(current.width - frame.width) < 8, abs(current.height - frame.height) < 8 { break }
        }
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        return frameOf(window) ?? frame
    }

    func menuItems(app appQuery: String?, path: [String]) throws -> [String] {
        let app = try resolveApp(appQuery)
        let root = AXUIElementCreateApplication(app.processIdentifier)
        guard let bar = elementAttr(root, kAXMenuBarAttribute) else { throw AgentError("app sem barra de menus") }
        var current = bar
        for title in path {
            guard let next = menuChild(current, title) else { throw AgentError("menu não encontrado: \(title). Opções: \(menuTitles(current).joined(separator: " | "))") }
            current = next
        }
        return menuTitles(current)
    }

    func pressMenu(app appQuery: String?, path: [String]) throws {
        let app = try resolveApp(appQuery)
        let root = AXUIElementCreateApplication(app.processIdentifier)
        guard let bar = elementAttr(root, kAXMenuBarAttribute) else { throw AgentError("app sem barra de menus") }
        var current = bar
        for title in path {
            guard let next = menuChild(current, title) else { throw AgentError("menu não encontrado: \(title). Opções: \(menuTitles(current).joined(separator: " | "))") }
            current = next
        }
        guard AXUIElementPerformAction(current, kAXPressAction as CFString) == .success else { throw AgentError("não consegui acionar \(path.last ?? "")") }
    }

    private func menuEntries(_ element: AXUIElement) -> [AXUIElement] {
        var out: [AXUIElement] = []
        for child in children(of: element) {
            let role = stringAttr(child, kAXRoleAttribute) ?? ""
            if role == kAXMenuRole { out += children(of: child) } else { out.append(child) }
        }
        return out
    }

    private func menuTitles(_ element: AXUIElement) -> [String] {
        menuEntries(element).compactMap { stringAttr($0, kAXTitleAttribute) }.filter { !$0.isEmpty }
    }

    private func menuChild(_ element: AXUIElement, _ title: String) -> AXUIElement? {
        let entries = menuEntries(element)
        let wanted = title.lowercased()
        return entries.first { (stringAttr($0, kAXTitleAttribute) ?? "").lowercased() == wanted }
            ?? entries.first { (stringAttr($0, kAXTitleAttribute) ?? "").lowercased().contains(wanted) }
    }

    func press(_ node: Node) -> Bool {
        let actions = actionNames(node.element)
        for action in [kAXPressAction, kAXConfirmAction, kAXPickAction, "AXOpen"] where actions.contains(action) {
            if AXUIElementPerformAction(node.element, action as CFString) == .success { return true }
        }
        return false
    }

    func showMenu(_ node: Node) -> Bool {
        AXUIElementPerformAction(node.element, kAXShowMenuAction as CFString) == .success
    }

    func focus(_ node: Node) -> Bool {
        AXUIElementSetAttributeValue(node.element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
    }

    func setValue(_ node: Node, _ text: String) -> Bool {
        AXUIElementSetAttributeValue(node.element, kAXValueAttribute as CFString, text as CFString) == .success
    }

    func liveLabel(_ node: Node) -> String {
        let title = clean(stringAttr(node.element, kAXTitleAttribute))
        if !title.isEmpty { return title }
        let desc = clean(stringAttr(node.element, kAXDescriptionAttribute))
        if !desc.isEmpty { return desc }
        var raw: CFTypeRef?
        AXUIElementCopyAttributeValue(node.element, kAXChildrenAttribute as CFString, &raw)
        let children = (raw as? [AXUIElement]) ?? []
        if !children.isEmpty { return collectText(children, budget: 25, limit: 120) }
        return clean(stringAttr(node.element, kAXValueAttribute))
    }

    func checkExpected(_ node: Node, _ step: JSON) throws {
        guard let expected = step["expect"] as? String, !expected.isEmpty else { return }
        let fold = { (text: String) in text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).trimmingCharacters(in: .whitespacesAndNewlines) }
        let live = fold(liveLabel(node))
        let want = fold(expected)
        if live.isEmpty || live.contains(want) || want.contains(live) { return }
        throw AgentError("alvo mudou: esperava \"\(expected)\", agora \"\(liveLabel(node))\"")
    }

    func currentFrame(_ node: Node) -> CGRect {
        frameOf(node.element) ?? node.frame
    }

    func raise(_ app: NSRunningApplication) {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        if let window = elementAttr(root, kAXFocusedWindowAttribute) ?? elementAttr(root, kAXMainWindowAttribute) {
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        }
    }

    func frontSignature() -> String {
        guard let app = NSWorkspace.shared.frontmostApplication else { return "|" }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.3)
        let title = elementAttr(root, kAXFocusedWindowAttribute).flatMap { stringAttr($0, kAXTitleAttribute) } ?? ""
        return (app.localizedName ?? "") + "|" + title
    }

    func focusedWindowFrame(_ app: NSRunningApplication) -> CGRect? {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 1)
        guard let window = elementAttr(root, kAXFocusedWindowAttribute) ?? elementAttr(root, kAXMainWindowAttribute) else { return nil }
        return frameOf(window)
    }

    private func fetch(_ element: AXUIElement) -> [Any?] {
        var raw: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(element, attributeNames as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &raw)
        guard status == .success, let array = raw as? [AnyObject] else { return Array(repeating: nil, count: attributeNames.count) }
        return array.map { item -> Any? in
            if CFGetTypeID(item) == AXValueGetTypeID() && AXValueGetType(item as! AXValue) == .axError { return nil }
            return item
        }
    }

    private func collectText(_ elements: [AXUIElement], budget: Int, limit: Int) -> String {
        var parts: [String] = []
        var remaining = budget
        func go(_ list: [AXUIElement]) {
            for element in list {
                if remaining <= 0 { return }
                remaining -= 1
                let values = fetch(element)
                let role = shortRole((values[A.role.rawValue] as? String) ?? "", subrole: (values[A.subrole.rawValue] as? String) ?? "")
                if role == "text" || role == "heading" {
                    let text = clean((values[A.value.rawValue] as? String) ?? (values[A.title.rawValue] as? String))
                    if !text.isEmpty { parts.append(text) }
                } else if role == "image" {
                    let text = clean(values[A.description.rawValue] as? String)
                    if !text.isEmpty { parts.append(text) }
                }
                if let children = values[A.children.rawValue] as? [AXUIElement] { go(children) }
            }
        }
        go(elements)
        let joined = parts.joined(separator: " ")
        return joined.count > limit ? String(joined.prefix(limit)) + "…" : joined
    }

    private func windows(of root: AXUIElement) -> [AXUIElement] {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &raw) == .success else { return [] }
        return (raw as? [AXUIElement]) ?? []
    }

    private func actionNames(_ element: AXUIElement) -> [String] {
        var raw: CFArray?
        guard AXUIElementCopyActionNames(element, &raw) == .success else { return [] }
        return (raw as? [String]) ?? []
    }
}

func elementAttr(_ element: AXUIElement, _ name: String) -> AXUIElement? {
    var raw: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &raw) == .success, let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
    return (raw as! AXUIElement)
}

func attrBool(_ element: AXUIElement, _ name: String) -> Bool? {
    var raw: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &raw) == .success else { return nil }
    return raw as? Bool
}

func stringAttr(_ element: AXUIElement, _ name: String) -> String? {
    var raw: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &raw) == .success else { return nil }
    return raw as? String
}

func frameOf(_ element: AXUIElement) -> CGRect? {
    var position: CFTypeRef?
    var size: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
          AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success else { return nil }
    let frame = rect(position: position, size: size)
    return frame.width > 0 ? frame : nil
}

private func rect(position: Any?, size: Any?) -> CGRect {
    var point = CGPoint.zero
    var extent = CGSize.zero
    if let position, CFGetTypeID(position as CFTypeRef) == AXValueGetTypeID() { AXValueGetValue(position as! AXValue, .cgPoint, &point) }
    if let size, CFGetTypeID(size as CFTypeRef) == AXValueGetTypeID() { AXValueGetValue(size as! AXValue, .cgSize, &extent) }
    return CGRect(origin: point, size: extent)
}

private func shortRole(_ role: String, subrole: String) -> String {
    switch subrole {
    case "AXSecureTextField": return "password"
    case "AXSearchField": return "searchfield"
    case "AXSwitch": return "switch"
    case "AXTabButton": return "tab"
    default: break
    }
    switch role {
    case "AXStaticText": return "text"
    case "AXTextField": return "textfield"
    case "AXTextArea": return "textarea"
    case "AXCheckBox": return "checkbox"
    case "AXRadioButton": return "radio"
    case "AXPopUpButton": return "popupbutton"
    case "AXComboBox": return "combobox"
    case "AXMenuItem": return "menuitem"
    case "AXMenuButton": return "menubutton"
    case "AXMenuBarItem": return "menubaritem"
    case "AXDisclosureTriangle": return "disclosure"
    case "AXWebArea": return "webarea"
    case "AXScrollArea": return "scrollarea"
    case "AXTabGroup": return "tabgroup"
    case "AXValueIndicator": return "valueindicator"
    case "AXProgressIndicator": return "progress"
    case "AXDockItem": return "dockitem"
    case "AXColorWell": return "colorwell"
    default:
        let trimmed = role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
        return trimmed.lowercased()
    }
}

private func clean(_ text: String?) -> String {
    guard let text else { return "" }
    let collapsed = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    return collapsed.count > 300 ? String(collapsed.prefix(300)) + "…" : collapsed
}

private func hasValue(_ raw: Any?) -> Bool {
    if let text = raw as? String { return !text.isEmpty }
    return false
}

private func urlString(_ raw: Any) -> String? {
    if let url = raw as? URL { return url.absoluteString }
    if let url = raw as? NSURL { return url.absoluteString }
    return nil
}

private func describeValue(_ raw: Any?, role: String, max: Int) -> String {
    guard let raw else { return "" }
    if let text = raw as? String {
        if role == "textarea" {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count <= max { return trimmed }
            let half = max / 2
            return String(trimmed.prefix(half)) + "\n…[\(trimmed.count - max) caracteres omitidos]…\n" + String(trimmed.suffix(half))
        }
        return clean(text)
    }
    if let number = raw as? NSNumber {
        if ["checkbox", "radio", "switch", "disclosure"].contains(role) { return number.intValue == 0 ? "desmarcado" : "marcado" }
        return number.stringValue
    }
    return ""
}

func children(of element: AXUIElement) -> [AXUIElement] {
    var raw: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &raw) == .success else { return [] }
    return (raw as? [AXUIElement]) ?? []
}
