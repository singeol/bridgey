import Foundation

// Scoped to a single, already accepted outgoing stream. A late resume for
// a previous Android surface cannot restart a more recently paused stream.
struct ViewerPause {
    private(set) var paused = false
    private var epoch: Int64 = 0

    mutating func pause(_ sequence: Int64) -> Bool {
        guard !paused, epoch < Int64.max, sequence == epoch + 1 else { return false }
        epoch = sequence
        paused = true
        return true
    }

    mutating func resume(_ sequence: Int64) -> Bool {
        guard paused, sequence == epoch else { return false }
        paused = false
        return true
    }
}

enum VideoPreset {
    case speed, quality
    var edge: Int { self == .speed ? 960 : 1600 }
    var ceiling: Int { self == .speed ? 1_800_000 : 5_000_000 }
}

// Same ACK clock, congestion response and bounded GOP recovery as Android.
struct VideoWindow {
    private let maximum: Int
    private(set) var bitrate: Int
    private var pending: [Int64: Int64] = [:]
    private var lastChange: Int64 = -1
    private var healthy = 0
    private(set) var needsKey = true

    init(_ preset: VideoPreset) { maximum = preset.ceiling; bitrate = preset.ceiling }

    private mutating func reduce(_ now: Int64) {
        healthy = 0
        if lastChange < 0 || now - lastChange >= 500 {
            bitrate = max(maximum / 5, bitrate * 3 / 4)
            lastChange = now
        }
    }

    mutating func admit(_ seq: Int64, key: Bool, now: Int64) -> Bool {
        guard pending.count < 4 else {
            needsKey = true
            reduce(now)
            return false
        }
        if needsKey && !key { return false }
        needsKey = false
        pending[seq] = now
        return true
    }

    func waiting(_ seq: Int64) -> Bool { pending[seq] != nil }

    mutating func ack(_ seq: Int64, now: Int64) {
        guard let sent = pending.removeValue(forKey: seq) else { return }
        let elapsed = now - sent
        if elapsed >= 140 { reduce(now) }
        else if elapsed > 85 { healthy = 0 }
        else {
            healthy += 1
            if healthy >= 30 && now - lastChange >= 1000 {
                bitrate = min(maximum, bitrate + maximum / 10)
                lastChange = now
                healthy = 0
            }
        }
    }
}

struct VideoUnit {
    static let capability = "screen_hevc_v1"
    static let limit = 512 * 1024
    static let part = BlockFrame.maximum - 6
    let width: Int
    let height: Int
    let bytes: Data

    static func valid(_ w: Int, _ h: Int) -> Bool {
        (2...1600).contains(w) && (2...1600).contains(h) && w.isMultiple(of: 2) && h.isMultiple(of: 2)
    }

    func parts() throws -> [Data] {
        guard Self.valid(width, height), (1...Self.limit).contains(bytes.count) else { throw VideoError.invalid }
        let count = (bytes.count + Self.part - 1) / Self.part
        return (0..<count).map { i in
            var data = Data([UInt8(i), UInt8(count), UInt8(width >> 8), UInt8(width & 255),
                             UInt8(height >> 8), UInt8(height & 255)])
            data.append(bytes.dropFirst(i * Self.part).prefix(Self.part))
            return data
        }
    }

    struct Assembly {
        private var next = 0
        private var count = 0
        private var width = 0
        private var height = 0
        private var data = Data()

        mutating func append(_ part: Data) throws -> VideoUnit? {
            guard (7...BlockFrame.maximum).contains(part.count) else { throw VideoError.invalid }
            let b = Array(part.prefix(6)).map(Int.init)
            let i = b[0], n = b[1], w = b[2] * 256 + b[3], h = b[4] * 256 + b[5]
            guard i == next, n <= (limit + VideoUnit.part - 1) / VideoUnit.part, i < n, VideoUnit.valid(w, h),
                  i == n - 1 || part.count == BlockFrame.maximum,
                  data.count + part.count - 6 <= limit else { throw VideoError.invalid }
            if i == 0 { count = n; width = w; height = h }
            guard count == n, width == w, height == h else { throw VideoError.invalid }
            data.append(part.dropFirst(6))
            next += 1
            guard next == n else { return nil }
            defer { self = Assembly() }
            return VideoUnit(width: w, height: h, bytes: data)
        }
    }
}

enum VideoError: Error { case invalid }
