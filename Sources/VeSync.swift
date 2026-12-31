import CryptoKit
import Foundation

/// What VeSync gives back for a sign-in. The password is never part of it.
struct Session: Codable, Equatable {
    var token: String
    var accountID: String
    var countryCode: String
    var region: String

    enum CodingKeys: String, CodingKey {
        case token, accountID = "account_id", countryCode = "country_code", region = "current_region"
    }
}

struct Purifier: Equatable {
    let id: String
    let module: String
    let name: String
    let model: String
    let firmware: String?
}

/// VeSync asked for a second factor.
struct CodeChallenge: Equatable {
    enum Method: String {
        case app = "otp", email, backup = "backupCode"
        var title: String { ["otp": "Authenticator app", "email": "Email", "backupCode": "Backup code"][rawValue]! }
        fileprivate var field: String { ["otp": "otpCode", "email": "emailCode", "backupCode": "backupCode"][rawValue]! }
    }
    let ticket: String
    let email: String
    let methods: [Method]
}

enum VeSyncError: Error, Equatable {
    case wrongPassword, needsCode(CodeChallenge), wrongCode, codeExpired
    case signedOut, tooManyRequests, purifierOffline
    case unreachable, unexpected

    var message: String {
        switch self {
        case .wrongPassword: return "VeSync didn't accept that email or password."
        case .needsCode: return "VeSync needs a verification code."
        case .wrongCode: return "That code didn't work. Check it, or get a new one."
        case .codeExpired: return "The verification expired. Please sign in again."
        case .signedOut: return "Your VeSync session ended. Please sign in again."
        case .tooManyRequests: return "VeSync is limiting requests. Trying again in 15 minutes."
        case .purifierOffline: return "The purifier isn't connected. Check its power and Wi-Fi."
        case .unreachable: return "Can't reach VeSync. Check your internet connection."
        case .unexpected: return "VeSync sent an answer this app doesn't understand."
        }
    }
}

/// Talks to VeSync's cloud, read-only. The requests match those of pyvesync 3.7.0
/// (github.com/webdjoe/pyvesync), since VeSync has no public documentation.
final class VeSync: NSObject, URLSessionTaskDelegate {
    /// The only servers this app ever contacts.
    static let hosts = ["US": "smartapi.vesync.com", "EU": "smartapi.vesync.eu"]
    private static let largestReply = 2_000_000

    private var urls: URLSession!
    private let terminal: String

