// swiftlint:disable legacy_objc_type
#if os(macOS)
  public import AppKit
  import ObjectiveC
  import os

  /// Intercepts clipboard, browser, panels, alerts, windows and quitting for tests.
  public enum SystemSideEffects {
    /// What product code tried to do.
    public struct Record: Equatable, Sendable {
      /// URLs and applications it tried to open.
      public var openedURLs: [URL] = []
      /// Titles of the windows it tried to show.
      public var shownWindowTitles: [String] = []
      /// Messages of the alerts it tried to show.
      public var alertMessages: [String] = []
      /// Messages of alerts that offered a suppression checkbox.
      public var suppressibleAlertMessages: [String] = []
      /// How many open or save panels it tried to show.
      public var panelCount = 0
    }
    private typealias OpenedHandler = @convention(block) (NSRunningApplication?, NSError?) -> Void
    private typealias ResponseHandler = @convention(block) (Int) -> Void
    private typealias AlertSheet =
      @convention(c) (NSAlert, Selector, NSWindow?, ResponseHandler?) -> Void
    private typealias WindowInit =
      @convention(c) (NSWindow, Selector, NSRect, UInt, UInt, Bool) -> NSWindow
    private typealias SetAlpha = @convention(c) (NSWindow, Selector, CGFloat) -> Void
    private typealias MenuPopUp =
      @convention(c) (NSMenu, Selector, NSMenuItem?, NSPoint, NSView?) -> Bool
    private typealias PanelSheet =
      @convention(c) (NSSavePanel, Selector, NSWindow?, ResponseHandler?) -> Void
    private typealias PanelURL = @convention(c) (NSSavePanel, Selector) -> NSURL?
    private struct State {
      var record = Record()
      var alertResponse = NSApplication.ModalResponse.alertFirstButtonReturn
      var panelResponse = NSApplication.ModalResponse.cancel
      var panelURL: URL?
      var (opensFail, showsAlertSheets, ticksSuppression) = (false, false, false)
      var menuChoice: String?
    }
    private final class WindowAnswer: Sendable {
      let (alert, panel): (NSApplication.ModalResponse, NSApplication.ModalResponse)
      init(alert: NSApplication.ModalResponse, panel: NSApplication.ModalResponse) {
        (self.alert, self.panel) = (alert, panel)
      }
    }
    private static let state = OSAllocatedUnfairLock(initialState: State())
    private static let installed = OSAllocatedUnfairLock(initialState: false)
    private nonisolated(unsafe) static var origWinInit: IMP?
    private nonisolated(unsafe) static var origSetAlpha: IMP?
    private nonisolated(unsafe) static var origPanelURL: IMP?
    private nonisolated(unsafe) static var origAlertSheet: IMP?
    private nonisolated(unsafe) static let answerKey = UnsafeMutableRawPointer.allocate(
      byteCount: 1, alignment: 1)
    static let menuIntercepted = Notification.Name("OmnigentViewTesting.menuIntercepted")
    /// A private clipboard standing in for `NSPasteboard.general`, unique to this process.
    public static var pasteboard: NSPasteboard {
      NSPasteboard(name: NSPasteboard.Name("OmnigentViewTesting-\(getpid())"))
    }
    /// Everything recorded since the last `reset()`.
    public static var record: Record { state.withLock { $0.record } }
    /// Clears recorded side effects, the private clipboard and default answers.
    public static func reset() {
      _ = (state.withLock { $0 = State() }, pasteboard.clearContents())
    }
    /// Sets how alerts, panels, and workspace opens answer until the next `reset()`.
    public static func answer(
      alert: NSApplication.ModalResponse = .alertFirstButtonReturn,
      panel: NSApplication.ModalResponse = .cancel, panelURL: URL? = nil, opensFail: Bool = false,
      ticksSuppression: Bool = false
    ) {
      state.withLock {
        ($0.alertResponse, $0.panelResponse, $0.panelURL, $0.opensFail, $0.ticksSuppression) = (
          alert, panel, panelURL, opensFail, ticksSuppression
        )
      }
    }
    /// Makes an alert sheet open for real on its window until the next `reset()`.
    public static func showAlertSheets() { state.withLock { $0.showsAlertSheets = true } }
    /// Makes a popped-up menu choose its item titled `title` until the next `reset()`.
    public static func chooseFromMenus(_ title: String) { state.withLock { $0.menuChoice = title } }
    /// Sets per-window alert and panel sheet responses that outlast `reset()`.
    @MainActor public static func answer(
      alert: NSApplication.ModalResponse = .alertFirstButtonReturn,
      panel: NSApplication.ModalResponse = .cancel, for window: NSWindow
    ) {
      unsafe objc_setAssociatedObject(
        window, answerKey, WindowAnswer(alert: alert, panel: panel),
        .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
    /// Replaces the system entry points for this process, once.
    public static func install() {
      guard
        installed.withLock({ flag in
          defer { flag = true }
          return !flag
        })
      else { return }
      atexit { Self.endRunIfEarly(callStack: Thread.callStackSymbols) }
      requireShield(isRequested: RunnerLoopShield.isRequested)
      let general: @convention(c) (AnyClass, Selector) -> NSPasteboard = { _, _ in Self.pasteboard }
      replace(NSPasteboard.self, "generalPasteboard", isClassMethod: true, with: general)
      _ = (installWorkspace(), installPanels(), installAlerts(), installAppAndWindows())
    }
    private static func note(_ change: (inout Record) -> Void) {
      state.withLockUnchecked { change(&$0.record) }
    }
    private static func failRun(_ message: String) -> Never {
      _ = (FileHandle.standardError.write(Data("\(message)\n".utf8)), exit(70))
    }
    static func requireShield(isRequested: Bool) {
      guard isRequested else { failRun("The runner loop shield didn't start.") }
    }
    static func method(_ owner: AnyClass, _ name: String, isClassMethod: Bool = false) -> Method {
      let sel = NSSelectorFromString(name)
      let found =
        unsafe isClassMethod
        ? class_getClassMethod(owner, sel) : class_getInstanceMethod(owner, sel)
      guard let found = unsafe found else { failRun("SystemSideEffects: \(owner) has no \(name)") }
      return unsafe found
    }
    private static func replace<Fn>(
      _ owner: AnyClass, _ name: String, isClassMethod: Bool = false, with impl: Fn
    ) {
      let found = unsafe method(owner, name, isClassMethod: isClassMethod)
      unsafe method_setImplementation(found, unsafeBitCast(impl, to: IMP.self))
    }
    private static func swap<Fn>(_ owner: AnyClass, _ name: String, with impl: Fn) -> IMP {
      unsafe method_setImplementation(method(owner, name), unsafeBitCast(impl, to: IMP.self))
    }
    private static func installWorkspace() {
      let open: @convention(c) (NSWorkspace, Selector, NSURL) -> Bool = { _, _, url in
        Self.note { $0.openedURLs.append(url as URL) }
        return true
      }
      let openCfg:
        @convention(c) (NSWorkspace, Selector, NSURL, NSWorkspace.OpenConfiguration, OpenedHandler?)
          -> Void = { _, _, url, _, done in
            Self.note { $0.openedURLs.append(url as URL) }
            guard !Self.state.withLock({ $0.opensFail }) else {
              done?(nil, NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError))
              return
            }
            done?(NSRunningApplication.current, nil)
          }
      let openWith:
        @convention(c) (
          NSWorkspace, Selector, NSArray, NSURL, NSWorkspace.OpenConfiguration, OpenedHandler?
        ) -> Void = { _, _, urls, app, _, done in
          Self.note {
            $0.openedURLs.append(contentsOf: urls.compactMap { $0 as? URL })
            $0.openedURLs.append(app as URL)
          }
          done?(NSRunningApplication.current, nil)
        }
      let reveal: @convention(c) (NSWorkspace, Selector, NSArray) -> Void = { _, _, _ in }
      replace(NSWorkspace.self, "openURL:", with: open)
      for sel in [
        "openURL:configuration:completionHandler:",
        "openApplicationAtURL:configuration:completionHandler:",
      ] { replace(NSWorkspace.self, sel, with: openCfg) }
      replace(
        NSWorkspace.self, "openURLs:withApplicationAtURL:configuration:completionHandler:",
        with: openWith)
      replace(NSWorkspace.self, "activateFileViewerSelectingURLs:", with: reveal)
    }
    private static func installAlerts() {
      let run: @convention(c) (NSAlert, Selector) -> Int = { alert, _ in
        Self.noteAlert(alert)
        return Self.state.withLock { $0.alertResponse.rawValue }
      }
      let sheet: AlertSheet = { alert, sel, win, done in
        Self.noteAlert(alert)
        if Self.state.withLock({ $0.showsAlertSheets }), let orig = unsafe Self.origAlertSheet {
          return unsafe unsafeBitCast(orig, to: AlertSheet.self)(alert, sel, win, done)
        }
        done?(
          (Self.windowAnswer(for: win)?.alert ?? Self.state.withLock { $0.alertResponse }).rawValue)
      }
      replace(NSAlert.self, "runModal", with: run)
      unsafe origAlertSheet = swap(
        NSAlert.self, "beginSheetModalForWindow:completionHandler:", with: sheet)
    }
    private static func noteAlert(_ alert: NSAlert) {
      let tick = state.withLock { $0.ticksSuppression }
      let (msg, suppress) = MainActor.assumeIsolated {
        if tick, alert.showsSuppressionButton { alert.suppressionButton?.performClick(nil) }
        return (alert.messageText, alert.showsSuppressionButton)
      }
      note {
        $0.alertMessages.append(msg)
        if suppress { $0.suppressibleAlertMessages.append(msg) }
      }
    }
    private static func installAppAndWindows() {
      let isActive: @convention(c) (NSApplication, Selector) -> Bool = { _, _ in true }
      let noOpObj: @convention(c) (NSApplication, Selector, AnyObject?) -> Void = { _, _, _ in }
      let noOp: @convention(c) (NSApplication, Selector) -> Void = { _, _ in }
      let noOpBool: @convention(c) (NSApplication, Selector, Bool) -> Void = { _, _, _ in }
      let show: @convention(c) (NSWindow, Selector, AnyObject?) -> Void = { win, _, _ in
        let title = MainActor.assumeIsolated { win.title }
        Self.note { $0.shownWindowTitles.append(title) }
      }
      let popUp: MenuPopUp = { menu, _, _, _, view in
        nonisolated(unsafe) let opened = menu
        MainActor.assumeIsolated {
          if let win = unsafe view?.window {
            NotificationCenter.default.post(
              name: Self.menuIntercepted, object: win, userInfo: ["menu": unsafe opened])
          }
        }
        return Self.state.withLock({ $0.menuChoice }).map { Self.choose($0, in: menu) } ?? false
      }
      let makeInvisible: WindowInit = { win, sel, frame, style, back, deferred in
        let made = unsafe unsafeBitCast(Self.origWinInit, to: WindowInit.self)(
          win, sel, frame, style, back, deferred)
        MainActor.assumeIsolated {
          (made.alphaValue, made.ignoresMouseEvents, made.animationBehavior) = (0, true, .none)
        }
        return made
      }
      let keepZero: SetAlpha = { win, sel, _ in
        unsafe unsafeBitCast(Self.origSetAlpha, to: SetAlpha.self)(win, sel, 0)
      }
      replace(NSApplication.self, "isActive", with: isActive)
      replace(NSApplication.self, "terminate:", with: noOpObj)
      replace(NSApplication.self, "activate", with: noOp)
      replace(NSApplication.self, "activateIgnoringOtherApps:", with: noOpBool)
      for sel in ["makeKeyAndOrderFront:", "orderFront:"] {
        replace(NSWindow.self, sel, with: show)
      }
      replace(NSMenu.self, "popUpMenuPositioningItem:atLocation:inView:", with: popUp)
      unsafe origWinInit = swap(
        NSWindow.self, "initWithContentRect:styleMask:backing:defer:", with: makeInvisible)
      unsafe origSetAlpha = swap(NSWindow.self, "setAlphaValue:", with: keepZero)
    }
    private static func installPanels() {
      let run: @convention(c) (NSSavePanel, Selector) -> Int = { _, _ in
        Self.note { $0.panelCount += 1 }
        return Self.state.withLock { $0.panelResponse.rawValue }
      }
      let sheet: PanelSheet = { _, _, win, done in
        Self.note { $0.panelCount += 1 }
        done?(
          (Self.windowAnswer(for: win)?.panel ?? Self.state.withLock { $0.panelResponse }).rawValue)
      }
      let begin: @convention(c) (NSSavePanel, Selector, ResponseHandler?) -> Void = { _, _, done in
        Self.note { $0.panelCount += 1 }
        done?(Self.state.withLock { $0.panelResponse.rawValue })
      }
      let chosen: PanelURL = { panel, sel in
        if let url = Self.state.withLock({ $0.panelURL }) { return url as NSURL }
        guard let imp = unsafe Self.origPanelURL else { return nil }
        return unsafe unsafeBitCast(imp, to: PanelURL.self)(panel, sel)
      }
      let urls: @convention(c) (NSOpenPanel, Selector) -> NSArray = { _, _ in
        (Self.state.withLock { $0.panelURL }.map { [$0 as NSURL] } ?? []) as NSArray
      }
      replace(NSSavePanel.self, "runModal", with: run)
      replace(NSOpenPanel.self, "runModal", with: run)
      replace(NSSavePanel.self, "beginSheetModalForWindow:completionHandler:", with: sheet)
      replace(NSSavePanel.self, "beginWithCompletionHandler:", with: begin)
      unsafe origPanelURL = swap(NSSavePanel.self, "URL", with: chosen)
      replace(NSOpenPanel.self, "URLs", with: urls)
    }
    private static func choose(_ title: String, in menu: NSMenu) -> Bool {
      nonisolated(unsafe) let opened = menu
      return MainActor.assumeIsolated {
        var pending = [unsafe opened]
        while let next = pending.popLast() {
          if let idx = next.items.firstIndex(where: { $0.title == title }) {
            next.performActionForItem(at: idx)
            return true
          }
          pending.append(contentsOf: next.items.compactMap(\.submenu))
        }
        return false
      }
    }
    private static func windowAnswer(for window: NSWindow?) -> WindowAnswer? {
      MainActor.assumeIsolated {
        var cur = window
        while let cand = cur {
          if let ans = unsafe objc_getAssociatedObject(cand, answerKey) as? WindowAnswer {
            return ans
          }
          cur = cand.sheetParent
        }
        return nil
      }
    }
    static func endsRunEarly(callStack: [String]) -> Bool {
      callStack.contains { $0.contains("swift_task_asyncMainDrainQueue") }
        && !callStack.contains { $0.contains("SwiftPMGeneratedTestRunner") }
    }
    static func endRunIfEarly(callStack: [String]) {
      guard endsRunEarly(callStack: callStack) else { return }
      // coverage:off
      FileHandle.standardError.write(
        Data("FALSE PASS: the test runner's run loop stopped mid-run. Failing the run.\n".utf8))
      _exit(70)
    }
    // coverage:on
  }
#endif  // swiftlint:enable legacy_objc_type
