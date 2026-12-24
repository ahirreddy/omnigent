import enum OmnigentCoreFFI.DecisionKind
import enum OmnigentCoreFFI.DecisionResponse
import enum OmnigentCoreFFI.EditKind
import enum OmnigentCoreFFI.ElicitationValue
import enum OmnigentCoreFFI.FieldKind
import enum OmnigentCoreFFI.PermissionMode
import enum OmnigentCoreFFI.PersistMode
import struct OmnigentCoreFFI.EditedFile
import struct OmnigentCoreFFI.FormField
import struct OmnigentCoreFFI.PermissionOptions
import Foundation
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
#endif

/// Records what the tab strip and its menus ask the window to do.
@MainActor
final class TabSpy {
  var calls: [String] = []

  init() {
    #if os(macOS)
      SystemSideEffects.reset()
    #endif
  }

  /// Every action set, so each menu shows all its items.
  var actions: TabActions {
    var actions = basicActions
    actions.reopenClosed = { [self] in calls.append("reopen") }
    actions.reopenTab = { [self] in calls.append("reopen \($0)") }
    actions.moveToNewWindow = { [self] in calls.append("new window \($0)") }
    actions.showInPane = { [self] in calls.append("show \($0) \($1.rawValue)") }
    actions.focusPane = { [self] in calls.append("focus \($0.rawValue)") }
    actions.setSplitFraction = { [self] in calls.append("fraction \($0)") }
    actions.renameSession = { [self] in calls.append("rename \($0)") }
    actions.setViewMode = { [self] in calls.append("view \($0) \($1.rawValue)") }
    return actions
  }

  /// Every New Tab launcher, as the page and the + menu offer them.
  var newTabActions: NewTabPageActions {
    NewTabPageActions(
      newSideChat: { [self] in calls.append("side chat") },
      newTerminal: { [self] in calls.append("terminal \($0 ?? "-")") },
      openBrowser: { [self] in calls.append("browser") },
      openRemoteBrowser: { [self] in calls.append("remote \($0)") })
  }

  /// Only the actions every window has.
  var basicActions: TabActions {
    TabActions(
      select: { [self] in calls.append("select \($0)") },
      close: { [self] in calls.append("close \($0)") },
      newTab: { [self] in calls.append("new tab") },
      move: { [self] in calls.append("move \($0) \($1)") },
      setPinned: { [self] in calls.append("pin \($0) \($1)") },
      duplicate: { [self] in calls.append("duplicate \($0)") },
      closeOthers: { [self] in calls.append("close others \($0)") },
      closeToRight: { [self] in calls.append("close right \($0)") })
  }
}

enum TabFixture {
  /// Preferences of their own, so a remembered terminal stays in one test.
  static func scratchDefaults() throws -> UserDefaults {
    try #require(UserDefaults(suiteName: "tabs-\(UUID().uuidString)"))
  }

  static func tab(
    _ id: String, _ kind: TabKind = .chat, status: TabStatus = .none, isPinned: Bool = false,
    isClosable: Bool = true, pane: TabPane? = nil
  ) -> TabItemState {
    var tab = TabItemState(
      id: id, kind: kind, title: id.capitalized, status: status, isPinned: isPinned)
    tab.isClosable = isClosable
    tab.pane = pane
    return tab
  }

  /// Two tabs side by side: "one" (selected) and "two".
  static var pair: TabsState {
    TabsState(tabs: [tab("one"), tab("two")], selectedID: "one")
  }
}

#if os(macOS)
  extension OffscreenWindow {
    /// Presses at `start`, moves through `points` and optionally lets go. The events go to this
    /// window alone and follow a native drag; no system drag session starts.
    func dragGesture(
      from start: CGPoint, through points: [CGPoint], releases: Bool = true
    ) throws {
      // A window that isn't key takes the press as first mouse, and no gesture starts.
      window.makeKey()
      try sendMouse(.leftMouseDown, start)
      for point in points {
        try sendMouse(.leftMouseDragged, point)
      }
      if releases { try sendMouse(.leftMouseUp, points.last ?? start) }
    }

    /// Sends one mouse event from a run loop of its own, as `click` does: AppKit can stop the loop
    /// it handles an event in, and a test body's loop is the test runner's.
    func sendMouse(_ type: NSEvent.EventType, _ point: CGPoint) throws {
      let event = NSEvent.mouseEvent(
        with: type, location: host.convert(point, to: nil), modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
      guard let event else { throw OffscreenWindowError.eventUnavailable }
      nonisolated(unsafe) let sent = event
      let target = window
      CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
        MainActor.assumeIsolated { target.sendEvent(unsafe sent) }
        CFRunLoopStop(CFRunLoopGetMain())
      }
      _ = CFRunLoopRunInMode(.defaultMode, .greatestFiniteMagnitude, false)
      settle(0.02)
    }
  }
