import AppKit
import Combine

/// The numbers that can appear in the menu bar, in the order they appear.
enum Metric: String, CaseIterable, Identifiable {
    case aqi = "AQI", pm25 = "PM2.5", fan = "Fan", filter = "Filter life"
    static let key = "menuBarMetrics"
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .aqi: return "leaf" // clean air
        case .pm25: return "aqi.medium" // fine particles
        case .fan: return "fan"
        case .filter: return "air.purifier"
        }
    }

    static var chosen: Set<Metric> {
        guard let names = UserDefaults.standard.stringArray(forKey: key) else { return [.aqi, .pm25, .fan] }
        return Set(names.compactMap(Metric.init))
    }

    static func toggle(_ metric: Metric) {
        UserDefaults.standard.set(chosen.symmetricDifference([metric]).map(\.rawValue), forKey: key)
    }
}

/// What the menu bar and its menu say, for each state.
struct Display {
    var parts: [(symbol: String, text: String)]
    var spoken: String
    var lines: [String]

    @MainActor
    init(_ monitor: Monitor, showing metrics: Set<Metric>, now: Date = Date()) {
        switch monitor.phase {
        case .signedOut, .needsCode:
            parts = [("fan", "Sign in")]
            spoken = "Core 300S, sign in needed"
            lines = [monitor.problem ?? "Sign in to see your purifier"]
            return
        case .signedIn: break
        }
        // Not connected: just the icon, so old numbers never look current.
        guard let r = monitor.current(at: now) else {
            let trouble = monitor.connected == false || monitor.problem != nil
            parts = [(trouble ? "fan.slash" : "fan", "")]
            spoken = trouble ? "Air purifier not connected" : "Air purifier, waiting for a reading"
            lines = [monitor.problem ?? "Waiting for a reading…"]
            return
        }
        let fan: String
        if !r.isOn {
            fan = "Off"
        } else if r.mode == .manual {
            fan = r.speed.map(String.init) ?? "–"
        } else {
            fan = r.mode.title
        }
        parts = []
        lines = []
        var words: [String] = []
        // While it is off the sensor value may be old, so leave it out.
        if r.isOn, let pm = r.pm25, let aqi = r.aqi {
            if metrics.contains(.aqi) { parts.append((Metric.aqi.symbol, "\(aqi)")); words.append("AQI \(aqi)") }
            if metrics.contains(.pm25) { parts.append((Metric.pm25.symbol, "\(pm)")); words.append("PM2.5 \(pm)") }
            lines.append("AQI \(aqi)  ·  PM2.5 \(pm) µg/m³")
        }
        if metrics.contains(.fan) { parts.append((Metric.fan.symbol, fan)); words.append("Fan \(fan)") }
        if metrics.contains(.filter), let filter = r.filterLife {
            parts.append((Metric.filter.symbol, "\(filter)%"))
            words.append("Filter \(filter)%")
        }
        // Something must stay in the menu bar, or there would be no way back to the menu.
        if parts.isEmpty { parts = [("fan", "")]; words = ["Air purifier"] }
        spoken = words.joined(separator: ", ")
        lines.append("Fan: \(Int(fan) == nil ? fan : "Speed \(fan)")")
        if let filter = r.filterLife { lines.append("Filter \(filter)%") }
        lines.append(Self.age(of: r, now: now))
        if let problem = monitor.problem { lines.append(problem) }
    }

    static func age(of r: Reading, now: Date = Date()) -> String {
        let age = max(0, Int(now.timeIntervalSince(r.time)))
        return age < 60 ? "Updated \(age) s ago" : "Updated \(age / 60) min ago"
    }

    /// Changes only when the menu bar would look different.
    var key: String { parts.map { $0.symbol + $0.text }.joined(separator: "|") }

    /// Drawn as one template image, so macOS colors it for light, dark and highlighted menu bars.
    func image() -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
        let height: CGFloat = 18, inner: CGFloat = 2, outer: CGFloat = 6
        let items = parts.map { part in
            (NSImage(systemSymbolName: part.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config),
             NSAttributedString(string: part.text, attributes: [.font: font]))
        }
        func width(_ item: (NSImage?, NSAttributedString)) -> CGFloat {
            (item.0?.size.width ?? 0) + (item.0 != nil && item.1.length > 0 ? inner : 0) + item.1.size().width
        }
        let total = items.map(width).reduce(0, +) + outer * CGFloat(items.count - 1)
        let image = NSImage(size: NSSize(width: ceil(total), height: height), flipped: false) { _ in
            var x: CGFloat = 0
            for item in items {
                let t = item.1.size(), end = x + width(item)
                if let s = item.0 { s.draw(in: NSRect(x: x, y: (height - s.size.height) / 2, width: s.size.width, height: s.size.height)) }
                item.1.draw(at: NSPoint(x: end - t.width, y: (height - t.height) / 2))
                x = end + outer
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

@MainActor
final class MenuBar: NSObject, NSMenuDelegate {
    let menu = NSMenu()
    private let monitor: Monitor
    private let item: NSStatusItem
    private let openWindow: () -> Void
    private let openSettings: () -> Void
    private var shown = ""
    private var clock: Timer?
    private var changes: Set<AnyCancellable> = []

    init(_ monitor: Monitor, openWindow: @escaping () -> Void, openSettings: @escaping () -> Void) {
        self.monitor = monitor
        self.openWindow = openWindow
        self.openSettings = openSettings
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        monitor.objectWillChange.receive(on: RunLoop.main).sink { [weak self] in self?.show() }.store(in: &changes)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.show() }.store(in: &changes)
        show()
    }

    private func show() {
        if clock != nil { fill() }
        let display = Display(monitor, showing: Metric.chosen)
        guard display.key != shown else { return }
        shown = display.key
        item.button?.image = display.image()
        item.button?.setAccessibilityLabel(display.spoken)
    }

    func menuWillOpen(_: NSMenu) {
        menu.removeAllItems()
        fill()
        monitor.setWatching("menu", true)
        let clock = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.fill() } }
        RunLoop.main.add(clock, forMode: .common) // keeps going while the menu is open
        self.clock = clock
    }

    func menuDidClose(_: NSMenu) {
        clock?.invalidate()
        clock = nil
        monitor.setWatching("menu", false)
    }

    private func fill() {
        let lines = Display(monitor, showing: []).lines
        // Update in place: rebuilding an open menu would drop the highlighted row.
        if menu.items.count == lines.count + 6 {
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
        add("Open Core 300S", #selector(window))
        let metrics = NSMenuItem(title: "Show in Menu Bar", action: nil, keyEquivalent: "")
        metrics.submenu = NSMenu()
        for metric in Metric.allCases {
            let row = NSMenuItem(title: metric.rawValue, action: #selector(toggle), keyEquivalent: "")
            row.target = self
            row.representedObject = metric.rawValue
            row.image = NSImage(systemSymbolName: metric.symbol, accessibilityDescription: nil)
            row.state = Metric.chosen.contains(metric) ? .on : .off
            metrics.submenu!.addItem(row)
        }
        menu.addItem(metrics)
        add("Settings…", #selector(settings), ",")
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Core 300S", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func add(_ title: String, _ action: Selector, _ key: String = "") {
        let row = NSMenuItem(title: title, action: action, keyEquivalent: key)
        row.target = self
        menu.addItem(row)
    }

    @objc private func window() { openWindow() }
    @objc private func settings() { openSettings() }
    @objc private func toggle(_ row: NSMenuItem) {
        if let metric = (row.representedObject as? String).flatMap(Metric.init) { Metric.toggle(metric) }
        show()
    }
}
