public import AVFoundation
import CoreGraphics
public import CoreMedia
public import CoreVideo
public import Foundation
import ImageIO
public import OmnigentCoreFFI
import VideoToolbox
import os
#if os(iOS)
  import UIKit
#endif

/// Feeds access units to an `AVSampleBufferDisplayLayer`.
public final class RemoteVideoRenderer {
  /// The layer to show; size and position it over the content rect.
  public let layer = AVSampleBufferDisplayLayer()
  /// Asks the host for an IDR. Called once per recovery, not per dropped frame.
  public var requestKeyframe: (KeyframeReason) -> Void = { _ in }
  /// The decoded picture size changed (a new format), in video pixels.
  public var videoSizeChanged: (CGSize) -> Void = { _ in }
  var keyframeEnqueued: () -> Void = {}
  var showPicture: (CGImage?, Bool) -> Void = { _, _ in }
  /// The coded picture size of the current format, in video pixels.
  public private(set) var videoSize: CGSize?
  /// The last wrapping or decode error, for the UI.
  public private(set) var lastError: String?
  /// Frames handed to the decoder since creation.
  public private(set) var framesEnqueued = 0
  /// Whether the hardware decoder accepted the current format, once checked.
  public private(set) var hardwareDecode: HardwareDecodeReport?
  private var format: CMVideoFormatDescription?
  private var parameterSets: H264ParameterSets?
  private var waitingForKeyframe = true
  private var keyframeRequested = false
  private var observers: [any NSObjectProtocol] = []
  private var probeTask: Task<Void, Never>?
  private var cachedProbes: [H264ParameterSets: HardwareDecodeReport] = [:]
  #if os(iOS)
    private var isBackgrounded = UIApplication.shared.applicationState == .background
  #endif
  private static let log = Logger(subsystem: "ai.omnigent.remote-browser", category: "video")
  /// Creates a renderer.
  public init() {
    layer.videoGravity = .resize
    let renderer = layer.sampleBufferRenderer
    observers = [AVSampleBufferVideoRenderer.didFailToDecodeNotification, AVSampleBufferVideoRenderer.requiresFlushToResumeDecodingDidChangeNotification].map {
      NotificationCenter.default.addObserver(forName: $0, object: renderer, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.recoverIfNeeded() } }
    }
    #if os(iOS)
      observers += [
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.handleBackground() }
        },
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.handleForeground() }
        },
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.handleForeground() }
        },
        NotificationCenter.default.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.handleMediaServicesReset() }
        },
      ]
    #endif
  }
  isolated deinit {
    probeTask?.cancel()
    for obs in observers { NotificationCenter.default.removeObserver(obs) }
  }
  /// Decodes and shows `frame`, or drops it while waiting for a keyframe.
  public func enqueue(_ frame: VideoFrame) {
    #if os(iOS)
      guard !isBackgrounded else {
        waitingForKeyframe = true
        return
      }
    #endif
    recoverIfNeeded()
    let renderer = layer.sampleBufferRenderer
    if frame.keyframe {
      guard let sets = frame.params else {
        fail(.noFormat, reason: .decoderError)
        return
      }
      if frame.formatChanged || sets != parameterSets || format == nil { guard updateFormat(sets, renderer: renderer) else { return } }
      (waitingForKeyframe, keyframeRequested) = (false, false)
    }
    guard !waitingForKeyframe, let format else { return }
    do {
      renderer.enqueue(try H264SampleBuffers.sampleBuffer(avcc: frame.avcc, format: format, presentationMicroseconds: frame.ptsUs))
      if frame.keyframe { keyframeEnqueued() }
      (framesEnqueued, lastError) = (framesEnqueued + 1, nil)
    } catch { fail(error, reason: .decoderError) }
  }
  private func updateFormat(_ sets: H264ParameterSets, renderer: AVSampleBufferVideoRenderer) -> Bool {
    do {
      let desc = try H264SampleBuffers.formatDescription(sets)
      if format != nil { renderer.flush() }
      (format, parameterSets) = (desc, sets)
      let size = CGSize(width: Int(desc.dimensions.width), height: Int(desc.dimensions.height))
      if size != videoSize {
        videoSize = size
        videoSizeChanged(size)
      }
      if let cached = cachedProbes[sets] {
        hardwareDecode = cached
      } else {
        probeHardwareDecode(for: sets)
      }
      return true
    } catch {
      fail(error, reason: .decoderError)
      return false
    }
  }
  private func probeHardwareDecode(for sets: H264ParameterSets) {
    probeTask?.cancel()
    probeTask = Task.detached(priority: .utility) { [weak self] in
      guard !Task.isCancelled, let format = try? H264SampleBuffers.formatDescription(sets) else { return }
      let report = HardwareDecodeReport.probe(format)
      guard !Task.isCancelled else { return }
      await MainActor.run {
        guard let self, self.parameterSets == sets else { return }
        #if os(iOS)
          guard !self.isBackgrounded else { return }
        #endif
        if report.sessionCreated {
          if self.cachedProbes.count >= 16 { self.cachedProbes.removeAll() }
          self.cachedProbes[sets] = report
        }
        self.hardwareDecode = report
        Self.log.log(level: report.usingHardware ? .default : .error, "H.264 \(report.description, privacy: .public)")
      }
    }
  }
  #if os(iOS)
    private func handleBackground() {
      isBackgrounded = true
      probeTask?.cancel()
      probeTask = nil
    }
    private func handleForeground() {
      guard isBackgrounded else { return }
      isBackgrounded = false
      recoverAfterSuspension()
    }
    private func handleMediaServicesReset() {
      guard !isBackgrounded else { return }
      recoverAfterSuspension()
    }
    private func recoverAfterSuspension() {
      layer.sampleBufferRenderer.flush()
      keyframeRequested = false
      awaitKeyframe(.flush)
    }
  #endif
  /// The colour along the top edge of the picture on screen.
  public func sampleTopEdge() -> RemoteEdgeColor? { layer.sampleBufferRenderer.displayedPixelBuffer().flatMap { RemoteEdgeColor.sample($0) } }
  /// Drops the shown picture and waits for the next keyframe, asking for one.
  public func reset() {
    layer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    awaitKeyframe(.flush)
  }
  private func recoverIfNeeded() {
    #if os(iOS)
      guard !isBackgrounded else { return }
    #endif
    let renderer = layer.sampleBufferRenderer
    recover(failed: renderer.status == .failed, error: renderer.error, needsFlush: renderer.requiresFlushToResumeDecoding)
  }
  func recover(failed: Bool, error: (any Error)?, needsFlush: Bool) {
    let renderer = layer.sampleBufferRenderer
    if failed {
      let msg = error.map { String(describing: $0) } ?? "unknown decoder error"
      Self.log.error("Decoder failed: \(msg, privacy: .public)")
      lastError = msg
      renderer.flush()
      awaitKeyframe(.decoderError)
    } else if needsFlush {
      renderer.flush()
      awaitKeyframe(.flush)
    }
  }
  private func fail(_ error: RemoteVideoError, reason: KeyframeReason) {
    Self.log.error("\(error.description, privacy: .public)")
    lastError = error.description
    awaitKeyframe(reason)
  }
  private func awaitKeyframe(_ reason: KeyframeReason) {
    waitingForKeyframe = true
    if !exchange(&keyframeRequested, true) { requestKeyframe(reason) }
  }
}
/// The colour along the top edge of the page.
nonisolated public struct RemoteEdgeColor: Hashable, Sendable {
  /// sRGB components, 0–1.
  public var red: Double
  /// sRGB components, 0–1.
  public var green: Double
  /// sRGB components, 0–1.
  public var blue: Double
  /// Creates a colour.
  public init(red: Double, green: Double, blue: Double) { (self.red, self.green, self.blue) = (red, green, blue) }
  /// Relative luminance.
  public var luminance: Double { 0.2126 * red + 0.7152 * green + 0.0722 * blue }
  /// Whether light text reads better on it.
  public var isDark: Bool { luminance < 0.5 }
  /// Whether two samples differ by less than 2% on every channel.
  public func isClose(to other: Self) -> Bool { abs(red - other.red) < 0.02 && abs(green - other.green) < 0.02 && abs(blue - other.blue) < 0.02 }
  /// The top edge's uniform colour from a biplanar YCbCr or BGRA pixel buffer, or `nil` if busy.
  public static func sample(_ pixelBuffer: CVPixelBuffer, rows: Int = 4) -> Self? {
    let (width, height) = (CVPixelBufferGetWidth(pixelBuffer), CVPixelBufferGetHeight(pixelBuffer))
    guard width > 0, height > 0, CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
    let bt601 = (CVBufferCopyAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, nil) as? String) == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String)
    let reader: PixelReader
    switch CVPixelBufferGetPixelFormatType(pixelBuffer) {
    case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: reader = .yCbCr(fullRange: false, bt601: bt601)
    case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: reader = .yCbCr(fullRange: true, bt601: bt601)
    case kCVPixelFormatType_32BGRA: reader = .bgra
    default: return nil
    }
    var samples: [Self] = []
    for row in 0..<min(rows, height) {
      for col in stride(from: 0, to: width, by: max(1, width / 64)) {
        if let color = reader.read(pixelBuffer, column: col, row: row) { samples.append(color) }
      }
    }
    return dominant(samples)
  }
  static func dominant(_ samples: [Self]) -> Self? {
    guard !samples.isEmpty else { return nil }
    let count = Double(samples.count)
    let sum = samples.reduce(Self(red: 0, green: 0, blue: 0)) { Self(red: $0.red + $1.red, green: $0.green + $1.green, blue: $0.blue + $1.blue) }
    let mean = Self(red: sum.red / count, green: sum.green / count, blue: sum.blue / count)
    return Double(samples.count { abs($0.red - mean.red) < 0.06 && abs($0.green - mean.green) < 0.06 && abs($0.blue - mean.blue) < 0.06 }) >= count * 0.85 ? mean : nil
  }
  private enum PixelReader {
    case yCbCr(fullRange: Bool, bt601: Bool)
    case bgra
    func read(_ buffer: CVPixelBuffer, column: Int, row: Int) -> RemoteEdgeColor? {
      switch self {
      case .bgra:
        let pixel = bytes(buffer, plane: nil, column: column * 4, row: row, count: 3)
        return pixel.count == 3 ? RemoteEdgeColor(red: pixel[2], green: pixel[1], blue: pixel[0]) : nil
      case .yCbCr(let fullRange, let bt601):
        let (luma, chroma) = (bytes(buffer, plane: 0, column: column, row: row, count: 1), bytes(buffer, plane: 1, column: (column / 2) * 2, row: row / 2, count: 2))
        guard luma.count == 1, chroma.count == 2 else { return nil }
        let lumaVal = fullRange ? luma[0] : (luma[0] * 255 - 16) / 219
        let (blueDiff, redDiff) = fullRange ? (chroma[0] - 0.5, chroma[1] - 0.5) : ((chroma[0] * 255 - 128) / 224, (chroma[1] * 255 - 128) / 224)
        let (redW, blueW) = bt601 ? (0.299, 0.114) : (0.2126, 0.0722)
        let (red, blue) = (lumaVal + 2 * (1 - redW) * redDiff, lumaVal + 2 * (1 - blueW) * blueDiff)
        let green = (lumaVal - redW * red - blueW * blue) / (1 - redW - blueW)
        return RemoteEdgeColor(red: min(max(red, 0), 1), green: min(max(green, 0), 1), blue: min(max(blue, 0), 1))
      }
    }
    private func bytes(_ buffer: CVPixelBuffer, plane: Int?, column: Int, row: Int, count: Int) -> [Double] {
      let rowBytes = plane.map { CVPixelBufferGetBytesPerRowOfPlane(buffer, $0) } ?? CVPixelBufferGetBytesPerRow(buffer)
      let rows = plane.map { CVPixelBufferGetHeightOfPlane(buffer, $0) } ?? CVPixelBufferGetHeight(buffer)
      let base = if let plane { unsafe CVPixelBufferGetBaseAddressOfPlane(buffer, plane) } else { unsafe CVPixelBufferGetBaseAddress(buffer) }
      guard row < rows, column + count <= rowBytes, let base = unsafe base else { return [] }
      return (0..<count).map { Double(unsafe base.load(fromByteOffset: row * rowBytes + column + $0, as: UInt8.self)) / 255 }
    }
  }
}
/// Why a frame could not be handed to the decoder.
nonisolated public enum RemoteVideoError: Error, Hashable, Sendable, CustomStringConvertible {
  case badParameterSets(String)
  case sampleBufferFailed(String)
  case noFormat
  /// A readable message.
  public var description: String {
    switch self {
    case .badParameterSets(let detail): "The H.264 parameter sets are invalid: \(detail)."
    case .sampleBufferFailed(let detail): "The H.264 frame could not be wrapped: \(detail)."
    case .noFormat: "A video frame arrived before its keyframe."
    }
  }
}
/// CoreMedia wrapping for the stream the core delivers.
nonisolated public enum H264SampleBuffers {
  /// The format description for a keyframe's parameter sets (4-byte NAL lengths).
  public static func formatDescription(_ parameterSets: H264ParameterSets) throws(RemoteVideoError) -> CMVideoFormatDescription {
    guard !parameterSets.sps.isEmpty, !parameterSets.pps.isEmpty else { throw .badParameterSets("an empty SPS or PPS") }
    do { return try CMFormatDescription(h264ParameterSets: [parameterSets.sps, parameterSets.pps], nalUnitHeaderLength: 4) } catch { throw .badParameterSets(String(describing: error)) }
  }
  /// A ready sample buffer for one access unit, marked `DisplayImmediately`.
  public static func sampleBuffer(avcc: Data, format: CMVideoFormatDescription, presentationMicroseconds: UInt64) throws(RemoteVideoError) -> CMSampleBuffer {
    do {
      let block = try CMBlockBuffer(length: avcc.count)
      try unsafe avcc.withUnsafeBytes { try unsafe block.replaceDataBytes(with: $0) }
      let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: CMTimeValue(clamping: presentationMicroseconds), timescale: 1_000_000), decodeTimeStamp: .invalid)
      let sample = try CMSampleBuffer(dataBuffer: block, formatDescription: format, numSamples: 1, sampleTimings: [timing], sampleSizes: [avcc.count])
      sample.sampleAttachments[0][.displayImmediately] = true
      return sample
    } catch { throw .sampleBufferFailed(String(describing: error)) }
  }
}
/// Whether VideoToolbox decodes a format in hardware.
nonisolated public struct HardwareDecodeReport: Hashable, Sendable, CustomStringConvertible {
  /// `VTIsHardwareDecodeSupported` for H.264.
  public var codecSupported: Bool
  /// A session that requires hardware was created for this format.
  public var sessionCreated: Bool
  /// The session reports it uses the hardware decoder.
  public var usingHardware: Bool
  /// The creation or property status when something failed.
  public var status: OSStatus
  /// A one-line summary for logs.
  public var description: String { "hardware decode: codec \(codecSupported), session \(sessionCreated), using hardware \(usingHardware), status \(status)" }
  /// Probes `format` with a session that requires the hardware decoder.
  public static func probe(_ format: CMVideoFormatDescription) -> Self {
    let supported = VTIsHardwareDecodeSupported(kCMVideoCodecType_H264)
    var session: VTDecompressionSession?
    let spec = [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true] as CFDictionary
    let created = unsafe VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: spec, imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &session)
    guard created == noErr, let session else { return Self(codecSupported: supported, sessionCreated: false, usingHardware: false, status: created) }
    defer { VTDecompressionSessionInvalidate(session) }
    var value: CFTypeRef?
    let read = withUnsafeMutablePointer(to: &value) {
      unsafe VTSessionCopyProperty(session, key: kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder, allocator: nil, valueOut: UnsafeMutableRawPointer($0))
    }
    return Self(codecSupported: supported, sessionCreated: true, usingHardware: (value as? Bool) ?? false, status: read)
  }
}
nonisolated struct ChromePicture: Sendable {
  let image: CGImage
  let viewport: RemoteViewport
  enum DecodeError: Error { case invalidImage, excessiveDimensions }
  @concurrent static func decode(_ frame: ChromeBrowserFrame) async throws -> Self? {
    guard frame.width > 0, frame.height > 0, let src = CGImageSourceCreateWithData(frame.jpeg as CFData, nil),
      CGImageSourceGetType(src) as String? == "public.jpeg",
      let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
      let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0 else { throw DecodeError.invalidImage }
    guard width <= 8192, height <= 8192, width * height <= 16_777_216 else { throw DecodeError.excessiveDimensions }
    let ratio = Double(frame.width) / Double(frame.height)
    guard abs(Double(width) / Double(height) - ratio) <= ratio * 0.02 else { return nil }
    guard let image = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
      CGImageSourceGetStatusAtIndex(src, 0) == .statusComplete else { throw DecodeError.invalidImage }
    return Self(image: image, viewport: RemoteViewport(width: frame.width, height: frame.height, dpr: 1))
  }
}
