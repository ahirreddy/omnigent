public import AVFoundation
import CoreGraphics
public import CoreMedia
public import CoreVideo
public import Foundation
import ImageIO
public import OmnigentCoreFFI
import VideoToolbox
import os

/// Feeds access units to an `AVSampleBufferDisplayLayer`, which decodes H.264 in hardware on
/// macOS and iOS. Deltas wait for a keyframe; a decode failure, a flush the system requires (iOS
/// background) or a format change flushes the layer and asks for a new keyframe.
public final class RemoteVideoRenderer {
  /// The layer to show; size and position it over the content rect.
  public let layer = AVSampleBufferDisplayLayer()
  /// Asks the host for an IDR. Called once per recovery, not per dropped frame.
  public var requestKeyframe: (KeyframeReason) -> Void = { _ in }
  /// The decoded picture size changed (a new format), in video pixels.
  public var videoSizeChanged: (CGSize) -> Void = { _ in }
  /// The display layer accepted a keyframe, including after switching back from JPEG.
  var keyframeEnqueued: () -> Void = {}
  /// A decoded Chrome picture (nil when hidden) and whether its CSS dimensions changed.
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
  private static let log = Logger(subsystem: "ai.omnigent.remote-browser", category: "video")

  /// Creates a renderer.
  public init() {
    layer.videoGravity = .resize
    let center = NotificationCenter.default
    let renderer = layer.sampleBufferRenderer
    for name in [
      AVSampleBufferVideoRenderer.didFailToDecodeNotification,
      AVSampleBufferVideoRenderer.requiresFlushToResumeDecodingDidChangeNotification,
    ] {
      observers.append(
        center.addObserver(forName: name, object: renderer, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.recoverIfNeeded() }
        })
    }
  }

  isolated deinit {
    for observer in observers {
      NotificationCenter.default.removeObserver(observer)
    }
  }

  /// Decodes and shows `frame`, or drops it while waiting for a keyframe.
  /// - Parameter frame: The access unit.
  public func enqueue(_ frame: VideoFrame) {
    recoverIfNeeded()
    let renderer = layer.sampleBufferRenderer
    if frame.keyframe {
      guard let sets = frame.params else {
        fail(.noFormat, reason: .decoderError)
        return
      }
      if frame.formatChanged || sets != parameterSets || format == nil {
        do {
          let description = try H264SampleBuffers.formatDescription(sets)
          if format != nil { renderer.flush() }
          format = description
          parameterSets = sets
          let dimensions = description.dimensions
          let size = CGSize(width: Int(dimensions.width), height: Int(dimensions.height))
          if size != videoSize {
            videoSize = size
            videoSizeChanged(size)
          }
          checkHardwareDecode(description)
        } catch {
          fail(error, reason: .decoderError)
          return
        }
      }
      waitingForKeyframe = false
      keyframeRequested = false
    }
    guard !waitingForKeyframe, let format else { return }
    do {
      let sample = try H264SampleBuffers.sampleBuffer(
        avcc: frame.avcc, format: format, presentationMicroseconds: frame.ptsUs)
      renderer.enqueue(sample)
      if frame.keyframe { keyframeEnqueued() }
      framesEnqueued += 1
      lastError = nil
    } catch {
      fail(error, reason: .decoderError)
    }
  }

  /// The colour along the top edge of the picture on screen, when it is uniform.
  /// - Returns: The colour, or `nil` for a busy edge or no picture.
  public func sampleTopEdge() -> RemoteEdgeColor? {
    guard let buffer = layer.sampleBufferRenderer.displayedPixelBuffer() else { return nil }
    return RemoteEdgeColor.sample(buffer)
  }

  /// Drops the shown picture and waits for the next keyframe (for example after the tab was
  /// hidden), asking for one.
  public func reset() {
    layer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    awaitKeyframe(.flush)
  }

  private func recoverIfNeeded() {
    let renderer = layer.sampleBufferRenderer
    recover(
      failed: renderer.status == .failed, error: renderer.error,
      needsFlush: renderer.requiresFlushToResumeDecoding)
  }

  /// A failed decoder is reported and restarted; a required flush only asks for a new keyframe.
  func recover(failed: Bool, error: (any Error)?, needsFlush: Bool) {
    let renderer = layer.sampleBufferRenderer
    if failed {
      let message = error.map { String(describing: $0) } ?? "unknown decoder error"
      Self.log.error("Decoder failed: \(message, privacy: .public)")
      lastError = message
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
    guard !keyframeRequested else { return }
    keyframeRequested = true
    requestKeyframe(reason)
  }

  private func checkHardwareDecode(_ description: CMVideoFormatDescription) {
    let report = HardwareDecodeReport.probe(description)
    hardwareDecode = report
    // Once per format, persisted so the decode path can be checked after the fact.
    let level: OSLogType = report.usingHardware ? .default : .error
    Self.log.log(level: level, "H.264 \(report.description, privacy: .public)")
  }
}

