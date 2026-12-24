#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentCoreFFI
  import OmnigentInput
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentRemoteBrowser

  private enum MacEvents {
    static func mouse(_ type: NSEvent.EventType, at loc: CGPoint) throws -> NSEvent {
      try #require(
        NSEvent.mouseEvent(
          with: type, location: loc, modifierFlags: [], timestamp: 0, windowNumber: 0,
          context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    static func key(
      _ type: NSEvent.EventType = .keyDown, _ chars: String = "a", code: UInt16 = 0,
      flags: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
      try #require(
        NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
          context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false,
          keyCode: code))
    }
    static func flags(code: UInt16, flags: CGEventFlags) throws -> NSEvent {
      let evt = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
      evt.type = .flagsChanged
      evt.flags = flags
      return try #require(NSEvent(cgEvent: evt))
    }
    static func scroll(_ deltaY: Int32, _ deltaX: Int32 = 0, at loc: CGPoint) throws -> NSEvent {
      let evt = try #require(
        CGEvent(
          scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: deltaY,
          wheel2: deltaX, wheel3: 0))
      evt.location = CGPoint(x: loc.x, y: try #require(NSScreen.screens.first).frame.height - loc.y)
      return try #require(NSEvent(cgEvent: evt))
    }
  }

  @MainActor
  @Suite("Remote browser Mac view", .serialized)
  struct RemoteBrowserMacViewTests {
    private func loc(_ across: CGFloat, _ down: CGFloat) -> CGPoint {
      CGPoint(x: across, y: 1000 - down)
    }

    @Test func codecSwitchRendererHandoffFittingAndZoom() async throws {
      let hosted = HostedStore()
      defer { hosted.finish() }
      let surface = RemoteBrowserView(store: hosted.store)
      surface.frame = CGRect(x: 0, y: 0, width: 1000, height: 1000)
      var snap = HostedStore.snapshot()
      snap.settings = RemoteBrowserSettings(maxFps: 30, quality: .high, scale: 1, codec: .h264)
      await hosted.hostSends(snap)
      let frame = try #require(try SharedFixtures.stream(FixtureVideoStream.small).frames.first)
      hosted.connector.listener?.onVideo(frame: frame)
      await letTasksRun()
      let fit = try #require(surface.geometry)
      #expect(!surface.renderer.layer.isHidden && fit.scale == 1)
      surface.zoom.toggle(at: .zero, fit: fit.contentRect, bounds: surface.bounds.size)
      surface.relayout()
      #expect(surface.zoom.isZoomed && hosted.store.zoomPercent == 250)
      snap.settings?.codec = .jpeg
      snap.viewport = RemoteViewport(width: 640, height: 480, dpr: 1)
      await hosted.hostSends(snap)
      let bmp = unsafe NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
      )
      let jpeg = try #require(bmp?.representation(using: .jpeg, properties: [:]))
      hosted.connector.listener?.onStill(still: StillImage(kind: .still, ptsUs: 10, jpeg: jpeg))
      await letTasksRun()
      #expect(!surface.zoom.isZoomed && surface.renderer.layer.isHidden)
      #expect(surface.layer?.sublayers?.first?.contents != nil)
      snap.settings?.codec = .h264
      await hosted.hostSends(snap)
      hosted.connector.listener?.onVideo(frame: frame)
      await letTasksRun()
      let second = RemoteBrowserView(store: hosted.store)
      #expect(!surface.renderer.layer.isHidden && hosted.store.renderer === second.renderer)
      #expect(hosted.driverCalls.count { $0 == "keyframe flush" } >= 2)
    }

    @Test func mouseWheelKeyboardChordsAndIME() async throws {
      let (hosted, view) = await inControl()
      defer { hosted.finish() }
      let point = loc(100, 350)
      view.mouseDown(with: try MacEvents.mouse(.leftMouseDown, at: point))
      view.mouseUp(with: try MacEvents.mouse(.leftMouseUp, at: point))
      let clicks = hosted.connector.driver.mice
      #expect(
        clicks.count == 2 && clicks[0].x == 100 && clicks[0].y == 100 && clicks[1].kind == .up)
      view.scrollWheel(with: try MacEvents.scroll(-30, 12, at: point))
      view.scrollWheel(with: try MacEvents.scroll(-30, 12, at: loc(100, 100)))
      let wheel = try #require(hosted.connector.driver.mice.last)
      #expect(hosted.connector.driver.mice.count == 3 && wheel.dy == 30 && wheel.dx == -12)
      for pos in [loc(10, 300), loc(10, 10)] {
        view.mouseMoved(with: try MacEvents.mouse(.mouseMoved, at: pos))
      }
      #expect(hosted.connector.driver.mice.suffix(2).map(\.kind) == [.move, .leave])
      let far = loc(5000, -5000)
      view.mouseDragged(with: try MacEvents.mouse(.leftMouseDragged, at: far))
      view.mouseUp(with: try MacEvents.mouse(.leftMouseUp, at: far))
      #expect(
        hosted.connector.driver.mice.last?.x == 999 && hosted.connector.driver.mice.last?.y == 0)
      SystemSideEffects.install()
      _ = NSApplication.shared
      let rect = CGRect(x: -60_000, y: -60_000, width: 1000, height: 1000)
      let win = NSWindow(
        contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
      win.isReleasedWhenClosed = false
      win.contentView = view
      win.makeFirstResponder(view)
      defer { win.contentView = nil }
      hosted.store.pasteboard.write("pasted")
      for (key, flags, exp) in [
        ("c", NSEvent.ModifierFlags.command, "edit copy "), ("v", .command, "edit paste pasted"),
        ("z", [.command, .shift], "edit redo "),
      ] {
        let handled = view.performKeyEquivalent(
          with: try MacEvents.key(.keyDown, key, flags: flags))
        #expect(handled && hosted.driverCalls.last == exp)
      }
      #expect(!view.performKeyEquivalent(with: try MacEvents.key(.keyDown, "q", flags: .command)))
      await hosted.hostSends(HostedStore.snapshot(edit: false))
      #expect(view.performKeyEquivalent(with: try MacEvents.key(.keyDown, "c", flags: .command)))
      view.keyUp(with: try MacEvents.key(.keyUp, "\r", code: 36))
      view.flagsChanged(with: try MacEvents.flags(code: 56, flags: .maskShift))
      #expect(hosted.connector.driver.keys.contains { $0.key == "Enter" && $0.kind == .keyUp })
      #expect(hosted.connector.driver.keys.contains { $0.key == "Shift" })
      let none = NSRange(location: NSNotFound, length: 0)
      view.insertText("a", replacementRange: none)
      view.setMarkedText(
        "か", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
      #expect(view.hasMarkedText() && view.markedRange() == NSRange(location: 0, length: 1))
      view.unmarkText()
      view.cancelComposition()
      #expect(
        hosted.connector.driver.ime.map(\.op) == [.commit, .setComposition, .finish, .cancel])
      let fallback = unsafe view.firstRect(forCharacterRange: none, actualRange: nil)
      var snap = HostedStore.snapshot(viewport: RemoteViewport(width: 2000, height: 1000, dpr: 2))
      snap.textInput = RemoteBrowserTextInput(
        mode: .text, caret: RemoteRect(x: 700, y: 80, width: 0, height: 32))
      await hosted.hostSends(snap)
      let caretRng = NSRange(location: 0, length: 0)
      let pos = unsafe view.firstRect(forCharacterRange: caretRng, actualRange: nil)
      let expected = win.convertToScreen(
        view.convert(CGRect(x: 350, y: 290, width: 0, height: 16), to: nil))
      #expect(pos == expected)
      snap.textInput.caret?.x = -100
      await hosted.hostSends(snap)
      let offCaret = unsafe view.firstRect(forCharacterRange: caretRng, actualRange: nil)
      #expect(offCaret == fallback)
      let (watching, passive) = await inControl(
        HostedStore.snapshot(owner: .agent, holder: .nobody))
      defer { watching.finish() }
      passive.mouseDown(with: try MacEvents.mouse(.leftMouseDown, at: point))
      passive.keyUp(with: try MacEvents.key(.keyUp))
      passive.commitText("x", replacementRange: caretRng)
      #expect(watching.connector.driver.mice.isEmpty && watching.connector.driver.keys.isEmpty)
      #expect(watching.connector.driver.ime.isEmpty)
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

  @MainActor
  private struct TouchPage {
    let hosted: HostedStore
    let view: RemoteBrowserView
    let screen: InProcessWindow
    let touch: RemoteTouchController
    let pinch = ScriptedPinch()
    let pan = ScriptedPan()
    let longPress = ScriptedLongPress()
    let editMenu: RecordingEditMenu
    var mice: [MouseInput] { hosted.connector.driver.mice }
    init(_ snap: RemoteBrowserSnapshot = HostedStore.snapshot(), mode: RemoteViewportMode = .keep)
      async throws
    {
      hosted = HostedStore(mode: mode)
      view = RemoteBrowserView(store: hosted.store)
      screen = try InProcessWindow(view: view, width: 1000, height: 1000)
      touch = RemoteTouchController(view: view, pinch: pinch, pan: pan, longPress: longPress)
      view.touchInput = touch
      editMenu = RecordingEditMenu(delegate: touch)
      view.addInteraction(editMenu)
      touch.editMenu = editMenu
      await hosted.hostSends(snap)
    }
    func finish() {
      touch.stopMomentum()
      screen.close()
      hosted.finish()
    }
    static func scrolling(at off: Double = 100) -> RemoteBrowserSnapshot {
      var snap = HostedStore.snapshot()
      snap.scroll = RemoteScrollMetrics(
        x: 0, y: off, contentWidth: 1000, contentHeight: 2000, viewportWidth: 1000,
        viewportHeight: 500)
      return snap
    }
    func tap(_ across: CGFloat, _ down: CGFloat, double: Bool = false) {
      let rec = ScriptedTap(at: CGPoint(x: across, y: down))
      if double { touch.handleDoubleTap(rec) } else { touch.handleTap(rec) }
    }
    func drag(
      _ phase: UIGestureRecognizer.State, _ pos: CGPoint, moved: CGPoint = .zero,
      speed: CGPoint = .zero
    ) {
      (pan.phase, pan.point, pan.moved, pan.speed) = (phase, pos, moved, speed)
      touch.handlePan(pan)
    }
    func wait(_ check: () -> Bool) async -> Bool {
      let end = ContinuousClock.now + .seconds(4)
      while ContinuousClock.now < end, !check() { await screen.settle(.milliseconds(20)) }
      return check()
    }
  }

  @MainActor
  @Suite("Remote page touch and keyboard interaction", .serialized)
  struct RemoteTouchInteractionTests {
    @Test func tapsZoomLongPressHoverAndKeyboard() async throws {
      let page = try await TouchPage()
      defer { page.finish() }
      page.tap(100, 350)
      page.tap(100, 100)
      #expect(
        page.mice.map(\.kind) == [.move, .down, .up] && page.mice.map(\.y) == [100, 100, 100])
      page.touch.handleTwoFingerTap(ScriptedTap(at: CGPoint(x: 600, y: 700)))
      #expect(
        page.mice.suffix(3).map(\.button) == [nil, .right, .right] && page.mice.last?.y == 450)
      let before = try #require(page.touch.css(CGPoint(x: 400, y: 500)))
      page.tap(400, 500, double: true)
      let after = try #require(page.touch.css(CGPoint(x: 400, y: 500)))
      #expect(
        page.view.zoom.scale == RemoteZoomState.doubleTapScale && abs(after.x - before.x) < 0.001)
      page.tap(400, 500, double: true)
      #expect(!page.view.zoom.isZoomed)
      page.pinch.point = CGPoint(x: 500, y: 500)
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
        (.began, CGPoint(x: 200, y: 300)), (.changed, CGPoint(x: 260, y: 300)),
        (.ended, CGPoint(x: 260, y: 320)),
      ] {
        (page.longPress.phase, page.longPress.point) = (phase, pos)
        page.touch.handleLongPress(page.longPress)
      }
      let showedMenu = await page.wait { !page.editMenu.presentedAt.isEmpty }
      #expect(
        page.mice.dropFirst(base).first?.kind == .move && page.mice.last?.kind == .up && showedMenu)
      let hover = ScriptedHover()
      (hover.point, hover.phase) = (CGPoint(x: 300, y: 400), .changed)
      page.touch.handleHover(hover)
      hover.phase = .ended
      page.touch.handleHover(hover)
      #expect(page.mice.suffix(2).map(\.kind) == [.move, .leave])
      let proxy = page.view.keyboardProxy
      let drv = page.hosted.connector.driver
      proxy.insertText("ab\ncd\t")
      proxy.deleteBackward()
      proxy.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0))
      proxy.unmarkText()
      #expect(drv.ime.map(\.op) == [.commit, .commit, .setComposition, .finish])
      #expect(
        drv.keys.contains { $0.key == "Enter" } && drv.keys.contains { $0.key == "Backspace" })
      let watching = try await TouchPage(HostedStore.snapshot(owner: .agent, holder: .nobody))
      defer { watching.finish() }
      watching.tap(100, 350)
      #expect(watching.mice.isEmpty)
    }

    @Test func scrollingRubberBandZoomedPanAndScrollBars() async throws {
      let page = try await TouchPage(TouchPage.scrolling(at: 100))
      defer { page.finish() }
      page.drag(.began, CGPoint(x: 500, y: 410), moved: CGPoint(x: 0, y: 10))
      page.drag(.changed, CGPoint(x: 500, y: 380), moved: CGPoint(x: 0, y: -30))
      page.drag(.ended, CGPoint(x: 500, y: 380), speed: CGPoint(x: 0, y: -120))
      let coasted = await page.wait { page.mice.count > 4 }
      #expect(page.mice.prefix(2).map(\.dy) == [-10, 30] && coasted)
      page.touch.stopMomentum()
      let atTop = try await TouchPage(TouchPage.scrolling(at: 0))
      defer { atTop.finish() }
      atTop.drag(.began, CGPoint(x: 500, y: 400))
      atTop.drag(.changed, CGPoint(x: 500, y: 440), moved: CGPoint(x: 0, y: 40))
      #expect(atTop.mice.isEmpty && atTop.view.rubberBand.y > 0)
      atTop.drag(.ended, CGPoint(x: 500, y: 440))
      #expect(await atTop.wait { atTop.view.rubberBand == .zero })
      let zoomed = try await TouchPage(TouchPage.scrolling())
      defer { zoomed.finish() }
      zoomed.tap(500, 500, double: true)
      let start = zoomed.view.zoom.offset
      zoomed.drag(.began, CGPoint(x: 500, y: 500))
      zoomed.drag(.changed, CGPoint(x: 500, y: 460), moved: CGPoint(x: 0, y: -40))
      #expect(zoomed.view.zoom.offset.y == start.y - 40 && zoomed.mice.isEmpty)
      zoomed.drag(.changed, CGPoint(x: 500, y: 460), moved: CGPoint(x: 0, y: -2000))
      #expect(zoomed.mice.count == 1 && (zoomed.mice.first?.dy ?? 0) > 0)
      zoomed.tap(500, 500, double: true)
      zoomed.drag(.began, CGPoint(x: 990, y: 400))
      #expect(await zoomed.wait { zoomed.mice.suffix(3).map(\.kind) == [.move, .down, .move] })
      zoomed.drag(.ended, CGPoint(x: 990, y: 500))
      #expect(zoomed.mice.last?.kind == .up)
      let mobile = try await TouchPage(TouchPage.scrolling(at: 0), mode: .mobile(site: false))
      defer { mobile.finish() }
      let ind = try #require(mobile.view.scrollIndicator)
      let grab = CGPoint(x: ind.thumb.midX, y: ind.thumb.midY)
      mobile.drag(.began, grab)
      mobile.drag(.changed, CGPoint(x: grab.x, y: ind.track.midY))
      #expect(abs((mobile.mice.first?.dy ?? 0) - 750) < 0.001)
    }
  }
#endif
