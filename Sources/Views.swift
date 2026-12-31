import Charts
import ServiceManagement
import SwiftUI

struct MainView: View {
    @ObservedObject var monitor: Monitor

    var body: some View {
        switch monitor.phase {
        case .signedOut: SignInView(monitor: monitor)
        case .needsCode(let challenge): CodeView(monitor: monitor, challenge: challenge)
        case .signedIn: Dashboard(monitor: monitor)
        }
    }
}

// MARK: signing in

private struct Welcome<Content: View>: View {
    let title: String
    let text: String
    let problem: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 80, height: 80).accessibilityHidden(true)
            Text(title).font(.title.bold())
            Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            content
            if let problem { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.primary) }
        }
        .frame(width: 340)
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct SignInView: View {
    @ObservedObject var monitor: Monitor
    @State private var email = ""
    @State private var password = ""
    @State private var problem: String?
    @State private var busy = false

    var body: some View {
        Welcome(title: "Welcome to Core 300S",
                text: "Sign in with the account you use in the VeSync app. Your password goes only to VeSync and is never saved.",
                problem: problem ?? monitor.problem) {
            TextField("Email", text: $email).textContentType(.username)
            SecureField("Password", text: $password).textContentType(.password).onSubmit(submit)
            Button(action: submit) { Text(busy ? "Signing in…" : "Sign In").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(busy || email.isEmpty || password.isEmpty)
        }
        .textFieldStyle(.roundedBorder).controlSize(.large)
    }

    private func submit() {
        guard !busy, !email.isEmpty, !password.isEmpty else { return }
        let secret = password
        password = ""
        busy = true
        Task {
            problem = await monitor.signIn(email: email, password: secret)
            busy = false
        }
    }
}

struct CodeView: View {
    @ObservedObject var monitor: Monitor
    let challenge: CodeChallenge
    @State private var method: CodeChallenge.Method
    @State private var code = ""
    @State private var problem: String?
    @State private var sent = false
    @State private var busy = false

    init(monitor: Monitor, challenge: CodeChallenge) {
        self.monitor = monitor
        self.challenge = challenge
        _method = State(initialValue: challenge.methods[0])
    }

    var body: some View {
        Welcome(title: "Verify it's you", text: "Enter the code VeSync asks for to finish signing in.", problem: problem) {
            if challenge.methods.count > 1 {
                Picker("Verify with", selection: $method) { ForEach(challenge.methods, id: \.self) { Text($0.title).tag($0) } }
            }
            if method == .email {
                Button(sent ? "Send Another Code" : "Email Me a Code") {
                    run { let p = await monitor.sendCode(); sent = p == nil; return p }
                }
            }
            TextField("Code", text: $code).textContentType(.oneTimeCode).onSubmit(submit)
            Button(action: submit) { Text(busy ? "Checking…" : "Verify").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(busy || code.isEmpty)
            Button("Start Over") { monitor.signOut() }.buttonStyle(.link)
        }
        .textFieldStyle(.roundedBorder).controlSize(.large)
    }

    private func submit() {
        guard !code.isEmpty else { return }
        let entered = code
        code = ""
        run { await monitor.signIn(code: entered, method: method) }
    }

    private func run(_ action: @escaping () async -> String?) {
        guard !busy else { return }
        busy = true
        Task {
            problem = await action()
            busy = false
        }
    }
}

// MARK: dashboard

private struct Card<Content: View>: View {
    let title: String
    var note: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                Spacer(minLength: 8)
                if let note { Text(note).font(.callout).foregroundStyle(.secondary).monospacedDigit() }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
    }
}

private struct Figure: View {
    let title: String
    let value: String
    var note = ""

    var body: some View {
        Card(title: title) {
            Text(value).font(.system(size: 26, weight: .semibold))
            Text(note).font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct Dashboard: View {
    @ObservedObject var monitor: Monitor
    @State private var span = Span.day
    @State private var summary: Summary?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if let problem = monitor.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(.yellow.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                }
                Now(monitor: monitor).fixedSize(horizontal: false, vertical: true)
                Picker("Time range", selection: $span) { ForEach(Span.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().fixedSize().padding(.top, 8)
                if let summary { SummaryView(summary: summary).equatable() }
            }
            .padding(20)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: Request(span: span, time: monitor.reading?.time, purifier: monitor.purifier?.id)) {
            let new = await monitor.summary(span)
            if !Task.isCancelled { summary = new }
        }
    }

    private struct Request: Equatable { let span: Span, time: Date?, purifier: String? }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(monitor.purifier?.name ?? "Air purifier").font(.title.bold())
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(status(context.date)).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }

    private func status(_ now: Date) -> String {
        guard let r = monitor.reading else { return monitor.problem == nil ? "Reading the purifier…" : "No readings yet" }
        var parts = [monitor.connected == true ? "Connected" : "Not connected", Display.age(of: r, now: now)]
        if monitor.liveUsedUp { parts.append("updating less often for now, to stay under VeSync's daily limit") }
        return parts.joined(separator: "  ·  ")
    }
}

private struct Now: View {
    @ObservedObject var monitor: Monitor

    var body: some View {
        let r = monitor.reading
        HStack(spacing: 16) {
            air(r).frame(minWidth: 190)
            fan(r).frame(minWidth: 130)
            Card(title: "Filter life") {
                Text(r?.filterLife.map { "\($0)%" } ?? "–").font(.system(size: 26, weight: .semibold))
                if let life = r?.filterLife {
                    ProgressView(value: Double(life), total: 100).tint(life <= 5 ? .red : life <= 15 ? .orange : .accentColor)
                    Text(life <= 5 ? "Replace the filter" : life <= 15 ? "Order a filter soon" : "Remaining")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(minWidth: 130)
            Card(title: "Details") {
                Grid(alignment: .leading, verticalSpacing: 4) {
                    detail("Purifier's rating", r?.isOn == true ? r?.rating?.title : nil)
                    detail("Off timer", monitor.timerEnd.flatMap { $0 > Date() ? $0.formatted(date: .omitted, time: .shortened) : nil } ?? "None")
                    detail("Display", r?.displayOn.map { $0 ? "On" : "Off" })
                    detail("Child lock", r?.childLock.map { $0 ? "On" : "Off" })
                    detail("Auto preference", r?.autoPreference)
                    if let firmware = monitor.purifier?.firmware { detail("Firmware", firmware) }
                }
                .font(.callout)
            }
            .frame(minWidth: 222)
        }
    }

    private func fan(_ r: Reading?) -> some View {
        guard let r else { return Figure(title: "Fan", value: "–") }
        let speed = r.fanStep.map(Reading.fanTitle) ?? "–"
        if !r.isOn { return Figure(title: "Fan", value: "Off", note: "\(r.mode.title) mode when on") }
        if r.mode == .manual { return Figure(title: "Fan", value: speed, note: "Manual mode") }
        return Figure(title: "Fan", value: r.mode.title, note: r.mode == .auto ? "Now at \(speed.lowercased())" : "")
    }

    private func detail(_ name: String, _ value: String?) -> some View {
        GridRow {
            Text(name).foregroundStyle(.secondary)
            Text(value ?? "–").gridColumnAlignment(.trailing).frame(maxWidth: .infinity, alignment: .trailing)
        }
        .lineLimit(1)
    }

    @ViewBuilder private func air(_ r: Reading?) -> some View {
        Card(title: "Air quality") {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(r?.aqi.map(String.init) ?? "–").font(.system(size: 52, weight: .semibold))
                Text("AQI").foregroundStyle(.secondary)
            }
            if let r, let pm = r.pm25 {
                let aqi = AQI(pm25: pm)
                Label { Text(aqi.title).fontWeight(.semibold) } icon: { Image(systemName: aqi.symbol).foregroundStyle(aqi.color) }
                Text("PM2.5 \(pm) µg/m³").foregroundStyle(.secondary)
                if !r.isOn || monitor.connected != true {
                    Text(r.isOn ? "Last reading before it disconnected" : "It's off, so this may be out of date")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }
}

extension AQI {
    /// Shape and words carry the level as well as the color.
    var symbol: String {
        switch level {
        case .good: return "checkmark.circle.fill"
        case .moderate: return "minus.circle.fill"
        case .sensitive: return "exclamationmark.circle.fill"
        default: return "exclamationmark.triangle.fill"
        }
    }
    var color: Color {
        switch level {
        case .good: return .green
        case .moderate: return .yellow
        case .sensitive: return .orange
        default: return .red
        }
    }
}

/// Compared by its data, so new live readings don't redraw charts that haven't changed.
private struct SummaryView: View, Equatable {
    let summary: Summary
    @State private var hovered: Date?
    @State private var showsTable = false

    static func == (a: SummaryView, b: SummaryView) -> Bool { a.summary == b.summary }

    var body: some View {
        HStack(spacing: 16) {
            Figure(title: "Average PM2.5", value: summary.average.map { $0.formatted(.number.precision(.fractionLength(0...1))) } ?? "–", note: "µg/m³, while on")
            Figure(title: "Peak PM2.5", value: summary.peak.map { "\($0.value)" } ?? "–",
                   note: summary.peak.map { "µg/m³, " + Self.moment($0.time) } ?? "µg/m³")
            Figure(title: "Running time", value: Self.duration(summary.onSeconds), note: "of \(Self.duration(summary.recordedSeconds)) recorded")
        }
        .fixedSize(horizontal: false, vertical: true)
        let point = hovered.flatMap { h in summary.points.min { abs($0.time.timeIntervalSince(h)) < abs($1.time.timeIntervalSince(h)) } }
        Card(title: "PM2.5", note: point.map(pmNote) ?? "µg/m³") {
            if summary.points.contains(where: { $0.pm25 != nil }) {
                PM25Chart(summary: summary, selected: point, hovered: $hovered).frame(height: 210)
                Text("Dashed line: WHO guideline for a 24-hour average, 15. Blank where the purifier was off or nothing was recorded.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Text("Nothing recorded in this range yet.").foregroundStyle(.secondary).padding(.vertical, 24)
            }
        }
        if summary.recordedSeconds > 0 {
            Card(title: "Fan speed", note: point.map { Self.moment($0.time) + "  ·  " + ($0.fanStep.map(Reading.fanTitle) ?? "Nothing recorded") }) {
                FanChart(summary: summary, selected: point, hovered: $hovered).frame(height: 150).padding(.top, 8)
            }
        }
        if !summary.ratingSeconds.isEmpty {
            Card(title: "Time at each air quality level", note: "As rated by the purifier, while on") { ratings }
        }
        if summary.recordedSeconds > 0 {
            Card(title: "Recorded values") {
                DisclosureGroup("Show as table", isExpanded: $showsTable) {
                    if showsTable { ReadingsTable(summary: summary).frame(height: 320).padding(.top, 6) }
                }
            }
        }
    }

    private var ratings: some View {
        let total = max(1, summary.ratingSeconds.values.reduce(0, +))
        return Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
            ForEach(Reading.Rating.allCases, id: \.self) { rating in
                let seconds = summary.ratingSeconds[rating] ?? 0
                let share = Double(seconds) / Double(total)
                GridRow {
                    Text(rating.title)
                    ProgressView(value: share).accessibilityHidden(true)
                    Text(seconds == 0 ? "0%" : (share < 0.01 ? "<1%" : share.formatted(.percent.precision(.fractionLength(0)))) + "  ·  " + Self.duration(seconds))
                        .monospacedDigit().foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                }
            }
        }
        .font(.callout)
    }

    private func pmNote(_ p: Summary.Point) -> String {
        guard let pm = p.pm25, let highest = p.pm25Highest else { return Self.moment(p.time) + "  ·  Nothing recorded" }
        return "\(Self.moment(p.time))  ·  \(pm.formatted(.number.precision(.fractionLength(0...1)))) µg/m³, highest \(highest)"
    }

    static func moment(_ date: Date) -> String { date.formatted(.dateTime.day().month(.abbreviated).hour().minute()) }

    static func duration(_ seconds: Int) -> String {
        let minutes = Int((Double(seconds) / 60).rounded())
        if minutes < 60 { return "\(minutes) min" }
        return minutes < 48 * 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes / 60) h"
    }
}

/// The charts' values as text, newest first.
struct ReadingsTable: View {
    let summary: Summary

    var body: some View {
        Table(summary.points.filter { $0.pm25 != nil || $0.fanStep != nil }.reversed()) {
            TableColumn("Time") { Text(SummaryView.moment($0.time)) }
            TableColumn("Average PM2.5") { Text($0.pm25.map { $0.formatted(.number.precision(.fractionLength(0...1))) } ?? "–") }
            TableColumn("Highest PM2.5") { Text($0.pm25Highest.map(String.init) ?? "–") }
            TableColumn("Fan") { Text($0.fanStep.map(Reading.fanTitle) ?? "–") }
        }
        .monospacedDigit()
    }
}

/// Points in unbroken runs, so a gap in the data stays a gap in the line.
private struct Run: Identifiable {
    let id: Int
    var points: [(time: Date, value: Double)]

    static func split(_ points: [Summary.Point], _ value: (Summary.Point) -> Double?) -> [Run] {
        var runs: [Run] = []
        var open = false
        for p in points {
            guard let v = value(p) else { open = false; continue }
            if !open { runs.append(Run(id: runs.count, points: [])); open = true }
            runs[runs.count - 1].points.append((p.time, v))
        }
        return runs
    }
}

private struct PM25Chart: View {
    let summary: Summary
    let selected: Summary.Point?
    @Binding var hovered: Date?

    var body: some View {
        Chart {
            RuleMark(y: .value("WHO guideline", 15)).foregroundStyle(Color.secondary).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            ForEach(Run.split(summary.points) { $0.pm25 }) { run in
                if run.points.count == 1 {
                    PointMark(x: .value("Time", run.points[0].time), y: .value("PM2.5", run.points[0].value))
                }
                ForEach(run.points, id: \.time) { p in
                    AreaMark(x: .value("Time", p.time), y: .value("PM2.5", p.value), series: .value("Run", run.id), stacking: .unstacked)
                        .opacity(0.1)
                    LineMark(x: .value("Time", p.time), y: .value("PM2.5", p.value), series: .value("Run", run.id))
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }
            }
            if let selected {
                RuleMark(x: .value("Time", selected.time)).foregroundStyle(Color.secondary).lineStyle(StrokeStyle(lineWidth: 1))
                if let pm = selected.pm25 { PointMark(x: .value("Time", selected.time), y: .value("PM2.5", pm)).symbolSize(70) }
            }
        }
        .chartYScale(domain: 0...max(20, (summary.points.compactMap(\.pm25).max() ?? 0) * 1.1))
        .modifier(TimeAxis(summary: summary, hovered: $hovered))
    }
}

private struct FanChart: View {
    let summary: Summary
    let selected: Summary.Point?
    @Binding var hovered: Date?

    var body: some View {
        let top = max(4, summary.points.compactMap(\.fanStep).max() ?? 0)
        Chart {
            ForEach(runs) { run in
                ForEach(run.points, id: \.time) { p in
                    LineMark(x: .value("Time", p.time), y: .value("Fan", p.value), series: .value("Run", run.id))
                        .interpolationMethod(.stepEnd).lineStyle(StrokeStyle(lineWidth: 2, lineJoin: .round))
                }
            }
            if let selected {
                RuleMark(x: .value("Time", selected.time)).foregroundStyle(Color.secondary).lineStyle(StrokeStyle(lineWidth: 1))
                if let step = selected.fanStep { PointMark(x: .value("Time", selected.time), y: .value("Fan", Double(step))).symbolSize(70) }
            }
        }
        .chartYScale(domain: 0...Double(top))
        .chartYAxis {
            AxisMarks(position: .leading, values: (0...top).map(Double.init)) { mark in
                AxisGridLine()
                AxisValueLabel { if let v = mark.as(Double.self) { Text(Reading.fanTitle(step: Int(v))) } }
            }
        }
        .modifier(TimeAxis(summary: summary, hovered: $hovered))
    }

    /// Each value holds until the end of its slot.
    private var runs: [Run] {
        Run.split(summary.points) { $0.fanStep.map(Double.init) }.map { run in
            var run = run
            if let last = run.points.last { run.points.append((min(last.time.addingTimeInterval(Double(summary.span.bucket)), summary.end), last.value)) }
            return run
        }
    }
}

/// The same time axis and pointer tracking for both charts.
private struct TimeAxis: ViewModifier {
    let summary: Summary
    @Binding var hovered: Date?

    func body(content: Content) -> some View {
        content
            .chartXScale(domain: summary.start...max(summary.end, summary.start.addingTimeInterval(1)))
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 6)) { _ in
                    AxisTick()
                    switch summary.span {
                    case .hour: AxisValueLabel(format: .dateTime.hour().minute())
                    case .day: AxisValueLabel(format: .dateTime.hour())
                    case .week, .month: AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                    }
                }
            }
            .chartYAxis { AxisMarks(position: .leading) }
            .chartOverlay { chart in
                GeometryReader { box in
                    Rectangle().fill(.clear).contentShape(Rectangle()).onContinuousHover { phase in
                        switch phase {
                        case .active(let at):
                            guard let plot = chart.plotFrame else { return }
                            hovered = chart.value(atX: at.x - box[plot].origin.x, as: Date.self)
                        case .ended: hovered = nil
                        }
                    }
                }
            }
    }
}

// MARK: settings

struct SettingsView: View {
    @ObservedObject var monitor: Monitor
    @State private var chosen = Metric.chosen
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @State private var confirmErase = false

    var body: some View {
        Form {
            Section("Show in menu bar") {
                ForEach(Metric.allCases) { metric in
                    Toggle(isOn: Binding(get: { chosen.contains(metric) }, set: { _ in Metric.toggle(metric); chosen = Metric.chosen })) {
                        Label(metric.rawValue, systemImage: metric.symbol)
                    }
                }
            }
            Section {
                Toggle("Open at login", isOn: Binding(get: { opensAtLogin }, set: { LoginItem.set($0); opensAtLogin = LoginItem.isOn }))
            }
            Section("Your data") {
                LabeledContent("History is kept only on this Mac") { Button("Erase History…") { confirmErase = true } }
                if monitor.phase == .signedIn { LabeledContent("Signed in to VeSync") { Button("Sign Out") { monitor.signOut() } } }
            }
        }
        .formStyle(.grouped).frame(width: 440).fixedSize()
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            opensAtLogin = LoginItem.isOn
            chosen = Metric.chosen
        }
        .confirmationDialog("Erase all recorded history?", isPresented: $confirmErase) {
            Button("Erase History", role: .destructive) { monitor.history.erase() }
        } message: { Text("This can't be undone.") }
    }
}

enum LoginItem {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ on: Bool) {
        if on { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
        if on, SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }
}
