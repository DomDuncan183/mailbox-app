import Foundation

@main
struct EndpointDiscoveryChecks {
    static func main() {
        precondition(EndpointDescriptorName.decode("device-claim") == "device-claim")
        precondition(EndpointDescriptorName.decode(Data("device-claim\0".utf8)) == "device-claim")
        precondition(EndpointDescriptorName.decode(" \nprov-session\0") == "prov-session")
        precondition(EndpointDescriptorName.decode(Data([0xff])) == nil)
        precondition(EndpointDescriptorName.decode(42) == nil)
        var progress = EndpointDiscoveryProgress()
        progress.start(characteristics: 2)
        progress.discoveredDescriptorList(reads: 1)
        progress.readFinished()
        precondition(!progress.isComplete) // another characteristic still needs discovery
        progress.discoveredDescriptorList(reads: 1)
        precondition(!progress.isComplete)
        progress.readFinished()
        precondition(progress.isComplete)
        print("Endpoint descriptor and discovery barrier checks passed.")
    }
}
