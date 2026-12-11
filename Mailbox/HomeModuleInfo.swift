import Foundation

struct HomeModuleInfo: Decodable {
    let mailboxId: String
    let macAddress: String

    func validatedMACAddress(for mailboxID: String) throws -> String {
        guard mailboxId == mailboxID else { throw WorkerError.unexpectedMailbox }
        guard let address = MACAddress.normalized(macAddress),
              mailboxID == "MB-" + address.replacingOccurrences(of: ":", with: "").suffix(4) else {
            throw WorkerError.invalidResponse
        }
        return address
    }
}

enum MACAddress {
    static func normalized(_ value: String) -> String? {
        guard value.range(of: "^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$", options: .regularExpression) != nil else { return nil }
        return value.uppercased()
    }
}