#endif

#if os(macOS)
  extension RenderSupport {
    /// The view's pixels, for telling two states apart.
    static func picture(_ view: NSView, width: CGFloat, height: CGFloat) throws -> Data {
      let rendered = try render(
        view, width: width, height: height, scheme: .light, layout: .regular)
      return try #require(rendered.image.tiffRepresentation)
    }
  }

  extension NSView {
    func hoveredByPointer(_ inside: Bool, at point: CGPoint? = nil) throws {
      let area = try #require(trackingAreas.first { $0.options.contains(.mouseEnteredAndExited) })
      #expect(area.owner === self)
      let window = try #require(unsafe self.window)
      let center = point ?? CGPoint(x: bounds.midX, y: bounds.midY)
      if point != nil { #expect(area.rect.contains(center)) }
      let event = try #require(
        unsafe NSEvent.enterExitEvent(
          with: inside ? .mouseEntered : .mouseExited, location: convert(center, to: nil),
          modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: window.windowNumber,
          context: nil, eventNumber: 1, trackingNumber: 0, userData: nil))
      if inside { mouseEntered(with: event) } else { mouseExited(with: event) }
    }
  }

  extension OffscreenWindow {
    func hoverTab(_ id: String) throws {
      let button = try #require(
        drawnViews.compactMap { $0 as? MacTabStripButton }.first { $0.tabID == id })
      try button.hoveredByPointer(true)
      settle()
    }

    func tabButton(_ identifier: String) throws -> NSButton {
      try #require(
        drawnViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == identifier && !$0.isHiddenOrHasHiddenAncestor
        })
    }

    /// Visible portions of strip controls in screen order.
    var tabControlFrames: [CGRect] {
      let native = drawnViews.compactMap { view -> CGRect? in
        guard let button = view as? NSButton, !button.isHiddenOrHasHiddenAncestor else {
          return nil
        }
        let id = button.accessibilityIdentifier()
        let isStripAction =
          ["tab-new", "tab-overview", "tab-toggle-split", "arrange-panes"].contains(id)
        guard isStripAction || id.hasPrefix("tab-close-") || id.hasPrefix("tab-view-mode-") else {
          return nil
        }
        let visible = button.bounds.intersection(button.visibleRect)
        guard !visible.isEmpty else { return nil }
        return button.convert(visible, to: host)
      }
      return native.sorted { $0.midX < $1.midX }
    }

    func clickTabControl(at index: Int) throws {
      let frames = tabControlFrames
      guard frames.indices.contains(index) else {
        throw OffscreenWindowError.notFound("tab control \(index) of \(frames.count)")
      }
      try click(CGPoint(x: frames[index].midX, y: frames[index].midY))
    }

    /// The middle of the tab at this distance along an unpinned strip with equal tabs.
    func tabCenter(index: Int, width: CGFloat, leading: CGFloat = 4) -> CGPoint {
      CGPoint(x: leading + width * (CGFloat(index) + 0.5), y: host.bounds.midY)
    }
  }
#endif

/// No-op action bags and sample fixtures shared across OmnigentUI test targets.
enum SampleActions {
  static let conversation = ConversationActions(
    loadOlder: {}, openSession: { _ in }, openAttachment: { _ in }, openURL: { _ in },
    respond: { _, _ in }, validateForm: PreviewData.validate, dismissError: {}, retry: {})

  static let composer = ComposerActions(
    send: {}, interrupt: {}, addAttachments: { _ in }, removeAttachment: { _ in },
    selectModel: { _ in }, selectEffort: { _ in }, selectAgent: { _ in },
    acknowledgeUncertainDelivery: {}, dismissDeliveryError: {})

  static func sidebar(setDisplay: @escaping @MainActor (SessionDisplayOptions) -> Void)
    -> SidebarActions
  {
    SidebarActions(
      sessions: sessionList(), setDisplay: setDisplay,
      setQuickFilter: { _ in },
      switchServer: { _ in }, addServer: {}, openServerSettings: {})
  }

