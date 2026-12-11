import Foundation
import Observation
@preconcurrency import ESPProvision

@MainActor
@Observable
final class ProvisioningModel: ESPDeviceConnectionDelegate {
    enum Mode { case setup, recovery, wifiOnly }
    enum Stage { case devices, credentials, wifi, complete }
    var stage: Stage = .devices
    var devices: [ESPDevice] = []
    var networks: [String] = []
    var enterpriseNetworks: Set<String> = []
    var wifiAuthentication = WiFiAuthentication()
    var profileName = ""
    var setupCode = ""
    private let provisioningUsername = "mailbox"
    var ssid = ""
    var password = ""
    var busy = false
    var message = "Make sure your Home Module is plugged in"
    var error: String?
    private(set) var selectedMailboxID: String?
    private(set) var macAddress: String?
    private(set) var macAddressError: String?
    private var device: ESPDevice?
    private(set) var searchStarted = false
    private var operation = UUID()
    private var timeout: Task<Void, Never>?
    private var registrationTask: Task<Void, Never>?
    private let setupProfiles: MailboxProfiles?
    private let expectedMailboxID: String?
    private var issuedCredential: PairingResponse?
    var hasUnsavedCredential: Bool { issuedCredential != nil }
    let mode: Mode

    init(setupProfiles: MailboxProfiles? = nil, expectedMailboxID: String? = nil, mode: Mode = .setup) {
        self.mode = mode
        self.setupProfiles = setupProfiles
        self.expectedMailboxID = expectedMailboxID
        if mode == .wifiOnly, let expectedMailboxID {
            message = "Put \(expectedMailboxID) in Bluetooth setup mode, then search nearby."
        }
        ESPProvisionManager.shared.enableLogs(false)
    }

