import Foundation

enum WorkerError: LocalizedError {
    case configuration, invalidMailbox, unexpectedMailbox, invalidResponse, invalidClaim
    case invalidProof, alreadyClaimed, enrollmentUnavailable, pairingPending, expired, registrationChallengeUsed
    case unauthorized, missing, server, invalidImage, keychain, notPaired
    var errorDescription: String? {
        switch self {
        case .configuration: "The mailbox service is not configured yet."
        case .invalidMailbox: "Choose a Home Module before claiming this mailbox."
        case .unexpectedMailbox: "The Home Module or service returned a different mailbox. Reconnect to the correct device."
        case .invalidResponse: "The mailbox service returned an unexpected response. Access may have been issued; recovery may be needed."
        case .invalidClaim: "Your Home Module returned an invalid claim. Reconnect and check its firmware."
        case .invalidProof: "The service rejected your Home Module's proof. Check that firmware and Worker enrollment secrets match."
        case .alreadyClaimed: "This mailbox is already registered. Ask a paired phone to approve access, or use Bluetooth ownership recovery."
        case .pairingPending: "Waiting for approval from a paired phone."
        case .registrationChallengeUsed: "The registration challenge expired or was already used. Try connecting again to request a fresh challenge."
        case .expired: "This request expired or was already used. Start a new request."
        case .enrollmentUnavailable: "The mailbox service is not configured to accept claims yet."
        case .unauthorized: "Mailbox access was rejected or revoked. Pair again with an existing phone, or recover ownership over Bluetooth."
        case .notPaired: "Set up or join a mailbox from Mailboxes to view its photos."
        case .missing: "No photo yet. Waiting for this mailbox’s first upload."
        case .server: "The mailbox service couldn't complete the request. Please try again."
        case .invalidImage: "The mailbox service didn't return a valid JPEG photo."
        case .keychain: "Couldn't save mailbox access securely. Unlock your phone and retry before closing setup."
        }
    }
}

struct DeviceClaim: Codable {
    let mailboxId: String
    let deviceToken: String
    let nonce: String
    let proof: String

    func validate(expectedMailboxID: String, expectedNonce: String? = nil) throws {
        guard mailboxId == expectedMailboxID else { throw WorkerError.unexpectedMailbox }
        guard mailboxId.range(of: "^MB-[A-Z0-9]{4}$", options: .regularExpression) != nil,
              WorkerClient.validToken(deviceToken), WorkerClient.validToken(proof),
              nonce.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil,
              expectedNonce == nil || nonce == expectedNonce else { throw WorkerError.invalidClaim }
    }
}

struct PairingResponse: Decodable {
    let success: Bool
    let mailboxId: String
    let mailboxToken: String
}

// Never redirect signed claims or mailbox credentials to another endpoint.
final class WorkerSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct WorkerClient {
    let baseURL: String
    let session: URLSession

    init(baseURL: String, session: URLSession? = nil) {
        self.baseURL = baseURL
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 45
        configuration.urlCache = nil
        self.session = session ?? URLSession(configuration: configuration, delegate: WorkerSessionDelegate(), delegateQueue: nil)
    }

    private func endpoint(_ components: [String]) throws -> URL {
        guard let url = URL(string: baseURL), url.scheme?.lowercased() == "https",
              url.host != nil, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { throw WorkerError.configuration }
        return components.reduce(url) { $0.appendingPathComponent($1) }
    }

    static func validToken(_ value: String) -> Bool {
        value.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
    }

