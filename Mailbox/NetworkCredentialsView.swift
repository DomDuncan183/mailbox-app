import SwiftUI

struct NetworkCredentialsView: View {
    let scannedNetwork: String?
    let enterpriseNetwork: Bool
    let busy: Bool
    let onConnect: (String, String, WiFiAuthentication) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var networkName: String
    @State private var password = ""
    @State private var authentication: WiFiAuthentication
    private enum Field: Hashable { case network, username, password, domain, identity }
    @FocusState private var focus: Field?

    init(scannedNetwork: String?, enterpriseNetwork: Bool, busy: Bool,
         onConnect: @escaping (String, String, WiFiAuthentication) -> Void) {
        self.scannedNetwork = scannedNetwork
        self.enterpriseNetwork = enterpriseNetwork
        self.busy = busy
        self.onConnect = onConnect
        _networkName = State(initialValue: scannedNetwork ?? "")
        _authentication = State(initialValue: WiFiAuthentication(method: enterpriseNetwork ? .peap : .personal))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let scannedNetwork {
                        Label(scannedNetwork, systemImage: "wifi").font(.headline)
                    } else {
                        TextField("Network name (SSID)", text: $networkName)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .focused($focus, equals: .network)
                    }
                    Picker("Network type", selection: Binding(get: { authentication.method != .personal }, set: {
                        authentication.method = $0 ? .peap : .personal
                    })) {
                        Text("Personal / open").tag(false)
                        Text("School or work").tag(true)
                    }
                    if authentication.method != .personal {
                        TextField("Username", text: $authentication.username)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .focused($focus, equals: .username)
                    }
                    SecureField(authentication.method == .personal ? "Wi-Fi password" : "Account password", text: $password)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .focused($focus, equals: .password)
                        .submitLabel(.go)
                        .onSubmit { connect() }
                } footer: {
                    if authentication.method == .personal { Text("Leave the password blank for an open network.") }
                }.listRowBackground(AppTheme.card)
                if authentication.method != .personal {
                    Section {
                        TextField("Authentication server (e.g. radius.school.edu)", text: $authentication.domain)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                            .focused($focus, equals: .domain)
                        Picker("EAP method", selection: $authentication.method) {
                            ForEach(WiFiAuthentication.Method.allCases.filter { $0 != .personal }) { method in
                                Text(method.title).tag(method)
                            }
                        }
                        TextField("Outer identity (optional)", text: $authentication.identity)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .focused($focus, equals: .identity)
                    } header: { Text("School network settings") } footer: {
                        Text("Use the authentication server and EAP method supplied by your school’s IT department. The server certificate is checked using trusted public certificate authorities. Leave outer identity blank to use your username.")
                    }.listRowBackground(AppTheme.card)
                }
                Section {
                    Button("Connect") { connect() }
                        .disabled(busy || !authentication.isValid(ssid: networkName, password: password))
                }.listRowBackground(AppTheme.card)
            }
            .scrollContentBackground(.hidden)
            .modifier(AppSurface())
            .navigationTitle(scannedNetwork == nil ? "Hidden network" : "Join network")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { focus = nil; dismiss() } }
                ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { focus = nil } }
            }
        }
    }

    private func connect() {
        guard !busy, authentication.isValid(ssid: networkName, password: password) else { return }
        focus = nil
        onConnect(networkName, password, authentication)
        password = ""
        dismiss()
    }
}