    private func begin(_ text: String) -> UUID {
        timeout?.cancel()
        operation = UUID()
        let id = operation
        busy = true
        error = nil
        message = text
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled, let self, self.operation == id else { return }
            self.cancel()
            self.error = "Setup took too long. Move closer and try again. If Wi-Fi setup was interrupted, put the Home Module back into setup mode."
        }
        return id
    }

    private func finish() { timeout?.cancel(); busy = false }

    func search() {
        let id = begin("Looking for nearby Home Modules…")
        searchStarted = true
        // The SDK scans by name prefix; filter its advertisements by name and service.
        ESPProvisionManager.shared.searchESPDevices(devicePrefix: "MB-", transport: .ble, security: .secure) { [weak self] found, error in
            Task { @MainActor in
                guard let self, self.operation == id else { return }
                self.finish()
                self.searchStarted = false
                // Keep previous results if a refresh fails; cancellation also preserves them.
                if error == nil {
                    self.devices = (found ?? [])
                        .filter { GatewayDiscovery.matches(name: $0.name, advertisement: $0.advertisementData) && (self.expectedMailboxID == nil || $0.name == self.expectedMailboxID) }
                        .sorted { $0.name < $1.name }
                }
                self.message = self.devices.isEmpty ? "No MB-XXXX Home Modules found. Check Bluetooth permission and make sure your Home Module is nearby and powered on" : "Double check your device label"
                if error != nil { self.error = "No devices found" }
            }
        }
    }

    func cancelSearch() {
        guard searchStarted else { return }
        // Ignore the SDK's completion callback triggered by stopping discovery.
        operation = UUID()
        timeout?.cancel()
        searchStarted = false
        busy = false
        ESPProvisionManager.shared.stopESPDevicesSearch()
        error = nil
//        message = "Search canceled. Tap Search for Home Module to try again."
    }

    func select(_ selected: ESPDevice) {
        if selectedMailboxID != selected.name { issuedCredential = nil }
        selectedMailboxID = selected.name
        macAddress = setupProfiles?.macAddress(for: selected.name)
        macAddressError = nil
        selected.preferredBLEServiceUUID = GatewayDiscovery.serviceUUID
        device = selected
        stage = .credentials
        setupCode = ""
        error = nil
        message = "Enter the five-word setup password supplied with your Home Module"
    }

    func connect() {
        guard !busy, let device else { return }
        if mode == .recovery && (issuedCredential != nil || device.isSessionEstablished()) {
            recoverOwnership()
            return
        }
        let id = begin("Connecting securely to your Home Module…")
        device.connect(delegate: self) { [weak self] status in
            Task { @MainActor in
                guard let self, self.operation == id else { return }
                switch status {
                case .connected:
                    self.message = "Reading your Home Module’s MAC address…"
                    await self.readMACAddress(from: device, operationID: id)
                    guard self.operation == id else { return }
                    self.finish()
                    self.operation = UUID()
                    if self.mode == .recovery { self.recoverOwnership() } else {
                        self.stage = .wifi
                        self.scanNetworks()
                    }
                case .failedToConnect:
                    self.finish()
                    self.error = "Couldn't connect. Check the setup password, and make sure the Home Module is still in setup mode."
                case .disconnected:
                    self.finish()
                    self.stage = .credentials
                    self.password = ""
                    self.error = "Bluetooth disconnected. Move closer and reconnect."
                }
            }
        }
    }

    private func readMACAddress(from device: ESPDevice, operationID: UUID) async {
        macAddressError = nil
        do {
            let address = try await GatewayPairing.deviceInfo(from: device, mailboxID: device.name)
            guard operation == operationID else { return }
            macAddress = address
            setupProfiles?.updateMACAddress(address, for: device.name)
        } catch {
            guard operation == operationID else { return }
            macAddressError = error.localizedDescription
        }
    }

    func retryMACAddress() {
        guard !busy, let device else { return }
        let id = begin("Reading your Home Module’s MAC address…")
        registrationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.readMACAddress(from: device, operationID: id)
            guard self.operation == id else { return }
            self.finish()
            self.message = "Choose a network or enter its name below."
        }
    }

    func scanNetworks() {
        guard let device else { return }
        let id = begin("Looking for Wi-Fi networks from your Home Module…")
        device.scanWifiList { [weak self] list, error in
            Task { @MainActor in
                guard let self, self.operation == id else { return }
                self.finish()
                self.networks = Array(Set((list ?? []).map(\.ssid).filter { !$0.isEmpty })).sorted()
                self.enterpriseNetworks = Set((list ?? []).filter { $0.auth == .wpa2Enterprise }.map(\.ssid))
                self.message = "Choose a network or enter its name below."
                if error != nil { self.error = "Couldn't load networks. Try scanning again or enter the network name." }
            }
        }
    }

    func provision() {
        guard !busy, let device, !ssid.isEmpty, let mailboxID = selectedMailboxID else { return }
        if mode == .wifiOnly {
            guard mailboxID == expectedMailboxID else { return }
            let id = begin("Sending Wi-Fi settings to your Home Module…")
            provisionWiFi(device: device, operationID: id)
            return
        }
        guard mode == .setup, let profiles = setupProfiles else { return }
        let id = begin("Claiming access to your mailbox…")
        registrationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                // Claim while BLE is active, before Wi-Fi provisioning shuts it down.
                if try MailboxCredentials.token(for: mailboxID) == nil {
                    if self.issuedCredential == nil {
                        let client = WorkerClient(baseURL: AppConfiguration.workerBaseURL)
                        do {
                            self.issuedCredential = try await self.register(device, mailboxID: mailboxID, client: client)
                        } catch WorkerError.registrationChallengeUsed {
                            try Task.checkCancellation()
                            self.issuedCredential = try await self.register(device, mailboxID: mailboxID, client: client)
                        }
                    }
                    // Save even if cancellation arrives after the one-time server claim;
                    // losing this token would require Bluetooth recovery.
                    guard let credential = self.issuedCredential else { throw WorkerError.invalidResponse }
                    try MailboxCredentials.save(credential.mailboxToken, for: mailboxID)
                    self.issuedCredential = nil
                }
                guard profiles.remember(mailboxID: mailboxID, name: self.profileName) else {
                    self.finish()
                    self.error = "This mailbox name is already in use. Choose another name."
                    return
                }
                if let address = self.macAddress { profiles.updateMACAddress(address, for: mailboxID) }
                try Task.checkCancellation()
                guard self.operation == id else { return }
                let wifiID = self.begin("Sending Wi-Fi settings to your Home Module…")
                self.provisionWiFi(device: device, operationID: wifiID)
            } catch {
                guard !Task.isCancelled, self.operation == id else { return }
                self.finish()
                self.error = (error as? LocalizedError)?.errorDescription ?? "Couldn't complete the claim. Check your connection. If the service already issued access, recovery may be needed."
            }
        }
    }

    private func register(_ device: ESPDevice, mailboxID: String, client: WorkerClient) async throws -> PairingResponse {
        message = "Requesting a fresh registration challenge…"
        let challenge = try await client.challenge(mailboxID: mailboxID, purpose: "register")
        try Task.checkCancellation()
        message = "Reading your Home Module’s signed identity over Bluetooth…"
        let claim = try await GatewayPairing.claim(from: device, mailboxID: mailboxID, nonce: challenge.nonce)
        try Task.checkCancellation()
        message = "Submitting registration from this phone…"
        return try await client.register(claim)
    }

    private func recoverOwnership() {
        guard let device, let mailboxID = selectedMailboxID, let profiles = setupProfiles else { return }
        let id = begin("Recovering mailbox ownership…")
        registrationTask = Task { @MainActor in
            do {
                if self.issuedCredential == nil {
                    let client = WorkerClient(baseURL: AppConfiguration.workerBaseURL)
                    let challenge = try await client.challenge(mailboxID: mailboxID, purpose: "recover")
                    let claim = try await GatewayPairing.claim(from: device, mailboxID: mailboxID, nonce: challenge.nonce)
                    try Task.checkCancellation()
                    self.issuedCredential = try await client.recover(claim)
                }
                guard let credential = self.issuedCredential else { throw WorkerError.invalidResponse }
                try MailboxCredentials.save(credential.mailboxToken, for: mailboxID)
                self.issuedCredential = nil
                guard profiles.remember(mailboxID: mailboxID, name: self.profileName) else {
                    throw WorkerError.invalidResponse
                }
                if let address = self.macAddress { profiles.updateMACAddress(address, for: mailboxID) }
                guard self.operation == id else { return }
                self.finish()
                self.stage = .complete
                self.message = "Ownership recovered. All previous phone access was revoked."
                device.disconnect()
            } catch {
                guard self.operation == id, !Task.isCancelled else { return }
                self.finish()
                self.error = error.localizedDescription
            }
        }
    }

    private func provisionWiFi(device: ESPDevice, operationID id: UUID) {
        registrationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await GatewayPairing.configureWiFiAuthentication(self.wifiAuthentication, ssid: self.ssid,
                                                                    password: self.password, device: device)
                try Task.checkCancellation()
                guard self.operation == id else { return }
                self.applyWiFi(device: device, operationID: id)
            } catch {
                guard self.operation == id, !Task.isCancelled else { return }
                self.finish()
                self.password = ""
                self.error = error.localizedDescription
            }
        }
    }

    private func applyWiFi(device: ESPDevice, operationID id: UUID) {
        device.provision(ssid: ssid, passPhrase: wifiAuthentication.method == .personal ? password : "") { [weak self] status in
            Task { @MainActor in
                guard let self, self.operation == id else { return }
                switch status {
                case .configApplied:
                    self.message = "Waiting for the Home Module to confirm its Wi-Fi connection…"
                case .success:
                    self.finish()
                    self.operation = UUID()
                    self.password = ""
                    self.setupCode = ""
                    self.stage = .complete
                    self.message = self.mode == .wifiOnly
                        ? "Your Home Module is connected to the new Wi-Fi network."
                        : "Your Home Module is connected and mailbox access is saved."
                    device.disconnect()
                case .failure:
                    self.finish()
                    self.password = ""
                    self.error = "Couldn't finish Wi-Fi setup. Check the network and password. For school networks, also check the username, authentication server and EAP method with IT."
                }
            }
        }
    }

    func cancel() {
        registrationTask?.cancel()
        registrationTask = nil
        issuedCredential = nil
        operation = UUID()
        timeout?.cancel()
        if searchStarted { ESPProvisionManager.shared.stopESPDevicesSearch() }
        searchStarted = false
        device?.disconnect()
        device = nil
        busy = false
        password = ""
        setupCode = ""
        stage = .devices
    }

    nonisolated func getProofOfPossesion(forDevice: ESPDevice, completionHandler: @escaping (String) -> Void) {
        Task { @MainActor in
            completionHandler(SetupPassword.words(in: self.setupCode).joined(separator: "-"))
        }
    }

    nonisolated func getUsername(forDevice: ESPDevice, completionHandler: @escaping (String?) -> Void) {
        Task { @MainActor in completionHandler(self.provisioningUsername) }
    }
}
