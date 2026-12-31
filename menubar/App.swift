import AppKit
import ServiceManagement

/// Shows AQI and fan speed in the menu bar, using the dashboard's local server.
final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let base = URL(string: "http://127.0.0.1:\(ProcessInfo.processInfo.environment["CORE300S_PORT"] ?? "8300")")!
    private let resources = Bundle.main.resourceURL! // holds the server and its own copy of Python
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.urlCache = nil
        return URLSession(configuration: config)
    }()
    var status: Status?
    private var shown = ""
    private var failures = 0
    private var next: Timer? // the one pending check; nothing else runs while the menu is closed
    private var menuClock: Timer?
    private var menuOpen: Bool { menuClock != nil }
    private var server: Process?
    private let serverLeash = Pipe() // closes when this app ends, even in a crash, and the server stops
    private var lastLaunch = Date.distantPast

    func applicationDidFinishLaunching(_: Notification) {
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        // Start at login by default, once: after that it's the user's choice, here or in System Settings.
        if !UserDefaults.standard.bool(forKey: "loginItemOffered") {
            UserDefaults.standard.set(true, forKey: "loginItemOffered")
            setOpensAtLogin(true)
        }
        show()
        fetch()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(fetch), name: NSWorkspace.didWakeNotification, object: nil)
    }

    func applicationWillTerminate(_: Notification) {
        server?.terminate() // only ever the one this app started
    }

    /// Check again just after the server's next reading is due, or soon if there is nothing to show.
    private func scheduleNext() {
        let wait: TimeInterval
        if menuOpen {
            wait = 2
        } else if let status, let r = status.current() {
            wait = min(60, max(20, r.ts + status.refresh_seconds + 3 - Date().timeIntervalSince1970))
        } else {
            wait = status == nil && failures < 15 ? 2 : 30
        }
        next?.invalidate()
        let timer = Timer(timeInterval: wait, target: self, selector: #selector(fetch), userInfo: nil, repeats: false)
        timer.tolerance = wait / 5 // lets macOS batch this with other work
        RunLoop.main.add(timer, forMode: .common)
        next = timer
    }

    @objc private func fetch() {
        next?.invalidate()
        var url = URLComponents(url: base.appending(path: "api/status"), resolvingAgainstBaseURL: false)!
        if !menuOpen { url.queryItems = [URLQueryItem(name: "background", value: "1")] }
        session.dataTask(with: url.url!) { [weak self] data, _, _ in
            let status = data.flatMap { try? JSONDecoder().decode(Status.self, from: $0) }
            DispatchQueue.main.async { self?.received(status) }
        }.resume()
    }

    private func received(_ new: Status?) {
        if let new {
            failures = 0
            status = new
        } else {
            failures += 1
            status = nil
            startServer()
        }
        show()
        scheduleNext()
    }

    private func startServer() {
        guard server?.isRunning != true, Date().timeIntervalSince(lastLaunch) > 30 else { return }
        lastLaunch = Date()
        let process = Process()
        process.executableURL = resources.appending(path: "python/bin/python3.12")
        process.arguments = [resources.appending(path: "server/app.py").path, "--port", String(base.port!), "--exit-with-parent"]
        // Nothing may be written into the signed app, and the user's own Python setup must not leak in.
        process.environment = ProcessInfo.processInfo.environment
            .filter { !$0.key.hasPrefix("PYTHON") }
            .merging(["PYTHONDONTWRITEBYTECODE": "1", "PYTHONNOUSERSITE": "1"]) { $1 }
        process.standardInput = serverLeash.fileHandleForReading
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run(); server = process } catch { NSLog("Could not start the server: \(error)") }
    }

    private func show() {
        if menuOpen { fillMenu() }
        let display = Display(status, showing: Metric.chosen())
        guard display.key != shown else { return }
        shown = display.key
        item.button?.image = display.image()
        item.button?.setAccessibilityLabel(display.spoken)
    }

    // MARK: menu

    /// Opening the app again from Applications or Spotlight drops its menu down.
    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        item.button?.performClick(nil)
        return false
    }

    func menuWillOpen(_: NSMenu) {
        menu.removeAllItems()
        fillMenu()
        let clock = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.fillMenu() }
        RunLoop.main.add(clock, forMode: .common) // keeps going while the menu is open
        menuClock = clock
        fetch()
    }

    func menuDidClose(_: NSMenu) {
        menuClock?.invalidate()
        menuClock = nil
        scheduleNext()
    }

    private func fillMenu() {
        let lines = Display(status, showing: []).lines
        // Update in place: rebuilding an open menu would drop the highlighted row.
        if menu.items.count == lines.count + 5 {
            for (row, line) in zip(menu.items, lines) where row.title != line { row.title = line }
            return
        }
        menu.removeAllItems()
        for line in lines {
            let row = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            row.isEnabled = false
            menu.addItem(row)
        }
        menu.addItem(.separator())
        let open = NSMenuItem(title: "Open Dashboard", action: #selector(openDashboard), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        let metrics = NSMenuItem(title: "Show in Menu Bar", action: nil, keyEquivalent: "")
        metrics.submenu = NSMenu()
        for metric in Metric.allCases {
            let row = NSMenuItem(title: metric.rawValue, action: #selector(toggleMetric), keyEquivalent: "")
            row.target = self
            row.representedObject = metric.rawValue
            row.image = NSImage(systemSymbolName: metric.symbol, accessibilityDescription: nil)
            row.state = Metric.chosen().contains(metric) ? .on : .off
            metrics.submenu!.addItem(row)
        }
        menu.addItem(metrics)
        let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @objc private func toggleMetric(_ row: NSMenuItem) {
        (row.representedObject as? String).flatMap(Metric.init)?.toggle()
        show()
    }

    @objc private func toggleLogin() { setOpensAtLogin(SMAppService.mainApp.status != .enabled) }

    private func setOpensAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("Could not change Open at Login: \(error)")
        }
        menu.removeAllItems() // rebuilt with the new check mark next time it opens
        if on, SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    @objc private func openDashboard() { NSWorkspace.shared.open(base) }
}
