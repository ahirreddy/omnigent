#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentPlatform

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
      (control.stringValue, control.isEnabled) = (text, context.environment.isEnabled)
      context.coordinator.values.append(text)
    }
    func measure(_ limit: ControlSizeLimit, control: NSTextField, context: Context) -> CGSize? {
      CGSize(width: limit.width ?? 92, height: 24)
    }
    static func releaseControl(_ control: NSTextField, coordinator: Recorder) {
      coordinator.releases += 1
    }
  }

  @MainActor @Suite(.serialized) struct PlatformShimTests {
    init() {
      SystemSideEffects.install()
      SystemSideEffects.reset()
    }
    private final class CancelTarget: NSObject {
      var calls = 0
      @objc func cancel() { calls += 1 }
    }
    private func withWin(
      _ view: NSView, _ width: CGFloat = 340, _ height: CGFloat = 180,
      _ body: (OffscreenWindow<NSView>) throws -> Void
    ) throws {
      let win = OffscreenWindow(view, width: width, height: height)
      defer { win.close() }
      try body(win)
    }

    @Test func coreShimsAndLifetime() async throws {
      let (first, rep, btn) = (NSTextField(labelWithString: "First"), NSButton(), NSButton())
      let slot = NativeSlot(content: first)
      slot.content = first
      let hadFirst = slot.subviews == [first]
      slot.content = rep
      let hadRep = slot.subviews == [rep]
      slot.content = nil
      btn.identify("act")
      let setID =
        btn.accessibilityIdentifier() == "act" && btn.cell?.accessibilityIdentifier() == "act"
      btn.identify(nil)
      let emptyPB = Pasteboard.string == nil
      for txt in ["", "👩‍👩‍👧‍👦", "line\nbreak", "second"] {
        Pasteboard.copy(txt)
        #expect(Pasteboard.string == txt)
      }
      let link = try #require(URL(string: "https://example.com/a?b=c"))
      try await ExternalURLOpener.open(link)
      let bad = try #require(URL(string: "nope://x"))
      #expect(hadFirst && hadRep && slot.subviews.isEmpty && setID && emptyPB)
      #expect(btn.cell?.accessibilityIdentifier() != "act")
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "second")
      #expect(SystemSideEffects.record.openedURLs == [link])
      #expect(PlatformError.cannotOpenURL(bad).description.contains("nope://x"))
      let (rec, ctx) = (Recorder(), NativeViewContext())
      autoreleasepool {
        let host = TestConfiguration(text: "Before", recorder: rec).makeView(in: ctx)
        let editor = host.control
        host.apply(
          TestConfiguration(text: "After", recorder: Recorder()),
          in: ctx.setting(\.isEnabled, false))
        #expect(host.control === editor && !editor.isEnabled && editor.stringValue == "After")
        #expect(host.context.coordinator === rec && rec.values == ["Before", "After"])
        #expect(host.preferredSize(in: .init(width: 145)) == CGSize(width: 145, height: 24))
      }
      let (minSz, bigSz) = (CGSize(width: 100, height: 120), CGSize(width: 720, height: 620))
      var frame = CGRect(x: 1, y: 2, width: 3, height: 4)
      let orig = NativeValue(get: { frame }, set: { frame = $0 }).field(\.origin)
      frame.size.width = 5
      orig.value = CGPoint(x: 9, y: 7)
      let readOnly = NativeValue.constant(3)
      readOnly.value = 6
      enum Option: NativeContextKey { static let defaultValue = "shared" }
      var child = ctx
      child[Option.self] = "child"
      #expect(
        rec.releases == 1 && MinimumSizeLayout.size(for: .init(bigSz), minimum: minSz) == bigSz)
      #expect(MinimumSizeLayout.size(for: .init(height: 98), minimum: minSz) == minSz)
      #expect(frame == CGRect(x: 9, y: 7, width: 5, height: 4) && readOnly.value == 3)
      #expect(ctx[Option.self] == "shared" && child[Option.self] == "child")
    }

    @Test func viewsLayoutAndSheets() throws {
      var retries = 0
      try withWin(HostReconnectView(wasAttached: false) { retries += 1 }) {
        try $0.clickControl(at: 0)
      }
      let load = LoadingCaptionView(title: "Loading")
      try withWin(load) { win in
        let cap = try #require(win.allViews.compactMap { $0 as? NSTextField }.first)
        load.title = "History"
        #expect(
          retries == 1 && cap.stringValue == "History" && NativeViewContext(view: load).isDark)
        #expect(load.intrinsicContentSize.height > cap.intrinsicContentSize.height)
      }
      let stk = NativeStack(.horizontal, spacing: 4, insets: ContentInsets(5))
      let (first, hid, last) = (NSView(), NSView(), NSView())
      hid.isHidden = true
      stk.append(first, fixed: 20)
      stk.append(hid, fixed: 30)
      stk.append(last, share: 1)
      let box = CGRect(x: 0, y: 0, width: 110, height: 30)
      stk.arrange(in: box)
      let ltrOK = first.frame.minX == 5 && last.frame.width == 76 && last.frame.maxX == 105
      stk.userInterfaceLayoutDirection = .rightToLeft
      stk.arrange(in: box)
      let rtlOK = first.frame.maxX == 105 && last.frame.minX == 5
      hid.isHidden = false
      stk.arrange(in: box)
      let unhidW = last.frame.width
      let add = NSTextField(labelWithString: "A")
      stk.setViews([last, first, add])
      stk.arrange(in: box)
      let hidDetached = unsafe hid.superview == nil
      #expect(ltrOK && rtlOK && unhidW == 42 && hidDetached)
      #expect(unsafe add.superview === stk && last.frame.maxX == 105 && first.frame.width == 20)
      #expect(first.frame.maxX == last.frame.minX - 4 && add.frame.minX == 5)
      let wrapped = NSTextField(
        wrappingLabelWithString: String(repeating: "Wrap this sentence. ", count: 20))
      let doc = NativeStack(views: [wrapped])
      let narrow = doc.contentSizeThatFits(width: 140)
      let pane = NativeScrollPane(content: doc, maximumHeight: 64)
      let cappedH = pane.contentSizeThatFits(width: 140).height
      pane.arrange(in: CGRect(x: 0, y: 0, width: 140, height: 64))
      let docH = doc.frame.height
      pane.replaceContent(NSTextField(labelWithString: "Done"))
      #expect(narrow.height > doc.contentSizeThatFits(width: 440).height && cappedH == 64)
      #expect(docH >= narrow.height && pane.contentSizeThatFits(width: 140).height < 64)
      #expect(unsafe doc.superview == nil)
      try withWin(NSView(), 480, 360) { win in
        let tgt = CancelTarget()
        var dismissals = 0
        var presented: NativeViewContext?
        let sheetHandle = NativeViewContext(view: win.host).presentSheet(
          "Details", size: CGSize(width: 320, height: 200), onDismiss: { dismissals += 1 },
          content: { ctx in
            presented = ctx
            ctx.setInteractiveDismissDisabled(true)
            let btn = NSButton(
              title: "Cancel", target: tgt, action: #selector(CancelTarget.cancel))
            btn.keyEquivalent = "\u{1b}"
            return btn
          })
        let hnd = try #require(sheetHandle)
        defer { hnd.dismiss() }
        let (ctx, pnl) = (try #require(presented), try #require(win.window.attachedSheet))
        let done = try #require(
          pnl.contentView?.subviews.first?.subviews.last?.subviews
            .compactMap { $0 as? NSButton }.first)
        pnl.cancelOperation(nil)
        let locked = tgt.calls == 0 && !done.isEnabled && win.window.attachedSheet === pnl
        ctx.setInteractiveDismissDisabled(false)
        pnl.cancelOperation(nil)
        let unlocked = tgt.calls == 1 && done.isEnabled && win.window.attachedSheet === pnl
        done.performClick(nil)
        hnd.dismiss()
        win.settle(0.35)
        var built = false
        let det = NativeViewContext(view: NSView()).presentSheet("Edit") { _ in
          built = true
          return NSView()
        }
        #expect(locked && unlocked && win.window.attachedSheet == nil && dismissals == 1)
        #expect(det == nil && !built)
      }
    }
  }
#endif
