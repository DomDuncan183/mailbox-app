import Foundation
import Security
import OSLog
@preconcurrency import ESPProvision

enum GatewayPairing {
    enum Failure: LocalizedError {
        case transport(String), endpointUnavailable(String), disconnected, timeout
        var errorDescription: String? {
            switch self {
            case .transport(let detail): "Couldn't communicate with the Home Module: \(detail)"
            case .endpointUnavailable(let path): "Bluetooth could not discover \(path) on the Home Module. Disconnect and reconnect to refresh its services."
            case .disconnected: "The secure Bluetooth session is not active. Reconnect to read the Home Module."
            case .timeout: "No reply from the Home Module within 20 seconds. Check the ESP32 log and reconnect."
            }
        }
    }

    @MainActor
    private final class Reply {
        var continuation: CheckedContinuation<Data, Error>?
        var timer: Task<Void, Never>?
        func finish(_ result: Result<Data, Error>) {
            guard let continuation else { return }
            self.continuation = nil
            timer?.cancel()
            continuation.resume(with: result)
        }
    }

    @MainActor
    static func claim(from device: ESPDevice, mailboxID: String, nonce: String) async throws -> DeviceClaim {
        guard nonce.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil else { throw WorkerError.invalidClaim }
        // Firmware expects exactly 32 lowercase hex bytes, no JSON or NUL.
        let response = try await exchange(path: "device-claim", data: Data(nonce.utf8), device: device)
        guard let claim = try? JSONDecoder().decode(DeviceClaim.self, from: response) else { throw WorkerError.invalidClaim }
        try claim.validate(expectedMailboxID: mailboxID, expectedNonce: nonce)
        return claim
    }

    @MainActor
    static func deviceInfo(from device: ESPDevice, mailboxID: String) async throws -> String {
        let response = try await exchange(path: "device-claim", data: Data("device-info".utf8), device: device)
        let info = try JSONDecoder().decode(HomeModuleInfo.self, from: response)
        return try info.validatedMACAddress(for: mailboxID)
    }

    @MainActor
    static func configureWiFiAuthentication(_ authentication: WiFiAuthentication, ssid: String,
                                            password: String, device: ESPDevice) async throws {
        guard authentication.isValid(ssid: ssid, password: password) else { throw WorkerError.invalidResponse }
        let response = try await exchange(path: "device-claim", data: authentication.packet(ssid: ssid, password: password), device: device)
        guard response == Data("wifi-auth-ok".utf8) else {
            throw Failure.transport("The Home Module couldn't apply the Wi-Fi authentication settings. Install the updated firmware and try again.")
        }
    }

    @MainActor
    private static func exchange(path: String, data: Data, device: ESPDevice) async throws -> Data {
        guard device.isSessionEstablished() else { throw Failure.disconnected }
        let reply = Reply()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                reply.continuation = continuation
                reply.timer = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(20))
                    guard !Task.isCancelled else { return }
                    reply.finish(.failure(Failure.timeout))
                }
                device.refreshBLEEndpointNames { names, error in
                    Task { @MainActor in
                        guard reply.continuation != nil else { return }
                        let logger = Logger(subsystem: "eecs.Maillbox", category: "BluetoothClaim")
                        logger.notice("Discovered BLE endpoints: \(names.joined(separator: ", "), privacy: .public)")
                        if let error {
                            reply.finish(.failure(Failure.transport(error.localizedDescription))); return
                        }
                        guard names.contains(path) else {
                            reply.finish(.failure(Failure.endpointUnavailable(path))); return
                        }
                device.sendData(path: path, data: data) { data, error in
                    Task { @MainActor in
                        if let error {
                            if case .sendDataError(let underlying) = error,
                               (underlying as NSError).domain == "com.espressif.ble",
                               (underlying as NSError).code == 1 {
                                reply.finish(.failure(Failure.endpointUnavailable(path)))
                            } else {
                                reply.finish(.failure(Failure.transport(error.description)))
                            }
                            return
                        }
                        guard let data else {
                            reply.finish(.failure(Failure.transport("The Bluetooth endpoint returned no data."))); return
                        }
                        reply.finish(.success(data))
                    }
                }
                    }
                }
                if Task.isCancelled { reply.finish(.failure(CancellationError())) }
            }
        } onCancel: {
            Task { @MainActor in reply.finish(.failure(CancellationError())) }
        }
    }
}
