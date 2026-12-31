import AppKit
import Combine

/// Keeps the current state of the purifier and decides when to read it.
@MainActor
final class Monitor: ObservableObject {
    enum Phase: Equatable { case signedOut, needsCode(CodeChallenge), signedIn }

    // VeSync blocks an account, its phone app included, past a daily number of requests. It doesn't publish
    // the number; other clients use 3200 + 1500 per device. By default this app uses half of what one device
    // gets, with the device list and timer checks counted in.
    static let dailyLimit = 3200 + 1500
    static let listEvery: TimeInterval = 1800
    static let timerEvery: TimeInterval = 300
    static let normalPace = (86400 / (Double(dailyLimit) / 2 - 86400 / listEvery - 86400 / timerEvery)).rounded(.up)
    static let livePace: TimeInterval = 10
    /// Live updates stop at this many readings in 24 hours. Even right after hours of watching, a day then
    /// comes to about 4500 requests, under the limit with some left for the phone app.
    static let liveBudget = 2800

    @Published private(set) var phase = Phase.signedOut
    @Published private(set) var purifier: Purifier?
    @Published private(set) var reading: Reading?
    @Published private(set) var connected: Bool?
    @Published private(set) var timerEnd: Date?
    @Published private(set) var problem: String?
    @Published private(set) var liveUsedUp = false

    let history: History
    private let cloud: VeSync
    private let sessionFile: URL
    private var session: Session?
    private var watchers: Set<String> = []
    private var next: Timer?
    private var polling = false
    private var generation = 0 // goes up at every sign-in or sign-out, so late answers are dropped
    private var lastPoll = Date.distantPast
    private var listDue = Date.distantPast
    private var timerDue = Date.distantPast
    private var pausedUntil = Date.distantPast

