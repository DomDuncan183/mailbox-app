import SwiftUI

struct MailboxProfilesView: View {
    let profiles: MailboxProfiles
    let onReturnHome: () -> Void
    @Environment(MailboxState.self) private var mailbox
    @Environment(\.dismiss) private var dismiss
    @State private var sharingProfile: MailboxProfile?
    @State private var wifiProfile: MailboxProfile?
    @State private var recoveryProfile: MailboxProfile?
    @State private var showingSetup = false
    @State private var removal: MailboxProfile?
    @State private var error: String?
    @State private var unpairing = false
    @State private var renamingID: String?
    @State private var draftName = ""
    @FocusState private var focusedNameID: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Button {
                        showingSetup = true
                    } label: {
                        HStack {
                            Label("Add mailbox", systemImage: "plus")
                            Spacer(minLength: 0)
                        }
                        .padding(20)
                        .contentShape(.interaction, Rectangle())
                        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 24))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)
                    Text("Your mailboxes").font(.headline).foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                    if profiles.profiles.isEmpty {
                        Text("Set up a Home Module to add your first mailbox.")
                            .foregroundStyle(.secondary).padding(.horizontal, 12)
                    }
                    ForEach(profiles.profiles) { profile in
                        SwipeToRemoveCard(onRemove: { removal = profile }) {
                            mailboxCard(profile)
                        }
                    }
                }.padding(20)
            }
            .modifier(AppSurface())
            .navigationTitle("Mailboxes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .disabled(unpairing)
            .confirmationDialog("Unpair this phone?", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }), titleVisibility: .visible) {
                if let profile = removal {
                    Button("Unpair \(profile.name)", role: .destructive) {
                        unpairing = true
                        Task { @MainActor in
                            defer { unpairing = false }
                            do { try await profiles.unpair(profile.id) }
                            catch { self.error = error.localizedDescription }
                        }
                    }
                }
            } message: { Text("This revokes this phone’s access and removes the mailbox here. Other phones keep their access.") }
            .alert("Couldn't unpair", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK") { error = nil }
            } message: { Text(error ?? "") }
            .sheet(item: $sharingProfile) { profile in
                ShareMailboxAccessView(profile: profile)
            }
            .sheet(item: $wifiProfile) { profile in
                ProvisioningView(setupProfiles: profiles, expectedMailboxID: profile.id, mode: .wifiOnly) { _ in onReturnHome() }
                    .presentationBackground(AppTheme.background)
            }
            .sheet(item: $recoveryProfile) { profile in
                PairMailboxView(profiles: profiles, expectedMailboxID: profile.id)
                    .presentationBackground(AppTheme.background)
            }
            .sheet(isPresented: $showingSetup) {
                AddMailboxView(profiles: profiles, onReturnHome: onReturnHome)
                    .presentationBackground(AppTheme.background)
            }

        }
    }

    private func mailboxCard(_ profile: MailboxProfile) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            if renamingID == profile.id {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 8) {
                        TextField("Home", text: $draftName)
                            .font(.headline)
                            .textFieldStyle(.plain)
                            .padding(.vertical, 8)
                            .overlay(alignment: .bottom) {
                                Rectangle().fill(Color.accentColor.opacity(0.5)).frame(height: 1)
                            }
                            .focused($focusedNameID, equals: profile.id)
                            .submitLabel(.done)
                            .onSubmit { saveName(for: profile) }
                            .accessibilityLabel("Mailbox name")
                        Button { saveName(for: profile) } label: {
                            Image(systemName: "checkmark")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                                .background(Color.accentColor, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Save mailbox name")
                        .disabled(profiles.nameError(draftName, excluding: profile.id) != nil)
                        .opacity(profiles.nameError(draftName, excluding: profile.id) == nil ? 1 : 0.4)
                        Button { finishRenaming() } label: {
                            Image(systemName: "xmark")
                                .font(.body.weight(.medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 44, height: 44)
                                .background(Color.secondary.opacity(0.12), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Cancel renaming")
                    }
                    Text(profile.id).font(.caption).foregroundStyle(.secondary)
                    if let validation = profiles.nameError(draftName, excluding: profile.id) {
                        Text(validation).font(.footnote).foregroundStyle(.red)
                    }
                }
            } else {
                Button {
                    profiles.selectedID = profile.id
                    dismiss()
                } label: {
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(profile.name).foregroundStyle(.primary).font(.headline)
                            Text(profile.id).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if profiles.selectedID == profile.id {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.blue)
                                .accessibilityLabel("Selected mailbox")
                        }
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }

            if renamingID != profile.id {
                MailDetectionSetting(mailboxID: profile.id)

                #if PUSH_NOTIFICATIONS
                Toggle("Mailbox notifications", isOn: Binding(
                    get: { profiles.profiles.first(where: { $0.id == profile.id })?.notificationsEnabled ?? false },
                    set: { enabled in
                        profiles.setNotificationsEnabled(enabled, for: profile.id)
                        if enabled && !mailbox.notificationsEnabled && !mailbox.notificationsDenied {
                            Task { await mailbox.enableNotifications() }
                        }
                    }
                ))
                .tint(.blue)
                if profile.notificationsEnabled && !mailbox.notificationsEnabled {
                    Button(mailbox.notificationsDenied ? "Allow notifications in Settings" : "Allow notifications") {
                        if mailbox.notificationsDenied { mailbox.openSettings() }
                        else { Task { await mailbox.enableNotifications() } }
                    }
                    .font(.subheadline)
                }
                #endif

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12)], spacing: 12) {
                    Button("Share access", systemImage: "square.and.arrow.up") { sharingProfile = profile }
                    Button("Rename", systemImage: "pencil") {
                        draftName = profile.name
                        withAnimation(.easeInOut(duration: 0.2)) { renamingID = profile.id }
                        focusedNameID = profile.id
                    }
                    Button("Change Wi-Fi", systemImage: "wifi") { wifiProfile = profile }
                    Button("Recover", systemImage: "key") {
                        recoveryProfile = profile
                    }
                }
                .buttonStyle(MailboxActionStyle())
            }
        }
    }

    private func saveName(for profile: MailboxProfile) {
        guard profiles.nameError(draftName, excluding: profile.id) == nil else { return }
        profiles.rename(profile.id, to: draftName)
        finishRenaming()
    }

    private func finishRenaming() {
        focusedNameID = nil
        withAnimation(.easeInOut(duration: 0.2)) { renamingID = nil }
        draftName = ""
    }

}


