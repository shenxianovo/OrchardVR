import Foundation
import VideoToolbox

private func check(_ status: OSStatus, _ operation: String) throws {
    guard status == noErr else { throw SenderError("\(operation) status=\(status)") }
}

struct EncodedFrame: Sendable {
    let bytes: Data
    let parameterSets: Data? // Present on IDRs only.
    let captureMicros: UInt64
    let milliseconds: Double

    func packet(id: UInt32, seq: UInt32) -> Data {
        var data = Data(capacity: bytes.count + 22)
        data.put(UInt32(bytes.count + 18))
        data.append(0x04)
        data.put(id)
        data.put(seq)
        data.put(captureMicros)
        data.append(parameterSets == nil ? 0 : 1)
        data.append(bytes)
        return data
    }

    init(sample: CMSampleBuffer, captureMicros: UInt64, milliseconds: Double) throws {
        guard let block = sample.dataBuffer, let format = sample.formatDescription else {
            throw SenderError("Missing HEVC sample data")
        }
        var count = 0, header: Int32 = 0
        try check(CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: 0,
            parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: &count,
            nalUnitHeaderLengthOut: &header), "HEVC configuration")
        // VideoToolbox uses four-byte NAL lengths. Replace them in place with Annex-B start codes.
        guard header == 4 else { throw SenderError("Unexpected HEVC NAL length field \(header)") }
        let size = CMBlockBufferGetDataLength(block)
        var data = Data(count: size)
        var idr = false
        try data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            guard let base = raw.baseAddress else { throw SenderError("Empty access unit") }
            try check(CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: base),
                      "Copy access unit")
            var offset = 0
            while offset < size {
                guard size - offset >= 6 else { throw SenderError("Truncated NAL header") }
                let length = Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self).bigEndian)
                guard length >= 2, length <= size - offset - 4 else { throw SenderError("Invalid NAL length") }
                let type = (raw[offset + 4] >> 1) & 63
                if type == 19 || type == 20 { idr = true }
                raw[offset] = 0
                raw[offset + 1] = 0
                raw[offset + 2] = 0
                raw[offset + 3] = 1
                offset += 4 + length
            }
        }
        var sets = Data()
        if idr {
            for i in 0..<count {
                var ptr: UnsafePointer<UInt8>?, length = 0
                try check(CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: i,
                    parameterSetPointerOut: &ptr, parameterSetSizeOut: &length,
                    parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil), "HEVC parameter set")
                guard let ptr, length >= 2 else { throw SenderError("Empty HEVC parameter set") }
                if (32...34).contains((ptr[0] >> 1) & 63) {
                    sets.put(UInt32(1))
                    sets.append(ptr, count: length)
                }
            }
        }
        self.bytes = data
        self.parameterSets = idr ? sets : nil
        self.captureMicros = captureMicros
        self.milliseconds = milliseconds
    }
}

// Called on the associated capture's serial sample queue. VT delivers compressed samples in decode order.
final class Encoder {
    private let session: VTCompressionSession
    // HEVC codes 16-pixel blocks. ScreenCaptureKit buffers carry no padding, and VideoToolbox pads such
    // input itself on a slow path: 3412x2132 at 60 fps took 90-140 ms per frame instead of about 25 ms.
    // A GPU copy into the encoder's own padded buffers takes about 3 ms.
    private let padding: (pool: CVPixelBufferPool, transfer: VTPixelTransferSession)?

    init(_ info: DisplayInfo) throws {
        let spec = [kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true,
                    kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true]
        let source: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                                       kCVPixelBufferWidthKey: info.pixelWidth,
                                       kCVPixelBufferHeightKey: info.pixelHeight]
        var created: VTCompressionSession?
        try check(VTCompressionSessionCreate(allocator: nil, width: Int32(info.pixelWidth),
            height: Int32(info.pixelHeight), codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: spec as CFDictionary, imageBufferAttributes: source as CFDictionary,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &created),
            "Create low-latency hardware HEVC session")
        guard let created else { throw SenderError("Missing HEVC encoder") }
        session = created
        let options: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_HEVC_Main_AutoLevel,
            kVTCompressionPropertyKey_ExpectedFrameRate: 60,
            kVTCompressionPropertyKey_AverageBitRate: 40_000_000,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: Int32.max,
            kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration: Double(Int32.max),
            kVTCompressionPropertyKey_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kVTCompressionPropertyKey_TransferFunction: kCVImageBufferTransferFunction_ITU_R_709_2,
            kVTCompressionPropertyKey_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
        ]
        for (key, value) in options {
            try check(VTSessionSetProperty(session, key: key, value: value as CFTypeRef), "\(key)")
        }
        try check(VTCompressionSessionPrepareToEncodeFrames(session), "Prepare HEVC encoder")
        if info.pixelWidth % 16 == 0 && info.pixelHeight % 16 == 0 {
            padding = nil
        } else {
            guard let pool = VTCompressionSessionGetPixelBufferPool(session) else {
                throw SenderError("Missing HEVC encoder buffer pool")
            }
            var transfer: VTPixelTransferSession?
            try check(VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer),
                      "Create pixel transfer")
            guard let transfer else { throw SenderError("Missing pixel transfer") }
            padding = (pool, transfer)
        }
        // Low-latency sessions do not report UsingHardwareAcceleratedVideoEncoder; creation already
        // failed above unless the required hardware encoder was available.
        log("encoder display=\(info.id) pixels=\(info.pixelWidth)x\(info.pixelHeight) hardware=required padded=\(padding != nil)")
    }

    deinit {
        VTCompressionSessionInvalidate(session)
        if let padding { VTPixelTransferSessionInvalidate(padding.transfer) }
    }

    func encode(_ buffer: CVPixelBuffer, captureMicros: UInt64, force: Bool,
                deliver: @escaping @Sendable (Result<EncodedFrame, Error>) -> Void) {
        let start = DispatchTime.now().uptimeNanoseconds
        var buffer = buffer
        if let padding {
            var padded: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(nil, padding.pool, &padded)
            guard status == kCVReturnSuccess, let padded else {
                return deliver(.failure(SenderError("Padded buffer status=\(status)")))
            }
            let copied = VTPixelTransferSessionTransferImage(padding.transfer, from: buffer, to: padded)
            guard copied == noErr else { return deliver(.failure(SenderError("Pad frame status=\(copied)"))) }
            buffer = padded
        }
        let pts = CMTime(value: Int64(start), timescale: 1_000_000_000)
        let options = force ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: buffer, presentationTimeStamp: pts,
            duration: .invalid, frameProperties: options, infoFlagsOut: nil) { status, flags, sample in
            let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            if status == noErr, flags.contains(.frameDropped), !force { return }
            deliver(Result {
                try check(status, "Encode callback")
                guard let sample else { throw SenderError("Missing HEVC access unit") }
                let frame = try EncodedFrame(sample: sample, captureMicros: captureMicros, milliseconds: ms)
                if force, frame.parameterSets == nil { throw SenderError("Forced HEVC frame was not an IDR") }
                return frame
            })
        }
        if status != noErr { deliver(.failure(SenderError("Submit frame status=\(status)"))) }
    }
}
