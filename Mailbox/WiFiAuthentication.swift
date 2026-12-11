import Foundation

struct WiFiAuthentication {
    enum Method: Int, CaseIterable, Identifiable {
        case personal = 0, peap = 1, ttlsMSCHAPv2 = 2, ttlsPAP = 3
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .personal: "Personal / open"
            case .peap: "PEAP"
            case .ttlsMSCHAPv2: "TTLS / MSCHAPv2"
            case .ttlsPAP: "TTLS / PAP"
            }
        }
    }
    var method: Method = .personal
    var username = ""
    var identity = ""
    var domain = ""

    func isValid(ssid: String, password: String) -> Bool {
        guard !ssid.isEmpty, ssid.utf8.count <= 32, !ssid.contains("\0"), !password.contains("\0") else { return false }
        if method == .personal { return password.utf8.count <= 63 }
        return !username.isEmpty && username.utf8.count <= 127 && !username.contains("\0")
            && !password.isEmpty && password.utf8.count <= 127
            && identity.utf8.count <= 127 && !identity.contains("\0")
            && domain.range(of: "^(?=.{1,253}$)[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?$", options: .regularExpression) != nil
    }

    // Versioned, length-prefixed UTF-8 fields; sent only inside the authenticated BLE session.
    func packet(ssid: String, password: String) -> Data {
        var data = Data("wifi-auth:".utf8)
        data.append(contentsOf: [1, UInt8(method.rawValue)])
        let fields = method == .personal ? [ssid, "", "", "", ""]
            : [ssid, username, password, identity.isEmpty ? username : identity, domain]
        for field in fields {
            let bytes = Data(field.utf8)
            data.append(contentsOf: [UInt8(bytes.count >> 8), UInt8(bytes.count & 255)])
            data.append(bytes)
        }
        return data
    }
}
