import AppKit

var failures = 0
func check(_ ok: Bool, _ what: String) {
    if !ok { failures += 1 }
    print(ok ? "ok  " : "FAIL", what)
}

let base = FileManager.default.temporaryDirectory.appending(path: "core300s-tests-\(UUID().uuidString)")

@MainActor func monitor(_ name: String) -> Monitor {
    try! Monitor(folder: base.appending(path: name), configuration: FakeCloud.configuration, terminal: "test")
}
@MainActor func signedIn(_ name: String) async -> Monitor {
    FakeCloud.reset()
    let m = monitor(name)
    let problem = await m.signIn(email: "demo@example.com", password: FakeCloud.password)
    if problem != nil { check(false, "sign in for \(name): \(problem!)") }
    return m
}
func files(_ name: String) -> [URL] {
    try! FileManager.default.contentsOfDirectory(at: base.appending(path: name), includingPropertiesForKeys: nil)
}
func permissions(_ url: URL) -> Int { try! FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as! Int }

func testNumbers() {
    let expected = [0: 0, 9: 50, 26: 82, 35: 99, 55: 149, 125: 200, 225: 300, 325: 499, 900: 500]
    check(expected.allSatisfy { AQI(pm25: $0.key).value == $0.value }, "AQI matches the EPA scale")
    let kinds: [(Int, Reply.Kind)] = [(0, .ok), (11, .offline), (4_041_004, .offline), (-11_300_027, .offline), (-11_201_022, .wrongPassword),
        (-11_257_000, .codeNeeded), (-11_231_000, .wrongCode), (-11_260_022, .otherRegion), (-11_260_001, .other), (-11_001_022, .signedOut),
        (-11_003_000, .tooMany), (-16_906_086, .tooMany), (-11_252_000, .codeExpired), (77, .other)]
    check(kinds.allSatisfy { Reply(code: $0.0, result: [:]).kind == $0.1 }, "VeSync's error codes are recognized")
}

func testHistory() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func add(_ h: History, _ ago: Double, on: Bool = true, pm: Int = 10, rating: Reading.Rating = .excellent, id: String = "d") {
        h.add(Reading(time: now.addingTimeInterval(-ago), isOn: on, mode: .manual, speed: 1, pm25: pm, rating: rating, filterLife: 90), purifier: id)
    }
    let h = try History(path: ":memory:", typicalGap: 60)
    for i in 0..<10 { add(h, 3000 - Double(i) * 60) } // 10 minutes on at 10
    for i in 0..<5 { add(h, 1200 - Double(i) * 60, on: false, pm: 500) } // after a gap, 5 minutes off with a silly reading
    for i in 0..<10 { add(h, 900 - Double(i) * 60, pm: 30, rating: .moderate) } // 10 minutes on at 30
    let s = h.summary(.hour, purifier: "d", now: now)
    check(s.recordedSeconds == 1500 && s.onSeconds == 1200, "gaps and off time are left out of the totals")
    check(s.average == 20 && s.peak?.value == 30 && s.peak?.time == now.addingTimeInterval(-900), "average and peak")
    check(s.ratingSeconds == [.excellent: 600, .moderate: 600], "time at each level")
    let uneven = try History(path: ":memory:", typicalGap: 60)
    add(uneven, 600)
    for i in 0..<6 { add(uneven, 540 - Double(i) * 10, pm: 40) }
    add(uneven, 480, on: false)
    check(uneven.summary(.hour, purifier: "d", now: now).average == 25, "live readings don't skew the average")
    check(h.summary(.month, purifier: "other", now: now).average == nil, "an empty history is fine")
    let nasty = "x'; DROP TABLE samples; --"
    add(h, 5, id: nasty)
    check(h.count(purifier: nasty, since: .distantPast) == 1 && h.count(purifier: "d", since: .distantPast) == 25, "SQL in a device ID is just text")
    h.erase()
    check(h.count(purifier: "d", since: .distantPast) == 0, "erasing the history")
}

