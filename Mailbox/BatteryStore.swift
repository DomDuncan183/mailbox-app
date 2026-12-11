import Foundation
import Observation

@MainActor
@Observable
final class BatteryStore {
    private(set) var reading: BatteryStatus?
    private(set) var errorMessage: String?
    private(set) var isLoading = false
    private var mailboxID: String?
    private var generation = UUID()
    private var credential: String?
    private let client = WorkerClient(baseURL: AppConfiguration.workerBaseURL)

    func select(mailboxID: String?) {
        generation = UUID()
        self.mailboxID = mailboxID
        reading = nil
        errorMessage = nil
        credential = nil
        isLoading = false
    }

    func load() async {
        guard !isLoading, let mailboxID else { return }
        let generation = self.generation
        isLoading = true
        errorMessage = nil
        defer { if self.generation == generation { isLoading = false } }
        do {
            guard let token = try MailboxCredentials.token(for: mailboxID) else { throw WorkerError.notPaired }
            if credential != token { reading = nil; credential = token }
            let result = try await client.battery(mailboxID: mailboxID, token: token)
            try Task.checkCancellation()
            guard self.generation == generation, try MailboxCredentials.token(for: mailboxID) == token else { return }
            reading = result
        } catch {
            guard self.generation == generation else { return }
            if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            if let error = error as? WorkerError {
                switch error {
                case .unauthorized, .notPaired: reading = nil; credential = nil
                default: break
                }
            }
            errorMessage = "Couldn't update battery status. \(error.localizedDescription)"
        }
    }
}
