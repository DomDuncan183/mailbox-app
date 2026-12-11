import Foundation

/// Server-backed activity; upload time is distinct from delivery or notification time.
struct MailboxActivity: Identifiable, Equatable {
    enum Kind { case photoUploaded }
    let id: String
    let filename: String
    let date: Date
    let kind: Kind
    var title: String {
        switch kind { case .photoUploaded: "Photo uploaded" }
    }
    var symbol: String {
        switch kind { case .photoUploaded: "photo" }
    }
}

struct ImageHistoryPage: Decodable {
    struct Photo: Decodable {
        let key: String
        let filename: String
        let size: Int
        let uploaded: String
    }
    let mailboxId: String
    let images: [Photo]
    let truncated: Bool
    let nextCursor: String?
}

