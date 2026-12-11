import SwiftUI

struct PairMailboxView: View {
    let profiles: MailboxProfiles
    let expectedMailboxID: String
    var body: some View {
        ProvisioningView(setupProfiles: profiles, expectedMailboxID: expectedMailboxID, mode: .recovery)
    }
}

struct RemotePairMailboxView: View {
    let profiles: MailboxProfiles
    var initialMailboxID = ""
    @Environment(\.dismiss) private var dismiss
    @State private var showingScanner = false
    @State private var initialized = false
    @State private var mailboxID = ""
    @State private var name = ""
    @State private var ticket: ClaimTicket?
    @State private var credential: PairingResponse?
    @State private var busy = false
    @State private var error: String?
    private let client = WorkerClient(baseURL: AppConfiguration.workerBaseURL)

    var body: some View {
        NavigationStack {
            Form {
                Section("Join a mailbox") {
                    if ticket == nil {
                        Button("Scan shared mailbox", systemImage: "qrcode.viewfinder") { showingScanner = true }
                        Text("Scan the owner’s QR code or enter the mailbox ID below.").foregroundStyle(.secondary)
                    }
                    TextField("MB-XXXX", text: $mailboxID).textInputAutocapitalization(.characters).autocorrectionDisabled()
                        .disabled(ticket != nil)
                    TextField("Mailbox name", text: $name).disabled(ticket != nil)
                    Text("On a phone already paired with this mailbox, open LetterPeek and approve the request under Share access.")
                }
                if let ticket {
                    Section("Compare with the owner") {
                        Text(PendingPairing(requestId: ticket.requestId, expiresAt: ticket.expiresAt).verificationCode)
                            .font(.title.monospaced().bold()).textSelection(.enabled)
                        Text(ticket.requestId).font(.caption.monospaced()).textSelection(.enabled)
                        Text("Expires \(Date(timeIntervalSince1970: ticket.expiresAt), style: .relative)")
                        Text("Keep this screen open until access is saved. Share the code or request ID with the owner.")
                        Button(credential == nil ? "Check approval" : "Retry saving access") { complete() }
                        if Date().timeIntervalSince1970 >= ticket.expiresAt && credential == nil {
                            Button("Start a new request") { self.ticket = nil; error = nil }
                        }
                    }
                } else {
                    Button("Request access") { start() }
                }
                if busy { ProgressView() }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .disabled(busy)
            .navigationTitle("Join mailbox")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) } }
            .interactiveDismissDisabled(busy || credential != nil)
            .sheet(isPresented: $showingScanner) {
                ScanMailboxAccessView { code in
                    mailboxID = code.mailboxID
                    if name.isEmpty {
                        name = profiles.profiles.first(where: { $0.id == code.mailboxID })?.name ?? ""
                    }
                    error = nil
                    showingScanner = false
                }
            }
            .onAppear {
                guard !initialized else { return }
                initialized = true
                mailboxID = initialMailboxID
                name = profiles.profiles.first(where: { $0.id == initialMailboxID })?.name ?? ""
            }
        }
    }

    private func start() {
        mailboxID = mailboxID.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard mailboxID.range(of: "^MB-[A-Z0-9]{4}$", options: .regularExpression) != nil else {
            error = "Enter the mailbox ID printed on the Home Module."; return
        }
        if let message = profiles.nameError(name, excluding: mailboxID) { error = message; return }
        busy = true; error = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                guard try MailboxCredentials.token(for: mailboxID) == nil else {
                    error = "This phone already has saved access. Unpair it before requesting new access, or use ownership recovery if access was revoked."; return
                }
                ticket = try await client.startPairing(mailboxID: mailboxID)
            } catch { self.error = error.localizedDescription }
        }
    }
    private func complete() {
        guard let ticket else { return }
        busy = true; error = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                if credential == nil { credential = try await client.completePairing(mailboxID: mailboxID, ticket: ticket) }
                guard let credential else { throw WorkerError.invalidResponse }
                try MailboxCredentials.save(credential.mailboxToken, for: mailboxID)
                profiles.remember(mailboxID: mailboxID, name: name)
                self.credential = nil
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
