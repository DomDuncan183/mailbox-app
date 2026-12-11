import Foundation
import Observation

@MainActor
@Observable
final class ActivityHistoryStore {
    private(set) var events: [MailboxActivity] = []
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private(set) var loadedAt: Date?
    private var mailboxID: String?
    private var generation = UUID()
    private var credential: String?
    private let client = WorkerClient(baseURL: AppConfiguration.workerBaseURL)

    func select(mailboxID: String?) {
        generation = UUID()
        self.mailboxID = mailboxID
        events = []
        errorMessage = nil
        loadedAt = nil
        isLoading = false
        credential = nil
    }

    func load() async {
        guard !isLoading, let mailboxID else { return }
        let generation = self.generation
        isLoading = true
        errorMessage = nil
        defer { if self.generation == generation { isLoading = false } }
        do {
            guard let token = try MailboxCredentials.token(for: mailboxID) else { throw WorkerError.notPaired }
            if credential != token { events = []; loadedAt = nil; credential = token }
            let result = try await client.activityHistory(mailboxID: mailboxID, token: token)
            try Task.checkCancellation()
            guard self.generation == generation, try MailboxCredentials.token(for: mailboxID) == token else { return }
            events = result
            loadedAt = Date()
        } catch {
            guard self.generation == generation else { return }
            if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            if let error = error as? WorkerError {
                switch error {
                case .unauthorized, .notPaired: events = []; loadedAt = nil; credential = nil
                default: break
                }
            }
            errorMessage = "Couldn't load activity. \(error.localizedDescription)"
        }
    }
}
