import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import OmnigentCoreFFI
import OmnigentInput
import Synchronization
import Testing
import VideoToolbox

@testable import OmnigentRemoteBrowser

#if os(macOS)
  import AppKit
#endif

@Suite("Remote browser chrome and control state")
struct ChromeStateTests {
  private func metrics(_ offset: Double, viewport: Double = 700, content: Double = 5000)
    -> RemoteScrollMetrics
  {
    RemoteScrollMetrics(
      x: 0, y: offset, contentWidth: 400, contentHeight: content, viewportWidth: 400,
      viewportHeight: viewport)
  }

  @Test func scrollCollapseRespondsToDirectionTopShortPageAndResize() {
    var bars = RemoteChromeCollapse()
    bars.scrolled(metrics(0))
    let small = bars.scrolled(metrics(10))
    #expect(!small)
    let collapsed = bars.scrolled(metrics(60))
    #expect(collapsed && bars.isCollapsed)
    // A viewport resize from collapsing is not a scroll back up.
    let resized = bars.scrolled(metrics(20, viewport: 740))
    #expect(!resized && bars.isCollapsed)
    let atTop = bars.scrolled(metrics(0))
    #expect(atTop && !bars.isCollapsed)
    bars.scrolled(metrics(400))
    #expect(bars.isCollapsed)
    let smallUp = bars.scrolled(metrics(390))
    #expect(!smallUp)
    let expanded = bars.scrolled(metrics(370))
    #expect(expanded && !bars.isCollapsed)
    var short = RemoteChromeCollapse()
    short.scrolled(metrics(0, content: 700))
    let shortMoved = short.scrolled(metrics(100, content: 700))
    #expect(!shortMoved)
  }

  @Test func controlStatusReflectsOwnerHolderHandoffAndMode() {
    func control(_ owner: ControlOwner, _ holder: ControlHolder, handoff: String? = nil)
      -> RemoteBrowserControl
    {
      RemoteBrowserControl(
        owner: owner, holder: holder, userId: nil,
        handoff: handoff.map { RemoteBrowserHandoff(id: "h1", reason: $0) })
    }
    let attached = RemoteBrowserConnection.attached(mode: .control)
    let agent = RemoteControlStatus(connection: attached, control: control(.agent, .nobody))
    #expect(agent.kind == .agentBrowsing && agent.canTakeOver)
    let mine = RemoteControlStatus(connection: attached, control: control(.user, .this))
    #expect(mine.kind == .inControl && !mine.canTakeOver)
    let other = RemoteControlStatus(connection: attached, control: control(.user, .other))
    #expect(other.kind == .otherDevice && !other.canTakeOver)
    let handoff = RemoteControlStatus(
      connection: attached, control: control(.agent, .nobody, handoff: "Sign in"))
    #expect(handoff.needsYou && handoff.canTakeOver && handoff.message.contains("Sign in"))
    let viewer = RemoteControlStatus(
      connection: .attached(mode: .view), control: control(.agent, .nobody))
    #expect(viewer.kind == .viewing && !viewer.canTakeOver)
    #expect(RemoteControlStatus(connection: .connecting, control: nil).kind == .unavailable)
  }
}

@Suite("Viewport geometry")
struct GeometryTests {
  private let viewport = RemoteViewport(width: 1280, height: 800, dpr: 1)

  @Test func wideAndTallViewsLetterboxScaleAndRoundTripCSSPoints() throws {
    let wide = try #require(
      RemoteViewportGeometry(viewport: viewport, bounds: CGSize(width: 2000, height: 800)))
    #expect(wide.scale == 1)
    #expect(wide.contentRect == CGRect(x: 360, y: 0, width: 1280, height: 800))
    #expect(wide.cssPoint(for: CGPoint(x: 360, y: 10)) == CGPoint(x: 0, y: 10))
    #expect(wide.cssPoint(for: CGPoint(x: 100, y: 10)) == nil)
    #expect(wide.cssPoint(for: CGPoint(x: 100, y: 10), clamped: true) == CGPoint(x: 0, y: 10))

