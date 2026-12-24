#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentCoreFFI
  import OmnigentInput
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentRemoteBrowser

  @MainActor
  private func neverShownWindow(size: CGSize) -> NSWindow {
    SystemSideEffects.install()
    _ = NSApplication.shared
    let window = NSWindow(
      contentRect: CGRect(origin: CGPoint(x: -60_000, y: -60_000), size: size),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    return window
  }

  @MainActor
  private func smallImage(_ type: NSBitmapImageRep.FileType = .png) throws -> Data {
    let bitmap = unsafe NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    return try #require(bitmap?.representation(using: type, properties: [:]))
  }

  private enum Events {
    static func mouse(
      _ type: NSEvent.EventType, at location: CGPoint, flags: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
      try #require(
        NSEvent.mouseEvent(
          with: type, location: location, modifierFlags: flags, timestamp: 0, windowNumber: 0,
          context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    static func key(
      _ type: NSEvent.EventType = .keyDown, _ characters: String = "a", keyCode: UInt16 = 0,
      flags: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
      try #require(
        NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
          context: nil, characters: characters, charactersIgnoringModifiers: characters,
          isARepeat: false, keyCode: keyCode))
    }

    static func flags(keyCode: UInt16, flags: CGEventFlags) throws -> NSEvent {
      let event = try #require(
        CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true))
      event.type = .flagsChanged
      event.flags = flags
      return try #require(NSEvent(cgEvent: event))
    }

    static func scroll(_ deltaY: Int32, _ deltaX: Int32 = 0, at location: CGPoint) throws -> NSEvent
    {
      let event = try #require(
        CGEvent(
          scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: deltaY,
          wheel2: deltaX, wheel3: 0))
      let screenHeight = try #require(NSScreen.screens.first).frame.height
      event.location = CGPoint(x: location.x, y: screenHeight - location.y)
      let scroll = try #require(NSEvent(cgEvent: event))
      let placed = scroll.locationInWindow
      try #require(abs(placed.x - location.x) < 1 && abs(placed.y - location.y) < 1, "\(placed)")
      return scroll
    }
  }

  private func location(_ across: CGFloat, _ down: CGFloat) -> CGPoint {
    CGPoint(x: across, y: 1000 - down)
  }

  @MainActor
  @Suite("Remote browser Mac view", .serialized)
  struct RemoteBrowserMacViewTests {
    private func view(
      _ hosted: HostedStore, width: CGFloat = 1000, height: CGFloat = 500
    ) -> RemoteBrowserView {
      let view = RemoteBrowserView(store: hosted.store)
      view.frame = CGRect(x: 0, y: 0, width: width, height: height)
      return view
    }

    @Test("Switching codecs displays JPEG and H.264, and a second view takes over the renderer")
    func codecSwitchAndRendererHandoff() async throws {
      let hosted = HostedStore()
      defer { hosted.finish() }
      let surface = view(hosted)
      var snapshot = HostedStore.snapshot()
      snapshot.settings = RemoteBrowserSettings(maxFps: 30, quality: .high, scale: 1, codec: .h264)
      await hosted.hostSends(snapshot)
      let frame = try #require(try SharedFixtures.stream(FixtureVideoStream.small).frames.first)
      hosted.connector.listener?.onVideo(frame: frame)
      await letTasksRun()
      #expect(!surface.renderer.layer.isHidden)

      snapshot.settings?.codec = .jpeg
      await hosted.hostSends(snapshot)
      let jpeg = try smallImage(.jpeg)
      hosted.connector.listener?.onStill(still: StillImage(kind: .still, ptsUs: 10, jpeg: jpeg))
      await letTasksRun()
      #expect(surface.renderer.layer.isHidden)
      #expect(surface.layer?.sublayers?.first?.contents != nil)

      snapshot.settings?.codec = .h264
      await hosted.hostSends(snapshot)
      hosted.connector.listener?.onVideo(frame: frame)
      await letTasksRun()
      #expect(!surface.renderer.layer.isHidden)

      let second = view(hosted)
      #expect(hosted.store.renderer === second.renderer && hosted.store.renderer !== surface.renderer)
      #expect(hosted.driverCalls.filter { $0 == "keyframe flush" }.count >= 2)
    }

    @Test("Viewport fitting, zoom reset on new size, and video-size viewport derivation")
    func fittingAndZoomReset() async throws {
      let hosted = HostedStore()
      defer { hosted.finish() }
      let surface = view(hosted, width: 1000, height: 1000)
      await hosted.hostSends(HostedStore.snapshot())
      let fit = try #require(surface.geometry)
      #expect(fit.scale == 1 && fit.contentRect == CGRect(x: 0, y: 250, width: 1000, height: 500))
      surface.zoom.toggle(at: .zero, fit: fit.contentRect, bounds: surface.bounds.size)
      surface.relayout()
      #expect(surface.zoom.isZoomed && hosted.store.zoomPercent == 250)
      await hosted.hostSends(
        HostedStore.snapshot(viewport: RemoteViewport(width: 640, height: 480, dpr: 1)))
      #expect(!surface.zoom.isZoomed)

      let sharp = RemoteViewportGeometry.viewport(
        videoSize: CGSize(width: 2560, height: 1600), deviceScale: 2)
      #expect(sharp == RemoteViewport(width: 1280, height: 800, dpr: 2))
      #expect(
        RemoteViewportGeometry.viewport(
          videoSize: CGSize(width: 10, height: 10), deviceScale: .nan
        ).dpr == 1)
    }

    @Test("Clicks, wheels, drags, and letterbox exits map to CSS pixels only while in control")
    func mouseAndWheelInput() async throws {
      let (hosted, view) = await inControl()
      defer { hosted.finish() }
      let point = location(100, 350)
      view.mouseDown(with: try Events.mouse(.leftMouseDown, at: point))
      view.mouseUp(with: try Events.mouse(.leftMouseUp, at: point))
      let clicks = hosted.connector.driver.mice
      try #require(clicks.count == 2)
      #expect(clicks[0].kind == .down && clicks[0].x == 100 && clicks[0].y == 100)
      #expect(clicks[1].kind == .up)

      view.scrollWheel(with: try Events.scroll(-30, 12, at: point))
      view.scrollWheel(with: try Events.scroll(-30, 12, at: location(100, 100)))
      let wheel = try #require(hosted.connector.driver.mice.last)
      #expect(hosted.connector.driver.mice.count == 3)
      #expect(wheel.kind == .wheel && wheel.dy == 30 && wheel.dx == -12)

      view.mouseMoved(with: try Events.mouse(.mouseMoved, at: location(10, 300)))
      view.mouseMoved(with: try Events.mouse(.mouseMoved, at: location(10, 10)))
      view.mouseMoved(with: try Events.mouse(.mouseMoved, at: location(10, 20)))
      #expect(hosted.connector.driver.mice.suffix(2).map(\.kind) == [.move, .leave])

      let far = location(5000, -5000)
      view.mouseDragged(with: try Events.mouse(.leftMouseDragged, at: far))
      view.mouseUp(with: try Events.mouse(.leftMouseUp, at: far))
      let mouseUp = try #require(hosted.connector.driver.mice.last)
      #expect(mouseUp.kind == .up && mouseUp.x == 999 && mouseUp.y == 0)

      let (watching, passiveView) = await inControl(
        HostedStore.snapshot(owner: .agent, holder: .nobody))
      defer { watching.finish() }
      passiveView.mouseDown(with: try Events.mouse(.leftMouseDown, at: point))
      passiveView.keyUp(with: try Events.key(.keyUp))
      passiveView.commitText("x", replacementRange: NSRange(location: 0, length: 0))
      #expect(watching.connector.driver.mice.isEmpty && watching.connector.driver.keys.isEmpty)
      #expect(watching.connector.driver.ime.isEmpty)
    }

    @Test("Editing chords become edit commands when supported, else fall back to keys")
    func keyboardAndEditingChords() async throws {
      let hosted = HostedStore()
      let view = RemoteBrowserView(store: hosted.store)
      let window = neverShownWindow(size: CGSize(width: 800, height: 500))
      window.contentView = view
      window.makeFirstResponder(view)
      defer {
        hosted.finish()
        window.contentView = nil
      }
      await hosted.hostSends(HostedStore.snapshot(edit: true))
      hosted.store.pasteboard.write("pasted")

      for (key, flags, expected) in [
        ("c", NSEvent.ModifierFlags.command, "edit copy "),
        ("v", .command, "edit paste pasted"),
        ("z", [.command, .shift], "edit redo "),
      ] {
        #expect(view.performKeyEquivalent(with: try Events.key(.keyDown, key, flags: flags)))
        #expect(hosted.driverCalls.last == expected)
      }
      #expect(!view.performKeyEquivalent(with: try Events.key(.keyDown, "q", flags: .command)))

      await hosted.hostSends(HostedStore.snapshot(edit: false))
      #expect(view.performKeyEquivalent(with: try Events.key(.keyDown, "c", flags: .command)))
      #expect(!hosted.connector.driver.keys.isEmpty)

      view.keyUp(with: try Events.key(.keyUp, "\r", keyCode: 36))
      view.flagsChanged(with: try Events.flags(keyCode: 56, flags: .maskShift))
      #expect(hosted.connector.driver.keys.contains { $0.key == "Enter" && $0.kind == .keyUp })
      #expect(hosted.connector.driver.keys.contains { $0.key == "Shift" })
    }

    @Test("IME composition, commits, and candidate window caret placement")
    func imeAndCandidateWindow() async {
      let (hosted, view) = await inControl()
      defer { hosted.finish() }
      let none = NSRange(location: NSNotFound, length: 0)
      view.insertText("a", replacementRange: none)
      view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
      #expect(view.hasMarkedText() && view.markedRange() == NSRange(location: 0, length: 1))
      view.unmarkText()
      view.cancelComposition()
      #expect(
        hosted.connector.driver.ime.map(\.op) == [.commit, .setComposition, .finish, .cancel])

      let window = neverShownWindow(size: CGSize(width: 1000, height: 1000))
      window.contentView = view
      defer { window.contentView = nil }
      let fallback = unsafe view.firstRect(forCharacterRange: none, actualRange: nil)
      var snapshot = HostedStore.snapshot(
        viewport: RemoteViewport(width: 2000, height: 1000, dpr: 2))
      snapshot.textInput = RemoteBrowserTextInput(
        mode: .text, caret: RemoteRect(x: 700, y: 80, width: 0, height: 32))
      await hosted.hostSends(snapshot)
      let expected = CGRect(x: 350, y: 290, width: 0, height: 16)
      let positioned = unsafe view.firstRect(
        forCharacterRange: NSRange(location: 0, length: 0), actualRange: nil)
      #expect(positioned == window.convertToScreen(view.convert(expected, to: nil)))

      snapshot.textInput.caret?.x = -100
      await hosted.hostSends(snapshot)
      #expect(
        unsafe view.firstRect(forCharacterRange: NSRange(location: 0, length: 0), actualRange: nil)
          == fallback)
    }
  }
#endif
