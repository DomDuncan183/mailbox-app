import Foundation

// Isolate profile persistence from Keychain, disk photos, and live network access.
enum MailboxCredentials {
    static func removeRetiredTestCredential() throws -> Bool { false }
    static func token(for id: String) throws -> String? { nil }
    static func remove(for id: String) throws {}
}
struct PhotoCache {
    func remove(mailboxID: String) {}
}

@main
struct NotificationProfileChecks {
    @MainActor static func main() async throws {
        let suite = "notification-profile-checks.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        // Upgrading must preserve profiles saved before notification preferences existed.
        defaults.set(Data("""
            [{"id":"MB-A3F2","name":"Home"}]
            """.utf8), forKey: "mailbox.profiles")
        let profiles = MailboxProfiles(defaults: defaults)
        precondition(profiles.profiles.count == 1)
        precondition(profiles.profiles[0].notificationsEnabled)

        // Adding a mailbox after enabling alerts must opt it into subscription sync.
        precondition(profiles.remember(mailboxID: "MB-B123", name: "Office"))
        precondition(profiles.profiles.allSatisfy(\.notificationsEnabled))
        let accessRevision = profiles.accessRevision
        profiles.setNotificationsEnabled(false, for: "MB-A3F2")
        precondition(profiles.notificationRevision == 1)
        precondition(profiles.accessRevision == accessRevision)
        precondition(profiles.profiles[1].notificationsEnabled)

        let restored = MailboxProfiles(defaults: defaults)
        precondition(!restored.profiles[0].notificationsEnabled)
        precondition(restored.profiles[1].notificationsEnabled)
        precondition(restored.remember(mailboxID: "MB-A3F2", name: "House"))
        precondition(!restored.profiles[0].notificationsEnabled, "Recovery must preserve the preference")

        restored.setNotificationsEnabled(false, for: "MB-A3F2")
        restored.setNotificationsEnabled(true, for: "MB-FFFF")
        precondition(restored.notificationRevision == 0)
        restored.setNotificationsEnabled(true, for: "MB-A3F2")
        precondition(restored.notificationRevision == 1)
        precondition(MailboxProfiles(defaults: defaults).profiles[0].notificationsEnabled)

        restored.setNotificationsEnabled(false, for: "MB-B123")
        try await restored.unpair("MB-B123")
        precondition(restored.remember(mailboxID: "MB-B123", name: "Office"))
        precondition(restored.profiles[1].notificationsEnabled, "A newly paired profile should enable alerts")
        print("Notification profile migration, new profiles, independent preferences, persistence, recovery and re-pair checks passed.")

        // Selection persists immediately, without requiring a rename or another save.
        restored.selectedID = "MB-A3F2"
        precondition(MailboxProfiles(defaults: defaults).selectedID == "MB-A3F2")
        restored.selectedID = "MB-B123"
        precondition(MailboxProfiles(defaults: defaults).selectedID == "MB-B123")
        try await restored.unpair("MB-B123")
        precondition(MailboxProfiles(defaults: defaults).selectedID == "MB-A3F2")
        precondition(restored.remember(mailboxID: "MB-B123", name: "Office"))
        precondition(MailboxProfiles(defaults: defaults).selectedID == "MB-B123")
        defaults.removeObject(forKey: "mailbox.lastSelectedProfile")
        defaults.set("MB-B123", forKey: "mailbox.defaultProfile")
        precondition(MailboxProfiles(defaults: defaults).selectedID == "MB-B123")
        defaults.set("MB-FFFF", forKey: "mailbox.lastSelectedProfile")
        defaults.set("MB-FFFF", forKey: "mailbox.defaultProfile")
        let fallback = MailboxProfiles(defaults: defaults)
        precondition(fallback.selectedID == "MB-A3F2")
        try await fallback.unpair("MB-A3F2")
        try await fallback.unpair("MB-B123")
        precondition(MailboxProfiles(defaults: defaults).selectedID == nil)
        print("Last profile selection, relaunch, setup, removal, legacy default migration and empty-profile checks passed.")
    }
}
