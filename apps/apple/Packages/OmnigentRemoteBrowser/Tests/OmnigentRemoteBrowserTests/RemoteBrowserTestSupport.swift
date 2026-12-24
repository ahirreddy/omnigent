import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import OmnigentCoreFFI
import Synchronization
import VideoToolbox

@testable import OmnigentRemoteBrowser

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
#else
  import UIKit
#endif

/// A store attached to a recording driver, with an in-memory pasteboard and clean viewport defaults.
@MainActor
struct HostedStore {
  let connector = RecordingConnector()
  let store: RemoteBrowserStore

  init(lastURL: String = "", mode: RemoteViewportMode = .keep, tabID: String = "t") {
    #if os(macOS)
      SystemSideEffects.install()
    #endif
    UserDefaults.standard.removeObject(forKey: RemoteViewportModeDefaults.key)
    store = RemoteBrowserStore(sessionID: "s", tabID: tabID, lastURL: lastURL)
    store.pasteboard = MemoryPasteboard()
    store.attach(using: connector, mode: .control, hostID: nil)
    store.viewportMode = mode
  }

  var driverCalls: [String] { connector.driver.log }

  func finish() {
    store.detach()
    UserDefaults.standard.removeObject(forKey: RemoteViewportModeDefaults.key)
  }

  static func snapshot(
    connection: RemoteBrowserConnection = .attached(mode: .control),
    owner: ControlOwner = .user, holder: ControlHolder = .this,
    viewport: RemoteViewport? = RemoteViewport(width: 1000, height: 500, dpr: 1),
    edit: Bool = true
  ) -> RemoteBrowserSnapshot {
    var snapshot = RemoteBrowserSnapshot.initial(url: "https://example.com/", profile: "work")
    snapshot.connection = connection
    snapshot.control = RemoteBrowserControl(
      owner: owner, holder: holder, userId: nil, handoff: nil)
    snapshot.viewport = viewport
    snapshot.capabilities.edit = edit
    return snapshot
  }

  func hostSends(_ snapshot: RemoteBrowserSnapshot) async {
    connector.listener?.onState(snapshot: snapshot)
    await letTasksRun()
  }
}

/// A store in control with a 1000 x 1000 view showing a 1000 x 500 page (letterboxed y 250..750).
@MainActor
func inControl(
  _ snapshot: RemoteBrowserSnapshot = HostedStore.snapshot()
) async -> (HostedStore, RemoteBrowserView) {
  let hosted = HostedStore()
  let view = RemoteBrowserView(store: hosted.store)
  view.frame = CGRect(x: 0, y: 0, width: 1000, height: 1000)
  await hosted.hostSends(snapshot)
  return (hosted, view)
}

/// Lets queued main-actor work run without sleeping.
@MainActor
func letTasksRun() async {
  for _ in 0..<40 { await Task.yield() }
}

/// A driver that records each call and optionally fails input with `failure`.
nonisolated final class RecordingBrowserDriver: RemoteBrowserDriverProtocol {
  private let calls = Mutex<[String]>([])
  private let failure = Mutex<(any Error & Sendable)?>(nil)
  private let sentSettings = Mutex<[RemoteBrowserSettingsUpdate]>([])
  private let sentMice = Mutex<[MouseInput]>([])
  private let sentKeys = Mutex<[KeyInput]>([])
  private let sentIme = Mutex<[ImeInput]>([])

  var log: [String] { calls.withLock { $0 } }
  var settings: [RemoteBrowserSettingsUpdate] { sentSettings.withLock { $0 } }
  var mice: [MouseInput] { sentMice.withLock { $0 } }
  var keys: [KeyInput] { sentKeys.withLock { $0 } }
  var ime: [ImeInput] { sentIme.withLock { $0 } }

  func fail(with error: (any Error & Sendable)?) { failure.withLock { $0 = error } }

  private func record(_ call: String) { calls.withLock { $0.append(call) } }

  private func recordThrowing(_ call: String) throws {
    record(call)
    if let error = failure.withLock({ $0 }) { throw error }
  }

  func start() { record("start") }
  func chromeTab(action: ChromeBrowserAction) { record("chrome \(action)") }
  func stop() { record("stop") }
  func foreground() { record("foreground") }
  func setVisible(visible: Bool) { record("visible \(visible)") }
  func requestKeyframe(reason: KeyframeReason) { record("keyframe \(reason)") }
  func requestStill(kind: StillKind) { record("still \(kind)") }
  func takeControl() { record("take") }
  func releaseControl() { record("release") }
  func replyDialog(id: String, accept: Bool, text: String?) { record("dialog \(id)") }
  func updateSettings(update: RemoteBrowserSettingsUpdate) {
    sentSettings.withLock { $0.append(update) }
    record("settings")
  }
  func mouse(input: MouseInput) throws {
    sentMice.withLock { $0.append(input) }
    try recordThrowing("mouse")
  }
  func key(input: KeyInput) throws {
    sentKeys.withLock { $0.append(input) }
    try recordThrowing("key")
  }
  func ime(input: ImeInput) throws {
    sentIme.withLock { $0.append(input) }
    try recordThrowing("ime")
  }
  func touch(input: TouchInput) throws { try recordThrowing("touch") }
  func nav(op operation: NavOp, url: String?) throws {
    try recordThrowing("nav \(operation) \(url ?? "")")
  }
  func resize(viewport: RemoteViewport) throws { try recordThrowing("resize") }
  func setViewport(request: RemoteViewportRequest?) throws { try recordThrowing("viewport") }
  func edit(op operation: RemoteEditOp, text: String?) throws {
    try recordThrowing("edit \(operation) \(text ?? "")")
  }
}