    init(configuration: URLSessionConfiguration = .ephemeral, terminal: String) {
        self.terminal = terminal
        super.init()
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 40
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        urls = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    /// A redirect could carry the token to another server, so none is followed.
    func urlSession(_: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse,
                    newRequest _: URLRequest) async -> URLRequest? { nil }

    // MARK: signing in

    func signIn(email: String, password: String) async throws -> Session {
        // VeSync's API takes the password as an MD5 hash. It is only sent over HTTPS, and not kept.
        let hash = Insecure.MD5.hash(data: Data(password.utf8)).map { String(format: "%02x", $0) }.joined()
        let reply = try await account("authByPWDOrOTM", ["email": email, "password": hash, "authProtocolType": "generic"])
        if reply.kind == .codeNeeded {
            let methods = (reply.result["mfaMethodList"] as? [String] ?? []).compactMap(CodeChallenge.Method.init)
            guard let ticket = reply.text("bizToken"), !methods.isEmpty else { throw VeSyncError.unexpected }
            throw VeSyncError.needsCode(CodeChallenge(ticket: ticket, email: email, methods: methods))
        }
        // Whatever else is wrong with a password sign-in, VeSync turned it down.
        try reply.check(otherwise: .wrongPassword)
        return try await exchange(reply)
    }

    func sendCode(_ challenge: CodeChallenge) async throws {
        try await account("sendVerifyEmailCodeNoAuth",
                          ["email": challenge.email, "bizToken": challenge.ticket, "bizType": "verify2fa"]).check()
    }

    func signIn(_ challenge: CodeChallenge, method: CodeChallenge.Method, code: String) async throws -> Session {
        let reply = try await account("authBy2fa", [
            "bizToken": challenge.ticket, "mfaMethod": method.rawValue, method.field: code.filter { !$0.isWhitespace },
        ])
        try reply.check(otherwise: .wrongCode)
        return try await exchange(reply)
    }

    private func account(_ method: String, _ fields: [String: Any]) async throws -> Reply {
        var body = signInBody(method, country: "US")
        body["appID"] = "eldodkfj"
        body["sourceAppID"] = "eldodkfj"
        return try await send("/globalPlatform/api/accountAuth/v1/" + method, body.merging(fields) { $1 }, region: "US")
    }

    /// Trades the one-time code from signing in for a session, moving to the account's own region if needed.
    private func exchange(_ signedIn: Reply) async throws -> Session {
        guard let code = signedIn.text("authorizeCode") else { throw VeSyncError.unexpected }
        let path = "/user/api/accountManage/v1/loginByAuthorizeCode4Vesync"
        var region = "US"
        var body = signInBody("loginByAuthorizeCode4Vesync", country: "US")
        body["emailSubscriptions"] = false
        body["authorizeCode"] = code
        var reply = try await send(path, body, region: region)
        if reply.kind == .otherRegion {
            guard let next = reply.text("currentRegion"), Self.hosts[next] != nil,
                  let country = reply.text("countryCode"), let ticket = reply.text("bizToken")
            else { throw VeSyncError.unexpected }
            region = next
            body["userCountryCode"] = country
            body["bizToken"] = ticket
            body["regionChange"] = "lastRegion"
            reply = try await send(path, body, region: region)
        }
        try reply.check()
        guard let token = reply.text("token"), let account = reply.text("accountID"),
              let country = reply.text("countryCode") else { throw VeSyncError.unexpected }
        return Session(token: token, accountID: account, countryCode: country, region: region)
    }

    private func signInBody(_ method: String, country: String) -> [String: Any] {
        ["method": method, "acceptLanguage": "en", "accountID": "", "clientInfo": "Mac", "clientType": "vesyncApp",
         "clientVersion": "VeSync 5.6.60", "debugMode": false, "osInfo": "Android", "terminalId": terminal,
         "timeZone": TimeZone.current.identifier, "token": "", "userCountryCode": country, "traceId": trace()]
    }

    // MARK: reading

    /// The account's purifiers this app can read, a Core 300S first, with whether each is connected.
    func purifiers(_ session: Session) async throws -> [(purifier: Purifier, connected: Bool)] {
        var body = deviceBody(session)
        body["method"] = "devices"
        body["pageNo"] = 1
        body["pageSize"] = 100
        let reply = try await send("/cloud/v1/deviceManaged/devices", body, region: session.region)
        try reply.check()
        guard let list = reply.result["list"] as? [[String: Any]] else { throw VeSyncError.unexpected }
        let families = ["Core200S", "Core300S", "Core400S", "Core600S", "LAP-C20", "LAP-C30", "LAP-C40", "LAP-C60"]
        return list.compactMap { item in
            guard let id = Reply.text(item["cid"]), let module = Reply.text(item["configModule"]),
                  let model = Reply.text(item["deviceType"]), families.contains(where: model.hasPrefix) else { return nil }
            let name = Reply.text(item["deviceName"]) ?? "Air purifier"
            let firmware = Reply.text(item["currentFirmVersion"]).map { String($0.prefix(20)) }
            return (Purifier(id: id, module: module, name: String(name.prefix(60)), model: model, firmware: firmware),
                    Reply.text(item["connectionStatus"]) != "offline")
        }.sorted { a, b in
            func rank(_ p: Purifier) -> Int { p.model.hasPrefix("Core300S") || p.model.hasPrefix("LAP-C30") ? 0 : 1 }
            return (rank(a.purifier), a.purifier.id) < (rank(b.purifier), b.purifier.id)
        }
    }

    func reading(_ purifier: Purifier, _ session: Session) async throws -> Reading {
        let r = try await ask(purifier, "getPurifierStatus", session)
        guard let isOn = Reply.flag(r["enabled"]), let mode = Reply.text(r["mode"]) else { throw VeSyncError.unexpected }
        let settings = r["configuration"] as? [String: Any]
        let preference = (settings?["auto_preference"] as? [String: Any])?["type"]
        return Reading(
            time: Date(), isOn: isOn, mode: Reading.Mode(rawValue: mode) ?? .manual,
            speed: Reply.number(r["level"], in: 1...5), pm25: Reply.number(r["air_quality_value"], in: 0...2000),
            rating: Reply.number(r["air_quality"], in: 1...4).flatMap(Reading.Rating.init),
            filterLife: Reply.number(r["filter_life"], in: 0...100), childLock: Reply.flag(r["child_lock"]),
            displayOn: Reply.flag(settings?["display"]),
            autoPreference: Reply.text(preference).map { String($0.prefix(30)).capitalized })
    }

    /// When the running off-timer ends, or nil if there is none.
    func timerEnd(_ purifier: Purifier, _ session: Session) async throws -> Date? {
        let r = try await ask(purifier, "getTimer", session)
        guard let timer = (r["timers"] as? [[String: Any]])?.first,
              let left = Reply.number(timer["remain"], in: 1...(48 * 3600)) else { return nil }
        return Date().addingTimeInterval(Double(left))
    }

    private func ask(_ purifier: Purifier, _ question: String, _ session: Session) async throws -> [String: Any] {
        var body = deviceBody(session)
        body["method"] = "bypassV2"
        body["debugMode"] = false
        body["userCountryCode"] = session.countryCode
        body["cid"] = purifier.id
        body["deviceId"] = purifier.id
        body["configModule"] = purifier.module
        body["configModel"] = purifier.module
        body["payload"] = ["method": question, "source": "APP", "data": [String: Any]()] as [String: Any]
        let reply = try await send("/cloud/v2/deviceManaged/bypassV2", body, region: session.region)
        try reply.check()
        guard Reply.number(reply.result["code"], in: Int.min...Int.max) == 0,
              let inner = reply.result["result"] as? [String: Any] else { throw VeSyncError.unexpected }
        return inner
    }

    private func deviceBody(_ session: Session) -> [String: Any] {
        ["token": session.token, "accountID": session.accountID, "timeZone": TimeZone.current.identifier,
         "appVersion": "5.6.60", "phoneBrand": "Mac", "phoneOS": "Android", "acceptLanguage": "en", "traceId": trace()]
    }

    private func trace() -> String { String(Int(Date().timeIntervalSince1970)) }

    // MARK: sending

    private func send(_ path: String, _ body: [String: Any], region: String) async throws -> Reply {
        guard let host = Self.hosts[region] else { throw VeSyncError.unexpected }
        var request = URLRequest(url: URL(string: "https://" + host + path)!)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("okhttp/3.12.1", forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data: Data, response: URLResponse
        do {
            (data, response) = try await urls.data(for: request)
        } catch {
            throw VeSyncError.unreachable
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw VeSyncError.unreachable }
        guard data.count <= Self.largestReply,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let code = Reply.number(json["code"], in: Int.min...Int.max) else { throw VeSyncError.unexpected }
        return Reply(code: code, result: json["result"] as? [String: Any] ?? [:])
    }
}

/// An answer from VeSync. Everything in it is checked before use, as it comes from outside.
struct Reply {
    enum Kind { case ok, wrongPassword, codeNeeded, wrongCode, codeExpired, otherRegion, signedOut, tooMany, offline, other }

    let code: Int
    let result: [String: Any]

    var kind: Kind {
        // Codes come in families of a thousand, except for a few short ones.
        switch code {
        case 0: return .ok
        case 11, 4_041_004: return .offline
        default: break
        }
        switch code / 1000 * 1000 {
        case -11_201_000: return .wrongPassword
        case -11_257_000: return .codeNeeded
        case -11_231_000, -11_212_000, -11_217_000: return .wrongCode
        case -11_252_000, -11_253_000, -11_008_000: return .codeExpired
        case -11_260_000: return code == -11_260_022 ? .otherRegion : .other
        case -11_001_000: return .signedOut
        case -11_003_000, -16_906_000, -11_256_000, -11_213_000, -11_214_000, -11_264_000: return .tooMany
        case -11_300_000: return .offline
        default: return .other
        }
    }

    func check(otherwise: VeSyncError = .unexpected) throws {
        switch kind {
        case .ok: return
        case .wrongPassword: throw VeSyncError.wrongPassword
        case .wrongCode: throw VeSyncError.wrongCode
        case .codeExpired: throw VeSyncError.codeExpired
        case .signedOut: throw VeSyncError.signedOut
        case .tooMany: throw VeSyncError.tooManyRequests
        case .offline: throw VeSyncError.purifierOffline
        case .codeNeeded, .otherRegion, .other: throw otherwise
        }
    }

    func text(_ key: String) -> String? { Self.text(result[key]) }

    static func text(_ value: Any?) -> String? {
        if let s = value as? String { return s.isEmpty || s.count > 4000 ? nil : s }
        return (value as? NSNumber)?.stringValue
    }

    static func number(_ value: Any?, in range: ClosedRange<Int>) -> Int? {
        let n: Int?
        if let s = value as? String { n = Int(s) } else { n = (value as? NSNumber).flatMap { Int(exactly: $0.doubleValue) } }
        return n.flatMap { range.contains($0) ? $0 : nil }
    }

    static func flag(_ value: Any?) -> Bool? { (value as? NSNumber)?.boolValue }
}
