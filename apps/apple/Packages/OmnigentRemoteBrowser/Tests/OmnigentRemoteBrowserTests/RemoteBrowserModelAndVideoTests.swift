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

private typealias Geo = RemoteViewportGeometry
private typealias Map = RemoteInputMapping
private typealias Mode = RemoteViewportMode
private typealias Phys = RemoteScrollPhysics
private typealias Ptr = PointerInput
private typealias Mods = RemoteModifiers
private typealias H264 = H264SampleBuffers
private typealias VReq = RemoteViewportRequest

@Suite("Remote browser models, input mapping, H.264, and video renderer", .serialized)
struct RemoteBrowserModelAndVideoTests {
  private let viewport = vpt(1280, 800)
  private func vFrame(
    _ key: Bool = false, params: H264ParameterSets? = nil, avcc: Data = Data(), pts: UInt64 = 0
  ) -> VideoFrame {
    VideoFrame(
      streamId: .max, keyframe: key, ptsUs: pts, params: params, formatChanged: false, avcc: avcc)
  }

  @Test func chromeCollapseControlStatusAndGeometry() throws {
    var (bars, short) = (RemoteChromeCollapse(), RemoteChromeCollapse())
    bars.scrolled(scrollM(0))
    for (off, vpH, chg, col): (Double, Double, Bool, Bool) in [
      (10, 700, false, false), (60, 700, true, true), (20, 740, false, true), (0, 700, true, false),
    ] { #expect(bars.scrolled(scrollM(off, hgt: vpH)) == chg && bars.isCollapsed == col) }
    short.scrolled(scrollM(0, cHgt: 700))
    let shortChanged = short.scrolled(scrollM(100, cHgt: 700))
    #expect(!shortChanged)
    let att = RemoteBrowserConnection.attached(mode: .control)
    let cases: [(ControlOwner, ControlHolder, String?, RemoteControlStatus.Kind, Bool)] = [
      (.agent, .nobody, "Sign in", .agentBrowsing, true),
      (.user, .this, nil, .inControl, false), (.user, .other, nil, .otherDevice, false),
    ]
    for (owner, holder, reason, kind, canTake) in cases {
      let handoff = reason.map { RemoteBrowserHandoff(id: "h1", reason: $0) }
      let ctrl = RemoteBrowserControl(owner: owner, holder: holder, userId: nil, handoff: handoff)
      let status = RemoteControlStatus(connection: att, control: ctrl)
      #expect(status.kind == kind && status.canTakeOver == canTake)
      if reason != nil { #expect(status.needsYou && status.message.contains("Sign in")) }
    }
    let viewCtrl = RemoteBrowserControl(owner: .agent, holder: .nobody, userId: nil, handoff: nil)
    let viewing = RemoteControlStatus(connection: .attached(mode: .view), control: viewCtrl)
    #expect(viewing.kind == .viewing && !viewing.canTakeOver)
    #expect(RemoteControlStatus(connection: .connecting, control: nil).kind == .unavailable)
    let wide = try #require(Geo(viewport: viewport, bounds: dim(2000, 800)))
    #expect(wide.scale == 1 && wide.contentRect == CGRect(x: 360, y: 0, width: 1280, height: 800))
    #expect(wide.cssPoint(for: pnt(100, 10)) == nil)
    #expect(wide.cssPoint(for: pnt(100, 10), clamped: true) == pnt(0, 10))
    let tall = try #require(Geo(viewport: viewport, bounds: dim(640, 1000)))
    #expect(tall.scale == 0.5 && tall.cssPoint(for: pnt(320, 500)) == pnt(640, 400))
    #expect(tall.viewPoint(for: pnt(640, 400)) == pnt(320, 500) && tall.cssLength(10) == 20)
    let retina = Geo.viewport(videoSize: dim(2560, 1600), deviceScale: 2)
    let nanDpr = Geo.viewport(videoSize: dim(10, 10), deviceScale: .nan).dpr
    #expect(retina == vpt(1280, 800, 2) && nanDpr == 1)
  }

  @Test func inputMapping() throws {
    let geom = try #require(Geo(viewport: viewport, bounds: dim(640, 400)))
    func map(_ ptr: Ptr) -> MouseInput? { Map.mouse(ptr, geometry: geom) }
    let mapped = try #require(
      map(
        Ptr(
          kind: .press, location: pnt(100, 50), button: .right, clickCount: 2,
          modifiers: [.shift, .command, .rightMouse])))
    #expect(mapped.kind == .down && mapped.x == 200 && mapped.y == 100 && mapped.button == .right)
    #expect(
      mapped.clicks == 2 && Mods(rawValue: mapped.modifiers) == [.shift, .meta, .rightButton])
    let scrolled = try #require(map(Ptr(kind: .wheel, location: pnt(10, 10), deltaY: -30)))
    let out = pnt(700, 10)
    let drag = map(Ptr(kind: .move, location: out, modifiers: [.leftMouse]))
    let rel = try #require(
      map(Ptr(kind: .release, location: out, modifiers: [.leftMouse, .shift])))
    #expect(scrolled.dy == 60 && map(Ptr(kind: .move, location: out)) == nil)
    #expect(drag?.x == 1279 && rel.x == 1279 && rel.modifiers == Mods.shift.rawValue)
    for (code, chars, exp): (UInt16, String, String) in [
      (36, "\r", "Enter"), (123, "\u{F702}", "ArrowLeft"), (0, "", "Dead"),
    ] { #expect(Map.key(macKeyCode: code, characters: chars) == exp) }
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
        let evt = try MacEvents.key(type, chars, code: code, flags: flags, rep: rep)
        return Map.keys(InputTranslator.keyInputs(for: evt), characters: evt.characters ?? "")
      }
      let letter = try macKeys(.keyDown, 0, "a", .shift)
      let arrow = try macKeys(.keyDown, 123, "\u{F702}", [], true)
      let (copy, keyUp) = (try macKeys(.keyDown, 8, "c", .command), try macKeys(.keyUp, 0, "a"))
      #expect(letter.map(\.kind) == [.rawKeyDown, .char] && arrow[0].key == "ArrowLeft")
      #expect(arrow[0].repeat && Mods(rawValue: copy[0].modifiers) == [.meta])
      #expect(keyUp.map(\.kind) == [.keyUp])
    #endif
  }

  @Test func h264SampleBuffersHardwareDecodeAndRendererRecovery() throws {
    let large = try SharedFixtures.stream(FixtureVideoStream.large)
    let small = try SharedFixtures.stream(FixtureVideoStream.small, formatChanged: true)
    let first = try #require(large.frames.first)
    #expect(
      large.frames.count == 30 && large.width == 1280 && large.height == 800 && first.keyframe)
    let fmt = try H264.formatDescription(try #require(first.params))
    #expect(
      fmt.dimensions.width == 1280 && fmt.dimensions.height == 800 && fmt.mediaSubType == .h264)
    for frame in large.frames.prefix(2) {
      let bytes = [UInt8](frame.avcc)
      var off = 0
      while off < bytes.count {
        let len = bytes[off..<off + 4].reduce(0) { $0 << 8 | Int($1) }
        #expect((bytes[off + 4] & 0x1F) == (frame.keyframe ? 5 : 1))
        off += 4 + len
      }
      let sample = try H264.sampleBuffer(
        avcc: frame.avcc, format: fmt, presentationMicroseconds: frame.ptsUs)
      let raw = try sample.dataBuffer?.dataBytes()
      #expect(off == bytes.count && sample.numSamples == 1 && raw == frame.avcc)
      #expect(sample.sampleAttachments[0][.displayImmediately] as? Bool == true)
    }
    let badSets = H264ParameterSets(sps: Data([0x67]), pps: Data())
    #expect(throws: RemoteVideoError.self) { try H264.formatDescription(badSets) }
    #if !targetEnvironment(simulator)
      let report = HardwareDecodeReport.probe(fmt)
      #expect(report.codecSupported && report.sessionCreated && report.usingHardware)
      let decoder = try makeHardwareDecoder(fmt)
      defer { VTDecompressionSessionInvalidate(decoder) }
      var decoded = 0
      for frame in large.frames {
        let smp = try H264.sampleBuffer(
          avcc: frame.avcc, format: fmt, presentationMicroseconds: frame.ptsUs)
        let out = Mutex<(OSStatus, Int)>((noErr, 0))
        let err = VTDecompressionSessionDecodeFrame(
          decoder, sampleBuffer: smp, flags: [], infoFlagsOut: nil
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
    var (reqs, sizes): ([KeyframeReason], [CGSize]) = ([], [])
    (ren.requestKeyframe, ren.videoSizeChanged) = ({ reqs.append($0) }, { sizes.append($0) })
    ren.reset()
    ren.enqueue(large.frames[1])
    #expect(ren.framesEnqueued == 0 && reqs == [.flush])
    for frame in [large.frames[0], small.frames[0], small.frames[1]] { ren.enqueue(frame) }
    #expect(sizes == [dim(1280, 800), dim(640, 400)])
    ren.recover(failed: false, error: nil, needsFlush: true)
    #expect(reqs == [.flush, .flush] && ren.lastError == nil)
    ren.recover(failed: true, error: E2EError("the decoder died"), needsFlush: true)
    #expect(ren.lastError == "the decoder died" && reqs == [.flush, .flush, .decoderError])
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
    let junk = RemoteVideoRenderer()
    junk.enqueue(vFrame(true, avcc: large.frames[0].avcc))
    #expect(junk.lastError == RemoteVideoError.noFormat.description)
    junk.enqueue(vFrame())
    junk.enqueue(vFrame(true, params: H264ParameterSets(sps: Data([0xFF]), pps: Data())))
    #expect(junk.framesEnqueued == 0 && junk.lastError != nil)
    let goodSets = try #require(small.frames.first?.params)
    junk.enqueue(vFrame(true, params: goodSets, avcc: Data(repeating: 0xFF, count: 16), pts: .max))
    #expect(junk.videoSize == dim(640, 400))
  }

  @Test func viewportModesHostileClampingZoomAndScrollPhysics() async throws {
    let phone = dim(393, 659.5)
    let req = { (mode: Mode) in mode.request(viewSize: phone, screenScale: 3) }
    let fixed = Mode.fixed(RemoteViewportSize(width: 9000, height: 100, dpr: 2))
    #expect(req(.keep) == nil && req(.fitWindow) == VReq(viewport: vpt(393, 660), mobile: .off))
    #expect(req(.mobile(site: false)) == VReq(viewport: vpt(393, 660, 3), mobile: .layout))
    #expect(req(.mobile(site: true))?.mobile == .site && req(fixed)?.viewport == vpt(3840, 200, 2))
    for size in [dim(.nan, .nan), dim(.infinity, -1), .zero] {
      if let clamped = Mode.fitWindow.request(viewSize: size, screenScale: .nan) {
        #expect(clamped.viewport.width <= 3840 && clamped.viewport.height <= 3840)
      }
    }
    let huge = RemoteViewportSize(width: .max, height: .min, dpr: .infinity).viewport
    #expect(huge == vpt(3840, 200, 3) && ImeRange(rng(Int(UInt32.max) + 5, 5))?.end == .max)
    #expect(ImeRange(rng(NSNotFound, 0)) == nil)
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
    let (bounds, anchor) = (dim(1000, 800), pnt(700, 400))
    let base = try #require(Geo(viewport: viewport, bounds: bounds))
    var zoom = RemoteZoomState()
    let before = try #require(base.cssPoint(for: anchor))
    zoom.zoom(by: 2, anchor: anchor, fit: base.contentRect, bounds: bounds)
    let after = try #require(zoom.apply(to: base).cssPoint(for: anchor))
    #expect(zoom.scale == 2 && abs(after.x - before.x) < 0.001 && abs(after.y - before.y) < 0.001)
    let over = pnt(0, -zoom.contentRect(fit: base.contentRect).minY + 30)
    #expect(abs(zoom.pan(by: over, fit: base.contentRect, bounds: bounds).y - 30) < 1e-9)
    zoom.zoom(by: 50, anchor: .zero, fit: base.contentRect, bounds: bounds, elastic: true)
    #expect(zoom.scale > RemoteZoomState.maxScale)
    zoom.settle(anchor: .zero, fit: base.contentRect, bounds: bounds)
    #expect(zoom.scale == RemoteZoomState.maxScale)
    zoom.toggle(at: anchor, fit: base.contentRect, bounds: bounds)
    #expect(zoom == RemoteZoomState())
    var (mom, dist) = (RemoteMomentum(velocity: pnt(0, 3000)), 0.0)
    while !mom.isFinished { dist += mom.step(1.0 / 60).y }
    let total = 3000 / (1000 * -log(Phys.decelerationRate))
    let band = Phys.rubberBand(20, dimension: 800)
    #expect(abs(dist - total) < 15 && band > 0 && band < 20 && Phys.springBack(60, elapsed: 1) == 0)
    let scroll = scrollM(0, wid: 390, hgt: 664, cHgt: 3000)
    let downOK = Phys.canScroll(by: pnt(0, -10), metrics: scroll).y
    #expect(!Phys.canScroll(by: pnt(0, 10), metrics: scroll).y && downOK)
    let rect = CGRect(x: 0, y: 0, width: 390, height: 664)
    let ind = try #require(RemoteScrollIndicator(metrics: scroll, content: rect))
    let mid = ind.scrollOffset(thumbCenterY: ind.track.midY, metrics: scroll)
    #expect(abs(mid - (3000 - 664) / 2) < 1)
  }
}