@MainActor func testSignIn() async {
    let m = await signedIn("signin")
    check(m.phase == .signedIn && m.connected == true && m.problem == nil, "signing in")
    check(m.purifier?.model == "Core300S" && m.purifier?.firmware == "1.0.0" && m.reading?.pm25 == 8 && m.reading?.filterLife == 72, "finds the Core 300S and reads it")
    check(abs((m.timerEnd ?? .distantPast).timeIntervalSinceNow - 5400) < 5, "reads the timer")
    for _ in 0..<5 { await m.poll() }
    check(Set(FakeCloud.questions) == ["getPurifierStatus", "getTimer"], "only ever reads, never sends a command")
    check(FakeCloud.requests.allSatisfy { $0.url.scheme == "https" && $0.url.host == "smartapi.vesync.com" }, "talks only to VeSync, over HTTPS")

    let token = base.appending(path: "signin/vesync_token.json")
    check(permissions(token) == 0o600 && permissions(base.appending(path: "signin")) == 0o700
        && permissions(base.appending(path: "signin/history.db")) == 0o600, "files are private to this user")
    let secrets = [FakeCloud.password, FakeCloud.requests[0].body["password"] as! String, "demo@example.com"].map { Data($0.utf8) }
    check(files("signin").allSatisfy { f in secrets.allSatisfy { try! Data(contentsOf: f).range(of: $0) == nil } }, "email, password and its hash are never saved")

    let again = monitor("signin")
    await again.poll()
    check(again.connected == true, "stays signed in after a restart")
    FakeCloud.tokens = []
    await again.poll()
    check(again.phase == .signedOut && again.problem?.contains("sign in") == true && !FileManager.default.fileExists(atPath: token.path),
          "an ended session is deleted and asks to sign in")
    m.signOut()
    check(m.phase == .signedOut && m.reading == nil, "signing out")

    FakeCloud.reset()
    let wrong = monitor("wrong")
    let problem = await wrong.signIn(email: "demo@example.com", password: "nope")
    check(problem == VeSyncError.wrongPassword.message && wrong.phase == .signedOut, "wrong password")

    FakeCloud.reset()
    let two = monitor("two")
    _ = await two.signIn(email: "demo2fa@example.com", password: FakeCloud.password)
    guard case let .needsCode(challenge) = two.phase else { return check(false, "asks for a code") }
    check(challenge.methods == [.app, .email], "asks for a code, skipping methods it doesn't know")
    let emailed = await two.sendCode()
    let bad = await two.signIn(code: "000000", method: .app)
    let stillAsking = two.phase != .signedOut
    let good = await two.signIn(code: "123 456", method: .email)
    check(emailed == nil && bad == VeSyncError.wrongCode.message && stillAsking && good == nil && two.phase == .signedIn, "verification codes")

    FakeCloud.reset()
    FakeCloud.region = ["accountID": "1", "acceptLanguage": "de", "countryCode": "DE", "token": "", "bizToken": "move", "currentRegion": "EU"]
    let eu = monitor("eu")
    _ = await eu.signIn(email: "demo@example.com", password: FakeCloud.password)
    check(eu.phase == .signedIn && FakeCloud.requests.last?.url.host == "smartapi.vesync.eu", "European accounts use the European server")
}