/// The colour along the top edge of the page, for tinting the status bar area and the address
/// pill as Safari does with a page's theme colour. Sampled from the decoded video on the client,
/// so it needs nothing from the host.
nonisolated public struct RemoteEdgeColor: Hashable, Sendable {
  /// sRGB components, 0–1.
  public var red: Double
  /// sRGB components, 0–1.
  public var green: Double
  /// sRGB components, 0–1.
  public var blue: Double

  /// Creates a colour.
  public init(red: Double, green: Double, blue: Double) {
    self.red = red
    self.green = green
    self.blue = blue
  }

  /// Relative luminance (Rec. 709 weights on the encoded values, close enough to pick a text
  /// colour).
  public var luminance: Double { 0.2126 * red + 0.7152 * green + 0.0722 * blue }

  /// Whether light text reads better on it.
  public var isDark: Bool { luminance < 0.5 }

  /// Whether two samples are close enough that the tint should not change.
  /// - Parameter other: The other colour.
  /// - Returns: Whether they differ by less than 2% on every channel.
  public func isClose(to other: Self) -> Bool {
    abs(red - other.red) < 0.02 && abs(green - other.green) < 0.02 && abs(blue - other.blue) < 0.02
  }

  /// The top edge's colour, when most of the top rows share one colour; `nil` for a busy edge
  /// (an image, a gradient), where the bars keep their own material.
  /// - Parameters:
  ///   - pixelBuffer: A decoded frame (biplanar 4:2:0 YCbCr or 32-bit BGRA).
  ///   - rows: How many pixel rows from the top to read.
  /// - Returns: The colour.
  public static func sample(_ pixelBuffer: CVPixelBuffer, rows: Int = 4) -> Self? {
    let width = CVPixelBufferGetWidth(pixelBuffer)
    let height = CVPixelBufferGetHeight(pixelBuffer)
    guard width > 0, height > 0 else { return nil }
    let locked = CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
    guard locked == kCVReturnSuccess else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
    let reader: PixelReader
    switch CVPixelBufferGetPixelFormatType(pixelBuffer) {
    case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
      reader = .yCbCr(fullRange: false, bt601: isBT601(pixelBuffer))
    case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
      reader = .yCbCr(fullRange: true, bt601: isBT601(pixelBuffer))
    case kCVPixelFormatType_32BGRA:
      reader = .bgra
    default:
      return nil
    }
    let step = max(1, width / 64)
    var samples: [Self] = []
    for row in 0..<min(rows, height) {
      for column in stride(from: 0, to: width, by: step) {
        if let color = reader.read(pixelBuffer, column: column, row: row) { samples.append(color) }
      }
    }
    return dominant(samples)
  }

  /// The mean of `samples` when at least 85% of them are within 6% of it.
  static func dominant(_ samples: [Self]) -> Self? {
    guard !samples.isEmpty else { return nil }
    let count = Double(samples.count)
    let mean = Self(
      red: samples.map(\.red).reduce(0, +) / count,
      green: samples.map(\.green).reduce(0, +) / count,
      blue: samples.map(\.blue).reduce(0, +) / count)
    let near = samples.filter {
      abs($0.red - mean.red) < 0.06 && abs($0.green - mean.green) < 0.06
        && abs($0.blue - mean.blue) < 0.06
    }
    return Double(near.count) >= count * 0.85 ? mean : nil
  }

  private static func isBT601(_ pixelBuffer: CVPixelBuffer) -> Bool {
    guard
      let matrix = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, nil)
        as? String
    else { return false }
    return matrix == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String)
  }

  private enum PixelReader {
    case yCbCr(fullRange: Bool, bt601: Bool)
    case bgra

    func read(_ buffer: CVPixelBuffer, column: Int, row: Int) -> RemoteEdgeColor? {
      switch self {
      case .bgra:
        let pixel = bytes(buffer, plane: nil, column: column * 4, row: row, count: 3)
        guard pixel.count == 3 else { return nil }
        return RemoteEdgeColor(red: pixel[2], green: pixel[1], blue: pixel[0])
      case .yCbCr(let fullRange, let bt601):
        let luma = bytes(buffer, plane: 0, column: column, row: row, count: 1)
        let chroma = bytes(buffer, plane: 1, column: (column / 2) * 2, row: row / 2, count: 2)
        guard luma.count == 1, chroma.count == 2 else { return nil }
        return Self.convert(
          luma: luma[0], blueChroma: chroma[0], redChroma: chroma[1], fullRange: fullRange,
          bt601: bt601)
      }
    }

    /// YCbCr (0–1 code values) to sRGB-encoded RGB.
    static func convert(
      luma: Double, blueChroma: Double, redChroma: Double, fullRange: Bool, bt601: Bool
    ) -> RemoteEdgeColor {
      let lumaValue = fullRange ? luma : (luma * 255 - 16) / 219
      let blueDiff = fullRange ? blueChroma - 0.5 : (blueChroma * 255 - 128) / 224
      let redDiff = fullRange ? redChroma - 0.5 : (redChroma * 255 - 128) / 224
      let (redWeight, blueWeight) = bt601 ? (0.299, 0.114) : (0.2126, 0.0722)
      let greenWeight = 1 - redWeight - blueWeight
      let red = lumaValue + 2 * (1 - redWeight) * redDiff
      let blue = lumaValue + 2 * (1 - blueWeight) * blueDiff
      let green = (lumaValue - redWeight * red - blueWeight * blue) / greenWeight
      func clamp(_ value: Double) -> Double { min(max(value, 0), 1) }
      return RemoteEdgeColor(red: clamp(red), green: clamp(green), blue: clamp(blue))
    }

    /// `count` bytes at a byte column and row of a plane, as 0–1 values; empty outside it.
    private func bytes(_ buffer: CVPixelBuffer, plane: Int?, column: Int, row: Int, count: Int)
      -> [Double]
    {
      let rowBytes =
        plane.map { CVPixelBufferGetBytesPerRowOfPlane(buffer, $0) }
        ?? CVPixelBufferGetBytesPerRow(buffer)
      let rows =
        plane.map { CVPixelBufferGetHeightOfPlane(buffer, $0) } ?? CVPixelBufferGetHeight(buffer)
      guard row < rows, column + count <= rowBytes,
        let base = unsafe baseAddress(buffer, plane: plane)
      else { return [] }
      return (0..<count).map { offset in
        Double(unsafe base.load(fromByteOffset: row * rowBytes + column + offset, as: UInt8.self))
          / 255
      }
    }

    private func baseAddress(_ buffer: CVPixelBuffer, plane: Int?) -> UnsafeMutableRawPointer? {
      if let plane {
        return unsafe CVPixelBufferGetBaseAddressOfPlane(buffer, plane)
      }
      return unsafe CVPixelBufferGetBaseAddress(buffer)
    }
  }
}

