#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentCoreFFI
  import OmnigentInput
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentRemoteBrowser

  @Suite("Remote browser Mac view", .serialized)
  struct RemoteBrowserMacViewTests {
    private func loc(_ across: CGFloat, _ down: CGFloat) -> CGPoint { pnt(across, 1000 - down) }

    @Test func codecSwitchRendererHandoffFittingAndZoom() async throws {
      let (hosted, surface) = await inControl()
      defer { hosted.finish() }
      var snap = HostedStore.snap()
      snap.settings = RemoteBrowserSettings(maxFps: 30, quality: .high, scale: 1, codec: .h264)
      await hosted.hostSends(snap)
      let frame = try #require(try SharedFixtures.stream(FixtureVideoStream.small).frames.first)
      hosted.lst?.onVideo(frame: frame)
      await letTasksRun()
      let fit = try #require(surface.geometry)
      #expect(!surface.renderer.layer.isHidden && fit.scale == 1)
      surface.zoom.toggle(at: .zero, fit: fit.contentRect, bounds: surface.bounds.size)
      surface.relayout()
      #expect(surface.zoom.isZoomed && hosted.store.zoomPercent == 250)
      snap.settings?.codec = .jpeg
      snap.viewport = vpt(640, 480)
      await hosted.hostSends(snap)
      hosted.lst?.onStill(still: StillImage(kind: .still, ptsUs: 10, jpeg: try thumbJPEG()))
      await letTasksRun()
      #expect(!surface.zoom.isZoomed && surface.renderer.layer.isHidden)
      #expect(surface.layer?.sublayers?.first?.contents != nil)
      snap.settings?.codec = .h264
      await hosted.hostSends(snap)
      hosted.lst?.onVideo(frame: frame)
      await letTasksRun()
      let second = RemoteBrowserView(store: hosted.store)
      #expect(!surface.renderer.layer.isHidden && hosted.store.renderer === second.renderer)
      #expect(hosted.driverCalls.count { $0 == "keyframe flush" } >= 2)
    }

    @Test func mouseWheelKeyboardChordsAndIME() async throws {
      let (hosted, view) = await inControl()
      defer { hosted.finish() }
      let (point, drv) = (loc(100, 350), hosted.drv)
      view.mouseDown(with: try MacEvents.mouse(.leftMouseDown, at: point))
      view.mouseUp(with: try MacEvents.mouse(.leftMouseUp, at: point))
      let clickOK = drv.mice.count == 2 && drv.mice[0].x == 100 && drv.mice[0].y == 100
      #expect(clickOK && drv.mice[1].kind == .up)
      view.scrollWheel(with: try MacEvents.scroll(-30, 12, at: point))
      view.scrollWheel(with: try MacEvents.scroll(-30, 12, at: loc(100, 100)))
      let wheel = try #require(drv.mice.last)
      #expect(drv.mice.count == 3 && wheel.dy == 30 && wheel.dx == -12)
      for pos in [loc(10, 300), loc(10, 10)] {
        view.mouseMoved(with: try MacEvents.mouse(.mouseMoved, at: pos))
      }
      #expect(drv.mice.suffix(2).map(\.kind) == [.move, .leave])
      let far = loc(5000, -5000)
      view.mouseDragged(with: try MacEvents.mouse(.leftMouseDragged, at: far))
      view.mouseUp(with: try MacEvents.mouse(.leftMouseUp, at: far))
      #expect(drv.mice.last?.x == 999 && drv.mice.last?.y == 0)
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
        let ok = view.performKeyEquivalent(with: try MacEvents.key(.keyDown, key, flags: flags))
        #expect(ok && hosted.driverCalls.last == exp)
      }
      #expect(!view.performKeyEquivalent(with: try MacEvents.key(.keyDown, "q", flags: .command)))
      await hosted.hostSends(HostedStore.snap(edit: false))
      #expect(view.performKeyEquivalent(with: try MacEvents.key(.keyDown, "c", flags: .command)))
      view.keyUp(with: try MacEvents.key(.keyUp, "\r", code: 36))
      view.flagsChanged(with: try MacEvents.flags(code: 56, flags: .maskShift))
      let enterUp = drv.keys.contains { $0.key == "Enter" && $0.kind == .keyUp }
      #expect(enterUp && drv.keys.contains { $0.key == "Shift" })
      let none = rng(NSNotFound, 0)
      view.insertText("a", replacementRange: none)
      view.setMarkedText("か", selectedRange: rng(1, 0), replacementRange: none)
      #expect(view.hasMarkedText() && view.markedRange() == rng(0, 1))
      view.unmarkText()
      view.cancelComposition()
      #expect(drv.ime.map(\.op) == [.commit, .setComposition, .finish, .cancel])
      let fallback = unsafe view.firstRect(forCharacterRange: none, actualRange: nil)
      var snap = HostedStore.snap(viewport: vpt(2000, 1000, 2))
      let caret = RemoteRect(x: 700, y: 80, width: 0, height: 32)
      snap.textInput = RemoteBrowserTextInput(mode: .text, caret: caret)
      await hosted.hostSends(snap)
      let caretRng = rng(0, 0)
      let pos = unsafe view.firstRect(forCharacterRange: caretRng, actualRange: nil)
      let viewRect = view.convert(CGRect(x: 350, y: 290, width: 0, height: 16), to: nil)
      #expect(pos == win.convertToScreen(viewRect))
      snap.textInput.caret?.x = -100
      await hosted.hostSends(snap)
      #expect(unsafe view.firstRect(forCharacterRange: caretRng, actualRange: nil) == fallback)
      let (watching, passive) = await inControl(HostedStore.snap(owner: .agent, holder: .nobody))
      defer { watching.finish() }
      passive.mouseDown(with: try MacEvents.mouse(.leftMouseDown, at: point))
      passive.keyUp(with: try MacEvents.key(.keyUp))
      passive.commitText("x", replacementRange: caretRng)
      #expect(watching.drv.mice.isEmpty && watching.drv.keys.isEmpty && watching.drv.ime.isEmpty)
    }
  }
