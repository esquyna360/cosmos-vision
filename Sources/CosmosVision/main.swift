import AppKit

let socketPath = NSHomeDirectory() + "/Library/Application Support/Cosmos Vision/agent.sock"

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let agent = Agent()
    var statusItem: NSStatusItem!
    var server: SocketServer!
    private var escape = DoubleEscape()
    var lastActivity = "-"

    func applicationDidFinishLaunching(_ notification: Notification) {
        Input.releaseHeldButtonOnTermination()
        signal(SIGPIPE, SIG_IGN)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "cursorarrow.rays", accessibilityDescription: "Cosmos Vision")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        agent.onActivity = { [weak self] line in
            DispatchQueue.main.async { self?.lastActivity = line }
        }
        FloatingIcon.shared.onClick = { Voice.shared.iconClicked() }
        FloatingIcon.shared.menu = { menu }
        Overlay.shared.setUp()
        NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            self?.watchEscape(event)
            let wanted: NSEvent.ModifierFlags = [.control, .option]
            let combo = event.modifierFlags.intersection([.control, .option, .command, .shift]) == wanted
            let hold = Settings.voiceMode == "segurar"
            switch event.type {
            case .keyDown where event.keyCode == 49 && combo:
                if event.isARepeat { return }
                DispatchQueue.main.async { hold ? Voice.shared.holdBegan() : Voice.shared.toggle() }
            case .keyUp where event.keyCode == 49 && hold:
                DispatchQueue.main.async { Voice.shared.holdEnded() }
            case .flagsChanged where hold && !combo:
                DispatchQueue.main.async { Voice.shared.holdEnded() }
            default:
                break
            }
        }
        Voice.shared.onChange = { [weak self] in
            DispatchQueue.main.async {
                FloatingIcon.shared.refresh()
                self?.statusItem.button?.image = NSImage(systemSymbolName: Voice.shared.listening ? "waveform.circle.fill" : "cursorarrow.rays", accessibilityDescription: "Cosmos Vision")
            }
        }
        server = SocketServer(path: socketPath) { [agent] cmd, args in try agent.handle(cmd, args) }
        do {
            try server.start()
            Brain.shared.start()
            if Settings.whisper { Parakeet.shared.loadIfDownloaded() }
            prepareAppsAsTheyComeForward()
        } catch {
            NSLog("Cosmos Vision: \(error)")
            NSApp.terminate(nil)
        }
        if !Accessibility.trusted { Accessibility.requestTrust() }
        if !ScreenReader.permitted { ScreenReader.requestPermission() }
    }

    private func watchEscape(_ event: NSEvent) {
        guard event.type == .keyDown, !event.isARepeat else { return }
        guard event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()) else { return }
        let modifiers = event.modifierFlags.intersection([.control, .option, .command, .shift])
        guard event.keyCode == 53, modifiers.isEmpty else { return escape.reset() }
        guard escape.pressed(at: event.timestamp * 1000) else { return }
        escape.reset()
        Halt.everythingIfActive()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let ax = Accessibility.trusted
        let screen = ScreenReader.permitted
        let granted = localized("liberada", "granted", "permitida")
        let missing = localized("FALTANDO", "MISSING", "FALTA")
        menu.addItem(withTitle: "\(localized("Acessibilidade", "Accessibility", "Accesibilidad")): \(ax ? granted : missing)", action: ax ? nil : #selector(openAccessibility), keyEquivalent: "").target = self
        menu.addItem(withTitle: "\(localized("Gravação de tela", "Screen recording", "Grabación de pantalla")): \(screen ? granted : missing)", action: screen ? nil : #selector(openScreenRecording), keyEquivalent: "").target = self
        menu.addItem(.separator())
        let pause = menu.addItem(withTitle: agent.paused ? localized("Retomar agente", "Resume agent", "Reanudar agente") : localized("Pausar agente", "Pause agent", "Pausar agente"), action: #selector(togglePause), keyEquivalent: "p")
        pause.target = self
        let effects = menu.addItem(withTitle: Overlay.shared.enabled ? localized("Desligar efeitos na tela", "Turn off screen effects", "Desactivar efectos en pantalla") : localized("Ligar efeitos na tela", "Turn on screen effects", "Activar efectos en pantalla"), action: #selector(toggleEffects), keyEquivalent: "e")
        effects.target = self
        let voice = menu.addItem(withTitle: Voice.shared.listening ? localized("Parar de ouvir (⌃⌥Espaço)", "Stop listening (⌃⌥Space)", "Dejar de escuchar (⌃⌥Espacio)") : localized("Ouvir comandos de voz (⌃⌥Espaço)", "Listen for voice commands (⌃⌥Space)", "Escuchar comandos de voz (⌃⌥Espacio)"), action: #selector(toggleVoice), keyEquivalent: "v")
        voice.target = self
        let modeNames = ["continuo": localized("Contínuo (ouve tudo)", "Continuous (hears everything)", "Continuo (escucha todo)"), "palavra": localized("Palavra de ativação (\"Cosmos, …\")", "Wake word (\"Cosmos, …\")", "Palabra de activación (\"Cosmos, …\")"), "segurar": localized("Segurar ⌃⌥Espaço para falar", "Hold ⌃⌥Space to talk", "Mantener ⌃⌥Espacio para hablar")]
        let mode = menu.addItem(withTitle: "\(localized("Modo de escuta", "Listening mode", "Modo de escucha")): \(modeNames[Settings.voiceMode] ?? Settings.voiceMode)", action: nil, keyEquivalent: "")
        let modes = NSMenu()
        for key in Settings.voiceModes {
            let item = modes.addItem(withTitle: modeNames[key] ?? key, action: #selector(chooseVoiceMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = key
            item.state = Settings.voiceMode == key ? .on : .off
        }
        mode.submenu = modes
        let mic = menu.addItem(withTitle: "\(localized("Microfone", "Microphone", "Micrófono")): \(Voice.inputName())" + (Voice.shared.listening ? String(format: " · %.0f%%", min(100, Voice.shared.peak * 400)) : ""), action: nil, keyEquivalent: "")
        let choices = NSMenu()
        let system = choices.addItem(withTitle: localized("Padrão do sistema", "System default", "Predeterminado del sistema"), action: #selector(chooseMic(_:)), keyEquivalent: "")
        system.target = self
        system.state = Voice.chosenUID == nil ? .on : .off
        choices.addItem(.separator())
        for input in Voice.inputs() {
            let item = choices.addItem(withTitle: input.name, action: #selector(chooseMic(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = input.uid
            item.state = Voice.chosenUID == input.uid ? .on : .off
        }
        choices.addItem(.separator())
        let settings = choices.addItem(withTitle: localized("Ajustes de Som…", "Sound Settings…", "Ajustes de Sonido…"), action: #selector(openSound), keyEquivalent: "")
        settings.target = self
        mic.submenu = choices
        menu.addItem(.separator())
        let iconName = localized("Ícone flutuante", "Floating icon", "Icono flotante")
        let panelName = localized("Painel completo", "Full panel", "Panel completo")
        let languageNames = ["auto": localized("Automático (idioma do Mac)", "Automatic (Mac language)", "Automático (idioma del Mac)"), "pt": "Português", "en": "English", "es": "Español"]
        addChoices(to: menu, title: "\(localized("Idioma", "Language", "Idioma")): \(languageNames[Settings.language] ?? "")", options: SpokenLanguage.choices.map { (languageNames[$0] ?? $0, $0) }, current: Settings.language, key: "language")
        addChoices(to: menu, title: "\(localized("Modelo", "Model", "Modelo")): \(Settings.model)", options: Settings.models.map { ($0 == "auto" ? "Auto (Sonnet 5.6)" : $0.capitalized, $0) }, current: Settings.model, key: "model")
        addChoices(to: menu, title: "\(localized("Esforço", "Effort", "Esfuerzo")): \(Settings.effort)", options: Settings.efforts.map { ($0, $0) }, current: Settings.effort, key: "effort")
        addChoices(to: menu, title: "\(localized("Aparência", "Appearance", "Apariencia")): \(Settings.panel == "icone" ? iconName : panelName)", options: [(iconName, "icone"), (panelName, "completo")], current: Settings.panel, key: "panel")
        let sizes: [(String, Double)] = [(localized("Pequeno", "Small", "Pequeño"), 0.65), (localized("Médio", "Medium", "Mediano"), 0.8), (localized("Grande", "Large", "Grande"), 1.0), (localized("Enorme", "Huge", "Enorme"), 1.25)]
        addChoices(to: menu, title: String(format: localized("Tamanho do painel: %.0f%%", "Panel size: %.0f%%", "Tamaño del panel: %.0f%%"), Settings.hudScale * 100), options: sizes.map { ($0.0, String($0.1)) }, current: String(Settings.hudScale), key: "hud_scale")
        menu.addItem(.separator())
        let demo = menu.addItem(withTitle: localized("Demonstrar efeitos", "Show the effects", "Mostrar los efectos"), action: #selector(demo), keyEquivalent: "d")
        demo.target = self
        let last = menu.addItem(withTitle: "\(localized("Última ação", "Last action", "Última acción")): \(lastActivity.prefix(60))", action: nil, keyEquivalent: "")
        last.isEnabled = false
        menu.addItem(.separator())
        menu.addItem(withTitle: localized("Sair", "Quit", "Salir"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    private func prepareAppsAsTheyComeForward() {
        let accessibility = agent.ax
        let queue = DispatchQueue(label: "cosmosvision.prepare")
        if let front = NSWorkspace.shared.frontmostApplication { queue.async { accessibility.prepare(front) } }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            queue.async { accessibility.prepare(app) }
        }
    }

    @objc func togglePause() {
        agent.paused.toggle()
        statusItem.button?.image = NSImage(systemSymbolName: agent.paused ? "pause.circle" : "cursorarrow.rays", accessibilityDescription: "Cosmos Vision")
    }

    private func addChoices(to menu: NSMenu, title: String, options: [(String, String)], current: String, key: String) {
        let parent = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (label, value) in options {
            let item = sub.addItem(withTitle: label, action: #selector(chooseSetting(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = [key, value]
            item.state = value == current ? .on : .off
        }
        parent.submenu = sub
    }

    @objc func chooseSetting(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2 else { return }
        let value: Any = pair[0] == "hud_scale" ? (Double(pair[1]) ?? 0.8) : pair[1]
        try? Settings.apply([pair[0]: value])
        Overlay.shared.say("\(sender.title) ✓", status: localized("configuração", "settings", "configuración"))
    }

    @objc func chooseMic(_ sender: NSMenuItem) {
        Voice.shared.choose(uid: sender.representedObject as? String)
    }

    @objc func openSound() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension?input")!)
    }

    @objc func chooseVoiceMode(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        try? Settings.apply(["voice_mode": key])
    }

    @objc func toggleVoice() {
        Voice.shared.toggle()
    }

    @objc func toggleEffects() {
        try? Settings.apply(["effects": !Overlay.shared.enabled])
    }

    @objc func demo() {
        DispatchQueue.global().async {
            let overlay = Overlay.shared
            overlay.say(localized("Olá! Sou o Cosmos Vision. Você vê aqui o que estou fazendo.", "Hi! I am Cosmos Vision. You can see here what I am doing.", "¡Hola! Soy Cosmos Vision. Aquí ves lo que estoy haciendo."))
            let screens = NSScreen.screens
            let primaryHeight = screens.first?.frame.height ?? 0
            for screen in screens {
                let f = screen.frame
                let center = CGPoint(x: f.midX, y: primaryHeight - f.midY)
                Input.glide(to: center, duration: 0.9)
                overlay.highlight(CGRect(x: center.x - 120, y: center.y - 30, width: 240, height: 60), label: screen.localizedName)
                overlay.click(at: center)
                Thread.sleep(forTimeInterval: 0.9)
            }
            overlay.keys(localized("digitando", "typing", "escribiendo"), near: nil)
            overlay.say(localized("Posso atravessar monitores e mostrar cada passo.", "I can cross monitors and show each step.", "Puedo cruzar monitores y mostrar cada paso."))
        }
    }

    @objc func openAccessibility() {
        Accessibility.requestTrust()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc func openScreenRecording() {
        ScreenReader.requestPermission()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    func applicationWillTerminate(_ notification: Notification) {
        Input.releaseHeldButton()
        Brain.shared.stop()
        unlink(socketPath)
        Whisper.shared.stopServer()
    }
}

Setup.answerScreenCheckIfAsked()

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