@MainActor func testTrouble() async {
    let m = await signedIn("trouble")
    let rows = m.history.count(purifier: "demo-id", since: .distantPast)
    FakeCloud.offline = true
    for _ in 0..<2 { await m.poll() }
    check(m.connected == false && m.current() == nil && m.pace == 2 * Monitor.normalPace, "a disconnected purifier shows no numbers")
    check(m.history.count(purifier: "demo-id", since: .distantPast) == rows, "and records nothing")
    FakeCloud.offline = false
    await m.poll()
    check(m.connected == true && m.problem == nil, "it recovers")
    FakeCloud.broken = true
    await m.poll()
    check(m.problem == VeSyncError.unreachable.message && m.current() != nil && m.phase == .signedIn, "a short outage keeps the last reading")
    check(m.current(at: Date().addingTimeInterval(200)) == nil, "but not for long")
    FakeCloud.broken = false
    FakeCloud.rateLimited = true
    await m.poll()
    let asked = FakeCloud.requests.count
    await m.poll()
    check(m.problem == VeSyncError.tooManyRequests.message && FakeCloud.requests.count == asked, "backs off when VeSync says too many")

    FakeCloud.reset()
    FakeCloud.noDevices = true
    let none = monitor("none")
    _ = await none.signIn(email: "demo@example.com", password: FakeCloud.password)
    check(none.problem?.hasPrefix("No Levoit Core purifier") == true, "no purifier on the account")
}

@MainActor func testPace() async {
    let extra = 86400 / Monitor.listEvery + 86400 / Monitor.timerEvery, limit = Double(Monitor.dailyLimit)
    let normal = 86400 / Monitor.normalPace + extra
    check(normal <= limit / 2 && normal > limit / 2 * 0.97, "by default, half of VeSync's daily limit (\(Int(normal)) requests)")
    let budget = Double(Monitor.liveBudget)
    check(budget + (86400 - budget * Monitor.livePace) / Monitor.normalPace + extra < limit, "never over the limit, even after hours of watching")
    let m = await signedIn("pace")
    check(m.pace == Monitor.normalPace, "normal pace in the background")
    m.setWatching("window", true)
    check(m.pace == Monitor.livePace, "live while watched")
    for i in 1...Monitor.liveBudget {
        var r = m.reading!
        r.time = Date().addingTimeInterval(-Double(i * 20))
        m.history.add(r, purifier: "demo-id")
    }
    await m.poll()
    check(m.liveUsedUp && m.pace == Monitor.normalPace, "live stops when its share is used up")
}

@MainActor func testAttacks() async {
    var m = await signedIn("redirect")
    FakeCloud.requests = []
    FakeCloud.redirect = URL(string: "https://evil.example/steal")
    await m.poll()
    check(!FakeCloud.requests.isEmpty && FakeCloud.requests.allSatisfy { $0.url.host == "smartapi.vesync.com" } && m.problem != nil, "redirects aren't followed, so the token can't leak")

    FakeCloud.reset()
    FakeCloud.region = ["countryCode": "US", "bizToken": "x", "currentRegion": "evil.example"]
    m = monitor("region")
    let problem = await m.signIn(email: "demo@example.com", password: FakeCloud.password)
    check(problem == VeSyncError.unexpected.message && FakeCloud.requests.allSatisfy { $0.url.host == "smartapi.vesync.com" }, "a made-up region can't send the app elsewhere")

    m = await signedIn("garbage")
    let junk = [Data("not json".utf8), Data("[1,2]".utf8), Data("{\"code\":\"abc\"}".utf8), Data(), Data("{\"code\":0,\"result\":5}".utf8),
                Data("{\"code\":0,\"result\":{\"code\":0,\"result\":[]}}".utf8), Data(repeating: 32, count: 3_000_000), Data("{\"code\":1e400}".utf8)]
    for data in junk { FakeCloud.rawReply = data; await m.poll() }
    check(m.problem != nil && m.phase == .signedIn && m.reading?.pm25 == 8, "garbage answers are ignored")
    FakeCloud.rawReply = nil
    FakeCloud.status["mode"] = String(repeating: "A", count: 100_000)
    await m.poll()
    check(m.problem == VeSyncError.unexpected.message && m.reading?.mode == .auto, "an absurdly long value is refused")
    FakeCloud.status = ["enabled": 1, "mode": "surprise", "level": 1e300, "air_quality": -7, "air_quality_value": 99_999_999,
                        "filter_life": -5, "child_lock": "maybe", "configuration": ["auto_preference": ["type": String(repeating: "B", count: 3000)]]]
    await m.poll()
    let r = m.reading!
    check(r.pm25 == nil && r.speed == nil && r.rating == nil && r.filterLife == nil && r.childLock == nil && (r.autoPreference ?? "").count <= 30, "impossible values are dropped")
    _ = Display(m, showing: Set(Metric.allCases)).image()

    try! Data("{\"token\":\"t\",\"account_id\":\"1\",\"country_code\":\"US\",\"current_region\":\"evil.example\"}".utf8).write(to: base.appending(path: "garbage/vesync_token.json"))
    check(monitor("garbage").phase == .signedOut, "a tampered sign-in file is refused")
}

