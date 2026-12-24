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

private struct DecoderDied: Error, CustomStringConvertible {
  var description: String { "the decoder died" }
}
private typealias Geo = RemoteViewportGeometry
private typealias Map = RemoteInputMapping
private typealias Mode = RemoteViewportMode
private typealias Phys = RemoteScrollPhysics

@MainActor
@Suite("Remote browser models, input mapping, H.264, and video renderer", .serialized)
struct RemoteBrowserModelAndVideoTests {
  private let viewport = RemoteViewport(width: 1280, height: 800, dpr: 1)

  private func vFrame(
    _ key: Bool = false, params: H264ParameterSets? = nil, avcc: Data = Data(), pts: UInt64 = 0
  ) -> VideoFrame {
    VideoFrame(
      streamId: .max, keyframe: key, ptsUs: pts, params: params, formatChanged: false, avcc: avcc)
  }

  @Test func chromeCollapseControlStatusAndGeometry() throws {
    func scroll(_ off: Double, vpH: Double = 700, content: Double = 5000) -> RemoteScrollMetrics {
      RemoteScrollMetrics(
        x: 0, y: off, contentWidth: 400, contentHeight: content, viewportWidth: 400,
        viewportHeight: vpH)
    }
    var bars = RemoteChromeCollapse()
    bars.scrolled(scroll(0))
    func step(_ off: Double, _ vpH: Double, _ expChg: Bool, _ expCol: Bool) {
      let changed = bars.scrolled(scroll(off, vpH: vpH))
      #expect(changed == expChg && bars.isCollapsed == expCol)
    }
    step(10, 700, false, false)
    step(60, 700, true, true)
    step(20, 740, false, true)
    step(0, 700, true, false)
    var short = RemoteChromeCollapse()
    short.scrolled(scroll(0, content: 700))
    #expect(short.scrolled(scroll(100, content: 700)) == false)
    let att = RemoteBrowserConnection.attached(mode: .control)
    func checkStatus(
      _ owner: ControlOwner, _ holder: ControlHolder, _ reason: String?,
      _ kind: RemoteControlStatus.Kind, _ canTake: Bool
    ) {
      let ctrl = RemoteBrowserControl(
        owner: owner, holder: holder, userId: nil,
        handoff: reason.map { RemoteBrowserHandoff(id: "h1", reason: $0) })
      let status = RemoteControlStatus(connection: att, control: ctrl)
      #expect(status.kind == kind && status.canTakeOver == canTake)
      if reason != nil { #expect(status.needsYou && status.message.contains("Sign in")) }
    }
    checkStatus(.agent, .nobody, "Sign in", .agentBrowsing, true)
    checkStatus(.user, .this, nil, .inControl, false)
    checkStatus(.user, .other, nil, .otherDevice, false)
    let viewCtrl = RemoteBrowserControl(owner: .agent, holder: .nobody, userId: nil, handoff: nil)
    let viewing = RemoteControlStatus(connection: .attached(mode: .view), control: viewCtrl)
    #expect(viewing.kind == .viewing && !viewing.canTakeOver)
    #expect(RemoteControlStatus(connection: .connecting, control: nil).kind == .unavailable)
    let wide = try #require(Geo(viewport: viewport, bounds: CGSize(width: 2000, height: 800)))
    #expect(wide.scale == 1 && wide.contentRect == CGRect(x: 360, y: 0, width: 1280, height: 800))
    #expect(wide.cssPoint(for: CGPoint(x: 100, y: 10)) == nil)
    #expect(wide.cssPoint(for: CGPoint(x: 100, y: 10), clamped: true) == CGPoint(x: 0, y: 10))
    let tall = try #require(Geo(viewport: viewport, bounds: CGSize(width: 640, height: 1000)))
    #expect(
      tall.scale == 0.5 && tall.cssPoint(for: CGPoint(x: 320, y: 500)) == CGPoint(x: 640, y: 400))
    #expect(
      tall.viewPoint(for: CGPoint(x: 640, y: 400)) == CGPoint(x: 320, y: 500)
        && tall.cssLength(10) == 20)
    let retina = Geo.viewport(videoSize: CGSize(width: 2560, height: 1600), deviceScale: 2)
    let nanDpr = Geo.viewport(videoSize: CGSize(width: 10, height: 10), deviceScale: .nan).dpr
    #expect(retina == RemoteViewport(width: 1280, height: 800, dpr: 2) && nanDpr == 1)
  }

  @Test func inputMapping() throws {
    let geom = try #require(Geo(viewport: viewport, bounds: CGSize(width: 640, height: 400)))
    let down = PointerInput(
      kind: .press, location: CGPoint(x: 100, y: 50), button: .right, clickCount: 2,
      modifiers: [.shift, .command, .rightMouse])
    let mapped = try #require(Map.mouse(down, geometry: geom))
    #expect(mapped.kind == .down && mapped.x == 200 && mapped.y == 100 && mapped.button == .right)
    #expect(
      mapped.clicks == 2
        && RemoteModifiers(rawValue: mapped.modifiers) == [.shift, .meta, .rightButton])
    let wheelIn = PointerInput(kind: .wheel, location: CGPoint(x: 10, y: 10), deltaY: -30)
    let scrolled = try #require(Map.mouse(wheelIn, geometry: geom))
    let out = CGPoint(x: 700, y: 10)
    let drag = Map.mouse(
      PointerInput(kind: .move, location: out, modifiers: [.leftMouse]), geometry: geom)
    let relIn = PointerInput(kind: .release, location: out, modifiers: [.leftMouse, .shift])
    let rel = try #require(Map.mouse(relIn, geometry: geom))
    #expect(
      scrolled.dy == 60
        && Map.mouse(PointerInput(kind: .move, location: out), geometry: geom) == nil)
    #expect(drag?.x == 1279 && rel.x == 1279 && rel.modifiers == RemoteModifiers.shift.rawValue)
    #expect(Map.key(macKeyCode: 36, characters: "\r") == "Enter")
    #expect(Map.key(macKeyCode: 123, characters: "\u{F702}") == "ArrowLeft")
    #expect(Map.key(macKeyCode: 0, characters: "") == "Dead")
    #expect(Map.namedKey(hidUsage: 0x28) == "Enter" && Map.namedKey(hidUsage: 0x04) == nil)
    let surr = Map.keys(
      [
        NativeKeyInput(kind: .rawKeyDown, nativeKeyCode: 0, character: 0xD83D),
        NativeKeyInput(kind: .char, nativeKeyCode: 0, character: 0xD83D),
        NativeKeyInput(kind: .char, nativeKeyCode: 0, character: 0xDE00),
      ], characters: "\u{1F600}")
    #expect(surr.map(\.kind) == [.rawKeyDown, .char] && surr[1].text == "\u{1F600}")
    #if os(macOS)
      func macKeys(
        _ type: NSEvent.EventType, _ code: UInt16, _ chars: String,
        _ flags: NSEvent.ModifierFlags = [], _ rep: Bool = false
      ) throws -> [KeyInput] {
        let evt = try #require(
          NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
            context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: rep,
            keyCode: code))
        return Map.keys(InputTranslator.keyInputs(for: evt), characters: evt.characters ?? "")
      }
      let letter = try macKeys(.keyDown, 0, "a", .shift)
      let arrow = try macKeys(.keyDown, 123, "\u{F702}", [], true)
      let copy = try macKeys(.keyDown, 8, "c", .command)
      let keyUp = try macKeys(.keyUp, 0, "a")
      #expect(
        letter.map(\.kind) == [.rawKeyDown, .char] && arrow[0].key == "ArrowLeft" && arrow[0].repeat
      )
      #expect(
        RemoteModifiers(rawValue: copy[0].modifiers) == [.meta] && keyUp.map(\.kind) == [.keyUp])
    #endif
  }

  @Test func h264SampleBuffersHardwareDecodeAndRendererRecovery() throws {
    let large = try SharedFixtures.stream(FixtureVideoStream.large)
    let small = try SharedFixtures.stream(FixtureVideoStream.small, formatChanged: true)
    let first = try #require(large.frames.first)
    #expect(
      large.frames.count == 30 && large.width == 1280 && large.height == 800 && first.keyframe)
    let format = try H264SampleBuffers.formatDescription(try #require(first.params))
    #expect(
      format.dimensions.width == 1280 && format.dimensions.height == 800
        && format.mediaSubType == .h264)
    for frame in large.frames.prefix(2) {
      let bytes = [UInt8](frame.avcc)
      var off = 0
      while off < bytes.count {
        let len = bytes[off..<off + 4].reduce(0) { $0 << 8 | Int($1) }
        #expect((bytes[off + 4] & 0x1F) == (frame.keyframe ? 5 : 1))
        off += 4 + len
      }
      let sample = try H264SampleBuffers.sampleBuffer(
        avcc: frame.avcc, format: format, presentationMicroseconds: frame.ptsUs)
      let raw = try sample.dataBuffer?.dataBytes()
      #expect(off == bytes.count && sample.numSamples == 1 && raw == frame.avcc)
      #expect(sample.sampleAttachments[0][.displayImmediately] as? Bool == true)
    }
    #expect(throws: RemoteVideoError.self) {
      try H264SampleBuffers.formatDescription(H264ParameterSets(sps: Data([0x67]), pps: Data()))
    }
    #if !targetEnvironment(simulator)
      let report = HardwareDecodeReport.probe(format)
      #expect(report.codecSupported && report.sessionCreated && report.usingHardware)
      let decoder = try makeHardwareDecoder(format)
      defer { VTDecompressionSessionInvalidate(decoder) }
      var decoded = 0
      for frame in large.frames {
        let sample = try H264SampleBuffers.sampleBuffer(
          avcc: frame.avcc, format: format, presentationMicroseconds: frame.ptsUs)
        let out = Mutex<(OSStatus, Int)>((noErr, 0))
        let err = VTDecompressionSessionDecodeFrame(
          decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil
        ) { status, _, buf, _, _ in
          out.withLock { $0 = (status, buf.map(CVPixelBufferGetWidth) ?? 0) }
        }
        let (frameErr, width) = out.withLock { $0 }
        #expect(err == noErr && frameErr == noErr && width == 1280)
        if width > 0 { decoded += 1 }
      }
      #expect(decoded == large.frames.count)
    #endif
    let ren = RemoteVideoRenderer()
    var reqs: [KeyframeReason] = []
    var sizes: [CGSize] = []
    ren.requestKeyframe = { reqs.append($0) }
    ren.videoSizeChanged = { sizes.append($0) }
    ren.reset()
    ren.enqueue(large.frames[1])
    #expect(ren.framesEnqueued == 0 && reqs == [.flush])
    for frame in [large.frames[0], small.frames[0], small.frames[1]] { ren.enqueue(frame) }
    #expect(sizes == [CGSize(width: 1280, height: 800), CGSize(width: 640, height: 400)])
    reqs.removeAll()
    ren.recover(failed: false, error: nil, needsFlush: true)
    #expect(reqs == [.flush] && ren.lastError == nil)
    reqs.removeAll()
    ren.recover(failed: true, error: DecoderDied(), needsFlush: true)
    #expect(ren.lastError == "the decoder died" && reqs == [.decoderError])
    ren.recover(failed: true, error: nil, needsFlush: false)
    #expect(ren.lastError == "unknown decoder error")
    ren.enqueue(large.frames[0])
    #expect(ren.framesEnqueued == 4 && ren.lastError == nil)
    var badFmt: CMVideoFormatDescription?
    let made = unsafe CMVideoFormatDescriptionCreate(
      allocator: nil, codecType: 0x7878_7878, width: 16, height: 16, extensions: nil,
      formatDescriptionOut: &badFmt)
    let probe = HardwareDecodeReport.probe(try #require(badFmt))
    #expect(made == noErr && !probe.sessionCreated && !probe.usingHardware)
    var noParams = large.frames[0]
    noParams.params = nil
    let junk = RemoteVideoRenderer()
    junk.enqueue(noParams)
    #expect(junk.lastError == RemoteVideoError.noFormat.description)
    junk.enqueue(vFrame())
    junk.enqueue(vFrame(true, params: H264ParameterSets(sps: Data([0xFF]), pps: Data())))
    #expect(junk.framesEnqueued == 0 && junk.lastError != nil)
    let goodSets = try #require(small.frames.first?.params)
    junk.enqueue(vFrame(true, params: goodSets, avcc: Data(repeating: 0xFF, count: 16), pts: .max))
    #expect(junk.videoSize == CGSize(width: 640, height: 400))
  }

  @Test func viewportModesHostileClampingZoomAndScrollPhysics() async throws {
    let phone = CGSize(width: 393, height: 659.5)
    let fitReq = RemoteViewportRequest(
      viewport: RemoteViewport(width: 393, height: 660, dpr: 1), mobile: .off)
    let mobReq = RemoteViewportRequest(
      viewport: RemoteViewport(width: 393, height: 660, dpr: 3), mobile: .layout)
    #expect(Mode.keep.request(viewSize: phone, screenScale: 3) == nil)
    #expect(Mode.fitWindow.request(viewSize: phone, screenScale: 3) == fitReq)
    #expect(Mode.mobile(site: false).request(viewSize: phone, screenScale: 3) == mobReq)
    #expect(Mode.mobile(site: true).request(viewSize: phone, screenScale: 3)?.mobile == .site)
    let fixed = Mode.fixed(RemoteViewportSize(width: 9000, height: 100, dpr: 2))
    #expect(
      fixed.request(viewSize: phone, screenScale: 3)?.viewport
        == RemoteViewport(width: 3840, height: 200, dpr: 2))
    for size in [
      CGSize(width: CGFloat.nan, height: CGFloat.nan),
      CGSize(width: CGFloat.infinity, height: -1), .zero,
    ] {
      if let req = Mode.fitWindow.request(viewSize: size, screenScale: .nan) {
        #expect(req.viewport.width <= 3840 && req.viewport.height <= 3840)
      }
    }
    let huge = RemoteViewportSize(width: .max, height: .min, dpr: .infinity).viewport
    let clampedIME = ImeRange(NSRange(location: Int(UInt32.max) + 5, length: 5))
    #expect(huge == RemoteViewport(width: 3840, height: 200, dpr: 3) && clampedIME?.end == .max)
    #expect(ImeRange(NSRange(location: NSNotFound, length: 0)) == nil)
    let defs = try #require(UserDefaults(suiteName: "remote-viewport-mode-tests"))
    defs.removePersistentDomain(forName: "remote-viewport-mode-tests")
    try RemoteViewportModeDefaults.save(.mobile(site: true), defs)
    #expect(RemoteViewportModeDefaults.load(defs) == .mobile(site: true))
    defs.set("not json", forKey: RemoteViewportModeDefaults.key)
    #expect(RemoteViewportModeDefaults.load(defs) == .keep)
    let host = FixtureRemoteBrowser(latency: .milliseconds(5))
    host.addTab(id: "btab_1", url: "https://example.com/")
    let store = RemoteBrowserStore(sessionID: "conv_a", tabID: "btab_1")
    defer { store.viewportMode = .keep }
    store.attach(using: host, mode: .control, hostID: nil)
    #expect(try await wait { store.snapshot.connection == .attached(mode: .control) })
    store.viewportMode = .mobile(site: false)
    store.viewChanged(size: phone, scale: 3)
    #expect(try await wait { store.snapshot.viewport?.width == 393 })
    #expect(store.snapshot.viewport?.dpr == 3 && store.showsOwnViewport)
    store.requestMobileWebsite(true)
    #expect(store.viewportMode == .mobile(site: true))
    store.viewportMode = .keep
    #expect(try await wait { store.snapshot.viewport?.width == 1280 })
    store.detach()
    let bounds = CGSize(width: 1000, height: 800)
    let base = try #require(Geo(viewport: viewport, bounds: bounds))
    var zoom = RemoteZoomState()
    let anchor = CGPoint(x: 700, y: 400)
    let before = try #require(base.cssPoint(for: anchor))
    zoom.zoom(by: 2, anchor: anchor, fit: base.contentRect, bounds: bounds)
    let after = try #require(zoom.apply(to: base).cssPoint(for: anchor))
    #expect(zoom.scale == 2 && abs(after.x - before.x) < 0.001 && abs(after.y - before.y) < 0.001)
    let over = CGPoint(x: 0, y: -zoom.contentRect(fit: base.contentRect).minY + 30)
    let left = zoom.pan(by: over, fit: base.contentRect, bounds: bounds)
    #expect(abs(left.y - 30) < 1e-9)
    zoom.zoom(by: 50, anchor: .zero, fit: base.contentRect, bounds: bounds, elastic: true)
    #expect(zoom.scale > RemoteZoomState.maxScale)
    zoom.settle(anchor: .zero, fit: base.contentRect, bounds: bounds)
    #expect(zoom.scale == RemoteZoomState.maxScale)
    zoom.toggle(at: anchor, fit: base.contentRect, bounds: bounds)
    #expect(zoom == RemoteZoomState())
    var mom = RemoteMomentum(velocity: CGPoint(x: 0, y: 3000))
    var dist = 0.0
    while !mom.isFinished { dist += mom.step(1.0 / 60).y }
    let total = 3000 / (1000 * -log(Phys.decelerationRate))
    let band = Phys.rubberBand(20, dimension: 800)
    #expect(abs(dist - total) < 15 && band > 0 && band < 20 && Phys.springBack(60, elapsed: 1) == 0)
    let scroll = RemoteScrollMetrics(
      x: 0, y: 0, contentWidth: 390, contentHeight: 3000, viewportWidth: 390, viewportHeight: 664)
    #expect(!Phys.canScroll(by: CGPoint(x: 0, y: 10), metrics: scroll).y)
    #expect(Phys.canScroll(by: CGPoint(x: 0, y: -10), metrics: scroll).y)
    let rect = CGRect(x: 0, y: 0, width: 390, height: 664)
    let ind = try #require(RemoteScrollIndicator(metrics: scroll, content: rect))
    let midOff = ind.scrollOffset(thumbCenterY: ind.track.midY, metrics: scroll)
    #expect(abs(midOff - (3000 - 664) / 2) < 1)
  }
}
