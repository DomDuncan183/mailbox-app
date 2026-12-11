import Foundation

@main
struct PhotoCacheChecks {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = PhotoCache(directory: directory)
        let photo = CachedPhoto(data: Data([0xff, 0xd8, 0xff, 0xd9]), etag: "\"version-1\"", checkedAt: Date())
        let token = String(repeating: "a", count: 64)
        cache.save(photo, mailboxID: "MB-A3F2", service: "https://worker.example", token: token)
        // A new cache instance restores the image and version after relaunch.
        let restored = PhotoCache(directory: directory).load(mailboxID: "MB-A3F2", service: "https://worker.example", token: token)
        precondition(restored?.data == photo.data && restored?.etag == photo.etag)
        precondition(cache.load(mailboxID: "MB-FFFF", service: "https://worker.example", token: token) == nil)
        precondition(cache.load(mailboxID: "MB-A3F2", service: "https://other.example", token: token) == nil)
        precondition(cache.load(mailboxID: "MB-A3F2", service: "https://worker.example", token: String(repeating: "b", count: 64)) == nil)
        let file = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first!
        precondition(!file.lastPathComponent.contains(token))
        try Data("corrupted cache".utf8).write(to: file)
        precondition(cache.load(mailboxID: "MB-A3F2", service: "https://worker.example", token: token) == nil)
        cache.save(photo, mailboxID: "MB-A3F2", service: "https://worker.example", token: token)
        cache.save(photo, mailboxID: "MB-FFFF", service: "https://worker.example", token: token)
        cache.remove(mailboxID: "MB-A3F2")
        precondition(cache.load(mailboxID: "MB-A3F2", service: "https://worker.example", token: token) == nil)
        precondition(cache.load(mailboxID: "MB-FFFF", service: "https://worker.example", token: token) != nil)
        print("Persistent photo cache, credential isolation, corruption and removal checks passed.")
    }
}