/// Why a frame could not be handed to the decoder.
nonisolated public enum RemoteVideoError: Error, Hashable, Sendable, CustomStringConvertible {
  /// CoreMedia rejected the SPS/PPS.
  case badParameterSets(String)
  /// The access unit could not be wrapped in a sample buffer.
  case sampleBufferFailed(String)
  /// A delta arrived before any keyframe.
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

/// CoreMedia wrapping for the stream the core delivers: a format description from SPS/PPS, and
/// one `CMSampleBuffer` per AVCC access unit, marked to display immediately.
nonisolated public enum H264SampleBuffers {
  /// The format description for a keyframe's parameter sets (4-byte NAL lengths).
  /// - Parameter parameterSets: SPS and PPS.
  /// - Returns: The description; its dimensions are the coded picture size.
  /// - Throws: ``RemoteVideoError/badParameterSets(_:)``.
  public static func formatDescription(_ parameterSets: H264ParameterSets) throws(RemoteVideoError)
    -> CMVideoFormatDescription
  {
    // CoreMedia's Swift initializer traps on an empty parameter set.
    guard !parameterSets.sps.isEmpty, !parameterSets.pps.isEmpty else {
      throw .badParameterSets("an empty SPS or PPS")
    }
    do {
      return try CMFormatDescription(
        h264ParameterSets: [parameterSets.sps, parameterSets.pps], nalUnitHeaderLength: 4)
    } catch {
      throw .badParameterSets(String(describing: error))
    }
  }

  /// A ready sample buffer for one access unit, with `DisplayImmediately` set so the layer shows
  /// it on arrival instead of scheduling it against a timebase.
  /// - Parameters:
  ///   - avcc: NAL units with 4-byte big-endian lengths.
  ///   - format: The stream's format description.
  ///   - presentationMicroseconds: Host capture time.
  /// - Returns: The sample buffer.
  /// - Throws: ``RemoteVideoError/sampleBufferFailed(_:)``.
  public static func sampleBuffer(
    avcc: Data, format: CMVideoFormatDescription, presentationMicroseconds: UInt64
  ) throws(RemoteVideoError) -> CMSampleBuffer {
    do {
      let block = try CMBlockBuffer(length: avcc.count)
      try unsafe avcc.withUnsafeBytes { bytes in
        try unsafe block.replaceDataBytes(with: bytes)
      }
      let timing = CMSampleTimingInfo(
        duration: .invalid,
        presentationTimeStamp: CMTime(
          value: CMTimeValue(clamping: presentationMicroseconds), timescale: 1_000_000),
        decodeTimeStamp: .invalid)
      let sample = try CMSampleBuffer(
        dataBuffer: block, formatDescription: format, numSamples: 1, sampleTimings: [timing],
        sampleSizes: [avcc.count])
      sample.sampleAttachments[0][.displayImmediately] = true
      return sample
    } catch {
      throw .sampleBufferFailed(String(describing: error))
    }
  }
}

/// Whether VideoToolbox decodes a format in hardware, read from a probe session that requires
/// the hardware decoder (`kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder`).
/// `AVSampleBufferDisplayLayer` picks the same decoder for the same format.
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
  public var description: String {
    "hardware decode: codec \(codecSupported), session \(sessionCreated), "
      + "using hardware \(usingHardware), status \(status)"
  }

  /// Probes `format` with a session that requires the hardware decoder.
  /// - Parameter format: An H.264 format description.
  /// - Returns: The report.
  public static func probe(_ format: CMVideoFormatDescription) -> Self {
    let supported = VTIsHardwareDecodeSupported(kCMVideoCodecType_H264)
    var session: VTDecompressionSession?
    let specification =
      [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true] as CFDictionary
    let created = unsafe VTDecompressionSessionCreate(
      allocator: nil, formatDescription: format, decoderSpecification: specification,
      imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &session)
    guard created == noErr, let session else {
      return Self(
        codecSupported: supported, sessionCreated: false, usingHardware: false, status: created)
    }
    defer { VTDecompressionSessionInvalidate(session) }
    var value: CFTypeRef?
    let read = withUnsafeMutablePointer(to: &value) { pointer in
      unsafe VTSessionCopyProperty(
        session, key: kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder,
        allocator: nil, valueOut: UnsafeMutableRawPointer(pointer))
    }
    let using = (value as? Bool) ?? false
    return Self(codecSupported: supported, sessionCreated: true, usingHardware: using, status: read)
  }
}

/// Keep a decoded picture and its input coordinate space together across resizes.
nonisolated struct ChromePicture: Sendable {
  let image: CGImage
  let viewport: RemoteViewport

  enum DecodeError: Error { case invalidImage, excessiveDimensions }

  /// Decode off the main actor. Chrome can briefly send an old image under a new page size.
  @concurrent
  static func decode(_ frame: ChromeBrowserFrame) async throws -> Self? {
    let data = frame.jpeg as CFData
    guard frame.width > 0, frame.height > 0,
      let source = CGImageSourceCreateWithData(data, nil),
      CGImageSourceGetType(source) as String? == "public.jpeg",
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
    else { throw DecodeError.invalidImage }
    guard width <= 8192, height <= 8192, width * height <= 16_777_216 else {
      throw DecodeError.excessiveDimensions
    }
    let ratio = Double(frame.width) / Double(frame.height)
    guard abs(Double(width) / Double(height) - ratio) <= ratio * 0.02 else { return nil }
    let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
    guard let image = CGImageSourceCreateImageAtIndex(source, 0, options),
      CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    else { throw DecodeError.invalidImage }
    return Self(
      image: image, viewport: RemoteViewport(width: frame.width, height: frame.height, dpr: 1))
  }
}