#endif

#if os(iOS)
  import Foundation
  import OmnigentCoreFFI
  import OmnigentViewTesting
  import Testing
  import UIKit

  @testable import OmnigentRemoteBrowser

  private struct TouchPage {
    let hosted: HostedStore
    let view: RemoteBrowserView
    let screen: InProcessWindow
    let touch: RemoteTouchController
    let pinch = ScriptedPinch()
    let pan = ScriptedPan()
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
      view.addInteraction(editMenu)
      await hosted.hostSends(snap)
    }
    func finish() {
      touch.stopMomentum()
      screen.close()
      hosted.finish()
    }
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
      _ phase: UIGestureRecognizer.State, _ xVal: CGFloat, _ yVal: CGFloat,
      mvY: CGFloat = 0, spY: CGFloat = 0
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
      page.tap(100, 350)
      page.tap(100, 100)
      let tapOK = page.mice.map(\.kind) == [.move, .down, .up]
      #expect(tapOK && page.mice.map(\.y) == [100, 100, 100])
      page.touch.handleTwoFingerTap(ScriptedTap(at: pnt(600, 700)))
      let rightOK = page.mice.suffix(3).map(\.button) == [nil, .right, .right]
      #expect(rightOK && page.mice.last?.y == 450)
      let before = try #require(page.touch.css(pnt(400, 500)))
      page.tap(400, 500, double: true)
      let after = try #require(page.touch.css(pnt(400, 500)))
      let zoomOK = page.view.zoom.scale == RemoteZoomState.doubleTapScale
      #expect(zoomOK && abs(after.x - before.x) < 0.001)
      page.tap(400, 500, double: true)
      #expect(!page.view.zoom.isZoomed)
      page.pinch.point = pnt(500, 500)
      for (phase, scale): (UIGestureRecognizer.State, CGFloat) in [
        (.began, 1), (.changed, 10), (.ended, 1),
      ] {
        (page.pinch.phase, page.pinch.scale) = (phase, scale)
        page.touch.handlePinch(page.pinch)
      }
      #expect(page.view.zoom.scale == RemoteZoomState.maxScale)
      page.tap(500, 500, double: true)
      let base = page.mice.count
      for (phase, pos): (UIGestureRecognizer.State, CGPoint) in [
        (.began, pnt(200, 300)), (.changed, pnt(260, 300)), (.ended, pnt(260, 320)),
      ] {
        (page.longPress.phase, page.longPress.point) = (phase, pos)
        page.touch.handleLongPress(page.longPress)
      }
      let showedMenu = await page.wait { !page.editMenu.presentedAt.isEmpty }
      let lpMove = page.mice.dropFirst(base).first?.kind == .move
      #expect(lpMove && page.mice.last?.kind == .up && showedMenu)
      let hover = ScriptedHover()
      (hover.point, hover.phase) = (pnt(300, 400), .changed)
      page.touch.handleHover(hover)
      hover.phase = .ended
      page.touch.handleHover(hover)
      #expect(page.mice.suffix(2).map(\.kind) == [.move, .leave])
      let (proxy, drv) = (page.view.keyboardProxy, page.hosted.drv)
      proxy.insertText("ab\ncd\t")
      proxy.deleteBackward()
      proxy.setMarkedText("か", selectedRange: rng(1, 0))
      proxy.unmarkText()
      #expect(drv.ime.map(\.op) == [.commit, .commit, .setComposition, .finish])
      let enterKey = drv.keys.contains { $0.key == "Enter" }
      #expect(enterKey && drv.keys.contains { $0.key == "Backspace" })
      let watching = try await TouchPage(HostedStore.snap(owner: .agent, holder: .nobody))
      defer { watching.finish() }
      watching.tap(100, 350)
      #expect(watching.mice.isEmpty)
    }

    @Test func scrollingRubberBandZoomedPanAndScrollBars() async throws {
      let page = try await TouchPage(TouchPage.scrolling(at: 100))
      defer { page.finish() }
      page.drag(.began, 500, 410, mvY: 10)
      page.drag(.changed, 500, 380, mvY: -30)
      page.drag(.ended, 500, 380, spY: -120)
      let coasted = await page.wait { page.mice.count > 4 }
      #expect(page.mice.prefix(2).map(\.dy) == [-10, 30] && coasted)
      page.touch.stopMomentum()
      let atTop = try await TouchPage(TouchPage.scrolling(at: 0))
      defer { atTop.finish() }
      atTop.drag(.began, 500, 400)
      atTop.drag(.changed, 500, 440, mvY: 40)
      #expect(atTop.mice.isEmpty && atTop.view.rubberBand.y > 0)
      atTop.drag(.ended, 500, 440)
      #expect(await atTop.wait { atTop.view.rubberBand == .zero })
      let zoomed = try await TouchPage(TouchPage.scrolling())
      defer { zoomed.finish() }
      zoomed.tap(500, 500, double: true)
      let start = zoomed.view.zoom.offset
      zoomed.drag(.began, 500, 500)
      zoomed.drag(.changed, 500, 460, mvY: -40)
      #expect(zoomed.view.zoom.offset.y == start.y - 40 && zoomed.mice.isEmpty)
      zoomed.drag(.changed, 500, 460, mvY: -2000)
      #expect(zoomed.mice.count == 1 && (zoomed.mice.first?.dy ?? 0) > 0)
      zoomed.tap(500, 500, double: true)
      zoomed.drag(.began, 990, 400)
      #expect(await zoomed.wait { zoomed.mice.suffix(3).map(\.kind) == [.move, .down, .move] })
      zoomed.drag(.ended, 990, 500)
      #expect(zoomed.mice.last?.kind == .up)
      let mobile = try await TouchPage(TouchPage.scrolling(at: 0), mode: .mobile(site: false))
      defer { mobile.finish() }
      let ind = try #require(mobile.view.scrollIndicator)
      mobile.drag(.began, ind.thumb.midX, ind.thumb.midY)
      mobile.drag(.changed, ind.thumb.midX, ind.track.midY)
      #expect(abs((mobile.mice.first?.dy ?? 0) - 750) < 0.001)
    }
  }
#endif
