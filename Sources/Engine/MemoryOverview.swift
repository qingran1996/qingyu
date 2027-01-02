import Foundation

/// Snapshot of the displayed emulator processes. RSS and guest RAM overlap
/// these footprints and must never be added to them.
public struct MemoryOverview {
    public let footprintGiB: Double?
    public let lowestAvailableMiB: Int?
    public let sampledGuests: Int
    public let count: Int

    public init(_ readings: [(HostSample?, GuestSample?)]) {
        count = readings.count
        var processes = Set<Int32>()
        var footprint = 0.0
        var available = [Int]()
        for (host, guest) in readings {
            if let host, host.memory.isFinite, host.memory >= 0, processes.insert(host.pid).inserted {
                footprint += host.memory
            }
            if let guest, let free = guest.availableMiB, guest.totalMemoryMB > 0,
               (0...guest.totalMemoryMB).contains(free) {
                available.append(free)
            }
        }
        footprintGiB = count > 0 && processes.count == count ? footprint : nil
        lowestAvailableMiB = available.min()
        sampledGuests = available.count
    }
}
