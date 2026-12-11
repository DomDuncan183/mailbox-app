import Foundation

@main
struct HomeModuleInfoChecks {
    @MainActor
    static func main() throws {
        let info = HomeModuleInfo(mailboxId: "MB-A3F2", macAddress: "aa:bb:cc:dd:a3:f2")
        let address = try info.validatedMACAddress(for: "MB-A3F2")
        precondition(address == "AA:BB:CC:DD:A3:F2")
        precondition(MACAddress.normalized("AA:BB:CC:DD:A3") == nil)
        precondition(MACAddress.normalized("AA:BB:CC:DD:ZZ:ZZ") == nil)
        do {
            _ = try info.validatedMACAddress(for: "MB-FFFF")
            fatalError("Accepted another mailbox's identity")
        } catch WorkerError.unexpectedMailbox {}
        do {
            _ = try HomeModuleInfo(mailboxId: "MB-A3F2", macAddress: "AA:BB:CC:DD:00:00")
                .validatedMACAddress(for: "MB-A3F2")
            fatalError("Accepted a MAC address for another device")
        } catch WorkerError.invalidResponse {}
        // Profiles saved before MAC address support must still decode.
        let legacy = Data(#"{"id":"MB-A3F2","name":"Home"}"#.utf8)
        var profile = try JSONDecoder().decode(MailboxProfile.self, from: legacy)
        precondition(profile.macAddress == nil && profile.name == "Home")
        profile.macAddress = address
        let restored = try JSONDecoder().decode(MailboxProfile.self, from: JSONEncoder().encode(profile))
        precondition(restored.macAddress == address)
        let suiteName = "MailboxMACChecks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let profiles = MailboxProfiles(defaults: defaults)
        precondition(profiles.profiles.isEmpty)
        profiles.updateMACAddress(address, for: "MB-A3F2")
        precondition(profiles.profiles.isEmpty)
        let reopened = MailboxProfiles(defaults: defaults)
        precondition(reopened.macAddress(for: "MB-A3F2") == address)
        precondition(reopened.remember(mailboxID: "MB-A3F2", name: "Home"))
        precondition(reopened.profiles.first?.macAddress == address)
        let savedProfile = MailboxProfiles(defaults: defaults)
        precondition(savedProfile.profiles.first?.macAddress == address)
        precondition(savedProfile.macAddress(for: "MB-FFFF") == nil)
        print("MAC validation, mailbox identity, profile migration, and saving before registration checks passed.")
    }
}
