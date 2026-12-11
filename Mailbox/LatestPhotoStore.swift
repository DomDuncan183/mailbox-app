import Foundation
import Observation
import UIKit

@MainActor
@Observable
final class LatestPhotoStore {
    private(set) var mailboxID: String?
    private(set) var image: UIImage?
    private(set) var isLoading = false
    private(set) var loadedAt: Date?
    private(set) var errorMessage: String?
    private var generation = UUID()
    private let cache = PhotoCache()
    private var cached: CachedPhoto?
    private var cachedToken: String?
    private let client = WorkerClient(baseURL: AppConfiguration.workerBaseURL)

    func select(mailboxID: String?) {
        generation = UUID()
        self.mailboxID = mailboxID
        image = nil
        loadedAt = nil
        errorMessage = nil
        isLoading = false
        cached = nil
        cachedToken = nil
        if let mailboxID, let token = try? MailboxCredentials.token(for: mailboxID),
           let photo = cache.load(mailboxID: mailboxID, service: client.baseURL, token: token),
           let decoded = UIImage(data: photo.data) {
            cached = photo
            cachedToken = token
            image = decoded
            loadedAt = photo.checkedAt
        }
    }

    func load() async {
        guard !isLoading, let mailboxID else { return }
        let id = generation
        isLoading = true
        errorMessage = nil
        defer { if generation == id { isLoading = false } }
        do {
            guard let token = try MailboxCredentials.token(for: mailboxID) else { throw WorkerError.notPaired }
            if cachedToken != token {
                cached = nil
                cachedToken = token
                image = nil
                loadedAt = nil
            }
            let result = try await client.latest(mailboxID: mailboxID, token: token, etag: cached?.etag)
            guard generation == id else { return }
            // Ignore a response if pairing changed while it was in flight.
            guard try MailboxCredentials.token(for: mailboxID) == token else { return }
            let checkedAt = Date()
            switch result {
            case .notModified:
                guard cached != nil, image != nil else { throw WorkerError.invalidResponse }
            case .downloaded(let data, let etag):
                guard let decoded = UIImage(data: data) else { throw WorkerError.invalidImage }
                let photo = CachedPhoto(data: data, etag: etag, checkedAt: checkedAt)
                cache.save(photo, mailboxID: mailboxID, service: client.baseURL, token: token)
                cached = photo
                image = decoded
            }
            loadedAt = checkedAt
        } catch {
            guard generation == id else { return }
            if (error as? URLError)?.code == .cancelled { return }
            if let error = error as? WorkerError {
                switch error {
                case .unauthorized, .notPaired, .missing:
                    image = nil; loadedAt = nil; cached = nil; cachedToken = nil
                    cache.remove(mailboxID: mailboxID)
                default: break
                }
            }
            errorMessage = (error as? WorkerError)?.errorDescription ?? "Couldn't reach your mailbox service. Check your connection and try again."
        }
    }
}
