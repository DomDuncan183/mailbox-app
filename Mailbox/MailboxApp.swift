import SwiftUI

@main
struct MailboxApp: App {
    @State private var profiles = MailboxProfiles()
    #if PUSH_NOTIFICATIONS
    @UIApplicationDelegateAdaptor(MailboxAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    #else
    @State private var mailbox = MailboxState()
    #endif

    var body: some Scene {
        WindowGroup {
            ContentView(profiles: profiles)
                #if PUSH_NOTIFICATIONS
                .environment(appDelegate.mailbox)
                .task { await appDelegate.mailbox.refreshNotificationStatus() }
                .task(id: "\(profiles.accessRevision)-\(profiles.notificationRevision)-\(appDelegate.mailbox.notificationSyncID)") {
                    await appDelegate.mailbox.syncNotifications(profiles: profiles.profiles)
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        Task { await appDelegate.mailbox.refreshNotificationStatus() }
                    }
                }
                #else
                .environment(mailbox)
                #endif
        }
    }
}
