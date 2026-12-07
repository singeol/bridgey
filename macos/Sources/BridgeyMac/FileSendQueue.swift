import Foundation

struct OutgoingQueuedFile: Equatable {
    let url: URL
    let deviceID: String
}

enum OutgoingFileQueueAction: Equatable {
    case wait
    case stopForDevice(String)
    case start(id: String, item: OutgoingQueuedFile)
}

func nextOutgoingFileAction(
    queue: inout FileSendQueue<OutgoingQueuedFile>,
    connectedDeviceID: String?,
    filesAvailable: Bool
) -> OutgoingFileQueueAction {
    guard let connectedID = connectedDeviceID else { return .wait }
    guard filesAvailable else { return .stopForDevice(connectedID) }
    guard let next = queue.startNext(where: { $0.deviceID == connectedID }) else { return .wait }
    return .start(id: next.id, item: next.item)
}

func pendingShareCanDispatch(
    containsWebURL: Bool,
    isConnected: Bool,
    featureStateReceived: Bool,
    legacyLinkFallbackReady: Bool
) -> Bool {
    guard isConnected else { return false }
    guard containsWebURL else { return true }
    return featureStateReceived || legacyLinkFallbackReady
}

/// Orders outgoing files so that only one is offered at a time. The next file
/// starts after the current one completes, fails, or is cancelled. Each file
/// still uses its own `files.offer`, so the wire protocol is unchanged.
struct FileSendQueue<Item> {
    private(set) var currentID: String?
    private var pending: [(id: String, item: Item)] = []

    var pendingIDs: [String] { pending.map(\.id) }
    var isEmpty: Bool { currentID == nil && pending.isEmpty }

    func pendingIDs(where matches: (Item) -> Bool) -> [String] {
        pending.filter { matches($0.item) }.map(\.id)
    }

    mutating func enqueue(id: String, item: Item) {
        guard id != currentID, !pending.contains(where: { $0.id == id }) else { return }
        pending.append((id, item))
    }

    /// Returns the next file to start, or nil while a file is in progress or nothing is waiting.
    mutating func startNext() -> (id: String, item: Item)? {
        startNext { _ in true }
    }

    /// Returns the next waiting file matching `matches`, or nil while a file is in progress or none matches.
    mutating func startNext(where matches: (Item) -> Bool) -> (id: String, item: Item)? {
        guard currentID == nil, let index = pending.firstIndex(where: { matches($0.item) }) else { return nil }
        let next = pending.remove(at: index)
        currentID = next.id
        return next
    }

    /// Marks the current file as done. Returns false when the ID is not the current file.
    @discardableResult
    mutating func finish(id: String) -> Bool {
        guard currentID == id else { return false }
        currentID = nil
        return true
    }

    /// Removes a file that has not started yet.
    @discardableResult
    mutating func removePending(id: String) -> Bool {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return false }
        pending.remove(at: index)
        return true
    }

    /// Removes every waiting file matching `matches` and returns their IDs in queue order.
    @discardableResult
    mutating func removePending(where matches: (Item) -> Bool) -> [String] {
        let removed = pending.filter { matches($0.item) }.map(\.id)
        pending.removeAll { matches($0.item) }
        return removed
    }

    /// Removes every file that has not started yet and returns their IDs in queue order.
    @discardableResult
    mutating func removeAllPending() -> [String] {
        let ids = pendingIDs
        pending.removeAll()
        return ids
    }

    /// Forgets the current and waiting files and returns their IDs, current file first.
    @discardableResult
    mutating func removeAll() -> [String] {
        let ids = (currentID.map { [$0] } ?? []) + pendingIDs
        currentID = nil
        pending.removeAll()
        return ids
    }
}
