// Checks the menu bar text and drives the real menu code, with made-up readings and no network.
// Run with ../test.sh. It keeps its own settings, separate from the app's.
import AppKit

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok  " : "FAIL", what)
    if !ok { failures += 1 }
}

let now = Date()
func status(auth: String = "signed_in", online: Bool = true, error: String? = nil, age: Double = 5,
            on: Bool = true, mode: String = "auto", step: Int? = 4) -> Status {
    let reading: [String: Any?] = ["ts": now.timeIntervalSince1970 - age, "is_on": on, "mode": mode, "fan_step": step,
                                   "pm25": 26, "aqi": 82, "aq_name": "Good", "filter_life": 32]
    let json: [String: Any?] = ["auth": auth, "online": online, "error": error, "refresh_seconds": 43, "reading": reading.mapValues { $0 ?? NSNull() }]
    return try! JSONDecoder().decode(Status.self, from: JSONSerialization.data(withJSONObject: json.mapValues { $0 ?? NSNull() }))
}
func text(_ status: Status?, _ metrics: Set<Metric> = [.aqi, .pm25, .fan]) -> String {
    Display(status, showing: metrics, now: now).parts.map { "\($0.symbol):\($0.text)" }.joined(separator: " ")
}

// What each state shows
check(text(status()) == "leaf:82 aqi.medium:26 fan:Auto", "auto mode shows Auto, not a speed")
check(text(status(mode: "manual")) == "leaf:82 aqi.medium:26 fan:3", "manual mode shows the speed")
check(text(status(mode: "sleep", step: 1)) == "leaf:82 aqi.medium:26 fan:Sleep", "sleep mode")
check(text(status(mode: "manual", step: nil)) == "leaf:82 aqi.medium:26 fan:–", "unknown speed")
check(text(status(on: false, step: 0)) == "fan:Off", "off hides the sensor values")
check(text(status(online: false), Set(Metric.allCases)) == "fan.slash:", "not connected hides everything")
check(text(status(error: "outage", age: 100)) == text(status()), "a short outage keeps the last reading")
check(text(status(error: "outage", age: 900)) == "fan.slash:", "a long outage hides it")
check(text(status(auth: "signed_out")) == "fan:Sign in", "signed out")
check(text(nil) == "fan:", "starting")

// Every choice of metrics
for bits in 0..<(1 << Metric.allCases.count) {
    let chosen = Set(Metric.allCases.enumerated().filter { bits >> $0.offset & 1 == 1 }.map(\.element))
    let parts = Display(status(), showing: chosen, now: now).parts.map(\.symbol)
    let expected = chosen.isEmpty ? ["fan"] : Metric.allCases.filter(chosen.contains).map(\.symbol)
    check(parts == expected, "chosen: \(Metric.allCases.filter(chosen.contains).map(\.rawValue))")
}
check((Metric.allCases.map(\.symbol) + ["fan.slash"]).allSatisfy {
    NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil
}, "every icon exists")

// The menu
_ = NSApplication.shared
let settings = "menuBarMetrics"
UserDefaults.standard.removeObject(forKey: settings)
let app = App()
app.status = status()
func submenu() -> NSMenu {
    app.menuWillOpen(app.menu)
    defer { app.menuDidClose(app.menu) }
    return app.menu.items.first { $0.title == "Show in Menu Bar" }!.submenu!
}
func ticked() -> [String] { submenu().items.filter { $0.state == .on }.map(\.title) }
check(ticked() == ["AQI", "PM2.5", "Fan"], "default choices")
submenu().performActionForItem(at: 0)
submenu().performActionForItem(at: 3)
check(ticked() == ["PM2.5", "Fan", "Filter life"], "clicking changes the choices")
for i in 1...3 { submenu().performActionForItem(at: i) }
check(ticked().isEmpty, "choosing nothing is remembered")
UserDefaults.standard.removeObject(forKey: settings)

print(failures == 0 ? "All passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
