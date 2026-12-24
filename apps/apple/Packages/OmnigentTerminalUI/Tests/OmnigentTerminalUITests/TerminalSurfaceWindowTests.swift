#if os(macOS)
  import AppKit
  import Foundation
  import Observation
  import OmnigentGhosttyKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentTerminalUI

  struct WindowedSurface {
    let connection = EchoTerminalConnection(prompt: "$ ", banner: "ready")
    let controller: TerminalSurfaceController
    let screen: OffscreenWindow<NSView>

    init(width: CGFloat = 480, height: CGFloat = 240) throws {
      SystemSideEffects.install()
      SystemSideEffects.reset()
      controller = try TerminalSurfaceController(connection: connection)
      screen = OffscreenWindow(
        SessionTerminalView(controller: controller), width: width, height: height)
      screen.window.makeFirstResponder(nil)
    }

    func settles(_ condition: () -> Bool) async -> Bool {
      await eventually {
        screen.settle(0.005)
        return condition()
      }
    }

    func ready() async -> Bool {
      await settles { controller.visibleText().contains("ready") }
    }

    var ghosttyGrid: TerminalGridSize? {
      guard let surface = unsafe controller.surface else { return nil }
      let size = unsafe ghostty_surface_size(surface)
      return TerminalGridSize(columns: Int(size.columns), rows: Int(size.rows))
    }

    func mouse(_ type: NSEvent.EventType, at point: CGPoint) throws {
      let event = try #require(
        NSEvent.mouseEvent(
          with: type, location: screen.host.convert(point, to: nil), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: screen.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
          pressure: type == .leftMouseUp ? 0 : 1))
      screen.window.makeKey()
      screen.window.sendEvent(event)
    }

    func scroll(pixels: Int32, over point: CGPoint) throws {
      let inWindow = screen.host.convert(point, to: nil)
      let event = try #require(
        CGEvent(
          scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: pixels, wheel2: 0,
          wheel3: 0))
      let screenHeight = try #require(NSScreen.screens.first).frame.height
      event.location = CGPoint(x: inWindow.x, y: screenHeight - inWindow.y)
      let wheel = try #require(NSEvent(cgEvent: event))
      screen.window.sendEvent(wheel)
      screen.settle(0.02)
    }

    func chord(
      _ characters: String, keyCode: UInt16, flags: NSEvent.ModifierFlags = .command
    ) throws -> Bool {
      let event = try #require(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: flags,
          timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: screen.window.windowNumber, context: nil, characters: characters,
          charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
      let handled = screen.window.performKeyEquivalent(with: event)
      screen.settle(0.02)
      return handled
    }

    func chooseEditItem(_ title: String) throws -> Bool {
      let menu = try #require(try screen.contextMenu(at: CGPoint(x: 100, y: 100)))
      let item = try #require(menu.items.first { $0.title == title })
      let action = try #require(item.action)
      guard controller.view.validateMenuItem(item) else { return false }
      let taken = controller.view.tryToPerform(action, with: item)
      screen.settle()
      return taken
    }

    var firstLineNumber: Int? {
      controller.visibleText().split(separator: "\n")
        .first { $0.hasPrefix("line-") }
        .flatMap { Int($0.dropFirst("line-".count)) }
    }

    static func numberedLines(_ count: Int) -> [UInt8] {
      Array((1...count).map { "line-\($0)\r\n" }.joined().utf8)
    }
  }

  extension TerminalGridSize {
    fileprivate func isSmaller(than other: TerminalGridSize) -> Bool {
      self != other && columns <= other.columns && rows <= other.rows
    }
  }

  @Suite("Windowed terminal interaction", .serialized)
  struct WindowedSurfaceTests {
    private let inside = CGPoint(x: 100, y: 100)

    @Test("click focuses terminal, drag selects and copies, and edit menu pastes and opens Find")
    func mouseAndEditMenu() async throws {
      let surface = try WindowedSurface()
      defer { surface.screen.close() }
      #expect(await surface.ready())

      try surface.mouse(.leftMouseDown, at: CGPoint(x: 3, y: 8))
      try surface.mouse(.leftMouseDragged, at: CGPoint(x: 120, y: 8))
      try surface.mouse(.leftMouseDragged, at: CGPoint(x: 240, y: 8))
      try surface.mouse(.leftMouseUp, at: CGPoint(x: 240, y: 8))
      #expect(await surface.settles { surface.controller.hasSelection })
      #expect(try surface.chooseEditItem("Copy"))
      #expect(
        SystemSideEffects.pasteboard.string(forType: .string)?.trimmingCharacters(
          in: .whitespacesAndNewlines) == "ready")

      try surface.screen.click(inside)
      #expect(surface.screen.window.firstResponder === surface.controller.view)
      SystemSideEffects.pasteboard.setString("from-clipboard", forType: .string)
      #expect(try surface.chooseEditItem("Paste"))
      #expect(await surface.settles { surface.connection.received == Array("from-clipboard".utf8) })

      #expect(try surface.chooseEditItem("Find\u{2026}"))
      #expect(await surface.settles { surface.controller.search != nil })
      try surface.screen.press(keyCode: 53, characters: "\u{1B}")
      #expect(await surface.settles { surface.controller.search == nil })
    }

    @Test("window resize updates grid, wheel scrolls history, and zoom/search chords work")
    func resizeScrollAndChords() async throws {
      let surface = try WindowedSurface()
      defer { surface.screen.close() }
      #expect(await surface.ready())

      let before = try #require(surface.connection.sizes.last)
      surface.screen.window.setContentSize(NSSize(width: 800, height: 480))
      #expect(await surface.settles { surface.connection.sizes.last != before })
      let resized = try #require(surface.connection.sizes.last)
      #expect(resized.columns > before.columns && resized == surface.ghosttyGrid)

      surface.controller.feed(WindowedSurface.numberedLines(200))
      #expect(await surface.settles { surface.controller.visibleText().contains("line-200") })
      let newest = try #require(surface.firstLineNumber)
      try surface.scroll(pixels: 300, over: inside)
      #expect(await surface.settles { (surface.firstLineNumber ?? newest) < newest })
      try surface.scroll(pixels: -100_000, over: inside)
      #expect(await surface.settles { surface.controller.visibleText().contains("line-200") })

      try surface.screen.click(inside)
      #expect(try surface.chord("=", keyCode: 24))
      #expect(await surface.settles { surface.ghosttyGrid?.isSmaller(than: resized) == true })
      #expect(try surface.chord("0", keyCode: 29))
      #expect(await surface.settles { surface.ghosttyGrid == resized })

      #expect(try surface.chord("f", keyCode: 3))
      #expect(await surface.settles { surface.controller.search != nil })
      surface.controller.updateSearch("line-19")
      #expect(await surface.settles { (surface.controller.search?.total ?? 0) >= 2 })
      #expect(try surface.chord("g", keyCode: 5))
      #expect(await surface.settles { surface.controller.search?.selected != nil })
      let first = try #require(surface.controller.search?.selected)
      #expect(try surface.chord("g", keyCode: 5))
      #expect(await surface.settles { surface.controller.search?.selected != first })
      #expect(try surface.chord("G", keyCode: 5, flags: [.command, .shift]))
      #expect(await surface.settles { surface.controller.search?.selected == first })
    }
  }

  @MainActor
  @Observable
  private final class FocusPage {
    var surface: TerminalSurfaceController?
    var isShown = true
    var isActive = true
    var showsSheet = false
  }

  private final class FocusHost: NSView {
    let page: FocusPage
    private let fields = [NSTextField(), NSTextField()]
    private let focus = PageFocusView(frame: .zero)
    private let watch = NativeObservation()
    private var terminal: SessionTerminalView?

    init(page: FocusPage) {
      self.page = page
      super.init(frame: .zero)
      for field in fields { addSubview(field) }
      addSubview(focus)
      watch.observe { [weak self] in self?.refresh() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func layout() {
      super.layout()
      for (index, field) in fields.enumerated() {
        field.frame = CGRect(
          x: 8, y: CGFloat(index) * 32, width: max(1, bounds.width - 16), height: 24)
      }
      terminal?.frame = CGRect(x: 0, y: 64, width: bounds.width, height: max(1, bounds.height - 64))
    }

    private func refresh() {
      if let surface = page.surface {
        if let terminal {
          terminal.show(surface)
        } else {
          let view = SessionTerminalView(controller: surface)
          terminal = view
          addSubview(view)
          needsLayout = true
        }
      } else {
        terminal?.removeFromSuperview()
        terminal = nil
      }
      focus.update(
        target: page.surface?.keyboardTarget, isShown: page.isShown, isActive: page.isActive)
      if page.showsSheet, let owner = unsafe window, owner.attachedSheet == nil {
        let sheet = NSWindow(
          contentRect: CGRect(x: 0, y: 0, width: 200, height: 100),
          styleMask: [.titled], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        owner.beginSheet(sheet)
      }
    }
  }

  @MainActor
  @Suite("Terminal keyboard focus", .serialized)
  struct TerminalKeyboardFocusTests {
    private func run<Content>(_ screen: OffscreenWindow<Content>, _ seconds: Double = 0.1)
      async throws
    {
      let deadline = ContinuousClock.now + .seconds(seconds)
      while ContinuousClock.now < deadline {
        screen.settle(0.005)
        try await Task.sleep(for: .milliseconds(5))
      }
    }

    private func settle<Content>(
      _ screen: OffscreenWindow<Content>, until condition: () -> Bool
    ) async throws -> Bool {
      let deadline = ContinuousClock.now + .seconds(3)
      while !condition(), ContinuousClock.now < deadline {
        screen.settle(0.005)
        try await Task.sleep(for: .milliseconds(5))
      }
      return condition()
    }

    @Test("takes focus when shown in active pane, yields on hide/sheet, and respects user field moves")
    func focusLifecycle() async throws {
      SystemSideEffects.install()
      let connection = EchoTerminalConnection(prompt: "$ ", banner: "ready")
      let page = FocusPage()
      let controller = try TerminalSurfaceController(connection: connection)
      page.surface = controller
      let screen = OffscreenWindow(FocusHost(page: page), width: 600, height: 400)
      screen.window.makeFirstResponder(nil)
      defer { screen.close() }

      #expect(try await settle(screen) { screen.window.firstResponder === controller.view })
      page.isActive = false
      try await run(screen, 0.25)
      #expect(screen.window.firstResponder === controller.view)
      page.isShown = false
      try await run(screen)
      #expect(screen.window.firstResponder === screen.window)

      page.isShown = true
      try await run(screen, 0.3)
      #expect(screen.window.firstResponder === screen.window, "inactive pane does not take focus")
      page.isActive = true
      #expect(try await settle(screen) { screen.window.firstResponder === controller.view })

      let fields = screen.allViews.compactMap { $0 as? NSTextField }.filter(\.isEditable)
      page.isShown = false
      try await run(screen)
      #expect(screen.window.makeFirstResponder(fields[0]))
      page.isShown = true
      try await run(screen, 0.02)
      #expect(screen.window.makeFirstResponder(fields[1]))
      try await run(screen, 0.35)
      #expect((screen.window.firstResponder as? NSTextView)?.delegate as? NSTextField === fields[1])

      let sheetPage = FocusPage()
      let sheetScreen = OffscreenWindow(FocusHost(page: sheetPage), width: 600, height: 400)
      sheetScreen.window.makeFirstResponder(nil)
      defer { sheetScreen.close() }
      sheetPage.showsSheet = true
      #expect(try await settle(sheetScreen) { sheetScreen.window.attachedSheet != nil })
      sheetPage.surface = try TerminalSurfaceController(connection: EchoTerminalConnection())
      try await run(sheetScreen, 0.35)
      #expect(sheetScreen.window.firstResponder === sheetScreen.window)
    }

    @Test("ignores focus after target moves windows and distinguishes list arrows from shortcuts")
    func movedTargetAndListKeys() async throws {
      final class TypingView: NSView { override var acceptsFirstResponder: Bool { true } }
      SystemSideEffects.install()
      let original = OffscreenWindow(NSView(), width: 300, height: 200)
      let other = OffscreenWindow(NSView(), width: 300, height: 200)
      defer {
        original.close()
        other.close()
      }
      let owner = PageFocusView()
      let target = TypingView()
      original.host.addSubview(owner)
      original.host.addSubview(target)
      owner.update(target: target, isShown: true, isActive: true)
      target.removeFromSuperview()
      other.host.addSubview(target)
      try await run(other, 0.25)
      #expect(other.window.firstResponder !== target)
      #expect(other.window.makeFirstResponder(target))
      owner.update(target: target, isShown: false, isActive: false)
      #expect(other.window.firstResponder === target)

      let arrow = try Events.key(characters: "\u{F701}", keyCode: 0x7D)
      let controlTab = try Events.key(characters: "\t", keyCode: 0x30, flags: .control)
      #expect(TerminalFocusRequest.movesThroughList(arrow))
      #expect(!TerminalFocusRequest.movesThroughList(controlTab))
      #expect(!TerminalFocusRequest.movesThroughList(try Events.key(characters: "\r", keyCode: 0x24)))
      let request = TerminalFocusRequest()
      request.begin(after: arrow)
      #expect(!request.isPending)
      request.begin(after: controlTab)
      #expect(request.isPending && !request.complete(NSView()))
      request.cancel()
      #expect(!request.isPending)
    }
  }

  @MainActor
  private func perform(
    _ tag: ghostty_action_tag_e, on controller: TerminalSurfaceController,
    configure: (inout ghostty_action_s) -> Void = { _ in }
  ) -> Bool {
    var action = unsafe ghostty_action_s()
    unsafe action.tag = tag
    unsafe configure(&action)
    return unsafe controller.handle(action: action)
  }

  @MainActor
  private func openLink(_ bytes: [UInt8], on controller: TerminalSurfaceController) -> Bool {
    bytes.withUnsafeBytes { raw in
      let text = unsafe raw.baseAddress?.assumingMemoryBound(to: CChar.self)
      return unsafe perform(GHOSTTY_ACTION_OPEN_URL, on: controller) { action in
        unsafe action.action.open_url.url = text
        unsafe action.action.open_url.len = UInt(bytes.count)
      }
    }
  }

  @Suite("Clipboard, links, and security callbacks", .serialized)
  struct TerminalClipboardTests {
    @Test("copies selection, pastes multiline text, and enforces remote clipboard consent and policy")
    func clipboardAndConsent() async throws {
      let surface = try NeverShownSurface()
      #expect(await surface.ready())
      SystemSideEffects.reset()

      surface.controller.selectAll()
      surface.view.copy(nil)
      #expect(SystemSideEffects.pasteboard.string(forType: .string)?.contains("ready") == true)
      #expect(surface.controller.pendingClipboard == nil)

      SystemSideEffects.pasteboard.setString("first\nsecond", forType: .string)
      surface.view.paste(nil)
      #expect(await eventually { surface.connection.received == Array("first\rsecond".utf8) })

      SystemSideEffects.reset()
      surface.controller.remoteCopied("secret", policy: .ask)
      let screen = OffscreenWindow(
        SessionTerminalView(controller: surface.controller), width: 460, height: 160)
      defer { screen.close() }
      screen.settle()
      func button(_ title: String) throws -> NSButton {
        try #require(screen.allViews.compactMap { $0 as? NSButton }.first { $0.title == title })
      }
      let staleCopy = try button("Copy")
      try screen.click(button("Ignore"))
      #expect(surface.controller.pendingClipboard == nil)
      surface.controller.remoteCopied("secret", policy: .ask)
      await screen.settleTasks()
      staleCopy.performClick(nil)
      #expect(surface.controller.pendingClipboard != nil)
      try screen.click(button("Copy"))
      #expect(
        surface.controller.pendingClipboard == nil
          && SystemSideEffects.pasteboard.string(forType: .string) == "secret")

      surface.controller.remoteCopied("blocked", policy: .block)
      #expect(surface.controller.lastError?.contains("blocked") == true)
      let defaults = try #require(UserDefaults(suiteName: "ClipboardPolicyTests.\(UUID())"))
      #expect(TerminalClipboardPolicy.current(defaults) == .ask)
      defaults.set("block", forKey: TerminalClipboardPolicy.key)
      #expect(TerminalClipboardPolicy.current(defaults) == .block)
    }

    @Test("opens web/mail links via window opener or Command-click and rejects disallowed schemes")
    func linkRoutingAndCommandClick() async throws {
      let surface = try NeverShownSurface()
      #expect(await surface.ready())
      SystemSideEffects.reset()

      #expect(TerminalLinks.open("https://example.com/a"))
      #expect(TerminalLinks.open("MAILTO:a@example.com"))
      #expect(!TerminalLinks.open("file:///etc/passwd") && !TerminalLinks.open("omnigent://evil"))

      var routed: [URL] = []
      let screen = OffscreenWindow(
        SessionTerminalView(
          controller: surface.controller,
          opener: TerminalLinkOpener { url in
            routed.append(url)
            return false
          }),
        width: 480, height: 240)
      defer { screen.close() }
      screen.settle()
      SystemSideEffects.reset()
      #expect(!openLink([0xFF, 0xFE], on: surface.controller))
      #expect(!openLink(Array("file:///tmp/example".utf8), on: surface.controller))
      #expect(openLink(Array("https://example.com/page".utf8), on: surface.controller))
      #expect(await eventually { surface.controller.lastError?.contains("could not be opened") == true })
      #expect(routed.map(\.absoluteString) == ["https://example.com/page"])

      let plain = try NeverShownSurface()
      #expect(await plain.ready())
      SystemSideEffects.reset()
      #expect(await plain.survives([], marker: "https://example.com/printed"))
      let point = CGPoint(x: 80, y: 224)
      plain.view.mouseDown(with: try Events.mouse(.leftMouseDown, at: point))
      plain.view.mouseUp(with: try Events.mouse(.leftMouseUp, at: point))
      try await Task.sleep(for: .milliseconds(150))
      #expect(SystemSideEffects.record.openedURLs.isEmpty)
      plain.view.flagsChanged(with: try Events.flags(keyCode: 0x37, flags: .maskCommand))
      plain.view.mouseDown(with: try Events.mouse(.leftMouseDown, at: point, flags: .command))
      plain.view.mouseUp(with: try Events.mouse(.leftMouseUp, at: point, flags: .command))
      #expect(
        await eventually {
          SystemSideEffects.record.openedURLs.map(\.absoluteString)
            == ["https://example.com/printed"]
        })
    }

    @Test("refuses remote OSC 52 clipboard reads, rings bell, and rejects off-main callbacks")
    func remoteReadBellAndOffMainCallbacks() async throws {
      let surface = try NeverShownSurface()
      #expect(await surface.ready())
      SystemSideEffects.reset()
      SystemSideEffects.pasteboard.setString("secret", forType: .string)
      guard let config = unsafe ghostty_config_new() else {
        Issue.record("libghostty made no config")
        return
      }
      defer { unsafe ghostty_config_free(config) }
      let text = "clipboard-read = ask\n"
      text.withCString { pointer in
        unsafe ghostty_config_load_string(config, pointer, UInt(text.utf8.count), "test")
      }
      unsafe ghostty_config_finalize(config)
      unsafe surface.controller.apply(config: config, colorScheme: .dark)
      surface.connection.emit(Array("\u{1b}]52;c;?\u{07}".utf8))
      #expect(await eventually { surface.controller.lastError?.contains("refused") == true })
      #expect(!(String(bytes: surface.connection.received, encoding: .utf8) ?? "").contains("c2VjcmV0"))

      var rings = 0
      surface.view.ringBell = { rings += 1 }
      surface.connection.emit([0x07])
      #expect(await eventually { rings == 1 })

      let refusedRead = await Task.detached {
        ghosttyReadClipboard(nil, GHOSTTY_CLIPBOARD_STANDARD, nil)
      }.value
      #expect(!refusedRead)
      await Task.detached {
        var content = unsafe ghostty_clipboard_content_s()
        unsafe ghosttyWriteClipboard(nil, GHOSTTY_CLIPBOARD_STANDARD, &content, 1, false)
      }.value
    }
  }
#endif
