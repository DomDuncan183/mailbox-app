// Local discovery barrier: descriptor-discovery callbacks may arrive after reads
// for earlier characteristics have already completed.
struct EndpointDiscoveryProgress {
    private(set) var pendingCharacteristics = 0
    private(set) var pendingReads = 0
    private(set) var started = false

    mutating func start(characteristics: Int) {
        pendingCharacteristics = characteristics
        pendingReads = 0
        started = true
    }
    mutating func discoveredDescriptorList(reads: Int) {
        pendingCharacteristics -= 1
        pendingReads += reads
    }
    mutating func readFinished() { pendingReads -= 1 }
    var isComplete: Bool { started && pendingCharacteristics == 0 && pendingReads == 0 }
}
