import Foundation
import Observation

struct MailboxProfile: Codable, Identifiable, Equatable {
    let id: String // Discovered Home Module name, also used as the Worker's mailbox ID.
    var name: String
    var macAddress: String? = nil
    var notificationsEnabled = true

    private enum CodingKeys: String, CodingKey {
        case id, name, macAddress, notificationsEnabled
    }

    init(id: String, name: String, macAddress: String? = nil, notificationsEnabled: Bool = true) {
        self.id = id
        self.name = name
        self.macAddress = macAddress
        self.notificationsEnabled = notificationsEnabled
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        macAddress = try values.decodeIfPresent(String.self, forKey: .macAddress)
        // Existing profiles previously followed the app's notification permission.
        notificationsEnabled = try values.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? true
    }
}

@MainActor
@Observable
final class MailboxProfiles {
    private let defaults: UserDefaults
    private(set) var profiles: [MailboxProfile]
    private(set) var cleanupError: String?
    private(set) var accessRevision = 0
    private(set) var notificationRevision = 0
    var photoRequestID: String { "\(selectedID ?? "")-\(accessRevision)" }
    var selectedID: String? {
        didSet { defaults.set(selectedID, forKey: "mailbox.lastSelectedProfile") }
    }

    var selected: MailboxProfile? { profiles.first { $0.id == selectedID } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        profiles = (defaults.data(forKey: "mailbox.profiles")
            .flatMap { try? JSONDecoder().decode([MailboxProfile].self, from: $0) }) ?? []
        do {
            if try MailboxCredentials.removeRetiredTestCredential() {
                profiles.removeAll { $0.id == "MB-B5B8" && $0.name == "Test mailbox" }
            }
        } catch {
            cleanupError = "Couldn't clean up the retired test credential. Unlock your phone and restart the app."
        }

        let savedSelection = defaults.string(forKey: "mailbox.lastSelectedProfile")
        let legacyDefault = defaults.string(forKey: "mailbox.defaultProfile")
        selectedID = [savedSelection, legacyDefault].compactMap { $0 }
            .first { id in profiles.contains { $0.id == id } } ?? profiles.first?.id
        persist()
    }

    func nameError(_ input: String, excluding id: String? = nil) -> String? {
        MailboxNameRules.error(input, existingNames: profiles.filter { $0.id != id }.map(\.name))
    }

    @discardableResult
    func remember(mailboxID: String, name: String? = nil) -> Bool {
        guard mailboxID.range(of: "^MB-[A-Z0-9]{4}$", options: .regularExpression) != nil else { return false }
        if let index = profiles.firstIndex(where: { $0.id == mailboxID }) {
            if let name {
                guard nameError(name, excluding: mailboxID) == nil else { return false }
                profiles[index].name = MailboxNameRules.resolved(name)
            }
        } else {
            guard nameError(name ?? "") == nil else { return false }
            let address = macAddress(for: mailboxID)
            let profile = MailboxProfile(
                id: mailboxID,
                name: MailboxNameRules.resolved(name ?? ""),
                macAddress: address
            )
            profiles.append(profile)
        }
        selectedID = mailboxID
        accessRevision += 1
        persist()
        return true
    }

    func macAddress(for mailboxID: String) -> String? {
        let saved = profiles.first(where: { $0.id == mailboxID })?.macAddress
            ?? defaults.string(forKey: "mailbox.macAddress.\(mailboxID)")
        return saved.flatMap(MACAddress.normalized)
    }

    func updateMACAddress(_ address: String, for mailboxID: String) {
        guard let normalized = MACAddress.normalized(address),
              mailboxID == "MB-" + normalized.replacingOccurrences(of: ":", with: "").suffix(4) else { return }
        // Bluetooth connects before a new mailbox profile is registered.
        defaults.set(normalized, forKey: "mailbox.macAddress.\(mailboxID)")
        if let index = profiles.firstIndex(where: { $0.id == mailboxID }) {
            profiles[index].macAddress = normalized
            persist()
        }
    }

    func rename(_ id: String, to name: String) {
        guard nameError(name, excluding: id) == nil,
              let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].name = MailboxNameRules.resolved(name)
        persist()
    }

    func setNotificationsEnabled(_ enabled: Bool, for id: String) {
        guard let index = profiles.firstIndex(where: { $0.id == id }),
              profiles[index].notificationsEnabled != enabled else { return }
        profiles[index].notificationsEnabled = enabled
        notificationRevision += 1
        persist()
    }

    func unpair(_ id: String) async throws {
        if let token = try MailboxCredentials.token(for: id) {
            do { try await WorkerClient(baseURL: AppConfiguration.workerBaseURL).unpair(mailboxID: id, token: token) }
            catch WorkerError.unauthorized { /* Already revoked by recovery or a previous attempt. */ }
            try MailboxCredentials.remove(for: id)
        }
        PhotoCache().remove(mailboxID: id)
        remove(id)
    }

    private func remove(_ id: String) {
        guard profiles.contains(where: { $0.id == id }) else { return }
        profiles.removeAll { $0.id == id }
        defaults.removeObject(forKey: "mailbox.macAddress.\(id)")
        if selectedID == id { selectedID = profiles.first?.id }
        accessRevision += 1
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(profiles) {
            defaults.set(data, forKey: "mailbox.profiles")
        }
        defaults.set(selectedID, forKey: "mailbox.lastSelectedProfile")
    }
}
