import AppKit
import ServiceManagement

let spec = TargetSpec()

// MARK: - Command line (no UI): HDRLock --status | --apply | --list

func runCLI(_ args: [String]) -> Int32 {
    if args.first == "--login" {
        let s = SMAppService.mainApp.status
        print("Abrir no login:", s == .enabled ? "ativo" : s == .requiresApproval ? "precisa de aprovação em Definições ▸ Geral ▸ Itens de início" : "inativo")
        return 0
    }
    let displays = Display.externals()
    if displays.isEmpty { print("Nenhum ecrã externo ativo."); return 1 }
    switch args.first {
    case "--status":
        for d in displays {
            print("\(d.name) [id \(d.id)]: \(d.currentLabel)  HDR=\(d.hdrEnabled)  ok=\(d.isOK(spec))")
        }
        return 0
    case "--list":
        for d in displays {
            guard let o = d.outputModes() else { print("\(d.name): sem modos"); continue }
            print("\(d.name):")
            for (i, m) in o.modes.enumerated() { print(i == o.current ? "  *" : "   ", i, m, m == spec.link ? "<- alvo" : "") }
        }
        return 0
    case "--apply":
        var rc: Int32 = 0
        for d in displays {
            let r = d.apply(spec)
            print("\(d.name): \(r)")
            if case .failed = r { rc = 1 }; if case .unavailable = r { rc = 1 }
        }
        return rc
    default:
        print("uso: HDRLock [--status | --list | --apply]")
        return 2
    }
}

let cliArgs = Array(CommandLine.arguments.dropFirst()).filter { $0.hasPrefix("--") }
if !cliArgs.isEmpty { exit(runCLI(cliArgs)) }

// MARK: - Menu bar app

final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private var pending: DispatchWorkItem?
    private var attempts = 0
    private var lastMessage = "A iniciar…"
    private var timer: Timer?
    private var recentChanges: [Date] = []
    private let defaults = UserDefaults.standard

    private var keepEnforced: Bool {
        get { defaults.object(forKey: "keepEnforced") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "keepEnforced") }
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        menu.delegate = self
        item.menu = menu
        setIcon(ok: nil)

        // First launch: register as login item.
        if !defaults.bool(forKey: "didSetupLoginItem") {
            try? SMAppService.mainApp.register()
            defaults.set(true, forKey: "didSetupLoginItem")
        }

        CGDisplayRegisterReconfigurationCallback({ _, flags, _ in
            guard !flags.contains(.beginConfigurationFlag) else { return }
            DispatchQueue.main.async { (NSApp.delegate as? AppController)?.schedule(after: 2, reason: "reconfig") }
        }, nil)

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.schedule(after: 4, reason: "wake") }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.schedule(after: 3, reason: "screens wake") }
        ws.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.schedule(after: 3, reason: "session") }

        // Safety net: cheap check every 30 s, acts only if the mode drifted.
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            guard let self, self.keepEnforced else { self?.refreshIcon(); return }
            if Display.externals().contains(where: { !$0.isOK(spec) }) { self.schedule(after: 0, reason: "timer") }
            else { self.refreshIcon() }
        }

        // At login the display may still be coming up: start a little later.
        schedule(after: 3, reason: "launch")
    }

    // MARK: Enforcement

    func schedule(after delay: TimeInterval, reason: String, manual: Bool = false) {
        guard manual || keepEnforced else { refreshIcon(); return }
        if reason != "verify" { attempts = 0 }
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.applyNow() }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }

    private func applyNow() {
        attempts += 1
        if attempts > 6 { lastMessage = "Desisti após várias tentativas"; refreshIcon(); return }

        let displays = Display.externals()
        if displays.isEmpty {
            lastMessage = "Nenhum ecrã externo"
            refreshIcon()
            schedule(after: 5, reason: "verify")   // display may still be coming up
            return
        }
        // Guard against fighting another app (e.g. BetterDisplay) that keeps changing it back.
        recentChanges = recentChanges.filter { $0.timeIntervalSinceNow > -60 }
        if recentChanges.count >= 4 {
            lastMessage = "Outra app está a mudar o modo (BetterDisplay?). Pausa de 1 min."
            refreshIcon()
            recentChanges.removeAll()
            schedule(after: 60, reason: "cooldown")
            return
        }
        var changed = false
        var problems: [String] = []
        for d in displays {
            switch d.apply(spec) {
            case .changed: changed = true
            case .alreadySet: break
            case .unavailable: problems.append("\(d.name): modo indisponível nesta resolução/Hz")
            case .failed(let e): problems.append("\(d.name): erro \(e)")
            }
        }
        if changed { recentChanges.append(Date()); lastMessage = "Modo aplicado"; schedule(after: 3, reason: "verify") }
        else if !problems.isEmpty { lastMessage = problems.joined(separator: " · ") }
        else { lastMessage = "OK" }
        refreshIcon()
    }

    // MARK: UI

    private func refreshIcon() {
        let ds = Display.externals()
        setIcon(ok: ds.isEmpty ? nil : ds.allSatisfy { $0.isOK(spec) })
    }

    private func setIcon(ok: Bool?) {
        let name: String
        switch ok {
        case .some(true): name = "sun.max.fill"
        case .some(false): name = "sun.max.trianglebadge.exclamationmark"
        case .none: name = "sun.max"
        }
        let img = NSImage(systemSymbolName: name, accessibilityDescription: "HDR Lock")
            ?? NSImage(systemSymbolName: "sun.max", accessibilityDescription: "HDR Lock")
        img?.isTemplate = true
        item.button?.image = img
        item.button?.toolTip = "HDR Lock — \(spec.label)"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if !privateAPIsAvailable {
            let w = NSMenuItem(title: "⚠︎ Esta versão do macOS não é suportada", action: nil, keyEquivalent: "")
            w.isEnabled = false
            menu.addItem(w)
        }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let header = NSMenuItem(title: "HDR Lock \(version) · alvo: \(spec.label)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        let ds = Display.externals()
        if ds.isEmpty {
            let i = NSMenuItem(title: "Nenhum ecrã externo ativo", action: nil, keyEquivalent: ""); i.isEnabled = false
            menu.addItem(i)
        }
        for d in ds {
            let mark = d.isOK(spec) ? "✓" : "✗"
            let i = NSMenuItem(title: "\(mark) \(d.name): \(d.currentLabel)", action: nil, keyEquivalent: "")
            i.isEnabled = false
            menu.addItem(i)
        }
        if lastMessage != "OK" {
            let m = NSMenuItem(title: lastMessage, action: nil, keyEquivalent: ""); m.isEnabled = false
            menu.addItem(m)
        }
        menu.addItem(.separator())

        let apply = NSMenuItem(title: "Aplicar agora", action: #selector(applyClicked), keyEquivalent: "a")
        apply.target = self
        menu.addItem(apply)

        let keep = NSMenuItem(title: "Manter automaticamente", action: #selector(toggleKeep), keyEquivalent: "")
        keep.target = self
        keep.state = keepEnforced ? .on : .off
        menu.addItem(keep)

        let login = NSMenuItem(title: "Abrir no login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Sair", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    @objc private func applyClicked() { schedule(after: 0, reason: "manual", manual: true) }

    @objc private func toggleKeep() {
        keepEnforced.toggle()
        if keepEnforced { schedule(after: 0, reason: "keep on") }
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            let a = NSAlert(); a.messageText = "Não foi possível alterar o arranque no login"
            a.informativeText = error.localizedDescription; a.runModal()
        }
    }
}

let app = NSApplication.shared
let controller = AppController()
app.delegate = controller
app.setActivationPolicy(.accessory)
app.run()
