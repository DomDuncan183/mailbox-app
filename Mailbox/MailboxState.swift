import Observation
import UIKit
#if PUSH_NOTIFICATIONS
import UserNotifications
#endif

@MainActor
@Observable
final class MailboxState {
    private(set) var notificationMailboxID: String?
    private(set) var notificationID = UUID()
    private(set) var registrationRevision = 0
    private(set) var notificationsEnabled = false
    private(set) var notificationsDenied = false
    var errorMessage: String?
    private(set) var deviceToken: String?

    var notificationDescription: String {
        #if PUSH_NOTIFICATIONS
        if notificationsEnabled {
            return "Notifications are allowed. Choose alerts for each mailbox in Mailboxes."
        }
        if notificationsDenied {
            return "Allow notifications in Settings to receive mail and battery alerts."
        }
        return "Get notifications for new mail, low charge, and battery faults."
        #else
        return "Push notifications are disabled in this test build. You can still set up your Home Module over Bluetooth."
        #endif
    }

    #if PUSH_NOTIFICATIONS
    func refreshNotificationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationsEnabled = [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus)
        notificationsDenied = settings.authorizationStatus == .denied
        registrationRevision += 1
        if notificationsEnabled { UIApplication.shared.registerForRemoteNotifications() }
    }

    func enableNotifications() async {
        do {
            _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            errorMessage = nil
            await refreshNotificationStatus()
        } catch {
            errorMessage = "Couldn't enable notifications. Please try again."
        }
    }

    func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    #endif

    // Never fetch arbitrary URLs supplied in a push. Use the saved mailbox credential.
    func receive(_ payload: [AnyHashable: Any]) {
        guard let id = payload["mailbox_id"] as? String,
              id.range(of: "^MB-[A-Z0-9]{4}$", options: .regularExpression) != nil else { return }
        notificationMailboxID = id
        notificationID = UUID()
    }

    var notificationSyncID: String {
        "\(deviceToken ?? "")-\(notificationsEnabled)-\(registrationRevision)"
    }

    func syncNotifications(profiles: [MailboxProfile]) async {
        guard !notificationsEnabled || deviceToken != nil else { return }
        let token = notificationsEnabled ? deviceToken : nil
        let client = WorkerClient(baseURL: AppConfiguration.workerBaseURL)
        var failed = false
        for profile in profiles {
            guard !Task.isCancelled else { return }
            do {
                guard let credential = try MailboxCredentials.token(for: profile.id) else { continue }
                try await client.updateNotifications(mailboxID: profile.id, token: credential,
                    deviceToken: profile.notificationsEnabled ? token : nil, environment: Self.pushEnvironment)
            } catch is CancellationError { return }
            catch WorkerError.unauthorized { continue }
            catch { if Task.isCancelled { return }; failed = true }
        }
        errorMessage = failed ? "Mailbox alerts couldn't sync. Reopen the app to retry." : nil
    }

    // Distribution signing can change the entitlement even for a Release build.
    // Read the installed provisioning profile to also support Release development builds.
    private static var pushEnvironment: String {
        if let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
           let data = try? Data(contentsOf: url),
           let text = String(data: data, encoding: .isoLatin1),
           let start = text.range(of: "<plist"), let end = text.range(of: "</plist>", range: start.lowerBound..<text.endIndex),
           let xml = String(text[start.lowerBound..<end.upperBound]).data(using: .isoLatin1),
           let profile = try? PropertyListSerialization.propertyList(from: xml, format: nil) as? [String: Any],
           let entitlements = profile["Entitlements"] as? [String: Any],
           let environment = entitlements["aps-environment"] as? String {
            return environment == "production" ? "production" : "sandbox"
        }
        #if DEBUG
        return "sandbox"
        #else
        return "production"
        #endif
    }

    func register(deviceToken data: Data) {
        deviceToken = data.map { String(format: "%02x", $0) }.joined()
    }
}

// The app requests permission from the home screen and registers again on activation.
#if PUSH_NOTIFICATIONS
final class MailboxAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    let mailbox = MailboxState()

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        mailbox.register(deviceToken: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        mailbox.errorMessage = "Delivery alerts couldn't connect. Please reopen the app to try again."
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        Task { @MainActor in
            completionHandler([.banner, .sound])
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        // UIKit's completion work can update scene snapshots. Keep it on the main
        // actor; the async delegate bridge can invoke it on a background executor.
        Task { @MainActor in
            if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
                mailbox.receive(response.notification.request.content.userInfo)
            }
            completionHandler()
        }
    }
}

#endif
