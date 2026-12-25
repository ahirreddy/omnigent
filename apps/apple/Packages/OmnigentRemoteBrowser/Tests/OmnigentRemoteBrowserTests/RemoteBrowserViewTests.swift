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
  import OmnigentViewTesting

  @Suite("Remote browser Mac view", .serialized) struct RemoteBrowserMacViewTests {
    private func loc(_ across: CGFloat, _ down: CGFloat) -> CGPoint { pnt(across, 1000 - down) }

    @Test func codecSwitchRendererHandoffFittingAndZoom() async throws {
      let (hosted, surface) = await inControl()
      defer { hosted.finish() }
      var snap = HostedStore.snap()
      snap.settings = RemoteBrowserSettings(maxFps: 30, quality: .high, scale: 1, codec: .h264)
      await hosted.hostSends(snap)
      let frame = try req(try SharedFixtures.stream(FixtureVideoStream.small).frames.first)
      _ = await (hosted.lst?.onVideo(frame: frame), letTasksRun())
      let fit = try req(surface.geometry)
      let h264OK = !surface.renderer.layer.isHidden && fit.scale == 1
      surface.zoom.toggle(at: .zero, fit: fit.contentRect, bounds: surface.bounds.size)
      surface.relayout()
      let zoomedOK = surface.zoom.isZoomed && hosted.store.zoomPercent == 250
      snap.settings?.codec = .jpeg
      snap.viewport = vpt(640, 480)
      await hosted.hostSends(snap)
      hosted.lst?.onStill(still: StillImage(kind: .still, ptsUs: 10, jpeg: try thumbJPEG()))
      await letTasksRun()
      let jpegOK =
        !surface.zoom.isZoomed && surface.renderer.layer.isHidden
        && surface.layer?.sublayers?.first?.contents != nil
      snap.settings?.codec = .h264
      _ = await (hosted.hostSends(snap), hosted.lst?.onVideo(frame: frame), letTasksRun())
      let second = RemoteBrowserView(store: hosted.store)
      chk(
        h264OK, zoomedOK, jpegOK, !surface.renderer.layer.isHidden,
        hosted.store.renderer === second.renderer,
        hosted.driverCalls.count { $0 == "keyframe flush" } >= 2)
    }

    @Test func mouseWheelKeyboardChordsAndIME() async throws {
      let (hosted, view) = await inControl()
      defer { hosted.finish() }
      let (point, drv) = (loc(100, 350), hosted.drv)
      view.mouseDown(with: try MacEvents.mouse(.leftMouseDown, at: point))
      view.mouseUp(with: try MacEvents.mouse(.leftMouseUp, at: point))
      let clickOK =
        drv.mice.count == 2 && drv.mice[0].x == 100 && drv.mice[0].y == 100
        && drv.mice[1].kind == .up
      view.scrollWheel(with: try MacEvents.scroll(-30, 12, at: point))
      view.scrollWheel(with: try MacEvents.scroll(-30, 12, at: loc(100, 100)))
      let wheel = try req(drv.mice.last)
      let wheelOK = drv.mice.count == 3 && wheel.dy == 30 && wheel.dx == -12
      for pos in [loc(10, 300), loc(10, 10)] {
        view.mouseMoved(with: try MacEvents.mouse(.mouseMoved, at: pos))
      }
      let (moveKinds, far) = (Array(drv.mice.suffix(2).map(\.kind)), loc(5000, -5000))
      view.mouseDragged(with: try MacEvents.mouse(.leftMouseDragged, at: far))
      view.mouseUp(with: try MacEvents.mouse(.leftMouseUp, at: far))
      let dragEnd = (drv.mice.last?.x, drv.mice.last?.y)
      _ = NSApplication.shared
      let win = NSWindow(
        contentRect: CGRect(x: -60_000, y: -60_000, width: 1000, height: 1000),
        styleMask: [.borderless], backing: .buffered, defer: false)
      (win.isReleasedWhenClosed, win.contentView) = (false, view)
      win.makeFirstResponder(view)
      defer { win.contentView = nil }
      hosted.store.pasteboard.write("pasted")
      for (key, flags, exp) in [
        ("c", NSEvent.ModifierFlags.command, "edit copy "), ("v", .command, "edit paste pasted"),
        ("z", [.command, .shift], "edit redo "),
      ] {
        chk(
          view.performKeyEquivalent(with: try MacEvents.key(.keyDown, key, flags: flags)),
          hosted.driverCalls.last == exp)
      }
      let noQuit = !view.performKeyEquivalent(
        with: try MacEvents.key(.keyDown, "q", flags: .command))
      await hosted.hostSends(HostedStore.snap(edit: false))
      let roCopy = view.performKeyEquivalent(
        with: try MacEvents.key(.keyDown, "c", flags: .command))
      view.keyUp(with: try MacEvents.key(.keyUp, "\r", code: 36))
      view.flagsChanged(with: try MacEvents.flags(code: 56, flags: .maskShift))
      let none = rng(NSNotFound, 0)
      view.insertText("a", replacementRange: none)
      view.setMarkedText("か", selectedRange: rng(1, 0), replacementRange: none)
      let hadMark = view.hasMarkedText() && view.markedRange() == rng(0, 1)
      _ = (view.unmarkText(), view.cancelComposition())
      let fallback = unsafe view.firstRect(forCharacterRange: none, actualRange: nil)
      var snap = HostedStore.snap(viewport: vpt(2000, 1000, 2))
      snap.textInput = RemoteBrowserTextInput(
        mode: .text, caret: RemoteRect(x: 700, y: 80, width: 0, height: 32))
      await hosted.hostSends(snap)
      let caretRng = rng(0, 0)
      let pos = unsafe view.firstRect(forCharacterRange: caretRng, actualRange: nil)
      let viewRect = view.convert(CGRect(x: 350, y: 290, width: 0, height: 16), to: nil)
      snap.textInput.caret?.x = -100
      await hosted.hostSends(snap)
      let (watching, passive) = await inControl(HostedStore.snap(owner: .agent, holder: .nobody))
      defer { watching.finish() }
      passive.mouseDown(with: try MacEvents.mouse(.leftMouseDown, at: point))
      passive.keyUp(with: try MacEvents.key(.keyUp))
      passive.commitText("x", replacementRange: caretRng)
      chk(
        clickOK, wheelOK, moveKinds == [.move, .leave], dragEnd == (999, 0), noQuit, roCopy,
        drv.keys.contains { $0.key == "Enter" && $0.kind == .keyUp },
        drv.keys.contains { $0.key == "Shift" }, hadMark,
        drv.ime.map(\.op) == [.commit, .setComposition, .finish, .cancel],
        pos == win.convertToScreen(viewRect),
        unsafe view.firstRect(forCharacterRange: caretRng, actualRange: nil) == fallback,
        watching.drv.mice.isEmpty, watching.drv.keys.isEmpty, watching.drv.ime.isEmpty)
    }
  }
