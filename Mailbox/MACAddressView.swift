import SwiftUI
import UIKit

struct MACAddressView: View {
    let address: String
    @State private var copied = false

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Wi-Fi MAC address").font(.caption).foregroundStyle(.secondary)
                Text(address).font(.subheadline.monospaced()).textSelection(.enabled)
            }
            Spacer(minLength: 0)
            Button {
                UIPasteboard.general.string = address
                copied = true
            } label: {
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .font(.subheadline)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(copied ? "MAC address copied" : "Copy Wi-Fi MAC address")
        }
        .onChange(of: address) { _, _ in copied = false }
    }
}


struct NetworkMACAddressSection: View {
    let address: String?
    let error: String?
    let busy: Bool
    let onRetry: () -> Void

    var body: some View {
        Section {
            if let address {
                MACAddressView(address: address)
            } else {
                Label("Wi-Fi MAC address unavailable", systemImage: "exclamationmark.circle")
                if let error {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
                Button("Retry reading MAC address", action: onRetry)
                    .disabled(busy)
            }
        } header: {
            Text("Network registration")
        } footer: {
            Text("Use this Wi-Fi MAC address to register your Home Module with your network before connecting.")
        }
        .listRowBackground(AppTheme.card)
    }
}
