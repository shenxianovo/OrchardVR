@preconcurrency import ScreenCaptureKit
import VideoToolbox

// Mutable encoder input state belongs to queue. The retained buffer keeps the latest SCK surface alive.
final class CaptureOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue: DispatchQueue
    private let encoder: Encoder
    private let deliver: @Sendable (Result<EncodedFrame, Error>) -> Void
    private var latest: CVPixelBuffer?
    private var captureMicros: UInt64 = 0

    init(info: DisplayInfo, deliver: @escaping @Sendable (Result<EncodedFrame, Error>) -> Void) throws {
        queue = DispatchQueue(label: "dev.orchardvr.mac.capture.\(info.id)", qos: .userInitiated)
        encoder = try Encoder(info)
        self.deliver = deliver
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid, let buffer = sample.imageBuffer,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              attachments.first?[.status] as? Int == SCFrameStatus.complete.rawValue else { return }
        let first = latest == nil
        latest = buffer
        captureMicros = UInt64(CMTimeConvertScale(sample.presentationTimeStamp, timescale: 1_000_000,
                                                   method: .default).value)
        encoder.encode(buffer, captureMicros: captureMicros, force: first, deliver: deliver)
    }

    func requestIDR() {
        queue.async { [self] in
            if let latest { encoder.encode(latest, captureMicros: captureMicros, force: true, deliver: deliver) }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { deliver(.failure(error)) }
}

@MainActor
final class Capture {
    let stream: SCStream
    let output: CaptureOutput
    let info: DisplayInfo
    private var statsTask: Task<Void, Never>?
    private var frames = 0, bytes = 0, maxBytes = 0, idrs = 0, drops = 0
    private var milliseconds = 0.0, maxMS = 0.0

    init(display: Display, deliver: @escaping @Sendable (Result<EncodedFrame, Error>) -> Void) throws {
        info = display.info
        guard (1...Int(UInt16.max)).contains(info.pixelWidth), (1...Int(UInt16.max)).contains(info.pixelHeight)
        else { throw SenderError("Invalid video dimensions \(info.pixelWidth)x\(info.pixelHeight)") }
        let config = SCStreamConfiguration()
        config.width = info.pixelWidth
        config.height = info.pixelHeight
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        config.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        config.colorSpaceName = CGColorSpace.itur_709
        config.captureResolution = .best
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.showsCursor = true
        output = try CaptureOutput(info: info, deliver: deliver)
        stream = SCStream(filter: SCContentFilter(display: display.source, excludingWindows: []),
                          configuration: config, delegate: output)
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
    }

    func record(_ frame: EncodedFrame, dropped: Int) {
        frames += 1
        bytes += frame.bytes.count
        maxBytes = max(maxBytes, frame.bytes.count)
        if frame.parameterSets != nil { idrs += 1 }
        milliseconds += frame.milliseconds
        maxMS = max(maxMS, frame.milliseconds)
        drops += dropped
    }

    func beginStats() {
        statsTask = Task { [weak self] in
            var last = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let n = Double(max(1, frames))
                log(String(format: "stats display=%u frames=%d fps=%.2f idr=%d avg_bytes=%.0f max_bytes=%d avg_encode_ms=%.2f max_encode_ms=%.2f backpressure_drops=%d",
                    info.id, frames, Double(frames) / (now - last), idrs, Double(bytes) / n, maxBytes,
                    milliseconds / n, maxMS, drops))
                last = now
                frames = 0; bytes = 0; maxBytes = 0; idrs = 0; drops = 0
                milliseconds = 0; maxMS = 0
            }
        }
    }

    func stop() async {
        statsTask?.cancel()
        do { try await stream.stopCapture() }
        catch let error as NSError where error.domain == SCStreamErrorDomain &&
            error.code == SCStreamError.Code.attemptToStopStreamState.rawValue {}
        catch { log("capture_stop_error display=\(info.id) error=\(error.localizedDescription)") }
    }
}