/// Hands out one ``RecordingBrowserDriver`` and retains attached listeners.
nonisolated final class RecordingConnector: RemoteBrowserConnecting {
  let driver = RecordingBrowserDriver()
  private let listeners = Mutex<[any RemoteBrowserListener]>([])

  var attachCount: Int { listeners.withLock { $0.count } }
  var listener: (any RemoteBrowserListener)? { listeners.withLock { $0.last } }

  func profiles(sessionID: String) throws -> [RemoteBrowserProfile] { [] }
  func createTab(sessionID: String, url: String?, profile: String?) throws
    -> RemoteBrowserTab
  { throw CancellationError() }
  func closeTab(sessionID: String, tabID: String) throws {}
  func attach(
    sessionID: String, tabID: String, mode: RemoteBrowserMode, hostID: String?,
    listener: any RemoteBrowserListener
  ) -> any RemoteBrowserDriverProtocol {
    listeners.withLock { $0.append(listener) }
    return driver
  }
}

/// Records snapshots, keyframes, and notices delivered across threads.
nonisolated final class RecordingBrowserListener: RemoteBrowserListener {
  private let states = Mutex<[RemoteBrowserSnapshot]>([])
  private let keyframes = Mutex<[UInt32]>([])
  private let notices = Mutex<[RemoteBrowserNotice]>([])

  var keyframeStreams: [UInt32] { keyframes.withLock { $0 } }
  var lastState: RemoteBrowserSnapshot? { states.withLock { $0.last } }
  var noticeMessages: [String] { notices.withLock { $0.map(\.message) } }

  func retryDelay(after failures: UInt32) -> UInt64? {
    states.withLock { snapshots in
      for snapshot in snapshots.reversed() {
        if case .reconnecting(_, failures, let delay) = snapshot.connection { return delay }
      }
      return nil
    }
  }

  func onState(snapshot: RemoteBrowserSnapshot) { states.withLock { $0.append(snapshot) } }
  func onVideo(frame: VideoFrame) {
    if frame.keyframe { keyframes.withLock { $0.append(frame.streamId) } }
  }
  func onStill(still: StillImage) {}
  func onChromeFrame(frame: ChromeBrowserFrame) {}
  func onClosed(reason: RemoteTabClosedReason?) {}
  func onNotice(notice: RemoteBrowserNotice) { notices.withLock { $0.append(notice) } }
  func onClipboard(op operation: RemoteEditOp, text: String) {}
}

nonisolated struct RGB: Equatable, Sendable, CustomStringConvertible {
  var red: Int
  var green: Int
  var blue: Int

  var isGreen: Bool { green > red + 60 && green > blue + 30 }
  var isRed: Bool { red > green + 60 && red > blue + 60 }
  var isDark: Bool { red < 80 && green < 80 && blue < 80 }
  var description: String { "rgb(\(red), \(green), \(blue))" }
}

nonisolated struct DecodedFrame: Sendable {
  var decodedAt: ContinuousClock.Instant
  var keyframe: Bool
  var box: RGB
  var background: RGB
  var fieldHasText: Bool
}

