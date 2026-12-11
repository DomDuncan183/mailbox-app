import SwiftUI

struct AddMailboxView: View {
    let profiles: MailboxProfiles
    let onReturnHome: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var destination: Destination?

    private enum Destination: String, Identifiable {
        case setup, join, recover
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    choice("Bluetooth setup", description: "Set up a new Home Module nearby and connect it to Wi-Fi.",
                           symbol: "antenna.radiowaves.left.and.right", destination: .setup)
                    choice("Join existing mailbox", description: "Request access from the LetterPeek app on a phone already paired with this mailbox.",
                           symbol: "person.badge.plus", destination: .join)
                    choice("Recover mailbox access", description: "Use Bluetooth and your Home Module’s setup password to restore access on this phone. Other phones will need to pair again.",
                           symbol: "key", destination: .recover)
                }
                .padding(20)
            }
            .modifier(AppSurface())
            .navigationTitle("Add mailbox")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .sheet(item: $destination) { destination in
                switch destination {
                case .setup:
                    ProvisioningView(setupProfiles: profiles) { _ in onReturnHome() }
                        .presentationBackground(AppTheme.background)
                case .join:
                    RemotePairMailboxView(profiles: profiles)
                        .presentationBackground(AppTheme.background)
                case .recover:
                    ProvisioningView(setupProfiles: profiles, mode: .recovery) { _ in onReturnHome() }
                        .presentationBackground(AppTheme.background)
                }
            }
        }
    }

    private func choice(_ title: String, description: String, symbol: String, destination: Destination) -> some View {
        Button { self.destination = destination } label: {
            HStack(alignment: .top, spacing: 16) {
                Image(systemName: symbol)
                    .font(.title2).foregroundStyle(.blue)
                    .frame(width: 32)
                VStack(alignment: .leading, spacing: 8) {
                    Text(title).font(.headline).foregroundStyle(.primary)
                    Text(description).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 24))
            .contentShape(RoundedRectangle(cornerRadius: 24))
        }
        .buttonStyle(.plain)
    }
}
