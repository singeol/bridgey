import AVFoundation
import CoreImage
import VideoToolbox

// VideoToolbox uses big-endian lengths. The wire format uses Annex B so
// MediaCodec can consume the parameter sets in-band on each random access point.
enum HEVC {
    static let canDecode = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
    static let canEncode: Bool = {
        var list: CFArray?
        guard VTCopyVideoEncoderList(nil, &list) == noErr,
              let info = list as? [[CFString: Any]] else { return false }
        return info.contains {
            $0[kVTVideoEncoderList_CodecType] as? UInt32 == kCMVideoCodecType_HEVC &&
            $0[kVTVideoEncoderList_IsHardwareAccelerated] as? Bool == true
        }
    }()
    static let start = Data([0, 0, 0, 1])

    static func check(_ status: OSStatus) throws {
        if status != noErr { throw VideoError.invalid }
    }

    static func pack(_ sample: CMSampleBuffer) throws -> (VideoUnit, Bool) {
        guard let fmt = sample.formatDescription, let block = sample.dataBuffer,
              (6...VideoUnit.limit).contains(block.dataLength) else { throw VideoError.invalid }
        let size = CMVideoFormatDescriptionGetDimensions(fmt)
        var length: Int32 = 0
        var headers = Data()
        for i in 0..<3 {
            var ptr: UnsafePointer<UInt8>?
            var len = 0
            try check(CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fmt, parameterSetIndex: i,
                parameterSetPointerOut: &ptr, parameterSetSizeOut: &len,
                parameterSetCountOut: nil, nalUnitHeaderLengthOut: &length))
            guard let ptr, (2...65536).contains(len), length == 4 else { throw VideoError.invalid }
            headers.append(start)
            headers.append(ptr, count: len)
        }
        var body = Data(count: block.dataLength)
        try body.withUnsafeMutableBytes { raw in
            try check(CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: raw.count,
                                                  destination: raw.baseAddress!))
        }
        var pos = 0
        var key = false
        while pos < body.count {
            guard pos + 6 <= body.count else { throw VideoError.invalid }
            let n = body[pos..<pos + 4].reduce(0) { ($0 << 8) | Int($1) }
            guard n >= 2, pos + 4 + n <= body.count else { throw VideoError.invalid }
            if (16...21).contains((body[pos + 4] >> 1) & 63) { key = true }
            body.replaceSubrange(pos..<pos + 4, with: start)
            pos += 4 + n
        }
        return (VideoUnit(width: Int(size.width), height: Int(size.height), bytes: key ? headers + body : body), key)
    }

    static func unpack(_ bytes: Data) throws -> (sets: [Data], frame: Data, key: Bool) {
        var sets = [Data](repeating: Data(), count: 3)
        var frame = Data()
        var key = false
        try bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var start = 0, nals = 0, hasPicture = false
            func add(_ end: Int) throws {
                guard start > 0, end >= start + 2, nals < 256 else { throw VideoError.invalid }
                nals += 1
                let type = Int(raw[start] >> 1) & 63
                if (32...34).contains(type) {
                    sets[type - 32] = Data(raw[start..<end])
                } else {
                    if type < 32 { hasPicture = true }
                    if (16...21).contains(type) { key = true }
                    var n = UInt32(end - start).bigEndian
                    withUnsafeBytes(of: &n) { frame.append(contentsOf: $0) }
                    frame.append(contentsOf: raw[start..<end])
                }
            }
            var i = 0
            while i + 2 < raw.count {
                if raw[i] == 0 && raw[i+1] == 0 && raw[i+2] == 1 {
                    let end = i > 0 && raw[i-1] == 0 ? i - 1 : i
                    if start != 0 { try add(end) }
                    else if end != 0 { throw VideoError.invalid }
                    start = i + 3
                    i = start
                } else { i += 1 }
            }
            try add(raw.count)
            guard hasPicture else { throw VideoError.invalid }
        }
        return (sets, frame, key)
    }
}

// Owned by the serial capture queue.
final class HEVCEncoder {
    private let session: VTCompressionSession
    private var bitrate = 0
    private var forceKey = true