  static func sessionList() -> SessionListActions {
    SessionListActions(
      setPinned: { _, _ in }, setArchived: { _, _ in },
      rename: { _, _ in }, setUnread: { _, _ in }, openInNewWindow: { _ in },
      webURL: { URL(string: "https://omnigent.example.com/c/\($0.id)") }, newSession: {})
  }
}

struct SampleConversation {
  let state: ConversationViewState
  var composer = PreviewData.composerRunning

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    ConversationScreen(
      state: state, composer: composer, draft: .local(""), showsInspector: .local(false),
      actions: SampleActions.conversation, composerActions: SampleActions.composer
    ).makeView(in: context)
  }
}

enum InboxTriageSamples {
  static var state: InboxViewState {
    var state = PreviewData.inbox
    for index in state.items.indices {
      state.items[index].agentName = index.isMultiple(of: 2) ? "Codex" : "Claude Code"
      state.items[index].executionContext = "Mac Studio · omnigent / auth-refresh"
      if state.items[index].decision != nil {
        state.items[index].waitingSince = state.items[index].date
      }
    }
    state.items[0].preview =
      PreviewData.codexCommand.permissions.command?.command ?? state.items[0].preview
    state.items[1].isUnread = false
    state.items[3].isPinned = true
    var question = InboxItem(
      id: "in5", kind: .question, sessionId: "sess_a2",
      sessionTitle: "Fix flaky SSE reconnect test",
      preview: "Should the reconnect test keep the last server between runs?",
      date: PreviewData.now.addingTimeInterval(-180),
      decision: DecisionCard(
        id: "triage-question", carryingSessionId: "sess_a2", title: "Keep the server?",
        detail: "Should the reconnect test keep the last server between runs?",
        kind: .choice(answerKey: "answer", options: ["Keep it between runs", "Start fresh"])))
    question.agentName = "Claude Code"
    question.executionContext = "Build Mac · omnigent / sign-in"
    question.waitingSince = question.date
    state.items.insert(question, at: 2)
    state.needsYouCount = sessionsNeedingYou(state.items)
    return state
  }

  static func sessionsNeedingYou(_ items: [InboxItem]) -> Int {
    Set(items.filter { $0.decision != nil && $0.isUnresolved }.map(\.sessionId)).count
  }
}

extension PreviewData {
  static let claudeBash = card(
    "elic_bash",
    detail: """
      Claude wants to call **Bash**

      Bash({"command": "rm -rf .build && swift test --parallel", "description": "Clean build, then run the tests"})
      """,
    permissions: PermissionOptions(rememberLabel: "Bash"), acceptsFeedback: true)

  static let singleEdit = card(
    "elic_edit", detail: "Claude wants to edit one file.",
    permissions: PermissionOptions(
      allowAllEdits: true,
      files: [
        DecisionFileChange(
          path: "apps/apple/Packages/OmnigentUI/README.md", added: 4, removed: 1, kind: .modify)
      ]),
    acceptsFeedback: true)

  static let longEdit = card(
    "elic_long_edit",
    detail: #"""
      Claude wants to call **Edit**

      Edit({"file_path": "apps/apple/Packages/OmnigentUI/Sources/OmnigentUIComponents/SessionList/SessionRow.swift", "old_string": "      Text(session.title).font(.body).lineLimit(1)\n      ProgressView().controlSize(.mini)\n      Spacer()", "new_string": "      Text(session.title).font(Theme.Typography.label).lineLimit(1).truncationMode(.middle)\n      if session.status == .running { RunningDot(isAnimating: isWindowActive) }\n      Spacer(minLength: Theme.Spacing.small)\n      NeedsYouCapsule(count: session.pendingDecisions)"})
      """#,
    permissions: PermissionOptions(rememberLabel: "Edit"), acceptsFeedback: true)

  static let dockDecisions = [codexCommand, approval, claudeBash, choice, planReview, form]
}

enum SidebarSamples {
  static var empty: SidebarViewState {
    var state = PreviewData.sidebar
    state.list.sessions = []
    state.projects = []
    state.list.filterCounts = [:]
    state.inboxCount = 0
    return state
  }
}

extension InterfaceTextSize {
  #if os(iOS)
    static let accessibility2 = Self(.accessibilityLarge)
    static let accessibility3 = Self(.accessibilityExtraLarge)
  #else
    static let accessibility2 = Self(scale: 33.0 / 17.0)
    static let accessibility3 = Self(scale: 40.0 / 17.0)
  #endif
}