    private func send<T: Decodable>(_ path: [String], body: Data? = nil, token: String? = nil,
                                     status: Int = 200, conflict: WorkerError = .expired) async throws -> T {
        var request = URLRequest(url: try endpoint(path), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = body == nil ? "GET" : "POST"
        if let body { request.httpBody = body; request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw WorkerError.server }
        switch response.statusCode {
        case status: break
        case 400: throw WorkerError.invalidClaim
        case 401, 403: throw token == nil ? WorkerError.invalidProof : WorkerError.unauthorized
        case 404: throw WorkerError.expired
        case 409:
            if path == ["device", "register"],
               let failure = try? JSONDecoder().decode(WorkerFailure.self, from: data),
               failure.error == "Challenge expired or already used" {
                throw WorkerError.registrationChallengeUsed
            }
            throw conflict
        case 503: throw WorkerError.enrollmentUnavailable
        default: throw WorkerError.server
        }
        guard let result = try? JSONDecoder().decode(T.self, from: data) else { throw WorkerError.invalidResponse }
        return result
    }

    func challenge(mailboxID: String, purpose: String) async throws -> DeviceChallenge {
        let result: DeviceChallenge = try await send(["device", "challenge"],
            body: JSONEncoder().encode(["mailboxId": mailboxID, "purpose": purpose]), status: 201, conflict: .alreadyClaimed)
        guard result.mailboxId == mailboxID else { throw WorkerError.unexpectedMailbox }
        guard result.purpose == purpose, result.expiresAt > Date().timeIntervalSince1970,
              result.nonce.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil else { throw WorkerError.invalidResponse }
        return result
    }

    func register(_ claim: DeviceClaim) async throws -> PairingResponse {
        try claim.validate(expectedMailboxID: claim.mailboxId)
        return try await credential(["device", "register"], body: JSONEncoder().encode(claim),
                                    mailboxID: claim.mailboxId, conflict: .alreadyClaimed)
    }

    private func credential(_ path: [String], body: Data, mailboxID: String,
                            conflict: WorkerError = .expired) async throws -> PairingResponse {
        let result: PairingResponse = try await send(path, body: body, status: 201, conflict: conflict)
        guard result.mailboxId == mailboxID else { throw WorkerError.unexpectedMailbox }
        guard result.success, Self.validToken(result.mailboxToken) else { throw WorkerError.invalidResponse }
        return result
    }

    func recover(_ claim: DeviceClaim) async throws -> PairingResponse {
        try claim.validate(expectedMailboxID: claim.mailboxId)
        let body = ["mode": "recover", "mailboxId": claim.mailboxId,
                    "deviceToken": claim.deviceToken, "nonce": claim.nonce, "proof": claim.proof]
        return try await credential(["device", "claim"], body: JSONSerialization.data(withJSONObject: body), mailboxID: claim.mailboxId)
    }

    func startPairing(mailboxID: String) async throws -> ClaimTicket {
        let ticket: ClaimTicket = try await send(["mailboxes", mailboxID, "pair", "start"], body: Data("{}".utf8), status: 201)
        try ticket.validate()
        return ticket
    }

    func completePairing(mailboxID: String, ticket: ClaimTicket) async throws -> PairingResponse {
        try ticket.validate()
        return try await credential(["mailboxes", mailboxID, "pair", "complete"],
            body: JSONEncoder().encode(["requestId": ticket.requestId, "requestSecret": ticket.requestSecret]), mailboxID: mailboxID, conflict: .pairingPending)
    }

    func pendingPairings(mailboxID: String, token: String) async throws -> [PendingPairing] {
        let result: PendingPairings = try await send(["mailboxes", mailboxID, "pair", "pending"], token: token)
        guard result.mailboxId == mailboxID else { throw WorkerError.unexpectedMailbox }
        guard result.requests.allSatisfy({ UUID(uuidString: $0.requestId) != nil }) else { throw WorkerError.invalidResponse }
        return result.requests
    }

    func approvePairing(mailboxID: String, requestID: String, token: String) async throws {
        let result: SuccessResponse = try await send(["mailboxes", mailboxID, "pair", "approve"],
            body: JSONEncoder().encode(["requestId": requestID]), token: token)
        guard result.success else { throw WorkerError.invalidResponse }
    }

    func updateNotifications(mailboxID: String, token: String, deviceToken: String?, environment: String) async throws {
        var body: [String: Any] = ["enabled": deviceToken != nil, "environment": environment]
        if let deviceToken { body["deviceToken"] = deviceToken }
        let result: SuccessResponse = try await send(["mailboxes", mailboxID, "notifications"],
            body: JSONSerialization.data(withJSONObject: body), token: token)
        guard result.success else { throw WorkerError.invalidResponse }
    }

    func battery(mailboxID: String, token: String) async throws -> BatteryStatus? {
        guard mailboxID.range(of: "^MB-[A-Z0-9]{4}$", options: .regularExpression) != nil,
              Self.validToken(token) else { throw WorkerError.notPaired }
        let response: BatteryResponse = try await send(["mailboxes", mailboxID, "battery"], token: token)
        guard response.mailboxId == mailboxID else { throw WorkerError.unexpectedMailbox }
        try response.battery?.validate()
        return response.battery
    }

    func unpair(mailboxID: String, token: String) async throws {
        let result: SuccessResponse = try await send(["mailboxes", mailboxID, "unpair"], body: Data("{}".utf8), token: token)
        guard result.success else { throw WorkerError.invalidResponse }
    }

    func activityHistory(mailboxID: String, token: String) async throws -> [MailboxActivity] {
        guard mailboxID.range(of: "^MB-[A-Z0-9]{4}$", options: .regularExpression) != nil,
              Self.validToken(token) else { throw WorkerError.notPaired }
        var cursor: String?
        var seenCursors = Set<String>()
        var events: [String: MailboxActivity] = [:]
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let standard = ISO8601DateFormatter()
        repeat {
            try Task.checkCancellation()
            var parts = URLComponents(url: try endpoint(["mailboxes", mailboxID, "images"]), resolvingAgainstBaseURL: false)!
            if let cursor { parts.queryItems = [URLQueryItem(name: "cursor", value: cursor)] }
            var request = URLRequest(url: parts.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw WorkerError.server }
            switch response.statusCode {
            case 200: break
            case 401, 403: throw WorkerError.unauthorized
            default: throw WorkerError.server
            }
            guard let page = try? JSONDecoder().decode(ImageHistoryPage.self, from: data),
                  page.images.count <= 100 else { throw WorkerError.invalidResponse }
            guard page.mailboxId == mailboxID else { throw WorkerError.unexpectedMailbox }
            for photo in page.images {
                guard Self.validImageFilename(photo.filename), photo.key == "\(mailboxID)/images/\(photo.filename)",
                      (4...128 * 1024).contains(photo.size),
                      let date = fractional.date(from: photo.uploaded) ?? standard.date(from: photo.uploaded) else {
                    throw WorkerError.invalidResponse
                }
                events[photo.key] = MailboxActivity(id: photo.key, filename: photo.filename, date: date, kind: .photoUploaded)
            }
            if page.truncated {
                guard let next = page.nextCursor, !next.isEmpty, next.count <= 4096,
                      seenCursors.insert(next).inserted else { throw WorkerError.invalidResponse }
                cursor = next
            } else { cursor = nil }
        } while cursor != nil
        // R2 pages are ordered by key, so sort only after collecting every page.
        return events.values.sorted { $0.date == $1.date ? $0.id > $1.id : $0.date > $1.date }
    }

    static func validImageFilename(_ filename: String) -> Bool {
        filename.count <= 200 && filename.range(of: "^[A-Za-z0-9._-]+\\.jpg$", options: .regularExpression) != nil
    }

    func historicalPhoto(mailboxID: String, filename: String, token: String) async throws -> Data {
        guard mailboxID.range(of: "^MB-[A-Z0-9]{4}$", options: .regularExpression) != nil,
              Self.validToken(token), Self.validImageFilename(filename) else { throw WorkerError.notPaired }
        var request = URLRequest(url: try endpoint(["mailboxes", mailboxID, "images", filename]), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw WorkerError.server }
        switch response.statusCode {
        case 200: break
        case 401, 403: throw WorkerError.unauthorized
        case 404: throw WorkerError.missing
        default: throw WorkerError.server
        }
        guard response.mimeType?.lowercased() == "image/jpeg", (4...128 * 1024).contains(data.count),
              data.starts(with: [0xff, 0xd8]), data.suffix(2).elementsEqual([0xff, 0xd9]) else { throw WorkerError.invalidImage }
        return data
    }

    func detection(mailboxID: String, token: String, etag: String? = nil, enabled: Bool? = nil) async throws -> MailDetectionResponse {
        var url = URLComponents(url: try endpoint(["mailboxes", mailboxID, "detection"]), resolvingAgainstBaseURL: false)!
        if let etag { url.queryItems = [URLQueryItem(name: "etag", value: etag)] }
        var request = URLRequest(url: url.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let enabled {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(["enabled": enabled])
        }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw WorkerError.server }
        if response.statusCode == 401 || response.statusCode == 403 { throw WorkerError.unauthorized }
        if response.statusCode == 503 { throw MailDetectionError.notConfigured }
        guard response.statusCode == 200 else { throw WorkerError.server }
        let result = try JSONDecoder().decode(MailDetectionResponse.self, from: data)
        guard result.mailboxId == mailboxID else { throw WorkerError.unexpectedMailbox }
        return result
    }

    func latest(mailboxID: String, token: String, etag: String? = nil) async throws -> LatestPhotoResponse {
        guard mailboxID.range(of: "^MB-[A-Z0-9]{4}$", options: .regularExpression) != nil,
              Self.validToken(token) else { throw WorkerError.notPaired }
        var request = URLRequest(url: try endpoint(["mailboxes", mailboxID, "latest"]), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("image/jpeg", forHTTPHeaderField: "Accept")
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw WorkerError.server }
        switch response.statusCode {
        case 200: break
        case 304:
            guard etag != nil else { throw WorkerError.invalidResponse }
            return .notModified
        case 401, 403: throw WorkerError.unauthorized
        case 404: throw WorkerError.missing
        default: throw WorkerError.server
        }
        guard response.mimeType?.lowercased() == "image/jpeg", data.count >= 4,
              data.count <= 128 * 1024, data.starts(with: [0xff, 0xd8]),
              data.suffix(2).elementsEqual([0xff, 0xd9]) else { throw WorkerError.invalidImage }
        return .downloaded(data, etag: response.value(forHTTPHeaderField: "ETag"))
    }
}

struct DeviceChallenge: Decodable {
    let mailboxId: String
    let nonce: String
    let purpose: String
    let expiresAt: TimeInterval
}
struct ClaimTicket: Codable {
    let requestId: String
    let requestSecret: String
    let expiresAt: TimeInterval
    func validate() throws {
        guard UUID(uuidString: requestId) != nil, WorkerClient.validToken(requestSecret),
              expiresAt > Date().timeIntervalSince1970 else { throw WorkerError.expired }
    }
}
struct PendingPairing: Decodable, Identifiable {
    let requestId: String
    let expiresAt: TimeInterval
    var id: String { requestId }
    var verificationCode: String { String(requestId.replacingOccurrences(of: "-", with: "").prefix(8)).uppercased() }
}
private struct PendingPairings: Decodable { let mailboxId: String; let requests: [PendingPairing] }
private struct SuccessResponse: Decodable { let success: Bool }

enum LatestPhotoResponse {
    case downloaded(Data, etag: String?)
    case notModified
}

private struct WorkerFailure: Decodable {
    let error: String
}

enum MailDetectionError: LocalizedError {
    case notConfigured
    var errorDescription: String? { "Mail detection isn't configured on the service yet. Try again after setup is complete." }
}

struct MailDetectionResponse: Decodable {
    let mailboxId: String
    let enabled: Bool
    let available: Bool
    let result: MailDetectionResult?
}

struct MailDetectionResult: Decodable {
    let status: String
    let mailPresent: Bool?
}