    init(width: Int, height: Int, bitrate: Int) throws {
        var created: VTCompressionSession?
        let spec = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary
        try HEVC.check(VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height),
            codecType: kCMVideoCodecType_HEVC, encoderSpecification: spec, imageBufferAttributes: nil,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &created))
        guard let created else { throw VideoError.invalid }
        session = created
        try HEVC.check(VTSessionSetProperties(created, propertyDictionary: [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_HEVC_Main_AutoLevel,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: 30,
            kVTCompressionPropertyKey_ExpectedFrameRate: 30
        ] as CFDictionary))
        try update(bitrate, key: true)
        try HEVC.check(VTCompressionSessionPrepareToEncodeFrames(created))
    }

    deinit { VTCompressionSessionInvalidate(session) }

    func flush() throws {
        try HEVC.check(VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid))
    }

    func update(_ rate: Int, key: Bool) throws {
        if key { forceKey = true }
        guard rate != bitrate else { return }
        try HEVC.check(VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate,
                                           value: NSNumber(value: rate)))
        bitrate = rate
    }

    func encode(_ buffer: CVPixelBuffer, time: CMTime, output: @escaping (VideoUnit?, Bool) -> Void) throws {
        let options: CFDictionary? = forceKey ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        forceKey = false
        try HEVC.check(VTCompressionSessionEncodeFrame(session, imageBuffer: buffer, presentationTimeStamp: time,
            duration: CMTime(value: 1, timescale: 30), frameProperties: options, infoFlagsOut: nil) {
                status, flags, sample in
                if flags.contains(.frameDropped) { return }
                guard status == noErr, let sample, let (unit, key) = try? HEVC.pack(sample) else {
                    output(nil, false)
                    return
                }
                output(unit, key)
            })
    }
}

// All parsing, decoding and pixel conversion run on one serial worker.
final class HEVCDecoder: @unchecked Sendable {
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var parameters: [Data] = []
    private let context = CIContext(options: [.cacheIntermediates: false])

    deinit { if let session { VTDecompressionSessionInvalidate(session) } }

    private func configure(_ sets: [Data], unit: VideoUnit) throws {
        guard sets.count == 3, sets.allSatisfy({ (2...65536).contains($0.count) }) else { throw VideoError.invalid }
        let params = sets.map { $0 as NSData }
        var ptrs = params.map { $0.bytes.assumingMemoryBound(to: UInt8.self) }
        var sizes = sets.map(\.count)
        var fmt: CMVideoFormatDescription?
        try withExtendedLifetime(params) {
            try HEVC.check(CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil,
                parameterSetCount: 3, parameterSetPointers: &ptrs, parameterSetSizes: &sizes,
                nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &fmt))
        }
        guard let fmt, matches(fmt, unit) else { throw VideoError.invalid }
        var created: VTDecompressionSession?
        try HEVC.check(VTDecompressionSessionCreate(allocator: nil, formatDescription: fmt,
            decoderSpecification: [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true] as CFDictionary,
            imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &created))
        if let session { VTDecompressionSessionInvalidate(session) }
        session = created
        format = fmt
        parameters = sets
    }

    private func matches(_ fmt: CMVideoFormatDescription, _ unit: VideoUnit) -> Bool {
        let d = CMVideoFormatDescriptionGetDimensions(fmt)
        return VideoUnit.valid(unit.width, unit.height) && d.width == unit.width && d.height == unit.height
    }

    func decode(_ unit: VideoUnit, sequence: Int64) throws -> CGImage {
        let (sets, data, key) = try HEVC.unpack(unit.bytes)
        if key && parameters != sets { try configure(sets, unit: unit) }
        guard let session, let format, matches(format, unit) else { throw VideoError.invalid }
        var block: CMBlockBuffer?
        try HEVC.check(CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil,
            blockLength: data.count, blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
            offsetToData: 0, dataLength: data.count, flags: 0, blockBufferOut: &block))
        guard let block else { throw VideoError.invalid }
        try data.withUnsafeBytes { raw in
            try HEVC.check(CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block,
                                                        offsetIntoDestination: 0, dataLength: raw.count))
        }
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: CMTime(value: sequence, timescale: 30), decodeTimeStamp: .invalid)
        var size = data.count
        try HEVC.check(CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample))
        guard let sample else { throw VideoError.invalid }
        var result: CVPixelBuffer?
        try HEVC.check(VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [],
            infoFlagsOut: nil) { status, _, buffer, _, _ in
                if status == noErr { result = buffer }
            })
        guard let result else { throw VideoError.invalid }
        let image = CIImage(cvPixelBuffer: result)
        guard let cg = context.createCGImage(image, from: image.extent) else { throw VideoError.invalid }
        return cg
    }
}
