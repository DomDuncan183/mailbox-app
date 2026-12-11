import Foundation

struct BatteryStatus: Decodable {
    let voltageMillivolts: Int
    let chargingState: String
    let low: Bool
    let critical: Bool
    let fault: String
    let updatedAt: TimeInterval

    var needsAttention: Bool { voltageMillivolts <= 2000 }
    var summary: String { needsAttention ? "Low battery" : "Optimal" }
    var isStale: Bool { Date().timeIntervalSince1970 - updatedAt > 24 * 60 * 60 }
    func validate() throws {
        guard (0...20000).contains(voltageMillivolts), !chargingState.isEmpty, chargingState.count <= 48,
              fault.range(of: "^[0-9A-F]{4}$", options: .regularExpression) != nil,
              updatedAt.isFinite, updatedAt > 0, updatedAt <= Date().timeIntervalSince1970 + 300 else {
            throw WorkerError.invalidResponse
        }
    }
}

struct BatteryResponse: Decodable {
    let mailboxId: String
    let battery: BatteryStatus?
}