    let tall = try #require(
      RemoteViewportGeometry(viewport: viewport, bounds: CGSize(width: 640, height: 1000)))
    #expect(tall.scale == 0.5)
    #expect(tall.contentRect == CGRect(x: 0, y: 300, width: 640, height: 400))
    #expect(tall.cssPoint(for: CGPoint(x: 320, y: 500)) == CGPoint(x: 640, y: 400))
    #expect(tall.viewPoint(for: CGPoint(x: 640, y: 400)) == CGPoint(x: 320, y: 500))
    #expect(tall.cssLength(10) == 20)
  }

  @Test func deviceScaleChangesVideoPixelsNotCSSPixels() throws {
    let viewport = RemoteViewportGeometry.viewport(
      videoSize: CGSize(width: 2560, height: 1600), deviceScale: 2)
    #expect(viewport == RemoteViewport(width: 1280, height: 800, dpr: 2))
    let geometry = try #require(
      RemoteViewportGeometry(viewport: viewport, bounds: CGSize(width: 1280, height: 800)))
    #expect(geometry.cssPoint(for: CGPoint(x: 1279, y: 799)) == CGPoint(x: 1279, y: 799))
  }
}

@Suite("Remote input mapping")
struct InputMappingTests {
  private let geometry: RemoteViewportGeometry

  init() throws {
    geometry = try #require(
      RemoteViewportGeometry(
        viewport: RemoteViewport(width: 1280, height: 800, dpr: 1),
        bounds: CGSize(width: 640, height: 400)))
  }

  @Test func pointerWheelDragClampingAndButtonModifiersMapToCSSPixels() throws {
    let down = PointerInput(
      kind: .press, location: CGPoint(x: 100, y: 50), button: .right, clickCount: 2,
      modifiers: [.shift, .command, .rightMouse])
    let mapped = try #require(RemoteInputMapping.mouse(down, geometry: geometry))
    #expect(mapped.kind == .down && mapped.x == 200 && mapped.y == 100)
    #expect(mapped.button == .right && mapped.clicks == 2)
    #expect(RemoteModifiers(rawValue: mapped.modifiers) == [.shift, .meta, .rightButton])

    let wheel = PointerInput(kind: .wheel, location: CGPoint(x: 10, y: 10), deltaY: -30)
    let scrolled = try #require(RemoteInputMapping.mouse(wheel, geometry: geometry))
    #expect(scrolled.dy == 60 && scrolled.dx == 0 && scrolled.button == nil)

    let outside = CGPoint(x: 700, y: 10)
    #expect(
      RemoteInputMapping.mouse(PointerInput(kind: .move, location: outside), geometry: geometry)
        == nil)
    let drag = RemoteInputMapping.mouse(
      PointerInput(kind: .move, location: outside, modifiers: [.leftMouse]), geometry: geometry)
    #expect(drag?.x == 1279 && drag?.modifiers == RemoteModifiers.leftButton.rawValue)
    let release = try #require(
      RemoteInputMapping.mouse(
        PointerInput(kind: .release, location: outside, modifiers: [.leftMouse, .shift]),
        geometry: geometry))
    #expect(release.x == 1279 && release.modifiers == RemoteModifiers.shift.rawValue)
  }

  @Test func namedKeysAndSurrogateCharactersMapCleanly() {
    #expect(RemoteInputMapping.key(macKeyCode: 36, characters: "\r") == "Enter")
    #expect(RemoteInputMapping.key(macKeyCode: 123, characters: "\u{F702}") == "ArrowLeft")
    #expect(RemoteInputMapping.key(macKeyCode: 0, characters: "") == "Dead")
    #expect(RemoteInputMapping.namedKey(hidUsage: 0x28) == "Enter")
    #expect(RemoteInputMapping.namedKey(hidUsage: 0x04) == nil)

    let inputs = [
      NativeKeyInput(kind: .rawKeyDown, nativeKeyCode: 0, character: 0xD83D),
      NativeKeyInput(kind: .char, nativeKeyCode: 0, character: 0xD83D),
      NativeKeyInput(kind: .char, nativeKeyCode: 0, character: 0xDE00),
    ]
    let keys = RemoteInputMapping.keys(inputs, characters: "\u{1F600}")
    #expect(keys.map(\.kind) == [.rawKeyDown, .char])
    #expect(keys[1].text == "\u{1F600}" && keys[0].code == nil)
  }

  #if os(macOS)
    @Test func macKeyEventsBecomeKeyRecords() throws {
      func keys(
        _ type: NSEvent.EventType, code: UInt16, characters: String,
        flags: NSEvent.ModifierFlags = [], isRepeat: Bool = false
      ) throws -> [KeyInput] {
        let event = try #require(
          NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
            context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: isRepeat, keyCode: code))
        return RemoteInputMapping.keys(
          InputTranslator.keyInputs(for: event), characters: event.characters ?? "")
      }
      let letter = try keys(.keyDown, code: 0, characters: "a", flags: .shift)
      #expect(letter.map(\.kind) == [.rawKeyDown, .char])
      #expect(RemoteModifiers(rawValue: letter[0].modifiers) == [.shift])
      let arrow = try keys(.keyDown, code: 123, characters: "\u{F702}", isRepeat: true)
      #expect(arrow.map(\.kind) == [.rawKeyDown] && arrow[0].key == "ArrowLeft" && arrow[0].repeat)
      let copy = try keys(.keyDown, code: 8, characters: "c", flags: .command)
      #expect(copy.map(\.kind) == [.rawKeyDown])
      #expect(RemoteModifiers(rawValue: copy[0].modifiers) == [.meta])
      #expect(try keys(.keyUp, code: 0, characters: "a").map(\.kind) == [.keyUp])
    }
  #endif
}