    init(folder: URL, configuration: URLSessionConfiguration = .ephemeral, terminal: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let database = folder.appending(path: "history.db")
        history = try History(path: database.path, typicalGap: Int(Self.normalPace))
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: database.path)
        cloud = VeSync(configuration: configuration, terminal: terminal)
        sessionFile = folder.appending(path: "vesync_token.json")
        if let saved = try? JSONDecoder().decode(Session.self, from: Data(contentsOf: sessionFile)), VeSync.hosts[saved.region] != nil {
            session = saved
            phase = .signedIn
        }
    }

    /// The last reading, unless the purifier is disconnected or the reading is too old to call current.
    func current(at now: Date = Date()) -> Reading? {
        guard phase == .signedIn, connected == true, let reading, now.timeIntervalSince(reading.time) < 180 else { return nil }
        return reading
    }

    // MARK: signing in and out

    /// These return what went wrong, in words for the user, or nil.
    func signIn(email: String, password: String) async -> String? {
        await signIn { try await self.cloud.signIn(email: email.trimmingCharacters(in: .whitespaces), password: password) }
    }

    func signIn(code: String, method: CodeChallenge.Method) async -> String? {
        guard case let .needsCode(challenge) = phase else { return VeSyncError.codeExpired.message }
        return await signIn { try await self.cloud.signIn(challenge, method: method, code: code) }
    }

    func sendCode() async -> String? {
        guard case let .needsCode(challenge) = phase else { return VeSyncError.codeExpired.message }
        do { try await cloud.sendCode(challenge) } catch { return message(error) }
        return nil
    }

    private func signIn(_ attempt: () async throws -> Session) async -> String? {
        let started = generation
        do {
            let new = try await attempt()
            guard started == generation else { return nil }
            forget()
            session = new
            try save(new)
            phase = .signedIn
            await poll()
            return nil
        } catch VeSyncError.needsCode(let challenge) {
            phase = .needsCode(challenge)
            return nil
        } catch {
            if error as? VeSyncError == .codeExpired { forget() }
            return message(error)
        }
    }

    func signOut() {
        forget()
        try? FileManager.default.removeItem(at: sessionFile)
    }

    private func forget() {
        generation += 1
        next?.invalidate()
        session = nil
        phase = .signedOut
        purifier = nil
        reading = nil
        connected = nil
        timerEnd = nil
        problem = nil
        listDue = .distantPast
        timerDue = .distantPast
        lastPoll = .distantPast
    }

    /// Only VeSync's token is stored, readable by this user alone and left out of backups.
    private func save(_ session: Session) throws {
        let new = sessionFile.appendingPathExtension("new")
        try? FileManager.default.removeItem(at: new)
        guard FileManager.default.createFile(atPath: new.path, contents: try JSONEncoder().encode(session),
                                             attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        guard rename(new.path, sessionFile.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        var file = sessionFile
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
    }

    private func message(_ error: Error) -> String {
        (error as? VeSyncError)?.message ?? "Couldn't save the sign-in on this Mac."
    }

    // MARK: reading

    /// While something on screen is watching, readings come faster.
    func setWatching(_ who: String, _ on: Bool) {
        guard watchers.contains(who) != on else { return }
        if on { watchers.insert(who) } else { watchers.remove(who) }
        schedule()
    }

    var isLive: Bool { !watchers.isEmpty && connected == true && problem == nil && !liveUsedUp }

    /// Each check on a disconnected purifier takes two requests, so make half as many.
    var pace: TimeInterval { isLive ? Self.livePace : Self.normalPace * (connected == false ? 2 : 1) }

    /// There is one timer, set for the next reading. Nothing else runs in between.
    private func schedule() {
        next?.invalidate()
        guard phase == .signedIn, !polling else { return }
        let wait = max(0.1, max(lastPoll.addingTimeInterval(pace), pausedUntil).timeIntervalSinceNow)
        let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { _ = Task { await self?.poll() } }
        }
        timer.tolerance = wait / 10 // lets macOS batch it with other work
        RunLoop.main.add(timer, forMode: .common) // keeps going while a menu is open
        next = timer
    }

    func start() { if phase == .signedIn { Task { await poll() } } }

    func poll() async {
        guard phase == .signedIn, let session, !polling, pausedUntil <= Date() else { return }
        polling = true
        let started = generation
        lastPoll = Date()
        defer {
            polling = false
            schedule()
        }
        do {
            try await read(session, started)
        } catch {
            guard started == generation else { return }
            switch error as? VeSyncError {
            case .signedOut:
                signOut()
                problem = VeSyncError.signedOut.message
                return
            case .purifierOffline: connected = false
            case .tooManyRequests: pausedUntil = Date().addingTimeInterval(900)
            default: break
            }
            problem = message(error)
        }
    }

    private func read(_ session: Session, _ started: Int) async throws {
        if purifier == nil || connected == false || listDue <= Date() {
            let found = try await cloud.purifiers(session).first
            guard started == generation else { return }
            listDue = Date().addingTimeInterval(Self.listEvery)
            purifier = found?.purifier
            if found == nil {
                reading = nil
                connected = nil
                problem = "No Levoit Core purifier on this VeSync account. Add it in the VeSync app first."
                return
            }
            if found?.connected == false { throw VeSyncError.purifierOffline }
        }
        guard let purifier else { return }
        let new = try await cloud.reading(purifier, session)
        guard started == generation else { return }
        history.add(new, purifier: purifier.id)
        liveUsedUp = history.count(purifier: purifier.id, since: new.time.addingTimeInterval(-86400)) >= Self.liveBudget
        connected = true
        problem = nil
        reading = new
        if timerDue <= Date() {
            timerDue = Date().addingTimeInterval(Self.timerEvery)
            let end = try await cloud.timerEnd(purifier, session)
            if started == generation { timerEnd = end }
        }
    }

    func summary(_ span: Span) async -> Summary? {
        guard let id = purifier?.id else { return nil }
        let history = history
        return await Task.detached { history.summary(span, purifier: id) }.value
    }
}