private struct MailboxActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 48)
            .foregroundStyle(isEnabled ? Color.blue : Color.secondary)
            .background(Color.blue.opacity(configuration.isPressed ? 0.2 : 0.1), in: RoundedRectangle(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18).strokeBorder(Color.blue.opacity(isEnabled ? 0.25 : 0.1))
            }
            .opacity(isEnabled ? 1 : 0.6)
            .contentShape(RoundedRectangle(cornerRadius: 18))
    }
}

private struct MailDetectionSetting: View {
    let mailboxID: String
    @State private var enabled = false
    @State private var loaded = false
    @State private var saving = false
    @State private var error: String?
    private let client = WorkerClient(baseURL: AppConfiguration.workerBaseURL)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Filter empty mailbox alerts", isOn: Binding(get: { enabled }, set: { value in
                Task { await update(value) }
            }))
            .tint(.blue)
            .disabled(!loaded || saving)
            Text("Sends new photos to Roboflow to skip alerts when the mailbox looks empty. If detection is unavailable, alerts continue. Applies to everyone sharing this mailbox.")
                .font(.caption).foregroundStyle(.secondary)
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
                Button("Try again") { Task { await update(nil) } }.font(.caption)
            }
            if saving { ProgressView().accessibilityLabel("Saving mail detection setting") }
        }
        .task { await update(nil) }
    }

    @MainActor private func update(_ value: Bool?) async {
        guard !saving else { return }
        saving = true
        error = nil
        defer { saving = false }
        do {
            guard let token = try MailboxCredentials.token(for: mailboxID) else { throw WorkerError.notPaired }
            let response = try await client.detection(mailboxID: mailboxID, token: token, enabled: value)
            enabled = response.enabled
            loaded = true
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
