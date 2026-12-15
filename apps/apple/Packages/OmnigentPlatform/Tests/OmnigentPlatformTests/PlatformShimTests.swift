#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentPlatform

  /// The clipboard and URL shims, stopped at the recorder so nothing reaches the real Mac.
  @MainActor
  @Suite("Platform shims", .serialized)
  struct PlatformShimTests {
    init() {
      SystemSideEffects.install()
      SystemSideEffects.reset()
    }

    @MainActor
    private final class CancelTarget: NSObject {
      var calls = 0
      @objc func cancel() { calls += 1 }
    }

    @Test("A slot mounts its initial content and swaps only when the child changes")
    func slotContent() {
      let first = NSTextField(labelWithString: "First")
      let slot = NativeSlot(content: first)
      #expect(slot.subviews == [first])
      slot.content = first
      #expect(slot.subviews == [first])
      let replacement = NSButton()
      slot.content = replacement
      #expect(slot.subviews == [replacement])
      slot.content = nil
      #expect(slot.subviews.isEmpty)
    }

    @Test("A native button and its cell expose and clear the same identifier")
    func buttonIdentifiers() {
      let button = NSButton()
      button.identify("test-action")
      #expect(button.accessibilityIdentifier() == "test-action")
      #expect(button.cell?.accessibilityIdentifier() == "test-action")
      button.identify(nil)
      #expect(button.cell?.accessibilityIdentifier() != "test-action")
    }

    @Test("Escape honors the sheet’s cancel action and its dismissal lock")
    func sheetCancellation() throws {
      let screen = OffscreenWindow(NSView(), width: 480, height: 320)
      defer { screen.close() }
      let target = CancelTarget()
      let context = NativeViewContext(view: screen.host)
      let handle = try #require(
        context.presentSheet("Test", size: CGSize(width: 300, height: 140)) { _ in
          let button = NSButton(
            title: "Cancel", target: target, action: #selector(CancelTarget.cancel))
          button.keyEquivalent = "\u{1b}"
          return button
        })
      defer { handle.dismiss() }
      let panel = try #require(screen.window.attachedSheet)
      let sheet = NativeViewContext(view: panel.contentView)
      sheet.setInteractiveDismissDisabled(true)
      panel.cancelOperation(nil)
      #expect(target.calls == 0)
      sheet.setInteractiveDismissDisabled(false)
      panel.cancelOperation(nil)
      #expect(target.calls == 1)
      #expect(screen.window.attachedSheet === panel)
    }

    @Test("Copying replaces what the clipboard held, and reads back")
    func copying() {
      #expect(Pasteboard.string == nil)
      Pasteboard.copy("first")
      Pasteboard.copy("second")
      #expect(Pasteboard.string == "second")
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "second")
    }

    @Test("Unicode and empty text survive the clipboard")
    func copyingOddText() {
      for text in ["", "👩‍👩‍👧‍👦", "line\nbreak", String(repeating: "W", count: 100_000)] {
        Pasteboard.copy(text)
        #expect(Pasteboard.string == text)
      }
    }

    @Test("Opening a URL hands exactly that URL to the system")
    func opening() async throws {
      let url = try #require(URL(string: "https://example.com/a?b=c"))
      try await ExternalURLOpener.open(url)
      #expect(SystemSideEffects.record.openedURLs == [url])
    }

    @Test("A refused URL names itself")
    func refusalText() throws {
      let url = try #require(URL(string: "nope://x"))
      #expect(PlatformError.cannotOpenURL(url).description.contains("nope://x"))
    }

  }

  @MainActor private final class Recorder {
    var values: [String] = []
    var releases = 0
  }

  private struct TestConfiguration: NativeControlConfiguration {
    typealias Control = NSTextField
    typealias Coordinator = Recorder
    let text: String
    let recorder: Recorder

    func makeCoordinator() -> Recorder { recorder }
    func makeControl(context: Context) -> NSTextField { NSTextField(labelWithString: text) }
    func refresh(_ control: NSTextField, context: Context) {
      control.stringValue = text
      control.isEnabled = context.environment.isEnabled
      context.coordinator.values.append(text)
    }
    func measure(_ limit: ControlSizeLimit, control: NSTextField, context: Context) -> CGSize? {
      CGSize(width: limit.width ?? 92, height: 24)
    }
    static func releaseControl(_ control: NSTextField, coordinator: Recorder) {
      coordinator.releases += 1
    }
  }

  extension PlatformShimTests {
    @Test("Updates preserve the editor and delegate, and release them exactly once")
    func controlLifetime() {
      let recorder = Recorder()
      let context = NativeViewContext()
      autoreleasepool {
        let host = TestConfiguration(text: "Before", recorder: recorder).makeView(in: context)
        let editor = host.control
        let next = TestConfiguration(text: "After", recorder: Recorder())
        host.apply(next, in: context.setting(\.isEnabled, false))
        #expect(host.control === editor)
        #expect(!editor.isEnabled)
        #expect(editor.stringValue == "After")
        #expect(host.context.coordinator === recorder)
        #expect(recorder.values == ["Before", "After"])
        #expect(host.preferredSize(in: .init(width: 145)) == CGSize(width: 145, height: 24))
        #expect(recorder.releases == 0)
      }
      #expect(recorder.releases == 1)
    }

    @Test("A window minimum has a constant-time answer even without a proposed width")
    func minimumLayout() {
      let minimum = CGSize(width: 100, height: 120)
      #expect(MinimumSizeLayout.size(for: .init(height: 98), minimum: minimum) == minimum)
      let larger = CGSize(width: 720, height: 620)
      #expect(MinimumSizeLayout.size(for: .init(larger), minimum: minimum) == larger)
    }

    @Test("A child field writes through without reverting other edits")
    func childValues() {
      var frame = CGRect(x: 1, y: 2, width: 3, height: 4)
      let value = NativeValue(get: { frame }, set: { frame = $0 })
      let origin = value.field(\.origin)
      frame.size.width = 5
      origin.value = CGPoint(x: 9, y: 7)
      #expect(frame == CGRect(x: 9, y: 7, width: 5, height: 4))
      let readOnly = NativeValue.constant(3)
      readOnly.value = 6
      #expect(readOnly.value == 3)
    }

    @Test("Window defaults and settings can be scoped to one child")
    func childContext() {
      enum Option: NativeContextKey {
        static let defaultValue = "shared"
      }
      let parent = NativeViewContext()
      var child = parent
      child[Option.self] = "child"
      #expect(parent[Option.self] == "shared")
      #expect(child[Option.self] == "child")
    }

    @Test("Reconnect offers retry on initial connection and passes through outside the notice")
    func reconnect() throws {
      var retries = 0
      let view = HostReconnectView(wasAttached: false) { retries += 1 }
      let screen = OffscreenWindow(view, width: 340, height: 130)
      defer { screen.close() }
      let retry = try #require(screen.allViews.compactMap { $0 as? NSButton }.first)
      #expect(!retry.isHiddenOrHasHiddenAncestor)
      #expect(view.hitTest(CGPoint(x: 8, y: 8)) == nil)
      try screen.clickControl(at: 0)
      #expect(retries == 1)
    }

    @Test("An attached host stays unobstructed during the reconnect grace period")
    func reconnectDelay() {
      let view = HostReconnectView(wasAttached: true) {}
      let screen = OffscreenWindow(view, width: 320, height: 180)
      defer { screen.close() }
      #expect(screen.controlFrames.isEmpty)
    }

    @Test("A retained loading caption follows its current operation")
    func progress() throws {
      let view = LoadingCaptionView(title: "Loading changes")
      let screen = OffscreenWindow(view, width: 300, height: 160)
      defer { screen.close() }
      let label = try #require(screen.allViews.compactMap { $0 as? NSTextField }.first)
      #expect(label.stringValue == view.title)
      view.title = "Loading history"
      #expect(label.stringValue == view.title)
      #expect(view.intrinsicContentSize.height > label.intrinsicContentSize.height)
      #expect(NativeViewContext(view: view).isDark)
    }
    @Test(
      "Hidden items consume no stack space and flexible items share the rest in either direction")
    func stack() {
      let stack = NativeStack(.horizontal, spacing: 4, insets: ContentInsets(5))
      let first = NSView()
      let hidden = NSView()
      hidden.isHidden = true
      let last = NSView()
      stack.append(first, fixed: 20)
      stack.append(hidden, fixed: 30)
      stack.append(last, share: 1)
      let bounds = CGRect(x: 0, y: 0, width: 110, height: 30)
      stack.arrange(in: bounds)
      #expect(first.frame.minX == 5)
      #expect(last.frame.width == 76)
      #expect(last.frame.maxX == 105)
      stack.userInterfaceLayoutDirection = .rightToLeft
      stack.arrange(in: bounds)
      #expect(first.frame.maxX == 105)
      #expect(last.frame.minX == 5)
      hidden.isHidden = false
      stack.arrange(in: bounds)
      #expect(last.frame.width == 42)
      let added = NSTextField(labelWithString: "A")
      stack.setViews([last, first, added])
      stack.arrange(in: bounds)
      #expect(unsafe hidden.superview == nil)
      #expect(unsafe added.superview === stack)
      #expect(last.frame.maxX == 105)
      #expect(first.frame.width == 20)
      #expect(first.frame.maxX == last.frame.minX - 4)
      #expect(added.frame.minX == 5)
    }

    @Test("A capped form measures wrapped text against the viewport and can replace its document")
    func scrollDocument() {
      let label = NSTextField(
        wrappingLabelWithString: String(repeating: "Wrap this sentence. ", count: 20))
      let stack = NativeStack(views: [label])
      let narrow = stack.contentSizeThatFits(width: 140)
      let wide = stack.contentSizeThatFits(width: 440)
      #expect(narrow.height > wide.height)
      let pane = NativeScrollPane(content: stack, maximumHeight: 64)
      #expect(pane.contentSizeThatFits(width: 140).height == 64)
      pane.arrange(in: CGRect(x: 0, y: 0, width: 140, height: 64))
      #expect(stack.frame.height >= narrow.height)
      let short = NSTextField(labelWithString: "Done")
      pane.replaceContent(short)
      #expect(pane.contentSizeThatFits(width: 140).height < 64)
      #expect(unsafe stack.superview == nil)
    }

    @Test("A native sheet protects pending changes and Done completes the dismissal only once")
    func sheetDone() throws {
      let anchor = NSView()
      let screen = OffscreenWindow(anchor, width: 420, height: 360)
      defer { screen.close() }
      let owner = NativeViewContext(view: anchor)
      var completionCount = 0
      var presented: NativeViewContext?
      let sheet = owner.presentSheet(
        "Details", size: CGSize(width: 320, height: 200),
        onDismiss: { completionCount += 1 },
        content: { context in
          presented = context
          context.setInteractiveDismissDisabled(true)
          return NSTextField(labelWithString: "Pending")
        })
      let handle = try #require(sheet)
      defer { handle.dismiss() }
      let context = try #require(presented)
      let panel = try #require(screen.window.attachedSheet)
      let controls = panel.contentView?.subviews.first?.subviews.last?.subviews
      let done = try #require(controls?.compactMap { $0 as? NSButton }.first)
      #expect(!done.isEnabled)
      panel.cancelOperation(nil)
      #expect(screen.window.attachedSheet === panel)
      context.setInteractiveDismissDisabled(false)
      #expect(done.isEnabled)
      done.performClick(nil)
      handle.dismiss()
      screen.settle(0.35)
      #expect(screen.window.attachedSheet == nil)
      #expect(completionCount == 1)
    }

    @Test("A detached presentation never falls through to an unrelated window")
    func detachedPresentation() {
      let anchor = NSView()
      let context = NativeViewContext(view: anchor)
      var madeView = false
      let handle = context.presentSheet("Edit") { _ in
        madeView = true
        return NSView()
      }
      #expect(handle == nil)
      #expect(!madeView)
    }
  }
#endif
