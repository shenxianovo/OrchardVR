import ImageIO
@preconcurrency import ScreenCaptureKit
import UniformTypeIdentifiers
import VideoToolbox

func configuration(_ pixels: CGSize) throws -> SCStreamConfiguration {
    guard pixels.width >= 1, pixels.height >= 1,
          pixels.width <= CGFloat(UInt16.max), pixels.height <= CGFloat(UInt16.max) else {
        throw SenderError("Cannot represent window dimensions \(pixels) in FRAME")
    }
    let config = SCStreamConfiguration()
    config.width = Int(pixels.width)
    config.height = Int(pixels.height)
    // One previous surface for comparison, one encoding, one pending, and room for the producer.
    config.queueDepth = 5
    config.colorSpaceName = CGColorSpace.sRGB
    config.captureResolution = .best
    config.scalesToFit = true
    config.ignoreShadowsSingleWindow = true
    config.ignoreGlobalClipSingleWindow = true
    config.showsCursor = false
    config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
    config.pixelFormat = kCVPixelFormatType_32BGRA
    return config
}

func pngData(_ image: CGImage) throws -> Data {
    let bytes = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)
    else { throw SenderError("Cannot create PNG destination") }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw SenderError("PNG encoding failed") }
    return bytes as Data
}

// ScreenCaptureKit owns the surface. Retaining it prevents reuse while the encoder reads it.
private struct Pixels: @unchecked Sendable {
    let buffer: CVPixelBuffer

    func samePixels(as other: Pixels) -> Bool {
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        guard width == CVPixelBufferGetWidth(other.buffer), height == CVPixelBufferGetHeight(other.buffer),
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard CVPixelBufferLockBaseAddress(other.buffer, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(other.buffer, .readOnly) }
        guard let a = CVPixelBufferGetBaseAddress(buffer), let b = CVPixelBufferGetBaseAddress(other.buffer)
        else { return false }
        let strideA = CVPixelBufferGetBytesPerRow(buffer), strideB = CVPixelBufferGetBytesPerRow(other.buffer)
        if strideA == width * 4, strideB == strideA { return memcmp(a, b, height * strideA) == 0 }
        for y in 0..<height {
            if memcmp(a + y * strideA, b + y * strideB, width * 4) != 0 { return false }
        }
        return true
    }

    func encode() throws -> EncodedFrame {
        let start = ProcessInfo.processInfo.systemUptime
        var cgImage: CGImage?
        let status = VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &cgImage)
        guard status == noErr, let image = cgImage else { throw SenderError("VT image status=\(status)") }
        let data = try pngData(image)
        return EncodedFrame(width: UInt16(image.width), height: UInt16(image.height), png: data,
                            milliseconds: (ProcessInfo.processInfo.systemUptime - start) * 1000)
    }
}

final class CaptureOutput: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    private let pending: AsyncStream<Pixels>.Continuation
    private let encoder: Task<Void, Never>
    private let failed: @Sendable (Error) -> Void

    init(frame: @escaping @MainActor @Sendable (EncodedFrame) -> Void,
         failed: @escaping @Sendable (Error) -> Void) {
        let (frames, pending) = AsyncStream<Pixels>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.pending = pending
        self.failed = failed
        self.encoder = Task.detached(priority: .userInitiated) {
            var previous: Pixels?
            for await pixels in frames {
                guard !Task.isCancelled else { break }
                // On some displays SCK emits complete samples even when the BGRA pixels are identical.
                if let previous, pixels.samePixels(as: previous) { continue }
                previous = pixels
                do {
                    let result = try autoreleasepool { try pixels.encode() }
                    await frame(result)
                } catch {
                    failed(error)
                    break
                }
            }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let status = attachments.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue,
              let buffer = sample.imageBuffer else { return }
        pending.yield(Pixels(buffer: buffer))
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { failed(error) }

    func finish() {
        pending.finish()
        encoder.cancel()
    }
}

@MainActor
final class Capture {
    let stream: SCStream
    let output: CaptureOutput
    var size: CGSize
    var lastPacket: Data?
    var frames = 0
    var bytes = 0
    var milliseconds = 0.0
    var sendDrops = 0
    var stats: Task<Void, Never>?

    init(window: Window, frame: @escaping @MainActor @Sendable (EncodedFrame) -> Void,
         failed: @escaping @Sendable (Error) -> Void) throws {
        size = window.info.pixels
        let config = try configuration(size)
        output = CaptureOutput(frame: frame, failed: failed)
        stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: window.source),
                          configuration: config, delegate: output)
        do {
            try stream.addStreamOutput(output, type: .screen,
                                       sampleHandlerQueue: DispatchQueue(label: "qw.capture.\(window.info.id)"))
        } catch {
            output.finish()
            throw error
        }
    }

    func beginStats(id: UInt32) {
        stats = Task { [weak self] in
            var last = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let n = Double(max(1, frames))
                log(String(format: "stats window=%u frames=%d fps=%.2f avg_png_bytes=%.0f avg_encode_ms=%.2f send_drops=%d",
                           id, frames, Double(frames) / (now - last), Double(bytes) / n, milliseconds / n, sendDrops))
                last = now
                frames = 0
                bytes = 0
                milliseconds = 0
                sendDrops = 0
            }
        }
    }

    func stop() async {
        stats?.cancel()
        output.finish()
        do { try await stream.stopCapture() }
        catch let error as NSError where error.domain == SCStreamErrorDomain &&
            error.code == SCStreamError.Code.attemptToStopStreamState.rawValue {
            // The delegate already reported that ScreenCaptureKit stopped this stream.
        }
        catch { log("capture_stop_error error=\(error.localizedDescription)") }
    }
}