#elseif os(iOS)
  import OmnigentViewTesting
  import UIKit

  private struct TouchPage {
    let (hosted, view): (HostedStore, RemoteBrowserView)
    let (screen, touch): (InProcessWindow, RemoteTouchController)
    let (pinch, pan) = (ScriptedPinch(), ScriptedPan())
    let longPress = ScriptedLongPress()
    let editMenu: RecordingEditMenu
    var mice: [MouseInput] { hosted.drv.mice }
    init(_ snap: RemoteBrowserSnapshot = HostedStore.snap(), mode: RemoteViewportMode = .keep)
      async throws
    {
      hosted = HostedStore(mode: mode)
      view = RemoteBrowserView(store: hosted.store)
      screen = try InProcessWindow(view: view, width: 1000, height: 1000)
      touch = RemoteTouchController(view: view, pinch: pinch, pan: pan, longPress: longPress)
      editMenu = RecordingEditMenu(delegate: touch)
      (view.touchInput, touch.editMenu) = (touch, editMenu)
      _ = await (view.addInteraction(editMenu), hosted.hostSends(snap))
    }
    func finish() { _ = (touch.stopMomentum(), screen.close(), hosted.finish()) }
    static func scrolling(at off: Double = 100) -> RemoteBrowserSnapshot {
      var snap = HostedStore.snap()
      snap.scroll = scrollM(off, wid: 1000, hgt: 500, cHgt: 2000)
      return snap
    }
    func tap(_ across: CGFloat, _ down: CGFloat, double: Bool = false) {
      let rec = ScriptedTap(at: pnt(across, down))
      if double { touch.handleDoubleTap(rec) } else { touch.handleTap(rec) }
    }
    func drag(
      _ phase: UIGestureRecognizer.State, _ xVal: CGFloat, _ yVal: CGFloat, mvY: CGFloat = 0,
      spY: CGFloat = 0
    ) {
      (pan.phase, pan.point, pan.moved, pan.speed) = (
        phase, pnt(xVal, yVal), pnt(0, mvY), pnt(0, spY)
      )
      touch.handlePan(pan)
    }
    func wait(_ check: () -> Bool) async -> Bool {
      let end = ContinuousClock.now + .seconds(4)
      while ContinuousClock.now < end, !check() { await screen.settle(.milliseconds(20)) }
      return check()
    }
  }

  @Suite("Remote page touch and keyboard interaction", .serialized)
  struct RemoteTouchInteractionTests {
    @Test func tapsZoomLongPressHoverAndKeyboard() async throws {
      let page = try await TouchPage()
      defer { page.finish() }
      _ = (page.tap(100, 350), page.tap(100, 100))
      let tapOK =
        page.mice.map(\.kind) == [.move, .down, .up] && page.mice.map(\.y) == [100, 100, 100]
      page.touch.handleTwoFingerTap(ScriptedTap(at: pnt(600, 700)))
      let rightOK =
        page.mice.suffix(3).map(\.button) == [nil, .right, .right] && page.mice.last?.y == 450
      let before = try req(page.touch.css(pnt(400, 500)))
      page.tap(400, 500, double: true)
      let after = try req(page.touch.css(pnt(400, 500)))
      let zoomOK =
        page.view.zoom.scale == RemoteZoomState.doubleTapScale && abs(after.x - before.x) < 0.001
      page.tap(400, 500, double: true)
      let unzoomed = !page.view.zoom.isZoomed
      page.pinch.point = pnt(500, 500)
      for (phase, scale): (UIGestureRecognizer.State, CGFloat) in [
        (.began, 1), (.changed, 10), (.ended, 1),
      ] {
        (page.pinch.phase, page.pinch.scale) = (phase, scale)
        page.touch.handlePinch(page.pinch)
      }
      let maxPinch = page.view.zoom.scale == RemoteZoomState.maxScale
      page.tap(500, 500, double: true)
      let base = page.mice.count
      for (phase, pos): (UIGestureRecognizer.State, CGPoint) in [
        (.began, pnt(200, 300)), (.changed, pnt(260, 300)), (.ended, pnt(260, 320)),
      ] {
        (page.longPress.phase, page.longPress.point) = (phase, pos)
        page.touch.handleLongPress(page.longPress)
      }
      let showedMenu = await page.wait { !page.editMenu.presentedAt.isEmpty }
      let lpOK = page.mice.dropFirst(base).first?.kind == .move && page.mice.last?.kind == .up
      let hover = ScriptedHover()
      (hover.point, hover.phase) = (pnt(300, 400), .changed)
      page.touch.handleHover(hover)
      hover.phase = .ended
      page.touch.handleHover(hover)
      let (proxy, drv) = (page.view.keyboardProxy, page.hosted.drv)
      _ = (proxy.insertText("ab\ncd\t"), proxy.deleteBackward())
      _ = (proxy.setMarkedText("か", selectedRange: rng(1, 0)), proxy.unmarkText())
      let watching = try await TouchPage(HostedStore.snap(owner: .agent, holder: .nobody))
      defer { watching.finish() }
      watching.tap(100, 350)
      chk(
        tapOK, rightOK, zoomOK, unzoomed, maxPinch, lpOK, showedMenu,
        page.mice.suffix(2).map(\.kind) == [.move, .leave],
        drv.ime.map(\.op) == [.commit, .commit, .setComposition, .finish],
        drv.keys.contains { $0.key == "Enter" }, drv.keys.contains { $0.key == "Backspace" },
        watching.mice.isEmpty)
    }

    @Test func scrollingRubberBandZoomedPanAndScrollBars() async throws {
      let page = try await TouchPage(TouchPage.scrolling(at: 100))
      defer { page.finish() }
      _ = (page.drag(.began, 500, 410, mvY: 10), page.drag(.changed, 500, 380, mvY: -30))
      page.drag(.ended, 500, 380, spY: -120)
      let coasted = await page.wait { page.mice.count > 4 }
      page.touch.stopMomentum()
      let atTop = try await TouchPage(TouchPage.scrolling(at: 0))
      defer { atTop.finish() }
      _ = (atTop.drag(.began, 500, 400), atTop.drag(.changed, 500, 440, mvY: 40))
      let banded = atTop.mice.isEmpty && atTop.view.rubberBand.y > 0
      atTop.drag(.ended, 500, 440)
      let sprang = await atTop.wait { atTop.view.rubberBand == .zero }
      let zoomed = try await TouchPage(TouchPage.scrolling())
      defer { zoomed.finish() }
      zoomed.tap(500, 500, double: true)
      let start = zoomed.view.zoom.offset
      _ = (zoomed.drag(.began, 500, 500), zoomed.drag(.changed, 500, 460, mvY: -40))
      let pannedZoom = zoomed.view.zoom.offset.y == start.y - 40 && zoomed.mice.isEmpty
      zoomed.drag(.changed, 500, 460, mvY: -2000)
      let passedZoom = zoomed.mice.count == 1 && (zoomed.mice.first?.dy ?? 0) > 0
      _ = (zoomed.tap(500, 500, double: true), zoomed.drag(.began, 990, 400))
      let barBegan = await zoomed.wait {
        zoomed.mice.suffix(3).map(\.kind) == [.move, .down, .move]
      }
      zoomed.drag(.ended, 990, 500)
      let mobile = try await TouchPage(TouchPage.scrolling(at: 0), mode: .mobile(site: false))
      defer { mobile.finish() }
      let ind = try req(mobile.view.scrollIndicator)
      mobile.drag(.began, ind.thumb.midX, ind.thumb.midY)
      mobile.drag(.changed, ind.thumb.midX, ind.track.midY)
      chk(
        page.mice.prefix(2).map(\.dy) == [-10, 30], coasted, banded, sprang, pannedZoom, passedZoom,
        barBegan, zoomed.mice.last?.kind == .up, abs((mobile.mice.first?.dy ?? 0) - 750) < 0.001)
    }
  }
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
    for (off, vpH, chg, col) in [
      (10.0, 700.0, false, false), (60, 700, true, true), (20, 740, false, true),
      (0, 700, true, false),
    ] { chk(bars.scrolled(scrollM(off, hgt: vpH)) == chg, bars.isCollapsed == col) }
    short.scrolled(scrollM(0, cHgt: 700))
    let att = RemoteBrowserConnection.attached(mode: .control)
    for (owner, holder, reason, kind, canTake) in [
      (
        ControlOwner.agent, ControlHolder.nobody, "Sign in" as String?,
        RemoteControlStatus.Kind.agentBrowsing, true
      ), (.user, .this, nil, .inControl, false), (.user, .other, nil, .otherDevice, false),
    ] {
      let handoff = reason.map { RemoteBrowserHandoff(id: "h1", reason: $0) }
      let status = RemoteControlStatus(
        connection: att,
        control: RemoteBrowserControl(owner: owner, holder: holder, userId: nil, handoff: handoff))
      chk(status.kind == kind, status.canTakeOver == canTake)
      if reason != nil { chk(status.needsYou, status.message.contains("Sign in")) }
    }
    let viewing = RemoteControlStatus(
      connection: .attached(mode: .view),
      control: RemoteBrowserControl(owner: .agent, holder: .nobody, userId: nil, handoff: nil))
    let wide = try req(Geo(viewport: viewport, bounds: dim(2000, 800)))
    let tall = try req(Geo(viewport: viewport, bounds: dim(640, 1000)))
    chk(
      !short.scrolled(scrollM(100, cHgt: 700)), viewing.kind == .viewing, !viewing.canTakeOver,
      RemoteControlStatus(connection: .connecting, control: nil).kind == .unavailable,
      wide.scale == 1, wide.contentRect == CGRect(x: 360, y: 0, width: 1280, height: 800),
      wide.cssPoint(for: pnt(100, 10)) == nil,
      wide.cssPoint(for: pnt(100, 10), clamped: true) == pnt(0, 10), tall.scale == 0.5,
      tall.cssPoint(for: pnt(320, 500)) == pnt(640, 400),
      tall.viewPoint(for: pnt(640, 400)) == pnt(320, 500), tall.cssLength(10) == 20,
      Geo.viewport(videoSize: dim(2560, 1600), deviceScale: 2) == vpt(1280, 800, 2),
      Geo.viewport(videoSize: dim(10, 10), deviceScale: .nan).dpr == 1)
  }

  @Test func inputMapping() throws {
    let geom = try req(Geo(viewport: viewport, bounds: dim(640, 400)))
    func map(_ ptr: Ptr) -> MouseInput? { Map.mouse(ptr, geometry: geom) }
    let mapped = try req(
      map(
        Ptr(
          kind: .press, location: pnt(100, 50), button: .right, clickCount: 2,
          modifiers: [.shift, .command, .rightMouse])))
    let scrolled = try req(map(Ptr(kind: .wheel, location: pnt(10, 10), deltaY: -30)))
    let out = pnt(700, 10)
    let drag = map(Ptr(kind: .move, location: out, modifiers: [.leftMouse]))
    let rel = try req(map(Ptr(kind: .release, location: out, modifiers: [.leftMouse, .shift])))
    let surr = Map.keys(
      [
        NativeKeyInput(kind: .rawKeyDown, nativeKeyCode: 0, character: 0xD83D),
        NativeKeyInput(kind: .char, nativeKeyCode: 0, character: 0xD83D),
        NativeKeyInput(kind: .char, nativeKeyCode: 0, character: 0xDE00),
      ], characters: "\u{1F600}")
    chk(
      mapped.kind == .down, mapped.x == 200, mapped.y == 100, mapped.button == .right,
      mapped.clicks == 2, Mods(rawValue: mapped.modifiers) == [.shift, .meta, .rightButton],
      scrolled.dy == 60, map(Ptr(kind: .move, location: out)) == nil, drag?.x == 1279,
      rel.x == 1279, rel.modifiers == Mods.shift.rawValue, Map.namedKey(hidUsage: 0x28) == "Enter",
      Map.namedKey(hidUsage: 0x04) == nil, surr.map(\.kind) == [.rawKeyDown, .char],
      surr[1].text == "\u{1F600}")
    for (code, chars, exp) in [
      (UInt16(36), "\r", "Enter"), (123, "\u{F702}", "ArrowLeft"), (0, "", "Dead"),
    ] { #expect(Map.key(macKeyCode: code, characters: chars) == exp) }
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
      chk(
        letter.map(\.kind) == [.rawKeyDown, .char], arrow[0].key == "ArrowLeft", arrow[0].repeat,
        Mods(rawValue: copy[0].modifiers) == [.meta], keyUp.map(\.kind) == [.keyUp])
    #endif
  }

  @Test func h264SampleBuffersHardwareDecodeAndRendererRecovery() throws {
    let large = try SharedFixtures.stream(FixtureVideoStream.large)
    let small = try SharedFixtures.stream(FixtureVideoStream.small, formatChanged: true)
    let first = try req(large.frames.first)
    let fmt = try H264.formatDescription(try req(first.params))
    chk(
      large.frames.count == 30, large.width == 1280, large.height == 800, first.keyframe,
      fmt.dimensions.width == 1280, fmt.dimensions.height == 800, fmt.mediaSubType == .h264)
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
      chk(
        off == bytes.count, sample.numSamples == 1,
        try sample.dataBuffer?.dataBytes() == frame.avcc,
        sample.sampleAttachments[0][.displayImmediately] as? Bool == true)
    }
    #expect(throws: RemoteVideoError.self) {
      try H264.formatDescription(H264ParameterSets(sps: Data([0x67]), pps: Data()))
    }
    #if !targetEnvironment(simulator)
      let report = HardwareDecodeReport.probe(fmt)
      chk(report.codecSupported, report.sessionCreated, report.usingHardware)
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
        chk(err == noErr, frameErr == noErr, width == 1280)
        if width > 0 { decoded += 1 }
      }
      #expect(decoded == large.frames.count)
    #endif
    let ren = RemoteVideoRenderer()
    var (reqs, sizes) = ([] as [KeyframeReason], [] as [CGSize])
    (ren.requestKeyframe, ren.videoSizeChanged) = ({ reqs.append($0) }, { sizes.append($0) })
    _ = (ren.reset(), ren.enqueue(large.frames[1]))
    chk(ren.framesEnqueued == 0, reqs == [.flush])
    for frame in [large.frames[0], small.frames[0], small.frames[1]] { ren.enqueue(frame) }
    ren.recover(failed: false, error: nil, needsFlush: true)
    let rec1 =
      sizes == [dim(1280, 800), dim(640, 400)] && reqs == [.flush, .flush] && ren.lastError == nil
    ren.recover(failed: true, error: E2EError("the decoder died"), needsFlush: true)
    let rec2 = ren.lastError == "the decoder died" && reqs == [.flush, .flush, .decoderError]
    ren.recover(failed: true, error: nil, needsFlush: false)
    let rec3 = ren.lastError == "unknown decoder error"
    ren.enqueue(large.frames[0])
    var badFmt: CMVideoFormatDescription?
    let made = unsafe CMVideoFormatDescriptionCreate(
      allocator: nil, codecType: 0x7878_7878, width: 16, height: 16, extensions: nil,
      formatDescriptionOut: &badFmt)
    let probe = HardwareDecodeReport.probe(try req(badFmt))
    let junk = RemoteVideoRenderer()
    junk.enqueue(vFrame(true, avcc: large.frames[0].avcc))
    let noFmtErr = junk.lastError == RemoteVideoError.noFormat.description
    junk.enqueue(vFrame())
    junk.enqueue(vFrame(true, params: H264ParameterSets(sps: Data([0xFF]), pps: Data())))
    let junkZero = junk.framesEnqueued == 0 && junk.lastError != nil
    let goodSets = try req(small.frames.first?.params)
    junk.enqueue(vFrame(true, params: goodSets, avcc: Data(repeating: 0xFF, count: 16), pts: .max))
    chk(
      rec1, rec2, rec3, ren.framesEnqueued == 4, ren.lastError == nil, made == noErr,
      !probe.sessionCreated, !probe.usingHardware, noFmtErr, junkZero,
      junk.videoSize == dim(640, 400))
  }

  @Test func viewportModesHostileClampingZoomAndScrollPhysics() async throws {
    let phone = dim(393, 659.5)
    let reqMode = { (mode: Mode) in mode.request(viewSize: phone, screenScale: 3) }
    let fixed = Mode.fixed(RemoteViewportSize(width: 9000, height: 100, dpr: 2))
    for size in [dim(.nan, .nan), dim(.infinity, -1), .zero] {
      if let clamped = Mode.fitWindow.request(viewSize: size, screenScale: .nan) {
        chk(clamped.viewport.width <= 3840, clamped.viewport.height <= 3840)
      }
    }
    let defs = try req(UserDefaults(suiteName: "remote-viewport-mode-tests"))
    defs.removePersistentDomain(forName: "remote-viewport-mode-tests")
    try RemoteViewportModeDefaults.save(.mobile(site: true), defs)
    let savedMode = RemoteViewportModeDefaults.load(defs)
    defs.set("not json", forKey: RemoteViewportModeDefaults.key)
    let host = FixtureRemoteBrowser(latency: .milliseconds(5))
    host.addTab(id: "btab_1", url: "https://example.com/")
    let store = RemoteBrowserStore(sessionID: "conv_a", tabID: "btab_1")
    defer { store.viewportMode = .keep }
    store.attach(using: host, mode: .control, hostID: nil)
    #expect(try await wait { store.snapshot.connection == .attached(mode: .control) })
    store.viewportMode = .mobile(site: false)
    store.viewChanged(size: phone, scale: 3)
    let mobOK = try await wait { store.snapshot.viewport?.width == 393 }
    let mobDpr = store.snapshot.viewport?.dpr == 3 && store.showsOwnViewport
    store.requestMobileWebsite(true)
    let siteMode = store.viewportMode == .mobile(site: true)
    store.viewportMode = .keep
    let keepOK = try await wait { store.snapshot.viewport?.width == 1280 }
    store.detach()
    let (bounds, anchor) = (dim(1000, 800), pnt(700, 400))
    let base = try req(Geo(viewport: viewport, bounds: bounds))
    var zoom = RemoteZoomState()
    let before = try req(base.cssPoint(for: anchor))
    zoom.zoom(by: 2, anchor: anchor, fit: base.contentRect, bounds: bounds)
    let after = try req(zoom.apply(to: base).cssPoint(for: anchor))
    let z2OK = zoom.scale == 2 && abs(after.x - before.x) < 0.001 && abs(after.y - before.y) < 0.001
    let over = pnt(0, -zoom.contentRect(fit: base.contentRect).minY + 30)
    let panOK = abs(zoom.pan(by: over, fit: base.contentRect, bounds: bounds).y - 30) < 1e-9
    zoom.zoom(by: 50, anchor: .zero, fit: base.contentRect, bounds: bounds, elastic: true)
    let elasticOK = zoom.scale > RemoteZoomState.maxScale
    zoom.settle(anchor: .zero, fit: base.contentRect, bounds: bounds)
    let settledOK = zoom.scale == RemoteZoomState.maxScale
    zoom.toggle(at: anchor, fit: base.contentRect, bounds: bounds)
    var (mom, dist) = (RemoteMomentum(velocity: pnt(0, 3000)), 0.0)
    while !mom.isFinished { dist += mom.step(1.0 / 60).y }
    let total = 3000 / (1000 * -log(Phys.decelerationRate))
    let band = Phys.rubberBand(20, dimension: 800)
    let scroll = scrollM(0, wid: 390, hgt: 664, cHgt: 3000)
    let ind = try req(
      RemoteScrollIndicator(metrics: scroll, content: CGRect(x: 0, y: 0, width: 390, height: 664)))
    chk(
      reqMode(.keep) == nil, reqMode(.fitWindow) == VReq(viewport: vpt(393, 660), mobile: .off),
      reqMode(.mobile(site: false)) == VReq(viewport: vpt(393, 660, 3), mobile: .layout),
      reqMode(.mobile(site: true))?.mobile == .site, reqMode(fixed)?.viewport == vpt(3840, 200, 2),
      RemoteViewportSize(width: .max, height: .min, dpr: .infinity).viewport == vpt(3840, 200, 3),
      ImeRange(rng(Int(UInt32.max) + 5, 5))?.end == .max, ImeRange(rng(NSNotFound, 0)) == nil,
      savedMode == .mobile(site: true), RemoteViewportModeDefaults.load(defs) == .keep, mobOK,
      mobDpr, siteMode, keepOK, z2OK, panOK, elasticOK, settledOK, zoom == RemoteZoomState(),
      abs(dist - total) < 15, band > 0, band < 20, Phys.springBack(60, elapsed: 1) == 0,
      !Phys.canScroll(by: pnt(0, 10), metrics: scroll).y,
      Phys.canScroll(by: pnt(0, -10), metrics: scroll).y,
      abs(ind.scrollOffset(thumbCenterY: ind.track.midY, metrics: scroll) - (3000 - 664) / 2) < 1)
  }
}
