import SwiftUI

struct ContentView: View {
    @Environment(MailboxState.self) private var mailbox
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var importedCode: MailboxAccessCode?
    @State private var invalidAccessLink = false
    @State private var showingProfiles = false
    @State private var showingMailboxPicker = false
    @State private var showingError = false
    @ScaledMetric(relativeTo: .body) private var mailboxRowHeight = 56
    let profiles: MailboxProfiles
    @State private var photos = LatestPhotoStore()
    @State private var battery = BatteryStore()
    @State private var history = ActivityHistoryStore()
    @State private var historyProfile: MailboxProfile?
    @State private var activityPhoto: MailboxActivity?
    @State private var fullscreenPhoto: FullscreenPhoto?

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let limit = typeSize.isAccessibilitySize ? 0 : (geometry.size.height > 780 ? 2 : (geometry.size.height > 650 ? 1 : 0))
                VStack(alignment: .leading, spacing: 10) {
                    header
                    mailboxSelector
                    photoControls
                    photoPanel
                    activityCard(limit: limit)
                    notificationPrompt
                    errorNotice
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
            }
            .modifier(AppSurface())
            .toolbar(.hidden, for: .navigationBar)
            .onOpenURL { url in
                do { importedCode = try MailboxAccessCode(url: url) }
                catch { invalidAccessLink = true }
            }
            .sheet(item: $importedCode) { code in ImportMailboxAccessView(code: code, profiles: profiles) }
            .alert("Invalid mailbox code", isPresented: $invalidAccessLink) {
                Button("OK", role: .cancel) {}
            } message: { Text("Ask the mailbox owner to share a new access QR code.") }
            .task(id: profiles.photoRequestID) {
                photos.select(mailboxID: profiles.selectedID)
                history.select(mailboxID: profiles.selectedID)
                battery.select(mailboxID: profiles.selectedID)
                await refreshMailbox()
            }
            .task(id: mailbox.notificationID) {
                guard let id = mailbox.notificationMailboxID,
                      profiles.profiles.contains(where: { $0.id == id }) else { return }
                if profiles.selectedID == id { await refreshMailbox() }
                else { profiles.selectedID = id }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await battery.load() } }
            }
            .sheet(item: $historyProfile) { profile in
                ActivityHistoryView(profile: profile).presentationBackground(AppTheme.background)
            }
            .sheet(item: $activityPhoto) { event in
                if let profile = profiles.selected { ActivityPhotoView(profile: profile, event: event) }
            }
            .sheet(isPresented: $showingProfiles) {
                MailboxProfilesView(profiles: profiles) { showingProfiles = false }
                    .presentationBackground(AppTheme.background)
            }
            .fullScreenCover(item: $fullscreenPhoto) { photo in PhotoViewer(image: photo.image) }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Label("LetterPeek", systemImage: "envelope.badge.fill")
                .font(.title2.bold()).foregroundStyle(.blue).lineLimit(1).minimumScaleFactor(0.75)
            Spacer(minLength: 8)
            Button { showingProfiles = true } label: {
                Label("Mailboxes", systemImage: "tray.2")
                    .font(.subheadline.weight(.medium)).lineLimit(1)
                    .padding(.horizontal, 14).frame(minHeight: 44)
                    .background(AppTheme.card, in: Capsule()).contentShape(Capsule())
            }.buttonStyle(.plain).foregroundStyle(.blue)
        }.padding(24)
    }

    @ViewBuilder private var mailboxSelector: some View {
        if !profiles.profiles.isEmpty {
            Button { showingMailboxPicker = true } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Current mailbox").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        Text(profiles.selected?.name ?? "Choose mailbox")
                            .font(.headline).foregroundStyle(.blue).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.blue)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 20))
                .contentShape(RoundedRectangle(cornerRadius: 20))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Current mailbox")
            .accessibilityValue(profiles.selected?.name ?? "None selected")
            .popover(isPresented: $showingMailboxPicker, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
                mailboxPicker.presentationCompactAdaptation(.popover)
            }
        }
    }

    private var batteryIndicator: (title: String, icon: String, color: Color) {
        guard battery.errorMessage == nil, let reading = battery.reading,
              reading.fault == "0000" else {
            return ("Check", "exclamationmark.triangle.fill", .red)
        }
        if reading.needsAttention {
            return ("Low", "battery.0percent", .orange)
        }
        return ("Good", "battery.100percent", .blue)
    }

    @ViewBuilder private var batteryStatus: some View {
        if profiles.selected != nil {
            let indicator = batteryIndicator
            photoControlLabel(indicator.title, systemImage: indicator.icon)
                .foregroundStyle(indicator.color)
                .background(AppTheme.card, in: Capsule())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Battery: \(indicator.title)")
        }
    }

    private func photoControlLabel(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.subheadline.weight(.medium))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
    }

    private var photoPanel: some View {
        GeometryReader { geometry in
            let side = max(0, min(geometry.size.width, geometry.size.height))
            Group {
                if profiles.profiles.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "tray").font(.title).foregroundStyle(.secondary)
                        Text("Add a mailbox to see photos").font(.headline)
                        Text("Tap Mailboxes to get started.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .padding(12)
                } else if let image = photos.image {
                    Button { fullscreenPhoto = FullscreenPhoto(image: image) } label: {
                        Image(uiImage: image).resizable().scaledToFit()
                            .frame(width: side, height: side)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open latest mailbox photo full screen")
                    .accessibilityHint("Pinch or double-tap to zoom")
                } else if photos.isLoading {
                    ProgressView("Loading latest photo…")

                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "tray").font(.title).foregroundStyle(.secondary)
                        Text("Waiting for mail").font(.headline)
                        Text(profiles.selected == nil ? "Add a mailbox to see its photos." : "Your latest mailbox photo will appear here.")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(2)
                    }.padding(12)
                }
            }
            .frame(width: side, height: side)
            .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 24))
            .clipShape(RoundedRectangle(cornerRadius: 24))
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: .infinity)
    }

    private func activityCard(limit: Int) -> some View {
        ActivityHistoryCard(profile: profiles.selected, history: history,
            onViewAll: { historyProfile = profiles.selected }, onSelect: { activityPhoto = $0 },
            previewLimit: limit, compact: true)
    }

    private var isRefreshing: Bool {
        photos.isLoading || history.isLoading || battery.isLoading
    }

    private var photoControls: some View {
        HStack(spacing: 12) {
            Button {
                if profiles.selected != nil { Task { await refreshMailbox() } }
                else { showingProfiles = true }
            } label: {
                photoControlLabel(isRefreshing ? "Loading…" : "Refresh", systemImage: "arrow.clockwise")
                    .foregroundStyle(.white)
                    .background(.blue, in: Capsule())
            }
            .buttonStyle(.plain).disabled(isRefreshing)
            .opacity(isRefreshing ? 0.5 : 1)
            batteryStatus
            Spacer(minLength: 0)
            if let date = photos.loadedAt {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Last checked")
                    Text(date, style: .time)
                }.font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    @ViewBuilder private var notificationPrompt: some View {
        #if PUSH_NOTIFICATIONS
        if !mailbox.notificationsEnabled {
            Button {
                if mailbox.notificationsDenied { mailbox.openSettings() }
                else { Task { await mailbox.enableNotifications() } }
            } label: {
                Label(mailbox.notificationsDenied ? "Enable notifications in Settings" : "Enable notifications", systemImage: "bell")
                    .font(.subheadline).frame(maxWidth: .infinity, minHeight: 44)
            }.buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
        #endif
    }

    private var updateError: String? { profiles.cleanupError ?? photos.errorMessage ?? battery.errorMessage ?? mailbox.errorMessage }
    @ViewBuilder private var errorNotice: some View {
        if let updateError {
            Button { showingError = true } label: {
                Label("Mailbox update needs attention", systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.red).lineLimit(1).frame(minHeight: 44)
            }
            .alert("Mailbox update", isPresented: $showingError) {
                Button("OK", role: .cancel) {}
            } message: { Text(updateError) }
        }
    }

    private func refreshMailbox() async {
        async let photoLoad: Void = photos.load()
        async let historyLoad: Void = history.load()
        async let batteryLoad: Void = battery.load()
        _ = await (photoLoad, historyLoad, batteryLoad)
    }

    private var mailboxPicker: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(profiles.profiles) { profile in
                    Button {
                        profiles.selectedID = profile.id
                        showingMailboxPicker = false
                    } label: {
                        HStack(spacing: 12) {
                            Text(profile.name)
                                .foregroundStyle(.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if profiles.selectedID == profile.id {
                                Image(systemName: "checkmark").foregroundStyle(.blue)
                            }
                        }
                        .padding(.horizontal, 16)
                        .frame(minHeight: mailboxRowHeight)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(profiles.selectedID == profile.id ? [.isSelected] : [])
                    if profile.id != profiles.profiles.last?.id {
                        Divider().padding(.horizontal, 16)
                    }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 280, height: min(CGFloat(profiles.profiles.count) * (mailboxRowHeight + 1), 336))
        .accessibilityLabel("Choose mailbox")
    }


}

#Preview {
    ContentView(profiles: MailboxProfiles()).environment(MailboxState())
}
