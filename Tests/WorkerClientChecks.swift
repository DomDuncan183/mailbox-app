import Foundation

final class MockWorkerProtocol: URLProtocol {
    static var respond: ((URLRequest) throws -> (Int, [String: String], Data))!
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, headers, data) = try Self.respond(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

@main
struct WorkerClientChecks {
    static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockWorkerProtocol.self]
        let client = WorkerClient(baseURL: "https://worker.example", session: URLSession(configuration: config))
        let appToken = String(repeating: "a", count: 64)
        let nonce = String(repeating: "b", count: 32)
        let claim = DeviceClaim(mailboxId: "MB-A3F2", deviceToken: String(repeating: "c", count: 64), nonce: nonce, proof: String(repeating: "d", count: 64))
        try claim.validate(expectedMailboxID: "MB-A3F2", expectedNonce: nonce)
        do {
            try claim.validate(expectedMailboxID: "MB-A3F2", expectedNonce: String(repeating: "e", count: 32))
            fatalError("Accepted wrong nonce")
        } catch WorkerError.invalidClaim {}
        do {
            try claim.validate(expectedMailboxID: "MB-FFFF", expectedNonce: nonce)
            fatalError("Accepted wrong device")
        } catch WorkerError.unexpectedMailbox {}
        MockWorkerProtocol.respond = { request in
            precondition(request.url?.path == "/device/claim" && request.httpMethod == "POST")
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? request.httpBodyStream!.readData()) as! [String: String]
            precondition(body["mode"] == "recover" && body["nonce"] == nonce)
            precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
            precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            return (201, [:], try JSONSerialization.data(withJSONObject: ["success": true, "mailboxId": "MB-A3F2", "mailboxToken": appToken]))
        }
        let result = try await client.recover(claim)
        precondition(result.mailboxToken == appToken)
        for status in [400, 401, 409, 503] {
            MockWorkerProtocol.respond = { _ in (status, [:], Data()) }
            do {
                _ = try await client.recover(claim)
                fatalError("Accepted rejected claim")
            } catch {
                switch (status, error) {
                case (400, WorkerError.invalidClaim), (401, WorkerError.invalidProof),
                     (409, WorkerError.expired), (503, WorkerError.enrollmentUnavailable): break
                default: throw error
                }
            }
        }
        MockWorkerProtocol.respond = { _ in
            (201, [:], try JSONSerialization.data(withJSONObject: ["success": true, "mailboxId": "MB-FFFF", "mailboxToken": appToken]))
        }
        do {
            _ = try await client.recover(claim)
            fatalError("Accepted mismatched server identity")
        } catch WorkerError.unexpectedMailbox {}
        MockWorkerProtocol.respond = { request in
            precondition(request.url?.path == "/mailboxes/MB-A3F2/latest")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(appToken)")
            precondition(request.cachePolicy == .reloadIgnoringLocalCacheData)
            return (200, ["Content-Type": "image/jpeg"], Data([0xff, 0xd8, 0xff, 0xd9]))
        }
        let image = try await client.latest(mailboxID: "MB-A3F2", token: appToken)
        guard case .downloaded(let photoData, _) = image else { fatalError("Expected downloaded JPEG") }
        precondition(photoData.count == 4)
        MockWorkerProtocol.respond = { request in
            precondition(request.value(forHTTPHeaderField: "If-None-Match") == "\"photo-v1\"")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(appToken)")
            return (304, ["ETag": "\"photo-v1\""], Data())
        }
        guard case .notModified = try await client.latest(mailboxID: "MB-A3F2", token: appToken, etag: "\"photo-v1\"") else {
            fatalError("Expected cached photo reuse")
        }
        do {
            MockWorkerProtocol.respond = { _ in (304, [:], Data()) }
            _ = try await client.latest(mailboxID: "MB-A3F2", token: appToken)
            fatalError("Accepted unchanged response without a cached version")
        } catch WorkerError.invalidResponse {}
        MockWorkerProtocol.respond = { request in
            precondition(request.value(forHTTPHeaderField: "If-None-Match") == "\"photo-v1\"")
            return (200, ["Content-Type": "image/jpeg", "ETag": "\"photo-v2\""], Data([0xff, 0xd8, 0xff, 0xd9]))
        }
        guard case .downloaded(_, let newTag) = try await client.latest(mailboxID: "MB-A3F2", token: appToken, etag: "\"photo-v1\"") else {
            fatalError("Expected changed image")
        }
        precondition(newTag == "\"photo-v2\"")
        for status in [401, 404] {
            MockWorkerProtocol.respond = { _ in (status, [:], Data()) }
            do {
                _ = try await client.latest(mailboxID: "MB-A3F2", token: appToken)
                fatalError("Accepted failed photo response")
            } catch {
                switch (status, error) {
                case (401, WorkerError.unauthorized), (404, WorkerError.missing): break
                default: throw error
                }
            }
        }
        let requestID = "12345678-1234-1234-1234-123456789abc"
        let expiry = Date().timeIntervalSince1970 + 600
        var paths: [String] = []
        MockWorkerProtocol.respond = { request in
            paths.append(request.url!.path)
            let path = request.url!.path
            let body = try request.httpBody.map { try JSONSerialization.jsonObject(with: $0) as! [String: String] }
                ?? request.httpBodyStream.map { try JSONSerialization.jsonObject(with: $0.readData()) as! [String: String] }
            if path == "/device/challenge" {
                precondition(body?["purpose"] == "register")
                return (201, [:], try JSONSerialization.data(withJSONObject: ["mailboxId": "MB-A3F2", "nonce": nonce, "purpose": "register", "expiresAt": expiry]))
            }
            if path == "/device/register" {
                precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
                precondition(body?["deviceToken"] == claim.deviceToken && body?["nonce"] == nonce)
                return (201, [:], try JSONSerialization.data(withJSONObject: ["success": true, "mailboxId": "MB-A3F2", "mailboxToken": appToken]))
            }
            if path.hasSuffix("/start") {
                precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
                return (201, [:], try JSONSerialization.data(withJSONObject: ["success": true, "mailboxId": "MB-A3F2", "requestId": requestID, "requestSecret": appToken, "expiresAt": expiry]))
            }
            if path.hasSuffix("/complete") {
                precondition(body?["requestSecret"] == appToken && body?["requestId"] == requestID)
                precondition(body?["deviceToken"] == nil)
                return (201, [:], try JSONSerialization.data(withJSONObject: ["success": true, "mailboxId": "MB-A3F2", "mailboxToken": appToken]))
            }
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(appToken)")
            if path.hasSuffix("/pending") {
                precondition(request.httpMethod == "GET")
                return (200, [:], try JSONSerialization.data(withJSONObject: ["mailboxId": "MB-A3F2", "requests": [["requestId": requestID, "expiresAt": expiry]]]))
            }
            if path.hasSuffix("/approve") { precondition(body?["requestId"] == requestID && body?["requestSecret"] == nil) }
            return (200, [:], Data("{\"success\":true}".utf8))
        }
        _ = try await client.challenge(mailboxID: "MB-A3F2", purpose: "register")
        let initial = try await client.register(claim)
        precondition(initial.mailboxToken == appToken)
        let ticket = try await client.startPairing(mailboxID: "MB-A3F2")
        let pending = try await client.pendingPairings(mailboxID: "MB-A3F2", token: appToken)
        precondition(pending.first?.verificationCode == "12345678")
        try await client.approvePairing(mailboxID: "MB-A3F2", requestID: requestID, token: appToken)
        _ = try await client.completePairing(mailboxID: "MB-A3F2", ticket: ticket)
        try await client.unpair(mailboxID: "MB-A3F2", token: appToken)
        precondition(paths.count == 7)
        for deviceToken in [String(repeating: "1", count: 64), nil] {
            MockWorkerProtocol.respond = { request in
                precondition(request.url?.path == "/mailboxes/MB-A3F2/notifications")
                precondition(request.httpMethod == "POST")
                precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(appToken)")
                let data = request.httpBody ?? request.httpBodyStream!.readData()
                let body = try JSONSerialization.jsonObject(with: data) as! [String: Any]
                precondition(body["enabled"] as? Bool == (deviceToken != nil))
                precondition(body["deviceToken"] as? String == deviceToken)
                precondition(body["environment"] as? String == "sandbox")
                return (200, [:], Data("{\"success\":true}".utf8))
            }
            try await client.updateNotifications(mailboxID: "MB-A3F2", token: appToken,
                deviceToken: deviceToken, environment: "sandbox")
        }
        MockWorkerProtocol.respond = { _ in
            (409, [:], Data(#"{"error":"Challenge expired or already used"}"#.utf8))
        }
        do {
            _ = try await client.register(claim)
            fatalError("Accepted a consumed registration challenge")
        } catch WorkerError.registrationChallengeUsed {}

        MockWorkerProtocol.respond = { _ in
            (409, [:], Data(#"{"error":"Device already registered"}"#.utf8))
        }
        do {
            _ = try await client.register(claim)
            fatalError("Accepted an already registered device")
        } catch WorkerError.alreadyClaimed {}

        MockWorkerProtocol.respond = { _ in (409, [:], Data()) }
        do {
            _ = try await client.completePairing(mailboxID: "MB-A3F2", ticket: ticket)
            fatalError("Accepted unapproved request")
        } catch WorkerError.pairingPending {}
        let code = try MailboxAccessCode(mailboxID: "MB-A3F2")
        precondition(code.url.fragment == nil)
        let parsedCode = try MailboxAccessCode(url: code.url)
        precondition(parsedCode.mailboxID == "MB-A3F2")
        do {
            _ = try MailboxAccessCode(url: URL(string: "letterpeek://mailbox/MB-A3F2#" + appToken)!)
            fatalError("Accepted legacy shared token")
        } catch WorkerError.invalidMailbox {}
        var historyPages = 0
        MockWorkerProtocol.respond = { request in
            precondition(request.url?.path == "/mailboxes/MB-A3F2/images")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(appToken)")
            historyPages += 1
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value
            let old: [String: Any] = ["key": "MB-A3F2/images/old.jpg", "filename": "old.jpg", "size": 4, "uploaded": "2026-11-01T12:00:00Z"]
            let new: [String: Any] = ["key": "MB-A3F2/images/new.jpg", "filename": "new.jpg", "size": 4, "uploaded": "2026-11-05T12:00:00.123Z"]
            let body: [String: Any]
            if cursor == nil {
                body = ["mailboxId": "MB-A3F2", "images": [old], "truncated": true, "nextCursor": "page+2/=&"]
            } else {
                precondition(cursor == "page+2/=&")
                body = ["mailboxId": "MB-A3F2", "images": [old, new], "truncated": false, "nextCursor": NSNull()]
            }
            return (200, [:], try JSONSerialization.data(withJSONObject: body))
        }
        let activity = try await client.activityHistory(mailboxID: "MB-A3F2", token: appToken)
        precondition(historyPages == 2 && activity.map(\.filename) == ["new.jpg", "old.jpg"])
        precondition(activity.first?.title == "Photo uploaded")
        MockWorkerProtocol.respond = { _ in
            (200, [:], try JSONSerialization.data(withJSONObject: ["mailboxId": "MB-A3F2", "images": [], "truncated": true, "nextCursor": "repeated"]))
        }
        do {
            _ = try await client.activityHistory(mailboxID: "MB-A3F2", token: appToken)
            fatalError("Accepted repeating cursor")
        } catch WorkerError.invalidResponse {}
        MockWorkerProtocol.respond = { _ in
            (200, [:], try JSONSerialization.data(withJSONObject: ["mailboxId": "MB-FFFF", "images": [], "truncated": false]))
        }
        do {
            _ = try await client.activityHistory(mailboxID: "MB-A3F2", token: appToken)
            fatalError("Accepted another mailbox's history")
        } catch WorkerError.unexpectedMailbox {}
        MockWorkerProtocol.respond = { _ in (401, [:], Data()) }
        do {
            _ = try await client.activityHistory(mailboxID: "MB-A3F2", token: appToken)
            fatalError("Accepted revoked history access")
        } catch WorkerError.unauthorized {}
        MockWorkerProtocol.respond = { request in
            precondition(request.url?.path == "/mailboxes/MB-A3F2/images/new.jpg")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(appToken)")
            return (200, ["Content-Type": "image/jpeg"], Data([0xff, 0xd8, 0xff, 0xd9]))
        }
        let historicalData = try await client.historicalPhoto(mailboxID: "MB-A3F2", filename: "new.jpg", token: appToken)
        precondition(historicalData.count == 4)
        precondition(!WorkerClient.validImageFilename("../new.jpg"))
        precondition(!WorkerClient.validImageFilename("new\\.jpg"))
        MockWorkerProtocol.respond = { _ in (200, ["Content-Type": "text/html"], Data("invalid".utf8)) }
        do {
            _ = try await client.historicalPhoto(mailboxID: "MB-A3F2", filename: "new.jpg", token: appToken)
            fatalError("Accepted invalid historical image")
        } catch WorkerError.invalidImage {}
        let batteryJSON = #"{"mailboxId":"MB-A3F2","battery":{"voltageMillivolts":3293,"chargingState":"not charging","low":false,"critical":false,"fault":"0000","updatedAt":1796331600}}"#
        MockWorkerProtocol.respond = { request in
            precondition(request.url?.path == "/mailboxes/MB-A3F2/battery")
            precondition(request.httpMethod == "GET")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(appToken)")
            return (200, [:], Data(batteryJSON.utf8))
        }
        let battery = try await client.battery(mailboxID: "MB-A3F2", token: appToken)
        precondition(battery?.summary == "Optimal")
        precondition(battery?.needsAttention == false)
        for (millivolts, expected) in [(1999, "Low battery"), (2000, "Low battery"), (2001, "Optimal")] {
            let reading = try JSONDecoder().decode(BatteryResponse.self,
                from: Data(batteryJSON.replacingOccurrences(of: "3293", with: String(millivolts)).utf8))
            precondition(reading.battery?.summary == expected)
        }
        MockWorkerProtocol.respond = { _ in (200, [:], Data(#"{"mailboxId":"MB-A3F2","battery":null}"#.utf8)) }
        let missingBattery = try await client.battery(mailboxID: "MB-A3F2", token: appToken)
        precondition(missingBattery == nil)
        MockWorkerProtocol.respond = { _ in (200, [:], Data(batteryJSON.replacingOccurrences(of: "MB-A3F2", with: "MB-FFFF").utf8)) }
        do { _ = try await client.battery(mailboxID: "MB-A3F2", token: appToken); fatalError("Accepted another mailbox battery") }
        catch WorkerError.unexpectedMailbox {}
        MockWorkerProtocol.respond = { _ in (200, [:], Data(batteryJSON.replacingOccurrences(of: "3293", with: "-1").utf8)) }
        do { _ = try await client.battery(mailboxID: "MB-A3F2", token: appToken); fatalError("Accepted invalid battery voltage") }
        catch WorkerError.invalidResponse {}
        MockWorkerProtocol.respond = { _ in (401, [:], Data()) }
        do { _ = try await client.battery(mailboxID: "MB-A3F2", token: appToken); fatalError("Accepted revoked battery access") }
        catch WorkerError.unauthorized {}
        MockWorkerProtocol.respond = { request in
            precondition(request.url?.path == "/mailboxes/MB-A3F2/detection")
            precondition(request.httpMethod == "GET")
            precondition(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == "\"photo-etag\"")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(appToken)")
            return (200, [:], Data(#"{"mailboxId":"MB-A3F2","enabled":true,"available":true,"result":{"status":"complete","mailPresent":false}}"#.utf8))
        }
        let detection = try await client.detection(mailboxID: "MB-A3F2", token: appToken, etag: "\"photo-etag\"")
        precondition(detection.result?.status == "complete" && detection.result?.mailPresent == false)
        MockWorkerProtocol.respond = { request in
            precondition(request.httpMethod == "POST")
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? request.httpBodyStream!.readData()) as! [String: Bool]
            precondition(body["enabled"] == false)
            return (200, [:], Data(#"{"mailboxId":"MB-A3F2","enabled":false,"available":true,"result":null}"#.utf8))
        }
        let disabled = try await client.detection(mailboxID: "MB-A3F2", token: appToken, enabled: false)
        precondition(!disabled.enabled && disabled.result == nil)
        MockWorkerProtocol.respond = { _ in (503, [:], Data()) }
        do { _ = try await client.detection(mailboxID: "MB-A3F2", token: appToken, enabled: true); fatalError("Accepted unconfigured detection") }
        catch MailDetectionError.notConfigured {}
        MockWorkerProtocol.respond = { _ in (401, [:], Data()) }
        do { _ = try await client.detection(mailboxID: "MB-A3F2", token: appToken); fatalError("Accepted revoked detection access") }
        catch WorkerError.unauthorized {}
        print("Mail detection preference, photo identity, display, configuration and authentication checks passed.")
        print("Battery HTTP authentication, missing telemetry, identity validation and voltage checks passed.")
        print("Setup, recovery, remote pairing, unpair, invitation photo, caching and activity history contract checks passed.")
    }
}

extension InputStream {
    func readData() -> Data {
        open(); defer { close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while hasBytesAvailable {
            let count = read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            result.append(contentsOf: buffer.prefix(count))
        }
        return result
    }
}
