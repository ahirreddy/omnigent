#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentGhosttyKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentTerminalUI

  /// Runs a Ghostty action through the controller, as the runtime's callback does.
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

  /// Reports a link as Ghostty does: bytes and a length.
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

  @Suite("Clipboard, selection and links through a real surface", .serialized)
  struct TerminalClipboardTests {
    @Test("Copy puts the selection on the clipboard, with no consent banner")
    func copySelection() async throws {
      let surface = try NeverShownSurface()
      #expect(await surface.ready())
      SystemSideEffects.reset()
      surface.controller.selectAll()
      #expect(surface.controller.hasSelection)
      surface.view.copy(nil)
      let copied = SystemSideEffects.pasteboard.string(forType: .string) ?? ""
      #expect(copied.contains("ready"))
      #expect(surface.controller.pendingClipboard == nil)
    }

    @Test("Paste types the clipboard into the program")
    func pasteClipboard() async throws {
      let surface = try NeverShownSurface()
      #expect(await surface.ready())
      SystemSideEffects.reset()
      SystemSideEffects.pasteboard.setString("from-clipboard", forType: .string)
      surface.view.paste(nil)
      let expected = Array("from-clipboard".utf8)
      #expect(
        await eventually { surface.connection.received.suffix(expected.count) == expected[...] })
    }

    @Test("Paste with an empty clipboard sends the program nothing")
    func pasteNothing() async throws {
      let surface = try NeverShownSurface()
      #expect(await surface.ready())
      SystemSideEffects.reset()
      surface.view.paste(nil)
      #expect(await surface.survives([], marker: "after-empty-paste"))
      #expect(surface.connection.received.isEmpty)
    }

    @Test("a multi-line paste the program did not ask for still arrives whole")
    func unsafePaste() async throws {
      let surface = try NeverShownSurface()
      #expect(await surface.ready())
      SystemSideEffects.reset()
      SystemSideEffects.pasteboard.setString("first\nsecond", forType: .string)
      surface.view.paste(nil)
      #expect(await eventually { surface.connection.received == Array("first\rsecond".utf8) })
    }

    @Test("the consent banner's Copy puts the program's text on the clipboard; Ignore doesn't")
    func consentBanner() throws {
      let surface = try NeverShownSurface()
      SystemSideEffects.reset()
      surface.controller.remoteCopied("secret", policy: .ask)
      let screen = OffscreenWindow(
        SessionTerminalView(controller: surface.controller), width: 460, height: 160)
      defer { screen.close() }
      screen.settle()
      func button(_ title: String) throws -> NSButton {
        try #require(screen.allViews.compactMap { $0 as? NSButton }.first { $0.title == title })
      }
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == nil)
      let original = try button("Copy")
      try screen.click(button("Ignore"))
      #expect(surface.controller.pendingClipboard == nil)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == nil)
      surface.controller.remoteCopied("secret", policy: .ask)
      screen.settle()
      original.performClick(nil)
      #expect(surface.controller.pendingClipboard != nil)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == nil)
      try screen.click(button("Copy"))
      #expect(surface.controller.pendingClipboard == nil)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "secret")
      surface.controller.acceptPendingClipboard()
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "secret")
    }

    @Test("a copy Ghostty flags as remote asks; a user's copy goes straight to the clipboard")
    func copiedRouting() throws {
      let controller = try NeverShownSurface().controller
      SystemSideEffects.reset()
      controller.copied(text: "user", requiresConfirmation: false)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "user")
      #expect(controller.pendingClipboard == nil)
      controller.remoteCopied("allowed", policy: .allow)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "allowed")
      #expect(controller.pendingClipboard == nil)
      controller.copied(text: "remote", requiresConfirmation: true)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "allowed")
      #expect(controller.pendingClipboard?.text == "remote")
    }

    @Test("web and mail links open; other schemes never reach the system")
    func links() {
      SystemSideEffects.install()
      SystemSideEffects.reset()
      #expect(TerminalLinks.open("https://example.com/a"))
      #expect(TerminalLinks.open("MAILTO:a@example.com"))
      #expect(!TerminalLinks.open("file:///etc/passwd"))
      #expect(!TerminalLinks.open("omnigent://evil"))
      #expect(
        SystemSideEffects.record.openedURLs.map(\.absoluteString) == [
          "https://example.com/a", "MAILTO:a@example.com",
        ])
    }

    @Test("a link Ghostty reports opens only when it is a web or valid link")
    func linkAction() throws {
      let controller = try NeverShownSurface().controller
      SystemSideEffects.reset()
      #expect(openLink(Array("https://example.com/x".utf8), on: controller))
      #expect(
        SystemSideEffects.record.openedURLs.map(\.absoluteString) == ["https://example.com/x"])

      #expect(!openLink([0xFF, 0xFE], on: controller))
      #expect(controller.lastError?.contains("not valid UTF-8") == true)
      let withoutURL = unsafe perform(GHOSTTY_ACTION_OPEN_URL, on: controller)
      #expect(!withoutURL)
      #expect(SystemSideEffects.record.openedURLs.count == 1)
    }

    @Test("A mounted terminal routes allowed links through its enclosing window")
    func windowLinkRoute() async throws {
      let controller = try NeverShownSurface().controller
      var routed: [URL] = []
      let screen = OffscreenWindow(
        SessionTerminalView(controller: controller)
          .environment(
            \.openTerminalURL,
            TerminalLinkOpener { url in
              routed.append(url)
              return false
            }),
        width: 480, height: 240)
      defer { screen.close() }
      screen.settle()
      SystemSideEffects.reset()
      #expect(!openLink(Array("file:///tmp/example".utf8), on: controller))
      #expect(openLink(Array("https://example.com/page".utf8), on: controller))
      #expect(await eventually { controller.lastError?.contains("could not be opened") == true })
      #expect(routed.map(\.absoluteString) == ["https://example.com/page"])
      #expect(SystemSideEffects.record.openedURLs.isEmpty)
    }

    @Test("a Command-click on an address the program printed opens it; a plain click does not")
    func commandClickOpensALink() async throws {
      let surface = try NeverShownSurface()
      #expect(await surface.ready())
      SystemSideEffects.reset()
      #expect(await surface.survives([], marker: "https://example.com/printed"))
      // The first row, inside the address: the view is 240 pt tall with 6 pt of padding.
      let point = CGPoint(x: 80, y: 224)
      surface.view.mouseMoved(with: try Events.mouse(.mouseMoved, at: point))
      surface.view.mouseDown(with: try Events.mouse(.leftMouseDown, at: point))
      surface.view.mouseUp(with: try Events.mouse(.leftMouseUp, at: point))
      try await Task.sleep(for: .milliseconds(200))
      #expect(SystemSideEffects.record.openedURLs.isEmpty)

      // Command goes down over the address, as a hand on the keyboard presses it.
      surface.view.flagsChanged(with: try Events.flags(keyCode: 0x37, flags: .maskCommand))
      surface.view.mouseDown(with: try Events.mouse(.leftMouseDown, at: point, flags: .command))
      surface.view.mouseUp(with: try Events.mouse(.leftMouseUp, at: point, flags: .command))
      #expect(
        await eventually {
          SystemSideEffects.record.openedURLs.map(\.absoluteString)
            == ["https://example.com/printed"]
        })
    }

    @Test("Ghostty's other actions: a render request is taken and an unknown one isn't")
    func otherActions() throws {
      let controller = try NeverShownSurface().controller
      _ = unsafe perform(GHOSTTY_ACTION_RENDER, on: controller)
      let unknown = unsafe perform(GHOSTTY_ACTION_NEW_TAB, on: controller)
      #expect(!unknown)
    }

    @Test("a program can't read the clipboard even when the config would ask")
    func remoteReadRefused() async throws {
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
      let answer = String(bytes: surface.connection.received, encoding: .utf8) ?? ""
      #expect(!answer.contains("c2VjcmV0"))
    }
  }
#endif
