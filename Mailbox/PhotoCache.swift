import Foundation
import CryptoKit

struct CachedPhoto: Codable {
    let data: Data
    let etag: String?
    let checkedAt: Date
}

/// An expendable, private cache scoped to the service, mailbox and phone credential.
struct PhotoCache {
    private let directory: URL

    init(directory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("MailboxPhotos", isDirectory: true)) {
        self.directory = directory
    }

    private func url(mailboxID: String, service: String, token: String) -> URL {
        let scope = Data("\(service.utf8.count):\(service)|\(mailboxID)|\(token)".utf8)
        let digest = SHA256.hash(data: scope).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("\(mailboxID)-\(digest).json")
    }

    func load(mailboxID: String, service: String, token: String) -> CachedPhoto? {
        let file = url(mailboxID: mailboxID, service: service, token: token)
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= 200 * 1024, let data = try? Data(contentsOf: file),
              let photo = try? JSONDecoder().decode(CachedPhoto.self, from: data),
              photo.data.count >= 4, photo.data.count <= 128 * 1024,
              photo.data.starts(with: [0xff, 0xd8]), photo.data.suffix(2).elementsEqual([0xff, 0xd9]) else { return nil }
        return photo
    }

    func save(_ photo: CachedPhoto, mailboxID: String, service: String, token: String) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(photo)
            #if os(iOS)
            try data.write(to: url(mailboxID: mailboxID, service: service, token: token), options: [.atomic, .completeFileProtection])
            #else
            try data.write(to: url(mailboxID: mailboxID, service: service, token: token), options: .atomic)
            #endif
        } catch { /* Cache failures must not prevent displaying a downloaded photo. */ }
    }

    func remove(mailboxID: String) {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for file in files where file.lastPathComponent.hasPrefix(mailboxID + "-") {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
