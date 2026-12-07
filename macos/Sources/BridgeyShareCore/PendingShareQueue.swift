import Foundation

public let pendingShareTTL: TimeInterval = 15 * 60
public let maxPendingShares = 10

public struct PendingShareDevice: Equatable, Sendable {
    public let id: String
    public let name: String
    public let ready: Bool

    public init(id: String, name: String, ready: Bool) {
        self.id = id
        self.name = name
        self.ready = ready
    }
}

public struct PendingShareEntry<Payload> {
    public let id: String
    public let targetDeviceID: String?
    public let payload: Payload
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString.lowercased(),
        targetDeviceID: String?,
        payload: Payload,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.targetDeviceID = targetDeviceID
        self.payload = payload
        self.createdAt = createdAt
    }
}

extension PendingShareEntry: Equatable where Payload: Equatable {}
extension PendingShareEntry: Sendable where Payload: Sendable {}

/// Matches queued shares against currently connected & feature-ready devices.
/// Shares targeting a specific device match only that device; untargeted shares go to
/// `selectedDeviceID` if ready, or the most recently connected ready device.
public func matchingPendingShares<Payload>(
    queue: [PendingShareEntry<Payload>],
    connections: [PendingShareDevice],
    selectedDeviceID: String?
) -> [(entry: PendingShareEntry<Payload>, device: PendingShareDevice)] {
    let readyConnections = connections.filter(\.ready)
    guard !queue.isEmpty, !readyConnections.isEmpty else { return [] }
    let defaultTarget = selectedDeviceID.flatMap { id in
        readyConnections.first(where: { $0.id == id })
    } ?? readyConnections.last
    return queue.compactMap { entry in
        let device: PendingShareDevice?
        if let targetID = entry.targetDeviceID {
            device = readyConnections.first(where: { $0.id == targetID })
        } else {
            device = defaultTarget
        }
        return device.map { (entry, $0) }
    }
}

/// Splits `queue` into `(active, expired)` using `ttl`.
public func partitionExpiredPendingShares<Payload>(
    queue: [PendingShareEntry<Payload>],
    now: Date = Date(),
    ttl: TimeInterval = pendingShareTTL
) -> (active: [PendingShareEntry<Payload>], expired: [PendingShareEntry<Payload>]) {
    var active: [PendingShareEntry<Payload>] = []
    var expired: [PendingShareEntry<Payload>] = []
    active.reserveCapacity(queue.count)
    for entry in queue {
        if now.timeIntervalSince(entry.createdAt) >= ttl {
            expired.append(entry)
        } else {
            active.append(entry)
        }
    }
    return (active, expired)
}

/// Keeps the newest `maxSize` entries and returns `(kept, evicted)`.
public func trimPendingShares<Payload>(
    queue: [PendingShareEntry<Payload>],
    maxSize: Int = maxPendingShares
) -> (kept: [PendingShareEntry<Payload>], evicted: [PendingShareEntry<Payload>]) {
    let limit = max(0, maxSize)
    guard queue.count > limit else { return (queue, []) }
    let dropCount = queue.count - limit
    return (Array(queue.dropFirst(dropCount)), Array(queue.prefix(dropCount)))
}
