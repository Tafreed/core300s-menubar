import AppKit

/// The parts of the dashboard's /api/status that the menu bar uses.
struct Status: Decodable {
    struct Reading: Decodable {
        let ts: Double
        let is_on: Bool
        let mode: String
        let fan_step: Int?
        let pm25: Int?
        let aqi: Int?
        let aq_name: String?
        let filter_life: Int?
    }
    let auth: String
    let refresh_seconds: Double
    let online: Bool?
    let error: String?
    let reading: Reading?

    /// The last reading, unless the purifier is offline or it is too old to call current.
    func current(at now: Date = Date()) -> Reading? {
        guard auth == "signed_in", online == true, let reading,
              now.timeIntervalSince1970 - reading.ts < 180 else { return nil }
        return reading
    }
}

/// The numbers that can appear in the menu bar, in the order they appear.
enum Metric: String, CaseIterable {
    case aqi = "AQI", pm25 = "PM2.5", fan = "Fan", filter = "Filter life"

    var symbol: String {
        switch self {
        case .aqi: return "leaf" // clean air
        case .pm25: return "aqi.medium" // fine particles
        case .fan: return "fan"
        case .filter: return "air.purifier"
        }
    }

    private static let key = "menuBarMetrics"

    static func chosen(in defaults: UserDefaults = .standard) -> Set<Metric> {
        guard let names = defaults.stringArray(forKey: key) else { return [.aqi, .pm25, .fan] }
        return Set(names.compactMap(Metric.init))
    }

    func toggle(in defaults: UserDefaults = .standard) {
        let now = Metric.chosen(in: defaults).symmetricDifference([self])
        defaults.set(now.map(\.rawValue), forKey: Metric.key)
    }
}

/// What the menu bar and the menu say, for each state.
struct Display {
    /// Each part is an icon, with or without text.
    var parts: [(symbol: String, text: String)]
    var spoken: String
    var lines: [String]

    init(_ status: Status?, showing metrics: Set<Metric>, now: Date = Date()) {
        guard let status else {
            parts = [("fan", "")]
            spoken = "Air purifier: starting"
            lines = ["Starting…"]
            return
        }
        guard status.auth == "signed_in" else {
            parts = [("fan", "Sign in")]
            spoken = "Air purifier: sign in needed"
            lines = [status.error ?? "Open the dashboard to sign in to VeSync."]
            return
        }
        // Not connected: just the icon, so old numbers never look current.
        guard let r = status.current(at: now) else {
            parts = [(status.online == false || status.error != nil ? "fan.slash" : "fan", "")]
            spoken = status.online == false ? "Air purifier not connected" : "Air purifier: no current reading"
            lines = [status.error ?? "Waiting for a reading…"]
            return
        }
        let fan: String
        if !r.is_on {
            fan = "Off"
        } else if r.mode == "auto" {
            fan = "Auto"
        } else {
            fan = [1: "Sleep", 2: "1", 3: "2", 4: "3"][r.fan_step ?? -1] ?? "–"
        }
        parts = []
        var words: [String] = []
        lines = []
        // While it is off the sensor value may be old, so leave it out.
        if r.is_on, let pm = r.pm25, let aqi = r.aqi {
            if metrics.contains(.aqi) { parts.append((Metric.aqi.symbol, String(aqi))); words.append("AQI \(aqi)") }
            if metrics.contains(.pm25) { parts.append((Metric.pm25.symbol, String(pm))); words.append("PM2.5 \(pm)") }
            lines.append("AQI \(aqi)  ·  PM2.5 \(pm) µg/m³")
        }
        if metrics.contains(.fan) { parts.append((Metric.fan.symbol, fan)); words.append("Fan \(fan)") }
        if metrics.contains(.filter), let filter = r.filter_life {
            parts.append((Metric.filter.symbol, "\(filter)%"))
            words.append("Filter \(filter)%")
        }
        // Something must stay in the menu bar, or there would be no way back to the menu.
        if parts.isEmpty { parts = [("fan", "")]; words = ["Air purifier"] }
        spoken = words.joined(separator: ", ")
        lines.append("Fan: \(Int(fan) == nil ? fan : "Speed \(fan)")")
        if let filter = r.filter_life { lines.append("Filter \(filter)%") }
        let age = max(0, Int(now.timeIntervalSince1970 - r.ts))
        lines.append(age < 60 ? "Updated \(age) s ago" : "Updated \(age / 60) min ago")
        if let error = status.error { lines.append(error) }
    }

    /// Changes only when the menu bar would look different.
    var key: String { parts.map { $0.symbol + $0.text }.joined(separator: "|") }

    /// Drawn as one template image, so macOS colors it for light, dark and highlighted menu bars.
    func image() -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
        let height: CGFloat = 18
        let items = parts.map { part -> (NSImage?, NSAttributedString) in
            let symbol = NSImage(systemSymbolName: part.symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(config)
            return (symbol, NSAttributedString(string: part.text, attributes: [.font: font]))
        }
        let inner: CGFloat = 2, outer: CGFloat = 6
        func width(_ item: (NSImage?, NSAttributedString)) -> CGFloat {
            let gap = item.0 != nil && item.1.length > 0 ? inner : 0
            return (item.0?.size.width ?? 0) + gap + item.1.size().width
        }
        let total = items.map(width).reduce(0, +) + outer * CGFloat(items.count - 1)
        let image = NSImage(size: NSSize(width: ceil(total), height: height), flipped: false) { _ in
            var x: CGFloat = 0
            for item in items {
                let t = item.1.size()
                if let symbol = item.0 {
                    let s = symbol.size
                    symbol.draw(in: NSRect(x: x, y: (height - s.height) / 2, width: s.width, height: s.height))
                }
                let end = x + width(item)
                item.1.draw(at: NSPoint(x: end - t.width, y: (height - t.height) / 2))
                x = end + outer
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
