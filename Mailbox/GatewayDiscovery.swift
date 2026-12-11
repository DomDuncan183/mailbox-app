import CoreBluetooth
import Foundation

/// Discovery hints identify compatible gateways; secure provisioning authenticates them.
enum GatewayDiscovery {
    // ESP firmware UUID bytes are LSB first. CoreBluetooth takes canonical UUID order.
    static let serviceUUID = CBUUID(string: "021A9004-0382-4AEA-BFF4-6B3F1C5ADFB4")

    static func matches(name: String, advertisement: [String: Any]?) -> Bool {
        guard name.range(of: "^MB-[0-9A-F]{4}$", options: .regularExpression) != nil,
              let advertisement else { return false }
        let services = advertisement[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let overflow = advertisement[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? []
        return (services + overflow).contains(serviceUUID)
    }
}
