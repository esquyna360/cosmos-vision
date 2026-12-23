import AppKit

let socketPath = NSHomeDirectory() + "/Library/Application Support/Cosmos Vision/agent.sock"

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let agent = Agent()
    var statusItem: NSStatusItem!
    var server: SocketServer!
    private var escape = DoubleEscape()
    var lastActivity = "nenhuma ação ainda"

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
        menu.addItem(withTitle: "Acessibilidade: \(ax ? "liberada" : "FALTANDO")", action: ax ? nil : #selector(openAccessibility), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Gravação de tela: \(screen ? "liberada" : "FALTANDO")", action: screen ? nil : #selector(openScreenRecording), keyEquivalent: "").target = self
        menu.addItem(.separator())
        let pause = menu.addItem(withTitle: agent.paused ? "Retomar agente" : "Pausar agente", action: #selector(togglePause), keyEquivalent: "p")
        pause.target = self
        let effects = menu.addItem(withTitle: Overlay.shared.enabled ? "Desligar efeitos na tela" : "Ligar efeitos na tela", action: #selector(toggleEffects), keyEquivalent: "e")
        effects.target = self
        let voice = menu.addItem(withTitle: Voice.shared.listening ? "Parar de ouvir (⌃⌥Espaço)" : "Ouvir comandos de voz (⌃⌥Espaço)", action: #selector(toggleVoice), keyEquivalent: "v")
        voice.target = self
        let modeNames = ["continuo": "Contínuo (ouve tudo)", "palavra": "Palavra de ativação (\"Cosmos, …\")", "segurar": "Segurar ⌃⌥Espaço para falar"]
        let mode = menu.addItem(withTitle: "Modo de escuta: \(modeNames[Settings.voiceMode] ?? Settings.voiceMode)", action: nil, keyEquivalent: "")
        let modes = NSMenu()
        for key in Settings.voiceModes {
            let item = modes.addItem(withTitle: modeNames[key] ?? key, action: #selector(chooseVoiceMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = key
            item.state = Settings.voiceMode == key ? .on : .off
        }
        mode.submenu = modes
        let mic = menu.addItem(withTitle: "Microfone: \(Voice.inputName())" + (Voice.shared.listening ? String(format: " · nível %.0f%%", min(100, Voice.shared.peak * 400)) : ""), action: nil, keyEquivalent: "")
        let choices = NSMenu()
        let system = choices.addItem(withTitle: "Padrão do sistema", action: #selector(chooseMic(_:)), keyEquivalent: "")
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
        let settings = choices.addItem(withTitle: "Ajustes de Som…", action: #selector(openSound), keyEquivalent: "")
        settings.target = self
        mic.submenu = choices
        menu.addItem(.separator())
        addChoices(to: menu, title: "Modelo: \(Settings.model == "auto" ? "automático (Sonnet 5.6)" : Settings.model)", options: Settings.models.map { ($0 == "auto" ? "Automático (Sonnet 5.6)" : $0.capitalized, $0) }, current: Settings.model, key: "model")
        addChoices(to: menu, title: "Esforço: \(Settings.effort)", options: Settings.efforts.map { ($0, $0) }, current: Settings.effort, key: "effort")
        addChoices(to: menu, title: "Aparência: \(Settings.panel == "icone" ? "ícone" : "painel completo")", options: [("Ícone flutuante", "icone"), ("Painel completo", "completo")], current: Settings.panel, key: "panel")
        let sizes: [(String, Double)] = [("Pequeno", 0.65), ("Médio", 0.8), ("Grande", 1.0), ("Enorme", 1.25)]
        addChoices(to: menu, title: String(format: "Tamanho do painel: %.0f%%", Settings.hudScale * 100), options: sizes.map { ($0.0, String($0.1)) }, current: String(Settings.hudScale), key: "hud_scale")
        menu.addItem(.separator())
        let demo = menu.addItem(withTitle: "Demonstrar efeitos", action: #selector(demo), keyEquivalent: "d")
        demo.target = self
        let last = menu.addItem(withTitle: "Última ação: \(lastActivity.prefix(60))", action: nil, keyEquivalent: "")
        last.isEnabled = false
        menu.addItem(.separator())
        menu.addItem(withTitle: "Sair", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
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
        Overlay.shared.say("\(sender.title) selecionado.", status: "configuração")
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
            overlay.say("Olá! Sou o Cosmos Vision. Quando eu estiver no controle, você vê a borda viva, o meu cursor e o que estou pensando aqui.")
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
            overlay.keys("digitando como um humano rápido", near: nil)
            overlay.say("Posso atravessar monitores, mirar em botões e narrar cada passo em tempo real.")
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

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
