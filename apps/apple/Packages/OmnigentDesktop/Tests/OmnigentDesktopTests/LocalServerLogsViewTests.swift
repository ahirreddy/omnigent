#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
  import Testing

  @testable import OmnigentDesktop

  /// The Server Logs window's content.
  @MainActor
  @Suite("Server logs", .serialized)
  struct LocalServerLogsViewTests {
    init() { DesktopSideEffects.reset() }

    private func hosted(_ fixture: DesktopFixture) -> OffscreenWindow<LocalServerLogsView> {
      OffscreenWindow(LocalServerLogsView(manager: fixture.manager), width: 800, height: 500)
    }

    /// The footer's buttons, left to right: Copy and Clear (while there's output), Open Log Folder.
    private func footerButtons(_ screen: OffscreenWindow<LocalServerLogsView>) -> [CGRect] {
      screen.controlFrames.filter { $0.minY > 400 }
    }

    private func segment(_ index: Int, in screen: OffscreenWindow<LocalServerLogsView>) throws {
      let picker = try #require(screen.allViews.compactMap { $0 as? NSSegmentedControl }.first)
      let frame = picker.convert(picker.bounds, to: screen.host)
      let width = frame.width / CGFloat(picker.segmentCount)
      try screen.click(CGPoint(x: frame.minX + width * (CGFloat(index) + 0.5), y: frame.midY))
    }

    @Test("reopening logs keeps the same window, content and responder until closed")
    func nativeWindow() throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let owner = fixture.desktop.serverLogs
      #expect(owner.window == nil)
      owner.present()
      defer { owner.close() }
      let first = try #require(owner.window)
      #expect(first.windowController === owner)
      #expect(!first.isRestorable)
      #expect(first.styleMask.contains([.closable, .miniaturizable, .resizable]))
      #expect(first.contentMinSize == NSSize(width: 520, height: 280))
      #expect(fixture.desktop.registry.commandWindow(for: first) == nil)
      let content = try #require(first.contentView)
      #expect(content is MacServerLogsView)
      let field = NSTextField()
      content.addSubview(field)
      #expect(first.makeFirstResponder(field))
      let responder = first.firstResponder
      owner.present()
      #expect(owner.window === first)
      #expect(first.contentView === content)
      #expect(first.firstResponder === responder)
      let sheet = NSPanel()
      first.beginSheet(sheet)
      owner.present()
      #expect(first.attachedSheet === sheet)
      first.endSheet(sheet)
      first.close()
      #expect(owner.window == nil)
      owner.present()
      let reopened = try #require(owner.window)
      #expect(reopened !== first)
      #expect(reopened.windowController === owner)
      #expect(reopened.contentView !== content)
    }

    @Test("a link opens its workspace while Logs is the only window")
    func linkFromLogs() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let desktop = fixture.desktop
      let server = try url("https://team.example.com")
      desktop.router.confirmUnknownServer = { _ in true }
      var opened: [ServerWindowID] = []
      desktop.showServerLogs { opened.append($0) }
      defer { desktop.serverLogs.close() }
      #expect(desktop.registry.entries.isEmpty)
      desktop.router.open(.conversation(sessionID: "example"), onServer: server)
      await desktop.router.drainTask?.value
      #expect(opened.map(\.serverURL) == [server])
      let workspace = try #require(opened.first)
      #expect(
        desktop.registry.pendingRoute(for: workspace.instance)
          == .conversation(sessionID: "example"))
      #expect(desktop.serverLogs.window != nil)
    }

    @Test("an edition without a local server explains itself instead of showing logs")
    func unavailable() throws {
      let fixture = try DesktopFixture(capability: .unavailable(.appSandbox))
      defer { fixture.cleanUp() }
      let screen = hosted(fixture)
      defer { screen.close() }
      let text = try screen.allText()
      #expect(text.contains("No Local Server"))
      #expect(text.contains("App Sandbox"))
      #expect(screen.controlFrames.isEmpty)
    }

    @Test("with no output it says what to expect, and Copy and Clear wait")
    func empty() throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let screen = hosted(fixture)
      defer { screen.close() }
      let text = try screen.allText()
      #expect(text.contains("No Output Yet"))
      #expect(text.contains("once the server starts"))
      let footer = screen.allViews.compactMap { $0 as? NSButton }
      #expect(footer.first { $0.title == "Copy" }?.isEnabled == false)
      #expect(footer.first { $0.title == "Clear" }?.isEnabled == false)
      #expect(footer.first { $0.title == "Open Log Folder" }?.isEnabled == true)
    }

    @Test("the picker switches between the server's and the host's output")
    func processes() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      fixture.manager.serverLog.appendEvent("server line")
      fixture.manager.hostLog.appendEvent("host line")
      let screen = hosted(fixture)
      defer { screen.close() }
      await flush(screen)
      #expect(try screen.allText().contains("server line"))
      #expect(try !screen.allText().contains("host line"))
      try segment(1, in: screen)
      await flush(screen)
      #expect(try screen.allText().contains("host line"))
      #expect(try screen.allText().contains("Not hosting"), "the footer follows the process")
      try segment(0, in: screen)
      await flush(screen)
      #expect(try screen.allText().contains("Not running"))
    }

    @Test("Copy puts the log on the clipboard, and Clear empties it")
    func copyAndClear() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      fixture.manager.serverLog.appendEvent("server line")
      let screen = hosted(fixture)
      defer { screen.close() }
      await flush(screen)
      let buttons = footerButtons(screen)
      try #require(buttons.count == 3, "\(screen.controlFrames)")
      try screen.click(buttons[0])
      #expect(
        SystemSideEffects.pasteboard.string(forType: .string)?.contains("server line") == true)
      try screen.click(buttons[1])
      await flush(screen)
      #expect(fixture.manager.serverLog.lines.isEmpty)
      #expect(try screen.allText().contains("No Output Yet"))
    }

    @Test("Open Log Folder says when there isn't one yet, in the footer")
    func logFolder() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let screen = hosted(fixture)
      defer { screen.close() }
      await flush(screen)
      try screen.click(try #require(footerButtons(screen).last))
      await flush(screen)
      #expect(try screen.allText().contains("does not exist yet"))
      try FileManager.default.createDirectory(
        at: fixture.manager.serverLogDirectory, withIntermediateDirectories: true)
      try screen.click(try #require(footerButtons(screen).last))
      #expect(SystemSideEffects.record.revealedURLs == [fixture.manager.serverLogDirectory])
    }

    @Test("Follow can be turned off, and new lines still arrive")
    func follow() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      for index in 0..<160 { fixture.manager.serverLog.appendEvent("output line \(index)") }
      let screen = hosted(fixture)
      defer { screen.close() }
      await flush(screen)
      let output = try #require(screen.allViews.compactMap { $0 as? MacLogOutput }.first)
      let text = output.textView
      #expect(output.documentVisibleRect.minY > 0)
      #expect(output.documentVisibleRect.maxY >= text.bounds.maxY - 16)
      fixture.manager.serverLog.appendEvent("first")
      await flush(screen)
      #expect(output.documentVisibleRect.maxY >= text.bounds.maxY - 16)
      let toggle = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first { $0.title == "Follow" })
      #expect(toggle.state == .on)
      try screen.click(toggle)
      await flush(screen)
      #expect(toggle.state == .off)
      let selected = NSRange(try #require(text.string.range(of: "output line 34")), in: text.string)
      text.setSelectedRange(selected)
      text.scrollRangeToVisible(selected)
      let parked = output.documentVisibleRect.minY
      fixture.manager.serverLog.appendEvent("second")
      await flush(screen)
      #expect(try screen.allText().contains("second"))
      #expect(text.selectedRange() == selected)
      #expect(abs(output.documentVisibleRect.minY - parked) < 1)
      try screen.click(toggle)
      await flush(screen)
      #expect(output.documentVisibleRect.minY > parked)
      #expect(output.documentVisibleRect.maxY >= text.bounds.maxY - 16)
    }

    @Test("a log past its capacity says how many earlier lines went, and a blank line still shows")
    func dropped() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let log = fixture.manager.serverLog
      for index in 0..<5_600 { log.appendEvent("line \(index)") }
      _ = log.append(LocalProcessOutput(.standardOutput, Data("\n".utf8)))
      #expect(log.droppedLineCount > 0)
      let screen = hosted(fixture)
      defer { screen.close() }
      await flush(screen)
      #expect(try screen.allText().contains("earlier lines not kept"))
    }

    @Test("trimming a live log keeps a retained selection and reading position")
    func trimReadingPosition() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let screen = hosted(fixture)
      defer { screen.close() }
      await flush(screen)
      let output = try #require(screen.allViews.compactMap { $0 as? MacLogOutput }.first)
      let log = LocalProcessLog(capacity: 100)
      for index in 0..<110 { log.appendEvent("line \(index) 🧪") }
      output.update(log, follow: false)
      let text = output.textView
      let selected = NSRange(try #require(text.string.range(of: "line 73 🧪")), in: text.string)
      text.setSelectedRange(selected)
      text.scrollRangeToVisible(selected)
      func topLine() -> Substring {
        let top = NSPoint(x: text.textContainerOrigin.x, y: output.documentVisibleRect.minY + 1)
        let string = text.string
        let offset = text.characterIndexForInsertion(at: top)
        let index = String.Index(utf16Offset: offset, in: string)
        return string[string.lineRange(for: index..<index)]
      }
      let line = topLine()
      log.appendEvent("next")
      output.update(log, follow: false)
      let after = text.string
      let selection = try #require(Range(text.selectedRange(), in: after))
      #expect(after[selection] == "line 73 🧪")
      #expect(topLine() == line)
      #expect(after.hasPrefix("11 earlier lines not kept\nline 11 🧪"))
      #expect(after.hasSuffix("line 109 🧪\nnext"))
    }
  }
#endif
