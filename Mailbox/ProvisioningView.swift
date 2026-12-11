import SwiftUI
import ESPProvision

struct ProvisioningView: View {
    private let profiles: MailboxProfiles?
    @State private var showingPasswordScanner = false
    var onProvisioned: (String) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    private enum Field: Hashable { case mailboxName, setupPassword }
    private struct NetworkEntry: Identifiable {
        let id = UUID()
        let scannedNetwork: String?
    }
    @State private var networkEntry: NetworkEntry?
    @State private var submittedNetwork = false
    @FocusState private var focusedField: Field?
    @State private var model: ProvisioningModel

    init(setupProfiles: MailboxProfiles? = nil, expectedMailboxID: String? = nil, mode: ProvisioningModel.Mode = .setup,
         onProvisioned: @escaping (String) -> Void = { _ in }) {
        self.profiles = setupProfiles
        self.onProvisioned = onProvisioned
        _model = State(initialValue: ProvisioningModel(setupProfiles: setupProfiles, expectedMailboxID: expectedMailboxID, mode: mode))
    }

    private var title: String {
        switch model.mode {
        case .setup: "Set up Home Module"
        case .recovery: "Recover ownership"
        case .wifiOnly: "Change Wi-Fi"
        }
    }

    private var nameError: String? {
        guard model.mode == .setup || model.mode == .recovery else { return nil }
        return profiles?.nameError(model.profileName, excluding: model.selectedMailboxID)
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                setupForm {
                    withAnimation { scroll.scrollTo("setup-progress", anchor: .top) }
                }
            }
        }
    }

    private func finish() {
        guard let mailboxID = model.selectedMailboxID else { return }
        dismiss()
        onProvisioned(mailboxID)
    }

    private func setupForm(scrollToProgress: @escaping () -> Void) -> some View {
        Form {
            Section {
                Label("Connect your Home Module", systemImage: "wifi")
                    .font(.title2.bold())
                    .id("setup-progress")
                if model.busy {
                    HStack(alignment: .top, spacing: 12) {
                        ProgressView().accessibilityHidden(true)
                        Text(model.message).foregroundStyle(.secondary)
                    }
                } else {
                    Text(model.message).foregroundStyle(.secondary)
                }
                if model.mode == .recovery {
                    Text("Recovery revokes access for every other phone. Put the Home Module in authenticated Bluetooth setup mode first. Wi-Fi and photos are retained.").foregroundStyle(.secondary)
                }
                if let error = model.error {
                    Text(error).foregroundStyle(.red).accessibilityAddTraits(.updatesFrequently)
                }
            }
            .listRowBackground(AppTheme.card)
            switch model.stage {
            case .devices:
                Section {
                    Button(
                        model.searchStarted ? "Cancel search" : "Search for Home Module",
                        systemImage: model.searchStarted ? "xmark.circle" : "antenna.radiowaves.left.and.right"
                    ) {
                        if model.searchStarted {
                            model.cancelSearch()
                        } else {
                            model.search()
                        }
                    }
                }.listRowBackground(AppTheme.card)
                Section("Nearby devices") {
                    if model.devices.isEmpty {
                        Text("No Home Modules to show")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(model.devices.indices, id: \.self) { index in
                        Button(model.devices[index].name) {
                            let device = model.devices[index]
                            model.select(device)
                            model.profileName = profiles?.profiles.first { $0.id == device.name }?.name ?? ""
                        }
                            .disabled(model.busy)
                    }
                }.listRowBackground(AppTheme.card)
            case .credentials:
                if (model.mode == .setup || model.mode == .recovery), profiles != nil {
                    Section {
                        TextField("Home", text: $model.profileName)
                            .accessibilityLabel("Mailbox name")
                            .focused($focusedField, equals: .mailboxName)
                            .submitLabel(.next)
                            .onSubmit { focusedField = .setupPassword }
                        if let nameError {
                            Text(nameError).font(.footnote).foregroundStyle(.red)
                        }
                    } header: {
                        Text("Mailbox name")
                    } footer: {
                        Text("Leave blank to use Home.")
                    }
                    .disabled(model.busy)
                    .listRowBackground(AppTheme.card)
                }
                Section {
                    SetupPasswordField(text: $model.setupCode, isFocused: Binding(
                        get: { focusedField == .setupPassword },
                        set: { focused in
                            if focused { focusedField = .setupPassword }
                            else if focusedField == .setupPassword { focusedField = nil }
                        }
                    ))
                    Button("Scan password QR code", systemImage: "qrcode.viewfinder") {
                        focusedField = nil
                        showingPasswordScanner = true
                    }
                    Button(model.mode == .recovery ? "Recover ownership and revoke other phones" : "Connect to Home Module") {
                        focusedField = nil
                        model.connect()
                    }
                    .disabled(nameError != nil)
                }.disabled(model.busy).listRowBackground(AppTheme.card)
            case .wifi:
                NetworkMACAddressSection(address: model.macAddress, error: model.macAddressError,
                                         busy: model.busy, onRetry: model.retryMACAddress)
                Section("Available networks") {
                    ForEach(model.networks, id: \.self) { network in
                        Button { networkEntry = NetworkEntry(scannedNetwork: network) } label: {
                            HStack {
                                Text(network).foregroundStyle(.primary)
                                Spacer()
                                if model.ssid == network { Image(systemName: "checkmark") }
                            }
                        }
                    }
                    Button("Scan again") { model.scanNetworks() }
                }.disabled(model.busy).listRowBackground(AppTheme.card)
            case .complete:
                Section {
                    Label(model.mode == .wifiOnly ? "Wi-Fi updated" : "Mailbox ready", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    if model.mode == .setup {
                        Text("Your mailbox is registered. You can now load its latest photo.")
                    }
                    Button("Done", action: finish)
                }.listRowBackground(AppTheme.card)
            }
            if model.stage != .devices && model.stage != .complete && !model.busy {
                Section { Button(model.mode == .wifiOnly ? "Back to search" : "Choose another device") { model.cancel() }.disabled(model.hasUnsavedCredential) }
                    .listRowBackground(AppTheme.card)
            }
        }
        .scrollContentBackground(.hidden)
        .modifier(AppSurface())
        .interactiveDismissDisabled(model.busy || model.hasUnsavedCredential)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Close") {
                if model.stage == .complete { finish() } else { dismiss() }
            }.disabled(model.busy || model.hasUnsavedCredential) }
            if model.stage == .wifi {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Network options", systemImage: "ellipsis.circle") {
                        Button("Hidden network…", systemImage: "wifi") {
                            networkEntry = NetworkEntry(scannedNetwork: nil)
                        }
                    }.disabled(model.busy)
                }
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { focusedField = nil }
            }
        }
        .sheet(isPresented: $showingPasswordScanner) {
            ScanQRCodeView(title: "Scan setup password",
                           cameraHelp: "Allow camera access in Settings, or enter the five words manually.") { value in
                guard let password = SetupPassword.scanned(value) else {
                    return "Scan a QR code containing the five-word setup password."
                }
                model.setupCode = password
                showingPasswordScanner = false
                return nil
            }
        }
        .sheet(item: $networkEntry, onDismiss: {
            guard submittedNetwork else { return }
            submittedNetwork = false
            scrollToProgress()
            model.provision()
        }) { entry in
            NetworkCredentialsView(scannedNetwork: entry.scannedNetwork,
                                   enterpriseNetwork: model.enterpriseNetworks.contains(entry.scannedNetwork ?? ""),
                                   busy: model.busy) { name, password, authentication in
                model.ssid = name
                model.password = password
                model.wifiAuthentication = authentication
                submittedNetwork = true
            }
            .presentationBackground(AppTheme.background)
            .presentationDetents([.large])
        }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: model.stage) { _, stage in
            if stage == .wifi {
                focusedField = nil
                scrollToProgress()
            }
        }
        .task(id: model.stage) {
            guard model.stage == .complete, model.mode == .setup || model.mode == .wifiOnly else { return }
            do {
                try await Task.sleep(for: .seconds(1.5))
                finish()
            } catch is CancellationError {
                return
            } catch {
                return
            }
        }
        .onDisappear { model.cancel() }
    }
}