/// Shared protocol fixtures from the repository's `client-core/fixtures/remote_browser`.
enum SharedFixtures {
  static let directory = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent()
    .appending(path: "client-core/fixtures/remote_browser")

  static func stream(_ name: String, formatChanged: Bool = false) throws -> FixtureVideoStream {
    let h264 = directory.appending(path: "h264")
    return try FixtureVideoStream(
      annexB: Data(contentsOf: h264.appending(path: "\(name).annexb")),
      index: Data(contentsOf: h264.appending(path: "\(name).frames.json")), streamID: 1,
      formatChanged: formatChanged)
  }

  static func index(_ name: String) throws -> [String: Any] {
    let data = try Data(
      contentsOf: directory.appending(path: "h264").appending(path: "\(name).frames.json"))
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
  }

  static func hex(_ string: String) -> Data {
    var bytes: [UInt8] = []
    var index = string.startIndex
    while index < string.endIndex {
      let next = string.index(index, offsetBy: 2)
      bytes.append(UInt8(string[index..<next], radix: 16) ?? 0)
      index = next
    }
    return Data(bytes)
  }
}

@Suite("H.264 fixtures to sample buffers")
struct VideoTests {
  @Test func fixtureFramesMatchCoreDeliveryShapeAndMakeSampleBuffers() throws {
    let stream = try SharedFixtures.stream(FixtureVideoStream.large)
    let index = try SharedFixtures.index(FixtureVideoStream.large)
    #expect(stream.frames.count == 30 && stream.width == 1280 && stream.height == 800)
    let first = try #require(stream.frames.first)
    #expect(first.keyframe)
    #expect(first.params?.sps == SharedFixtures.hex(try #require(index["sps_hex"] as? String)))
    #expect(first.params?.pps == SharedFixtures.hex(try #require(index["pps_hex"] as? String)))
    #expect(stream.frames.dropFirst().allSatisfy { !$0.keyframe && $0.params == nil })
    for frame in stream.frames {
      let bytes = [UInt8](frame.avcc)
      var offset = 0
      while offset < bytes.count {
        let length = bytes[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
        #expect((bytes[offset + 4] & 0x1F) == (frame.keyframe ? 5 : 1))
        offset += 4 + length
      }
      #expect(offset == bytes.count)
    }

    let format = try H264SampleBuffers.formatDescription(try #require(first.params))
    #expect(format.dimensions.width == 1280 && format.dimensions.height == 800)
    #expect(format.mediaSubType == .h264)
    for frame in stream.frames.prefix(3) {
      let sample = try H264SampleBuffers.sampleBuffer(
        avcc: frame.avcc, format: format, presentationMicroseconds: frame.ptsUs)
      #expect(sample.numSamples == 1 && sample.totalSampleSize == frame.avcc.count)
      #expect(try sample.dataBuffer?.dataBytes() == frame.avcc)
      #expect(sample.sampleAttachments[0][.displayImmediately] as? Bool == true)
    }
    #expect(throws: RemoteVideoError.self) {
      try H264SampleBuffers.formatDescription(H264ParameterSets(sps: Data([0x67]), pps: Data()))
    }
  }

  #if !targetEnvironment(simulator)
    @Test func theStreamDecodesInHardware() throws {
      let stream = try SharedFixtures.stream(FixtureVideoStream.large)
      let format = try H264SampleBuffers.formatDescription(try #require(stream.frames[0].params))
      let report = HardwareDecodeReport.probe(format)
      #expect(report.codecSupported && report.sessionCreated && report.usingHardware)
      var session: VTDecompressionSession?
      let specification =
        [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true] as CFDictionary
      #expect(
        unsafe VTDecompressionSessionCreate(
          allocator: nil, formatDescription: format, decoderSpecification: specification,
          imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &session)
          == noErr)
      let decoder = try #require(session)
      defer { VTDecompressionSessionInvalidate(decoder) }
      var decoded = 0
      for frame in stream.frames {
        let sample = try H264SampleBuffers.sampleBuffer(
          avcc: frame.avcc, format: format, presentationMicroseconds: frame.ptsUs)
        let output = Mutex<(status: OSStatus, width: Int)>((noErr, 0))
        let status = VTDecompressionSessionDecodeFrame(
          decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil
        ) { status, _, buffer, _, _ in
          output.withLock { $0 = (status, buffer.map(CVPixelBufferGetWidth) ?? 0) }
        }
        let (frameStatus, width) = output.withLock { $0 }
        #expect(status == noErr && frameStatus == noErr && width == 1280)
        if width > 0 { decoded += 1 }
      }
      #expect(decoded == stream.frames.count)
    }
  #endif
}

@MainActor
@Suite("Video renderer")
struct RendererTests {
  @Test func deltasWaitForAKeyframeAndAskForOneOnce() throws {
    let stream = try SharedFixtures.stream(FixtureVideoStream.large)
    let renderer = RemoteVideoRenderer()
    var requests: [KeyframeReason] = []
    renderer.requestKeyframe = { requests.append($0) }
    renderer.reset()
    renderer.enqueue(stream.frames[1])
    renderer.enqueue(stream.frames[2])
    #expect(renderer.framesEnqueued == 0 && requests == [.flush])
    renderer.enqueue(stream.frames[0])
    renderer.enqueue(stream.frames[1])
    #expect(renderer.framesEnqueued == 2 && renderer.videoSize == CGSize(width: 1280, height: 800))
  }

