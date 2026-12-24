#if os(iOS)
  import Foundation
  import OmnigentCoreFFI
  import OmnigentViewTesting
  import Testing
  import UIKit

  @testable import OmnigentRemoteBrowser

  /// A 1000 x 1000 view showing a 1000 x 500 page (letterboxed y 250..750 in desktop modes).
  @MainActor
  struct TouchPage {
    let hosted: HostedStore
    let view: RemoteBrowserView
    let screen: InProcessWindow
    let touch: RemoteTouchController
    let pinch = ScriptedPinch()
    let pan = ScriptedPan()
    let longPress = ScriptedLongPress()
    let editMenu: RecordingEditMenu

    init(
      _ snapshot: RemoteBrowserSnapshot = HostedStore.snapshot(),
      mode: RemoteViewportMode = .keep
    ) async throws {
      hosted = HostedStore(mode: mode)
      view = RemoteBrowserView(store: hosted.store)
      screen = try InProcessWindow(view: view, width: 1000, height: 1000)
      touch = RemoteTouchController(view: view, pinch: pinch, pan: pan, longPress: longPress)
      view.touchInput = touch
      editMenu = RecordingEditMenu(delegate: touch)
      view.addInteraction(editMenu)
      touch.editMenu = editMenu
      await hosted.hostSends(snapshot)
    }

    func finish() {
      touch.stopMomentum()
      screen.close()
      hosted.finish()
    }

    var mice: [MouseInput] { hosted.connector.driver.mice }

    static func scrolling(at offset: Double = 100) -> RemoteBrowserSnapshot {
      var snapshot = HostedStore.snapshot()
      snapshot.scroll = RemoteScrollMetrics(
        x: 0, y: offset, contentWidth: 1000, contentHeight: 2000, viewportWidth: 1000,
        viewportHeight: 500)
      return snapshot
    }

    func tap(_ across: CGFloat, _ down: CGFloat) {
      touch.handleTap(ScriptedTap(at: CGPoint(x: across, y: down)))
    }

    func doubleTap(_ across: CGFloat, _ down: CGFloat) {
      touch.handleDoubleTap(ScriptedTap(at: CGPoint(x: across, y: down)))
    }

    func drag(
      _ phase: UIGestureRecognizer.State, to point: CGPoint, moved: CGPoint = .zero,
      speed: CGPoint = .zero, fingers: Int = 1
    ) {
      pan.phase = phase
      pan.point = point
      pan.moved = moved
      pan.speed = speed
      pan.fingers = fingers
      touch.handlePan(pan)
    }

    func squeeze(_ phase: UIGestureRecognizer.State, scale: CGFloat = 1, at point: CGPoint) {
      pinch.phase = phase
      pinch.point = point
      pinch.scale = scale
      touch.handlePinch(pinch)
    }

    func press(_ phase: UIGestureRecognizer.State, at point: CGPoint) {
      longPress.phase = phase
      longPress.point = point
      touch.handleLongPress(longPress)
    }

    func wait(upTo limit: Duration = .seconds(4), until condition: () -> Bool) async -> Bool {
      let deadline = ContinuousClock.now + limit
      while ContinuousClock.now < deadline {
        if condition() { return true }
        await screen.settle(.milliseconds(20))
      }
      return condition()
    }
  }

  @MainActor
  @Suite("Remote page touch and keyboard interaction", .serialized)
  struct RemoteTouchInteractionTests {
    @Test("Taps click CSS pixels, two-finger taps right-click, and control gates input")
    func tapsAndControl() async throws {
      let page = try await TouchPage()
      defer { page.finish() }
      page.tap(100, 350)
      try #require(page.mice.count == 3)
      #expect(page.mice.map(\.kind) == [.move, .down, .up])
      #expect(page.mice.map(\.x) == [100, 100, 100] && page.mice.map(\.y) == [100, 100, 100])
      #expect(page.mice.map(\.modifiers) == [0, RemoteModifiers.leftButton.rawValue, 0])

      // Letterbox taps do not send clicks.
      page.tap(100, 100)
      #expect(page.mice.count == 3)

      let fingers = ScriptedTap()
      fingers.point = CGPoint(x: 600, y: 700)
      page.touch.handleTwoFingerTap(fingers)
      #expect(page.mice.suffix(3).map(\.button) == [nil, .right, .right])
      #expect(page.mice.last?.y == 450)

      let watching = try await TouchPage(HostedStore.snapshot(owner: .agent, holder: .nobody))
      defer { watching.finish() }
      watching.tap(100, 350)
      #expect(watching.mice.isEmpty)
    }

    @Test("Double-tap and pinch zoom anchor the point and settle within limits")
    func doubleTapAndPinchZoom() async throws {
      let page = try await TouchPage()
      defer { page.finish() }
      let before = try #require(page.touch.css(CGPoint(x: 400, y: 500)))
      page.doubleTap(400, 500)
      #expect(page.view.zoom.scale == RemoteZoomState.doubleTapScale)
      let after = try #require(page.touch.css(CGPoint(x: 400, y: 500)))
      #expect(abs(after.x - before.x) < 0.001 && abs(after.y - before.y) < 0.001)
      page.doubleTap(400, 500)
      #expect(!page.view.zoom.isZoomed)

      let centre = CGPoint(x: 500, y: 500)
      page.squeeze(.began, at: centre)
      page.squeeze(.changed, scale: 2, at: centre)
      #expect(page.view.zoom.scale == 2)
      page.squeeze(.changed, scale: 10, at: centre)
      #expect(page.view.zoom.scale > RemoteZoomState.maxScale)
      page.squeeze(.ended, at: centre)
      #expect(page.view.zoom.scale == RemoteZoomState.maxScale)
    }

    @Test("Long press double-clicks to select, drags, and opens edit menu; hover follows pointer")
    func longPressAndHover() async throws {
      let page = try await TouchPage()
      defer { page.finish() }
      let held = RemoteModifiers.leftButton.rawValue
      page.press(.began, at: CGPoint(x: 200, y: 300))
      #expect(page.mice.map(\.kind) == [.move, .down, .up, .down])
      #expect(page.mice.map(\.clicks) == [0, 1, 1, 2])
      page.press(.changed, at: CGPoint(x: 260, y: 300))
      #expect(page.mice.last?.x == 260 && page.mice.last?.modifiers == held)
      page.press(.ended, at: CGPoint(x: 260, y: 320))
      #expect(page.mice.last?.kind == .up)
      #expect(await page.wait { !page.editMenu.presentedAt.isEmpty })
      #expect(page.editMenu.presentedAt == [CGPoint(x: 260, y: 320)])

      let pointer = ScriptedHover()
      pointer.point = CGPoint(x: 300, y: 400)
      pointer.phase = .changed
      page.touch.handleHover(pointer)
      pointer.phase = .ended
      page.touch.handleHover(pointer)
      #expect(page.mice.suffix(2).map(\.kind) == [.move, .leave])
    }

    @Test("Drag scrolls the page, rubber-bands at edges, and flicks with momentum")
    func scrollingAndRubberBand() async throws {
      let page = try await TouchPage(TouchPage.scrolling(at: 100))
      defer { page.finish() }
      page.drag(.began, to: CGPoint(x: 500, y: 410), moved: CGPoint(x: 0, y: 10))
      page.drag(.changed, to: CGPoint(x: 500, y: 380), moved: CGPoint(x: 0, y: -30))
      page.drag(.ended, to: CGPoint(x: 500, y: 380), speed: CGPoint(x: 0, y: -120))
      #expect(page.mice.prefix(2).map(\.dy) == [-10, 30])
      #expect(await page.wait { page.mice.count > 4 })

      let atTop = try await TouchPage(TouchPage.scrolling(at: 0))
      defer { atTop.finish() }
      atTop.drag(.began, to: CGPoint(x: 500, y: 400))
      atTop.drag(.changed, to: CGPoint(x: 500, y: 440), moved: CGPoint(x: 0, y: 40))
      #expect(atTop.mice.isEmpty && atTop.view.rubberBand.y > 0)
      atTop.drag(.ended, to: CGPoint(x: 500, y: 440))
      #expect(await atTop.wait { atTop.view.rubberBand == .zero })
    }

    @Test("Zoomed pan moves video before scrolling, two fingers scroll, and scrollbar/indicator scrub")
    func zoomedPanAndScrollBars() async throws {
      let page = try await TouchPage(TouchPage.scrolling())
      defer { page.finish() }
      page.doubleTap(500, 500)
      let start = page.view.zoom.offset
      page.drag(.began, to: CGPoint(x: 500, y: 500))
      page.drag(.changed, to: CGPoint(x: 500, y: 460), moved: CGPoint(x: 0, y: -40))
      #expect(page.view.zoom.offset.y == start.y - 40 && page.mice.isEmpty)
      page.drag(.changed, to: CGPoint(x: 500, y: 460), moved: CGPoint(x: 0, y: -2000))
      #expect(page.mice.count == 1 && (page.mice.first?.dy ?? 0) > 0)

      page.doubleTap(500, 500)
      page.drag(.began, to: CGPoint(x: 990, y: 400))
      #expect(page.mice.last?.kind == .wheel && page.mice.last?.dy == 1)
      #expect(await page.wait { page.mice.suffix(3).map(\.kind) == [.move, .down, .move] })
      page.drag(.ended, to: CGPoint(x: 990, y: 500))
      #expect(page.mice.last?.kind == .up)

      let mobile = try await TouchPage(TouchPage.scrolling(at: 0), mode: .mobile(site: false))
      defer { mobile.finish() }
      let indicator = try #require(mobile.view.scrollIndicator)
      let grab = CGPoint(x: indicator.thumb.midX, y: indicator.thumb.midY)
      mobile.drag(.began, to: grab)
      mobile.drag(.changed, to: CGPoint(x: grab.x, y: indicator.track.midY))
      #expect(abs((mobile.mice.first?.dy ?? 0) - 750) < 0.001)
    }

    @Test("Software keyboard proxy commits text, marked composition, Return, Tab, and Backspace")
    func softwareKeyboardInput() async throws {
      let page = try await TouchPage()
      defer { page.finish() }
      let proxy = page.view.keyboardProxy
      let driver = page.hosted.connector.driver
      proxy.insertText("ab\ncd\t")
      proxy.deleteBackward()
      proxy.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0))
      proxy.unmarkText()
      #expect(driver.ime.map(\.op) == [.commit, .commit, .setComposition, .finish])
      #expect(driver.ime.prefix(2).map(\.text) == ["ab", "cd"])
      #expect(driver.keys.contains { $0.key == "Enter" })
      #expect(driver.keys.contains { $0.key == "Tab" })
      #expect(driver.keys.contains { $0.key == "Backspace" })
    }
  }
#endif
