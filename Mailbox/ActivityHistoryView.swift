import SwiftUI

struct ActivityHistoryCard: View {
    let profile: MailboxProfile?
    let history: ActivityHistoryStore
    let onViewAll: () -> Void
    let onSelect: (MailboxActivity) -> Void
    var previewLimit = 3
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 16) {
            HStack {
                Label("Activity history", systemImage: "clock.arrow.circlepath").font(.headline)
                Spacer()
                if profile != nil {
                    Button("View all", action: onViewAll)
                        .font(.subheadline.weight(.medium))
                        .buttonStyle(.bordered).buttonBorderShape(.capsule)
                }
            }
            if previewLimit > 0 {
            if profile == nil {
                Text("Add a mailbox to see its activity.").foregroundStyle(.secondary)
            } else if history.isLoading && history.events.isEmpty {
                ProgressView("Loading activity…")
            } else if history.events.isEmpty && history.errorMessage == nil {
                Text("No activity yet. New photo uploads will appear here.").foregroundStyle(.secondary)
            }
            ForEach(Array(history.events.prefix(previewLimit))) { event in
                Button { onSelect(event) } label: { ActivityRow(event: event) }.buttonStyle(.plain)
            }
            }
            if let error = history.errorMessage {
                Text(error).font(.footnote).foregroundStyle(.red).lineLimit(2)
                Button("Retry") { Task { await history.load() } }.buttonStyle(.bordered)
            }
            if !compact { Text("Times show when photos were uploaded.").font(.caption).foregroundStyle(.secondary) }
        }
        .padding(compact ? 12 : 20).frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 20))
    }
}

struct ActivityHistoryView: View {
    let profile: MailboxProfile
    @Environment(\.dismiss) private var dismiss
    @State private var history = ActivityHistoryStore()
    @State private var selectedEvent: MailboxActivity?

    private var days: [Date] {
        Set(history.events.map { Calendar.current.startOfDay(for: $0.date) }).sorted(by: >)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(profile.name).font(.headline)
                    Text("Photo uploads for this mailbox. Times reflect uploads, rather than confirmed delivery or notification receipt.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }.listRowBackground(AppTheme.card)
                if history.isLoading && history.events.isEmpty { ProgressView("Loading activity…") }
                if let error = history.errorMessage {
                    Section {
                        Text(error).foregroundStyle(.red)
                        Button("Retry") { Task { await history.load() } }
                    }.listRowBackground(AppTheme.card)
                } else if !history.isLoading && history.events.isEmpty {
                    ContentUnavailableView("No activity yet", systemImage: "clock", description: Text("New photo uploads will appear here."))
                        .listRowBackground(AppTheme.card)
                }
                ForEach(days, id: \.self) { day in
                    Section(day.formatted(date: .abbreviated, time: .omitted)) {
                        ForEach(history.events.filter { Calendar.current.isDate($0.date, inSameDayAs: day) }) { event in
                            Button { selectedEvent = event } label: { ActivityRow(event: event) }.buttonStyle(.plain)
                        }
                    }.listRowBackground(AppTheme.card)
                }
            }
            .scrollContentBackground(.hidden)
            .modifier(AppSurface())
            .navigationTitle("Activity history")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .refreshable { await history.load() }
            .task { history.select(mailboxID: profile.id); await history.load() }
            .sheet(item: $selectedEvent) { event in ActivityPhotoView(profile: profile, event: event) }
        }
    }
}

private struct ActivityRow: View {
    let event: MailboxActivity
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: event.symbol).foregroundStyle(.blue)
                .frame(width: 40, height: 40)
                .background(Color.blue.opacity(0.1), in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(event.title).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                Text(event.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4).contentShape(Rectangle())
    }
}

struct ActivityPhotoView: View {
    let profile: MailboxProfile
    let event: MailboxActivity
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var fullscreenPhoto: FullscreenPhoto?
    @State private var error: String?
    @State private var loading = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(profile.name).font(.headline)
                    Text(event.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                    if let image {
                        Button { fullscreenPhoto = FullscreenPhoto(image: image) } label: {
                            Image(uiImage: image).resizable().scaledToFit()
                        }.buttonStyle(.plain)
                        .accessibilityLabel("Open mailbox photo full screen")
                        .accessibilityHint("Pinch or double-tap to zoom")
                    }
                    if loading { ProgressView("Loading photo…") }
                    if let error {
                        Text(error).foregroundStyle(.red)
                        Button("Retry") { Task { await load() } }.buttonStyle(.bordered)
                    }
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
            .modifier(AppSurface())
            .navigationTitle("Mailbox photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .fullScreenCover(item: $fullscreenPhoto) { photo in PhotoViewer(image: photo.image) }
            .task { await load() }
        }
    }

    private func load() async {
        guard !loading else { return }
        loading = true; error = nil
        defer { loading = false }
        do {
            guard let token = try MailboxCredentials.token(for: profile.id) else { throw WorkerError.notPaired }
            let data = try await WorkerClient(baseURL: AppConfiguration.workerBaseURL)
                .historicalPhoto(mailboxID: profile.id, filename: event.filename, token: token)
            try Task.checkCancellation()
            guard try MailboxCredentials.token(for: profile.id) == token else { throw WorkerError.notPaired }
            guard let decoded = UIImage(data: data) else { throw WorkerError.invalidImage }
            image = decoded
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            image = nil
            self.error = "Couldn't open this photo. \(error.localizedDescription)"
        }
    }
}