  @Test func formatChangeReplacesFormatAndMissingParamsIsAnError() throws {
    let large = try SharedFixtures.stream(FixtureVideoStream.large)
    let small = try SharedFixtures.stream(FixtureVideoStream.small, formatChanged: true)
    let renderer = RemoteVideoRenderer()
    var sizes: [CGSize] = []
    renderer.videoSizeChanged = { sizes.append($0) }
    renderer.enqueue(large.frames[0])
    renderer.enqueue(small.frames[0])
    renderer.enqueue(small.frames[1])
    #expect(sizes == [CGSize(width: 1280, height: 800), CGSize(width: 640, height: 400)])
    #expect(renderer.framesEnqueued == 3)

    var bad = large.frames[0]
    bad.params = nil
    let emptyRenderer = RemoteVideoRenderer()
    var requests: [KeyframeReason] = []
    emptyRenderer.requestKeyframe = { requests.append($0) }
    emptyRenderer.enqueue(bad)
    #expect(emptyRenderer.lastError == RemoteVideoError.noFormat.description)
    #expect(requests == [.decoderError])
  }
}

@MainActor
@Suite("Remote browser viewport modes", .serialized)
struct ViewportModeTests {
  private let phone = CGSize(width: 393, height: 659.5)

  @Test func modesBuildClampedRequestsAndPersist() throws {
    #expect(RemoteViewportMode.keep.request(viewSize: phone, screenScale: 3) == nil)
    #expect(
      RemoteViewportMode.fitWindow.request(viewSize: phone, screenScale: 3)
        == RemoteViewportRequest(
          viewport: RemoteViewport(width: 393, height: 660, dpr: 1), mobile: .off))
    #expect(
      RemoteViewportMode.mobile(site: false).request(viewSize: phone, screenScale: 3)
        == RemoteViewportRequest(
          viewport: RemoteViewport(width: 393, height: 660, dpr: 3), mobile: .layout))
    #expect(
      RemoteViewportMode.mobile(site: true).request(viewSize: phone, screenScale: 3)?.mobile
        == .site)
    let fixed = RemoteViewportMode.fixed(RemoteViewportSize(width: 9000, height: 100, dpr: 2))
    #expect(
      fixed.request(viewSize: phone, screenScale: 3)?.viewport
        == RemoteViewport(width: 3840, height: 200, dpr: 2))

    let defaults = try #require(UserDefaults(suiteName: "remote-viewport-mode-tests"))
    defaults.removePersistentDomain(forName: "remote-viewport-mode-tests")
    #expect(RemoteViewportModeDefaults.load(defaults) == .keep)
    for mode in [
      RemoteViewportMode.mobile(site: true), .fitWindow,
      .fixed(RemoteViewportSize(width: 1440, height: 900, dpr: 2)),
    ] {
      try RemoteViewportModeDefaults.save(mode, defaults)
      #expect(RemoteViewportModeDefaults.load(defaults) == mode)
    }
    defaults.set("not json", forKey: RemoteViewportModeDefaults.key)
    #expect(RemoteViewportModeDefaults.load(defaults) == .keep)
  }

  @Test func storeFollowsMobileViewSizeRequestsMobileSiteAndRestoresOnKeep() async throws {
    let host = FixtureRemoteBrowser(latency: .milliseconds(5))
    host.addTab(id: "btab_1", url: "https://example.com/")
    let store = RemoteBrowserStore(sessionID: "conv_a", tabID: "btab_1")
    store.viewportMode = .keep
    defer { store.viewportMode = .keep }
    store.attach(using: host, mode: .control, hostID: nil)
    #expect(try await eventually(seconds: 2) { store.snapshot.connection == .attached(mode: .control) })
    store.viewportMode = .mobile(site: false)
    store.viewChanged(size: phone, scale: 3)
    #expect(try await eventually(seconds: 2) { store.snapshot.viewport?.width == 393 })
    #expect(store.snapshot.viewport?.dpr == 3 && store.snapshot.mobile == .layout)
    #expect(store.showsOwnViewport)
    store.viewChanged(size: CGSize(width: 852, height: 300), scale: 3)
    #expect(try await eventually(seconds: 2) { store.snapshot.viewport?.width == 852 })
    store.requestMobileWebsite(true)
    #expect(store.viewportMode == .mobile(site: true))
    store.viewportMode = .keep
    #expect(try await eventually(seconds: 2) { store.snapshot.viewport?.width == 1280 })
    #expect(!store.showsOwnViewport)
    store.detach()
  }
}