/// Hardware-decodes every H.264 access unit via VideoToolbox and samples the E2E fixture landmarks.
nonisolated final class E2EDecodingListener: RemoteBrowserListener {
  private struct Decoder {
    var parameterSets: H264ParameterSets?
    var format: CMVideoFormatDescription?
    var session: VTDecompressionSession?
  }

  private struct Received {
    var snapshot: RemoteBrowserSnapshot?
    var frames: [DecodedFrame] = []
    var titles: [String] = []
    var hardware: HardwareDecodeReport?
    var errors: [String] = []
    var notices: [String] = []
    var closed: RemoteTabClosedReason??
  }

  private let decoder = Mutex(Decoder())
  private let received = Mutex(Received())

  var snapshot: RemoteBrowserSnapshot? { received.withLock { $0.snapshot } }
  var frames: [DecodedFrame] { received.withLock { $0.frames } }
  var titles: [String] { received.withLock { $0.titles } }
  var hardware: HardwareDecodeReport? { received.withLock { $0.hardware } }
  var errors: [String] { received.withLock { $0.errors } }
  var notices: [String] { received.withLock { $0.notices } }
  var closed: RemoteTabClosedReason?? { received.withLock { $0.closed } }

  func onState(snapshot: RemoteBrowserSnapshot) {
    received.withLock { state in
      state.snapshot = snapshot
      if let title = snapshot.nav?.title, state.titles.last != title { state.titles.append(title) }
    }
  }

  func onVideo(frame: VideoFrame) {
    do {
      let sampled = try decoder.withLock { try decode(frame, with: &$0) }
      received.withLock { $0.frames.append(sampled) }
    } catch {
      received.withLock { $0.errors.append(String(describing: error)) }
    }
  }

  func onStill(still: StillImage) {}
  func onChromeFrame(frame: ChromeBrowserFrame) {}
  func onClosed(reason: RemoteTabClosedReason?) { received.withLock { $0.closed = .some(reason) } }
  func onNotice(notice: RemoteBrowserNotice) {
    received.withLock { $0.notices.append(notice.message) }
  }
  func onClipboard(op operation: RemoteEditOp, text: String) {}

  private func decode(_ frame: VideoFrame, with state: inout Decoder) throws -> DecodedFrame {
    if frame.keyframe, let sets = frame.params, sets != state.parameterSets {
      let format = try H264SampleBuffers.formatDescription(sets)
      if let old = state.session { VTDecompressionSessionInvalidate(old) }
      state.session = try Self.hardwareSession(format)
      state.format = format
      state.parameterSets = sets
      let report = HardwareDecodeReport.probe(format)
      received.withLock { $0.hardware = report }
    }
    guard let format = state.format, let session = state.session else {
      throw E2EError("a delta frame arrived before any keyframe")
    }
    let sample = try H264SampleBuffers.sampleBuffer(
      avcc: frame.avcc, format: format, presentationMicroseconds: frame.ptsUs)
    let output = Mutex<Result<DecodedFrame, E2EError>?>(nil)
    let status = VTDecompressionSessionDecodeFrame(
      session, sampleBuffer: sample, flags: [], infoFlagsOut: nil
    ) { status, _, buffer, _, _ in
      let result: Result<DecodedFrame, E2EError> =
        if status != noErr {
          .failure(E2EError("decode failed: \(status)"))
        } else if let buffer {
          .success(Self.samples(buffer, frame: frame))
        } else {
          .failure(E2EError("the decoder dropped a frame"))
        }
      output.withLock { $0 = result }
    }
    guard status == noErr else { throw E2EError("DecodeFrame failed: \(status)") }
    guard let result = output.withLock({ $0 }) else { throw E2EError("no decoder output") }
    return try result.get()
  }

  private static func hardwareSession(_ format: CMVideoFormatDescription) throws
    -> VTDecompressionSession
  {
    let specification =
      [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true] as CFDictionary
    let attributes =
      [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary
    var session: VTDecompressionSession?
    let created = unsafe VTDecompressionSessionCreate(
      allocator: nil, formatDescription: format, decoderSpecification: specification,
      imageBufferAttributes: attributes, outputCallback: nil, decompressionSessionOut: &session)
    guard created == noErr, let session else {
      throw E2EError("no hardware H.264 decoder for this stream: \(created)")
    }
    return session
  }

  private static func samples(_ buffer: CVImageBuffer, frame: VideoFrame) -> DecodedFrame {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let width = CVPixelBufferGetWidth(buffer)
    let height = CVPixelBufferGetHeight(buffer)
    let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
    let scale = Double(width) / 1280
    let base = unsafe CVPixelBufferGetBaseAddress(buffer)
    func pixel(_ cssX: Double, _ cssY: Double) -> RGB {
      let column = min(width - 1, Int(cssX * scale))
      let row = min(height - 1, Int(cssY * scale))
      guard let base = unsafe base else { return RGB(red: -1, green: -1, blue: -1) }
      let bytes = unsafe base.advanced(by: row * rowBytes + column * 4)
        .assumingMemoryBound(to: UInt8.self)
      return unsafe RGB(red: Int(bytes[2]), green: Int(bytes[1]), blue: Int(bytes[0]))
    }
    let fieldHasText = stride(from: 54.0, through: 100, by: 1).contains { pixel($0, 70).isDark }
    return DecodedFrame(
      decodedAt: .now, keyframe: frame.keyframe, box: pixel(1050, 190),
      background: pixel(1150, 600), fieldHasText: fieldHasText)
  }
}

nonisolated struct E2EError: Error, CustomStringConvertible {
  let description: String

  init(_ description: String) {
    self.description = description
  }
}
