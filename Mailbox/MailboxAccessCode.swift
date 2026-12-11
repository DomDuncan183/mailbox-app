import Foundation

struct MailboxAccessCode: Identifiable {
    var id: String { mailboxID }
    let mailboxID: String


    var url: URL {
        var parts = URLComponents()
        parts.scheme = "letterpeek"
        parts.host = "mailbox"
        parts.path = "/\(mailboxID)"
        // Invitations identify the mailbox; each phone requests its own credential.
        return parts.url!
    }

    init(mailboxID: String) throws {
        guard mailboxID.range(of: "^MB-[A-Z0-9]{4}$", options: .regularExpression) != nil else { throw WorkerError.invalidMailbox }
        self.mailboxID = mailboxID
    }

    init(url: URL) throws {
        guard url.absoluteString.count < 256,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "letterpeek", parts.host == "mailbox",
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.query == nil, parts.fragment == nil,
              parts.path.hasPrefix("/") else { throw WorkerError.invalidMailbox }
        try self.init(mailboxID: String(parts.path.dropFirst()))
    }
}
