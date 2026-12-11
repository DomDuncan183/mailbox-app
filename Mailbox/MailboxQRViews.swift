import SwiftUI
import CoreImage.CIFilterBuiltins
import VisionKit
import Vision

struct ShareMailboxAccessView: View {
    let profile: MailboxProfile
    @Environment(\.dismiss) private var dismiss
    @State private var pending: [PendingPairing] = []
    @State private var reviewingID: String?
    @State private var busy = false
    @State private var image: UIImage?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ScrollView { VStack(spacing: 24) {
                Text(profile.name).font(.title2.bold())
                Text(profile.id).foregroundStyle(.secondary)
                if let image {
                    Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                        .padding(24).background(.white).frame(maxWidth: 320)
                        .accessibilityLabel("Mailbox access QR code")
                    ShareLink(item: Image(uiImage: image),
                              preview: SharePreview("Mailbox access", image: Image(uiImage: image))) {
                        Label("Share QR code", systemImage: "square.and.arrow.up")
                    }.buttonStyle(.borderedProminent)
                }
                Text("Share the mailbox ID with the other phone so it can request access.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                VStack(alignment: .leading, spacing: 12) {
                    Text("Access requests").font(.headline)
                    Button("Refresh requests", systemImage: "arrow.clockwise") {
                        Task { await refresh() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(busy)
                    if let error {
                        Text(error).font(.subheadline).foregroundStyle(.red)
                    } else if pending.isEmpty && !busy {
                        Text("No pending requests.").font(.subheadline).foregroundStyle(.secondary)
                    }
                    ForEach(pending) { request in
                        requestCard(request)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }.padding(24) }
                .modifier(AppSurface())
                .navigationTitle("Share access")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
                .task {
                    do {
                        guard try MailboxCredentials.token(for: profile.id) != nil else {
                            error = "Register access to this mailbox before sharing it."
                            return
                        }
                        let code = try MailboxAccessCode(mailboxID: profile.id)
                        let filter = CIFilter.qrCodeGenerator()
                        filter.message = Data(code.url.absoluteString.utf8)
                        filter.correctionLevel = "M"
                        guard let output = filter.outputImage,
                              let cgImage = CIContext().createCGImage(output.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
                                  from: output.extent.applying(CGAffineTransform(scaleX: 10, y: 10))) else {
                            error = "Couldn't create the QR code. Try again."
                            return
                        }
                        image = UIImage(cgImage: cgImage)
                        await refresh()
                    } catch { self.error = error.localizedDescription }
                }
        }
    }

    private func requestCard(_ request: PendingPairing) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(request.verificationCode)
                .font(.title2.monospaced().weight(.semibold))
                .textSelection(.enabled)
            if reviewingID == request.id {
                Text("Compare this code with the one on the requesting phone. Approve only if they match.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(request.requestId)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                HStack {
                    Button("Approve access") { Task { await approve(request) } }
                        .buttonStyle(.borderedProminent)
                    Button("Cancel") { reviewingID = nil }
                        .buttonStyle(.bordered)
                }
                .disabled(busy)
            } else {
                Button("Review request") { reviewingID = request.id }
                    .buttonStyle(.bordered)
                    .disabled(busy)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 20))
    }

    private func refresh() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            guard let token = try MailboxCredentials.token(for: profile.id) else { throw WorkerError.notPaired }
            pending = try await WorkerClient(baseURL: AppConfiguration.workerBaseURL).pendingPairings(mailboxID: profile.id, token: token)
            if let reviewingID, !pending.contains(where: { $0.id == reviewingID }) {
                self.reviewingID = nil
            }
            error = nil
        } catch { self.error = error.localizedDescription }
    }
    private func approve(_ request: PendingPairing) async {
        guard !busy, reviewingID == request.id else { return }
        busy = true
        defer { busy = false }
        do {
            guard let token = try MailboxCredentials.token(for: profile.id) else { throw WorkerError.notPaired }
            try await WorkerClient(baseURL: AppConfiguration.workerBaseURL).approvePairing(mailboxID: profile.id, requestID: request.requestId, token: token)
            pending.removeAll { $0.id == request.id }
            reviewingID = nil
            error = nil
        } catch { self.error = error.localizedDescription }
    }

}

struct ImportMailboxAccessView: View {
    let code: MailboxAccessCode
    let profiles: MailboxProfiles
    var body: some View { RemotePairMailboxView(profiles: profiles, initialMailboxID: code.mailboxID) }
}

struct ScanMailboxAccessView: View {
    var onScan: (MailboxAccessCode) -> Void
    var body: some View {
        ScanQRCodeView(title: "Scan mailbox code",
                       cameraHelp: "Allow camera access in Settings on a supported iPhone, or scan the shared code with the iPhone Camera app.") { value in
            guard let url = URL(string: value), let code = try? MailboxAccessCode(url: url) else {
                return "Scan a new code from Share access. Older codes containing shared tokens are no longer supported."
            }
            onScan(code)
            return nil
        }
    }
}

struct ScanQRCodeView: View {
    let title: String
    let cameraHelp: String
    let onScan: (String) -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Group {
                if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                    MailboxCameraScanner { value in
                        error = onScan(value)
                    } onError: { error = "The camera couldn't start. Check camera access in Settings and try again." }
                    .ignoresSafeArea(edges: .bottom)
                } else {
                    ContentUnavailableView("Camera unavailable", systemImage: "camera",
                        description: Text(cameraHelp))
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .alert("Couldn't scan code", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK") { error = nil }
            } message: { Text(error ?? "") }
        }
    }
}

private struct MailboxCameraScanner: UIViewControllerRepresentable {
    let onScan: (String) -> Void
    let onError: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onScan: onScan, onError: onError) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced, recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false, isGuidanceEnabled: true, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        do { try scanner.startScanning() } catch { DispatchQueue.main.async { onError() } }
        return scanner
    }
    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        controller.stopScanning()
    }
    class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onScan: (String) -> Void
        let onError: () -> Void
        private var lastValue: String?
        init(onScan: @escaping (String) -> Void, onError: @escaping () -> Void) {
            self.onScan = onScan
            self.onError = onError
        }
        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                if case .barcode(let barcode) = item, let value = barcode.payloadStringValue, value != lastValue {
                    lastValue = value
                    onScan(value)
                    return
                }
            }
        }
        func dataScanner(_ scanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            onError()
        }
    }
}