@MainActor func testMenuBar() async {
    let m = await signedIn("menu")
    func text(_ metrics: Set<Metric> = [.aqi, .pm25, .fan], now: Date = Date()) -> String {
        Display(m, showing: metrics, now: now).parts.map { "\($0.symbol):\($0.text)" }.joined(separator: " ")
    }
    func change(_ values: [String: Any]) async { FakeCloud.status.merge(values) { $1 }; await m.poll() }
    check(text() == "leaf:44 aqi.medium:8 fan:Auto", "auto mode shows Auto, not a speed")
    for bits in 0..<(1 << Metric.allCases.count) {
        let chosen = Set(Metric.allCases.enumerated().filter { bits >> $0.offset & 1 == 1 }.map(\.element))
        let expected = chosen.isEmpty ? ["fan"] : Metric.allCases.filter(chosen.contains).map(\.symbol)
        if Display(m, showing: chosen).parts.map(\.symbol) != expected { check(false, "choice of metrics \(chosen)") }
    }
    await change(["mode": "manual", "level": 3])
    check(text() == "leaf:44 aqi.medium:8 fan:3", "manual mode shows the speed")
    await change(["mode": "sleep"])
    check(text() == "leaf:44 aqi.medium:8 fan:Sleep", "sleep mode")
    await change(["enabled": false])
    check(text() == "fan:Off", "off hides the sensor values")
    check(text(now: Date().addingTimeInterval(999)) == "fan:", "an old reading is hidden")
    FakeCloud.offline = true
    await m.poll()
    check(text(Set(Metric.allCases)) == "fan.slash:", "not connected hides everything")
    check((Metric.allCases.map(\.symbol) + ["fan.slash"]).allSatisfy { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil }, "every icon exists")

    UserDefaults.standard.removeObject(forKey: Metric.key)
    var opened = 0
    let bar = MenuBar(m, openWindow: { opened += 1 }, openSettings: { opened += 10 })
    func items() -> [NSMenuItem] { bar.menuWillOpen(bar.menu); defer { bar.menuDidClose(bar.menu) }; return bar.menu.items }
    func submenu() -> NSMenu { items().first { $0.submenu != nil }!.submenu! }
    func ticked() -> [String] { submenu().items.filter { $0.state == .on }.map(\.title) }
    check(ticked() == ["AQI", "PM2.5", "Fan"], "default metrics")
    submenu().performActionForItem(at: 0)
    submenu().performActionForItem(at: 3)
    check(ticked() == ["PM2.5", "Fan", "Filter life"], "clicking changes them")
    for i in 1...3 { submenu().performActionForItem(at: i) }
    check(ticked().isEmpty, "choosing none is remembered")
    let rows = items()
    for title in ["Open Core 300S", "Settings…"] { bar.menu.performActionForItem(at: rows.firstIndex { $0.title == title }!) }
    check(opened == 11, "the menu opens the window and settings")
    UserDefaults.standard.removeObject(forKey: Metric.key)
}

_ = NSApplication.shared
Task { @MainActor in
    testNumbers()
    do { try testHistory() } catch { check(false, "history: \(error)") }
    await testSignIn()
    await testTrouble()
    await testPace()
    await testAttacks()
    await testMenuBar()
    try? FileManager.default.removeItem(at: base)
    print(failures == 0 ? "All passed" : "\(failures) failed")
    exit(failures == 0 ? 0 : 1)
}
NSApplication.shared.run()
