import AppKit
import ServiceManagement

let spec = TargetSpec()

// MARK: - Command line (no UI): HDRLock --status | --apply | --list

func runCLI(_ args: [String]) -> Int32 {
    if args.first == "--login" {
        let s = SMAppService.mainApp.status
        print(L("cli.login", s == .enabled ? L("cli.login.on") : s == .requiresApproval ? L("cli.login.approval") : L("cli.login.off")))
        return 0
    }
    let displays = Display.externals()
    if displays.isEmpty { print(L("menu.noExternal")); return 1 }
    switch args.first {
    case "--status":
        for d in displays {
            print("\(d.name) [id \(d.id)]: \(d.currentLabel)  HDR=\(d.hdrEnabled)  ok=\(d.isOK(spec))")
        }
        return 0
    case "--list":
        for d in displays {
            guard let o = d.outputModes() else { print(L("cli.noModes", d.name)); continue }
            print("\(d.name):")
            for (i, m) in o.modes.enumerated() { print(i == o.current ? "  *" : "   ", i, m, m == spec.link ? L("cli.target") : "") }
        }
        return 0
    case "--diagnose":
        for d in displays {
            print("\(d.name): \(d.currentLabel)")
            Diagnosis.report(for: d, spec: spec).forEach { print("  " + $0) }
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
        print(L("cli.usage"))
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
    private var lastMessage: String? = L("msg.starting")   // nil = all good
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

        // First launch: register as login item, once, and only from an Applications folder.
        // Run from the DMG or a build folder, registering would point login at that copy.
        // A bundle identifier has at most one login item, so this never adds a second one.
        let path = Bundle.main.bundlePath
        let installed = path.hasPrefix("/Applications/")
            || path.hasPrefix(NSHomeDirectory() + "/Applications/")
        if installed, !defaults.bool(forKey: "didSetupLoginItem") {
            if SMAppService.mainApp.status != .enabled { try? SMAppService.mainApp.register() }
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
        if attempts > 6 { lastMessage = L("msg.gaveUp"); refreshIcon(); return }

        let displays = Display.externals()
        if displays.isEmpty {
            lastMessage = L("menu.noExternal")
            refreshIcon()
            schedule(after: 5, reason: "verify")   // display may still be coming up
            return
        }
        // Guard against fighting another app (e.g. BetterDisplay) that keeps changing it back.
        recentChanges = recentChanges.filter { $0.timeIntervalSinceNow > -60 }
        if recentChanges.count >= 4 {
            lastMessage = L("msg.fighting")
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
            case .unavailable: problems.append(L("msg.unavailable", d.name))
            case .failed(let e): problems.append(L("msg.error", d.name, Int(e)))
            }
        }
        if changed { recentChanges.append(Date()); lastMessage = L("msg.applied"); schedule(after: 3, reason: "verify") }
        else if !problems.isEmpty { lastMessage = problems.joined(separator: " · ") }
        else { lastMessage = nil }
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
            let w = NSMenuItem(title: L("menu.unsupported"), action: nil, keyEquivalent: "")
            w.isEnabled = false
            menu.addItem(w)
        }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let header = NSMenuItem(title: L("menu.header", version, spec.label), action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        let ds = Display.externals()
        if ds.isEmpty {
            let i = NSMenuItem(title: L("menu.noExternal"), action: nil, keyEquivalent: ""); i.isEnabled = false
            menu.addItem(i)
        }
        for d in ds {
            let mark = d.isOK(spec) ? "✓" : "✗"
            let i = NSMenuItem(title: "\(mark) \(d.name): \(d.currentLabel)", action: nil, keyEquivalent: "")
            i.isEnabled = false
            menu.addItem(i)
            let reasons = Diagnosis.reasons(for: d, spec: spec)
            if !reasons.isEmpty {
                menu.addItem(infoItem(L("why.title"), bold: true))
                reasons.forEach { menu.addItem(infoItem("• " + $0)) }
            }
        }
        if let lastMessage {
            let m = NSMenuItem(title: lastMessage, action: nil, keyEquivalent: ""); m.isEnabled = false
            menu.addItem(m)
        }
        menu.addItem(.separator())

        let apply = NSMenuItem(title: L("menu.apply"), action: #selector(applyClicked), keyEquivalent: "a")
        apply.target = self
        menu.addItem(apply)

        let keep = NSMenuItem(title: L("menu.keep"), action: #selector(toggleKeep), keyEquivalent: "")
        keep.target = self
        keep.state = keepEnforced ? .on : .off
        menu.addItem(keep)

        let login = NSMenuItem(title: L("menu.login"), action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: L("menu.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    /// A disabled, word-wrapped menu line for explanations.
    private func infoItem(_ text: String, bold: Bool = false) -> NSMenuItem {
        var lines: [String] = [], line = ""
        for word in text.split(separator: " ") {
            if line.count + word.count > 58, !line.isEmpty { lines.append(line); line = "  " }
            line += (line.isEmpty || line == "  " ? "" : " ") + word
        }
        if !line.isEmpty { lines.append(line) }
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        item.attributedTitle = NSAttributedString(string: lines.joined(separator: "\n"), attributes: [
            .font: bold ? NSFont.menuFont(ofSize: 12).withTraits(.bold) : NSFont.menuFont(ofSize: 12),
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
        item.isEnabled = false
        return item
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
            let a = NSAlert(); a.messageText = L("alert.loginFailed")
            a.informativeText = error.localizedDescription; a.runModal()
        }
    }
}

private extension NSFont {
    func withTraits(_ t: NSFontDescriptor.SymbolicTraits) -> NSFont {
        NSFont(descriptor: fontDescriptor.withSymbolicTraits(t), size: pointSize) ?? self
    }
}

// Only one copy at a time: if HDR Lock is already running (started twice, or from the
// DMG and from Applications), keep that one and quit this one before showing an icon.
if NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
    .contains(where: { $0.processIdentifier != getpid() && !$0.isTerminated }) { exit(0) }

let app = NSApplication.shared
let controller = AppController()
app.delegate = controller
app.setActivationPolicy(.accessory)
app.run()
