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
    typealias ResponseHandler = @convention(block) (Int) -> Void
    private typealias OpenConfigured =
      @convention(c) (NSWorkspace, Selector, NSURL, NSWorkspace.OpenConfiguration, OpenedHandler?)
      -> Void
    private typealias OpenWith =
      @convention(c) (
        NSWorkspace, Selector, NSArray, NSURL, NSWorkspace.OpenConfiguration, OpenedHandler?
      ) -> Void
    private typealias AlertSheet =
      @convention(c) (NSAlert, Selector, NSWindow?, ResponseHandler?) -> Void
    private typealias WindowInit =
      @convention(c) (NSWindow, Selector, NSRect, UInt, UInt, Bool) -> NSWindow
    private typealias SetAlpha = @convention(c) (NSWindow, Selector, CGFloat) -> Void
    private typealias MenuPopUp =
      @convention(c) (NSMenu, Selector, NSMenuItem?, NSPoint, NSView?) -> Bool
    struct State {
      var record = Record()
      var alertResponse = NSApplication.ModalResponse.alertFirstButtonReturn
      var panelResponse = NSApplication.ModalResponse.cancel
      var panelURL: URL?
      var opensFail = false
      var showsAlertSheets = false
      var menuChoice: String?
      var ticksSuppression = false
    }
    static let state = OSAllocatedUnfairLock(initialState: State())
    private nonisolated(unsafe) static var originalWindowInit: IMP?
    private nonisolated(unsafe) static var originalSetAlpha: IMP?
    nonisolated(unsafe) static var originalPanelURL: IMP?
    private nonisolated(unsafe) static var originalAlertSheet: IMP?
    private static let installation = OSAllocatedUnfairLock(initialState: false)
    static let menuIntercepted = Notification.Name("OmnigentViewTesting.menuIntercepted")
    /// A private clipboard standing in for `NSPasteboard.general`, unique to this process.
    public static var pasteboard: NSPasteboard {
      NSPasteboard(name: NSPasteboard.Name("OmnigentViewTesting-\(getpid())"))
    }
    /// Everything recorded since the last `reset()`.
    public static var record: Record { state.withLock { $0.record } }
    /// Clears recorded side effects, the private clipboard and default answers.
    public static func reset() {
      state.withLock { $0 = State() }
      pasteboard.clearContents()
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
    /// Replaces the system entry points for this process, once.
    public static func install() {
      guard
        installation.withLock({ installed in
          defer { installed = true }
          return !installed
        })
      else { return }
      atexit { Self.endRunIfEarly(callStack: Thread.callStackSymbols) }
      requireShield(isRequested: RunnerLoopShield.isRequested)
      let general: @convention(c) (AnyClass, Selector) -> NSPasteboard = { _, _ in Self.pasteboard }
      replace(NSPasteboard.self, "generalPasteboard", isClassMethod: true, with: general)
      _ = (installWorkspace(), installPanels(), installAlerts(), installApplication())
      _ = (installWindowsAndMenus(), installInvisibleWindows())
    }
    static func note(_ change: (inout Record) -> Void) {
      state.withLockUnchecked { change(&$0.record) }
    }
    static func failRun(_ message: String) -> Never {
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
    static func replace<Function>(
      _ owner: AnyClass, _ name: String, isClassMethod: Bool = false, with function: Function
    ) {
      let found = unsafe method(owner, name, isClassMethod: isClassMethod)
      unsafe method_setImplementation(found, unsafeBitCast(function, to: IMP.self))
    }
    private static func installWorkspace() {
      let open: @convention(c) (NSWorkspace, Selector, NSURL) -> Bool = { _, _, url in
        Self.note { $0.openedURLs.append(url as URL) }
        return true
      }
      let openConfigured: OpenConfigured = { _, _, url, _, done in
        Self.note { $0.openedURLs.append(url as URL) }
        guard !Self.state.withLock({ $0.opensFail }) else {
          done?(nil, NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError))
          return
        }
        done?(NSRunningApplication.current, nil)
      }
      let openWith: OpenWith = { _, _, urls, application, _, done in
        Self.note {
          $0.openedURLs.append(contentsOf: urls.compactMap { $0 as? URL })
          $0.openedURLs.append(application as URL)
        }
        done?(NSRunningApplication.current, nil)
      }
      let reveal: @convention(c) (NSWorkspace, Selector, NSArray) -> Void = { _, _, _ in }
      replace(NSWorkspace.self, "openURL:", with: open)
      for sel in [
        "openURL:configuration:completionHandler:",
        "openApplicationAtURL:configuration:completionHandler:",
      ] { replace(NSWorkspace.self, sel, with: openConfigured) }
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
      let sheet: AlertSheet = { alert, selector, window, done in
        Self.noteAlert(alert)
        if Self.state.withLock({ $0.showsAlertSheets }),
          let original = unsafe Self.originalAlertSheet
        {
          unsafe unsafeBitCast(original, to: AlertSheet.self)(alert, selector, window, done)
          return
        }
        done?(Self.alertResponse(for: window).rawValue)
      }
      replace(NSAlert.self, "runModal", with: run)
      let present = unsafe method(NSAlert.self, "beginSheetModalForWindow:completionHandler:")
      unsafe originalAlertSheet = method_setImplementation(
        present, unsafeBitCast(sheet, to: IMP.self))
    }
    private static func noteAlert(_ alert: NSAlert) {
      let ticksSuppression = state.withLock { $0.ticksSuppression }
      let (message, isSuppressible) = MainActor.assumeIsolated {
        if ticksSuppression, alert.showsSuppressionButton {
          alert.suppressionButton?.performClick(nil)
        }
        return (alert.messageText, alert.showsSuppressionButton)
      }
      note {
        $0.alertMessages.append(message)
        if isSuppressible { $0.suppressibleAlertMessages.append(message) }
      }
    }
    private static func installApplication() {
      let isActive: @convention(c) (NSApplication, Selector) -> Bool = { _, _ in true }
      let noOpObject: @convention(c) (NSApplication, Selector, AnyObject?) -> Void = { _, _, _ in }
      let noOp: @convention(c) (NSApplication, Selector) -> Void = { _, _ in }
      let noOpBool: @convention(c) (NSApplication, Selector, Bool) -> Void = { _, _, _ in }
      replace(NSApplication.self, "isActive", with: isActive)
      replace(NSApplication.self, "terminate:", with: noOpObject)
      replace(NSApplication.self, "activate", with: noOp)
      replace(NSApplication.self, "activateIgnoringOtherApps:", with: noOpBool)
    }
    private static func installWindowsAndMenus() {
      let show: @convention(c) (NSWindow, Selector, AnyObject?) -> Void = { window, _, _ in
        let title = MainActor.assumeIsolated { window.title }
        Self.note { $0.shownWindowTitles.append(title) }
      }
      let popUp: MenuPopUp = { menu, _, _, _, view in
        nonisolated(unsafe) let opened = menu
        MainActor.assumeIsolated {
          if let window = unsafe view?.window {
            NotificationCenter.default.post(
              name: Self.menuIntercepted, object: window, userInfo: ["menu": unsafe opened])
          }
        }
        return Self.state.withLock({ $0.menuChoice }).map { Self.choose($0, in: menu) } ?? false
      }
      for sel in ["makeKeyAndOrderFront:", "orderFront:"] {
        replace(NSWindow.self, sel, with: show)
      }
      replace(NSMenu.self, "popUpMenuPositioningItem:atLocation:inView:", with: popUp)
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
    private static func installInvisibleWindows() {
      let create = unsafe method(NSWindow.self, "initWithContentRect:styleMask:backing:defer:")
      unsafe originalWindowInit = method_getImplementation(create)
      let makeInvisible: WindowInit = { window, selector, frame, style, backing, deferred in
        let created = unsafe unsafeBitCast(Self.originalWindowInit, to: WindowInit.self)(
          window, selector, frame, style, backing, deferred)
        MainActor.assumeIsolated {
          (created.alphaValue, created.ignoresMouseEvents, created.animationBehavior) = (
            0, true, .none
          )
        }
        return created
      }
      unsafe method_setImplementation(create, unsafeBitCast(makeInvisible, to: IMP.self))
      let setAlpha = unsafe method(NSWindow.self, "setAlphaValue:")
      unsafe originalSetAlpha = method_getImplementation(setAlpha)
      let keepTransparent: SetAlpha = { window, selector, _ in
        unsafe unsafeBitCast(Self.originalSetAlpha, to: SetAlpha.self)(window, selector, 0)
      }
      unsafe method_setImplementation(setAlpha, unsafeBitCast(keepTransparent, to: IMP.self))
    }
  }
  extension SystemSideEffects {
    private typealias PanelSheet =
      @convention(c) (NSSavePanel, Selector, NSWindow?, ResponseHandler?) -> Void
    private typealias PanelURL = @convention(c) (NSSavePanel, Selector) -> NSURL?
    /// Makes an alert sheet open for real on its window until the next `reset()`.
    public static func showAlertSheets() { state.withLock { $0.showsAlertSheets = true } }
    /// Makes a popped-up menu choose its item titled `title` until the next `reset()`.
    public static func chooseFromMenus(_ title: String) { state.withLock { $0.menuChoice = title } }
    static func choose(_ title: String, in menu: NSMenu) -> Bool {
      nonisolated(unsafe) let opened = menu
      return MainActor.assumeIsolated {
        var pending = [unsafe opened]
        while let next = pending.popLast() {
          if let index = next.items.firstIndex(where: { $0.title == title }) {
            next.performActionForItem(at: index)
            return true
          }
          pending.append(contentsOf: next.items.compactMap(\.submenu))
        }
        return false
      }
    }
    static func installPanels() {
      let run: @convention(c) (NSSavePanel, Selector) -> Int = { _, _ in
        Self.note { $0.panelCount += 1 }
        return Self.state.withLock { $0.panelResponse.rawValue }
      }
      let sheet: PanelSheet = { _, _, window, done in
        Self.note { $0.panelCount += 1 }
        done?(Self.panelResponse(for: window).rawValue)
      }
      let begin: @convention(c) (NSSavePanel, Selector, ResponseHandler?) -> Void = { _, _, done in
        Self.note { $0.panelCount += 1 }
        done?(Self.state.withLock { $0.panelResponse.rawValue })
      }
      let chosenURLs: @convention(c) (NSOpenPanel, Selector) -> NSArray = { _, _ in
        (Self.state.withLock { $0.panelURL }.map { [$0 as NSURL] } ?? []) as NSArray
      }
      replace(NSSavePanel.self, "runModal", with: run)
      replace(NSOpenPanel.self, "runModal", with: run)
      replace(NSSavePanel.self, "beginSheetModalForWindow:completionHandler:", with: sheet)
      replace(NSSavePanel.self, "beginWithCompletionHandler:", with: begin)
      let saveMethod = unsafe method(NSSavePanel.self, "URL")
      let chosen: PanelURL = { panel, selector in
        if let url = Self.state.withLock({ $0.panelURL }) { return url as NSURL }
        guard let imp = unsafe Self.originalPanelURL else { return nil }
        return unsafe unsafeBitCast(imp, to: PanelURL.self)(panel, selector)
      }
      unsafe originalPanelURL = unsafe method_setImplementation(
        saveMethod, unsafe unsafeBitCast(chosen, to: IMP.self))
      replace(NSOpenPanel.self, "URLs", with: chosenURLs)
    }
    final class WindowAnswer: Sendable {
      let alert: NSApplication.ModalResponse
      let panel: NSApplication.ModalResponse
      init(alert: NSApplication.ModalResponse, panel: NSApplication.ModalResponse) {
        (self.alert, self.panel) = (alert, panel)
      }
    }
    private nonisolated(unsafe) static let answerKey = UnsafeMutableRawPointer.allocate(
      byteCount: 1, alignment: 1)
    /// Sets per-window alert and panel sheet responses that outlast `reset()`.
    @MainActor public static func answer(
      alert: NSApplication.ModalResponse = .alertFirstButtonReturn,
      panel: NSApplication.ModalResponse = .cancel, for window: NSWindow
    ) {
      unsafe objc_setAssociatedObject(
        window, answerKey, WindowAnswer(alert: alert, panel: panel),
        .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
    static func windowAnswer(for window: NSWindow?) -> WindowAnswer? {
      MainActor.assumeIsolated {
        var current = window
        while let candidate = current {
          if let answer = unsafe objc_getAssociatedObject(candidate, answerKey) as? WindowAnswer {
            return answer
          }
          current = candidate.sheetParent
        }
        return nil
      }
    }
    static func alertResponse(for window: NSWindow?) -> NSApplication.ModalResponse {
      windowAnswer(for: window)?.alert ?? state.withLock { $0.alertResponse }
    }
    static func panelResponse(for window: NSWindow?) -> NSApplication.ModalResponse {
      windowAnswer(for: window)?.panel ?? state.withLock { $0.panelResponse }
    }
  }
#endif  // swiftlint:enable legacy_objc_type
