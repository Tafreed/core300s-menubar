import CryptoKit
import Foundation

/// A pretend VeSync. It answers this app's requests inside the test, so nothing goes over the network.
final class FakeCloud: URLProtocol {
    // Made-up accounts that exist only in this file.
    static let password = "demo-password", code = "123456"

    static var tokens: Set<String> = []
    static var issued = 0
    static var offline = false, broken = false, rateLimited = false, noDevices = false
    static var region: [String: Any]? // answer the first exchange with "wrong region, go here"
    static var redirect: URL?
    static var rawReply: Data?
    static var status: [String: Any] = [:]
    static var deviceID = "demo-id"
    static var requests: [(url: URL, body: [String: Any])] = []

    static func reset() {
        tokens = []; offline = false; broken = false; rateLimited = false; noDevices = false
        region = nil; redirect = nil; rawReply = nil; deviceID = "demo-id"; requests = []
        status = ["enabled": true, "filter_life": 72, "mode": "auto", "level": 2, "air_quality": 1, "air_quality_value": 8,
                  "child_lock": false, "configuration": ["display": true, "auto_preference": ["type": "default"]]]
    }

    static var configuration: URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [FakeCloud.self]
        return c
    }

    static var questions: [String] { requests.compactMap { ($0.body["payload"] as? [String: Any])?["method"] as? String } }

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var data = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { data.append(contentsOf: buffer[0..<n]) }
        }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        DispatchQueue.main.async { self.respond(body) }
    }

    private func respond(_ body: [String: Any]) {
        Self.requests.append((request.url!, body))
        if let to = Self.redirect {
            let r = HTTPURLResponse(url: request.url!, statusCode: 307, httpVersion: nil, headerFields: ["Location": to.absoluteString])!
            var next = request
            next.url = to
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: r)
            client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let reply = Self.rawReply ?? (try! JSONSerialization.data(withJSONObject: Self.answer(body)))
        let r = HTTPURLResponse(url: request.url!, statusCode: Self.broken ? 503 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func answer(_ body: [String: Any]) -> [String: Any] {
        func ok(_ result: Any) -> [String: Any] { ["code": 0, "result": result] }
        let signedIn = ok(["accountID": "1", "authorizeCode": "demo-code"])
        switch body["method"] as? String {
        case "authByPWDOrOTM":
            let hash = Insecure.MD5.hash(data: Data(password.utf8)).map { String(format: "%02x", $0) }.joined()
            guard let email = body["email"] as? String, email.hasPrefix("demo"), body["password"] as? String == hash
            else { return ["code": -11_201_022, "msg": "password incorrect"] }
            if email.hasPrefix("demo2fa") {
                return ["code": -11_257_000, "result": ["accountID": "1", "bizToken": "ticket", "mfaMethodList": ["otp", "email", "new-kind"]] as [String: Any]]
            }
            return signedIn
        case "sendVerifyEmailCodeNoAuth": return ok(["verifiedEmail": body["email"]!])
        case "authBy2fa":
            return (body["otpCode"] ?? body["emailCode"]) as? String == code ? signedIn : ["code": -11_231_000]
        case "loginByAuthorizeCode4Vesync":
            if let region, body["regionChange"] == nil { return ["code": -11_260_022, "result": region] }
            issued += 1
            tokens.insert("demo-token-\(issued)")
            return ok(["accountID": "1", "acceptLanguage": "en", "countryCode": "US", "token": "demo-token-\(issued)"])
        default: break
        }
        guard let token = body["token"] as? String, tokens.contains(token) else { return ["code": -11_001_022, "msg": "token expired"] }
        if rateLimited { return ["code": -11_003_000] }
        if body["method"] as? String == "devices" {
            func device(_ id: String, _ type: String) -> [String: Any] {
                ["cid": id, "deviceName": "Demo purifier", "deviceType": type, "configModule": "demo", "currentFirmVersion": "1.0.0", "connectionStatus": offline ? "offline" : "online"]
            }
            return ok(["list": noDevices ? [device("plug", "ESW03-USA")] : [device("plug", "ESW03-USA"), device("a-400", "Core400S"), device(deviceID, "Core300S")]])
        }
        if offline { return ["code": -11_300_027] }
        if (body["payload"] as? [String: Any])?["method"] as? String == "getTimer" {
            return ok(["code": 0, "result": ["timers": [["id": 1, "remain": 5400, "total": 7200, "action": "off"]]]] as [String: Any])
        }
        return ok(["code": 0, "result": status] as [String: Any])
    }
}