final class MemoryPasteboard: RemotePasteboard {
  var text: String?

  func write(_ text: String) { self.text = text }
  func read() -> String? { text }
}

@Suite("Remote browser zoom and scroll math")
struct ZoomAndScrollTests {
  private let viewport = RemoteViewport(width: 1280, height: 800, dpr: 1)
  private let bounds = CGSize(width: 1000, height: 800)
  private var geometry: RemoteViewportGeometry {
    get throws { try #require(RemoteViewportGeometry(viewport: viewport, bounds: bounds)) }
  }

  private func close(_ left: CGPoint?, _ right: CGPoint, within tolerance: Double = 0.001) -> Bool {
    guard let left else { return false }
    return abs(left.x - right.x) < tolerance && abs(left.y - right.y) < tolerance
  }

  @Test func zoomKeepsAnchorClampsRubberBandsPansAndToggles() throws {
    let base = try geometry
    var zoom = RemoteZoomState()
    #expect(zoom.apply(to: base) == base && !zoom.isZoomed)

    let anchor = CGPoint(x: 700, y: 400)
    let before = try #require(base.cssPoint(for: anchor))
    zoom.zoom(by: 2, anchor: anchor, fit: base.contentRect, bounds: bounds)
    let zoomed = zoom.apply(to: base)
    #expect(zoom.scale == 2 && close(zoomed.cssPoint(for: anchor), before))
    #expect(abs(zoomed.cssLength(10) - base.cssLength(10) / 2) < 1e-9)

    let roomDown = -zoom.contentRect(fit: base.contentRect).minY
    let left = zoom.pan(
      by: CGPoint(x: 0, y: roomDown + 30), fit: base.contentRect, bounds: bounds)
    #expect(abs(left.y - 30) < 1e-9)

    zoom.zoom(by: 50, anchor: .zero, fit: base.contentRect, bounds: bounds, elastic: true)
    #expect(zoom.scale > RemoteZoomState.maxScale)
    zoom.settle(anchor: .zero, fit: base.contentRect, bounds: bounds)
    #expect(zoom.scale == RemoteZoomState.maxScale)
    zoom.toggle(at: anchor, fit: base.contentRect, bounds: bounds)
    #expect(zoom == RemoteZoomState())
  }

  @Test func momentumRubberBandScrollEdgesAndIndicator() throws {
    var momentum = RemoteMomentum(velocity: CGPoint(x: 0, y: 3000))
    var travelled = 0.0
    while !momentum.isFinished { travelled += momentum.step(1.0 / 60).y }
    let total = 3000 / (1000 * -log(RemoteScrollPhysics.decelerationRate))
    #expect(abs(travelled - total) < 15)
    var coarse = RemoteMomentum(velocity: CGPoint(x: 0, y: 3000))
    var coarseTravelled = 0.0
    while !coarse.isFinished { coarseTravelled += coarse.step(1.0 / 20).y }
    #expect(abs(coarseTravelled - travelled) < 2)

    let band = RemoteScrollPhysics.rubberBand(20, dimension: 800)
    #expect(band > 0 && band < 20 && RemoteScrollPhysics.rubberBand(-20, dimension: 800) == -band)
    #expect(RemoteScrollPhysics.springBack(60, elapsed: 1) == 0)

    let metrics = RemoteScrollMetrics(
      x: 0, y: 0, contentWidth: 390, contentHeight: 3000, viewportWidth: 390,
      viewportHeight: 664)
    #expect(!RemoteScrollPhysics.canScroll(by: CGPoint(x: 0, y: 10), metrics: metrics).y)
    #expect(RemoteScrollPhysics.canScroll(by: CGPoint(x: 0, y: -10), metrics: metrics).y)
    let indicator = try #require(
      RemoteScrollIndicator(metrics: metrics, content: CGRect(x: 0, y: 0, width: 390, height: 664)))
    let offset = indicator.scrollOffset(thumbCenterY: indicator.track.midY, metrics: metrics)
    #expect(abs(offset - (3000 - 664) / 2) < 1)
  }
}
