public import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

extension NativeViewContext {
  /// The window shows its session's toolbar controls and right panel around its tabs
  /// (``SessionChrome``), so a conversation inside shows neither.
  var hostsSessionChrome: Bool {
    get { self[HostsSessionChromeOption.self] }
    set { self[HostsSessionChromeOption.self] = newValue }
  }

  private enum HostsSessionChromeOption: NativeContextKey {
    static let defaultValue: Bool = false
  }
}

/// A session's toolbar controls (Agent info, the session menu, Share and the right-panel
/// toggle, with the Chat / Terminal switch where no tab carries it) and its right panel, with
/// what they act on.
public struct SessionChrome {
  let state: ConversationViewState
  let extras: ConversationExtras
  let actions: ConversationActions
  let mode: NativeValue<SessionViewMode>
  let showsInspector: NativeValue<Bool>
  let inspectorWidth: NativeValue<CGFloat?>?
  let inspectorTab: NativeValue<InspectorTab>
  let fork: NativeValue<ForkViewState?>
  var harnessMenus: SessionHarnessMenus?

  /// Creates the chrome.
  /// - Parameters:
  ///   - state: The session's conversation; its rows are not read.
  ///   - extras: The session menu, the right panel's content and Share.
  ///   - actions: What the right panel opens.
  ///   - mode: Chat or Terminal.
  ///   - showsInspector: Whether the right panel shows.
  ///   - inspectorWidth: The width the user last chose for this session's right panel.
  ///   - inspectorTab: The right panel's tab.
  ///   - fork: The Fork dialog's state; non-`nil` shows it.
  public init(
    state: ConversationViewState, extras: ConversationExtras, actions: ConversationActions,
    mode: NativeValue<SessionViewMode>, showsInspector: NativeValue<Bool>,
    inspectorWidth: NativeValue<CGFloat?>? = nil,
    inspectorTab: NativeValue<InspectorTab>, fork: NativeValue<ForkViewState?>
  ) {
    self.state = state
    self.extras = extras
    self.actions = actions
    self.mode = mode
    self.showsInspector = showsInspector
    self.inspectorWidth = inspectorWidth
    self.inspectorTab = inspectorTab
    self.fork = fork
  }
}
extension SessionChrome {
  /// Shows the right panel on `tab`, setting aside any open file or diff.
  func showPanel(_ tab: InspectorTab) {
    if let show = extras.showPanelTab {
      show(tab)
    } else {
      inspectorTab.wrappedValue = tab
      extras.slots.visibleDocuments?.showPanel()
      showsInspector.wrappedValue = true
    }
  }

  var creatorAction: TabMenuEntry.Item? {
    guard let open = actions.openSession, let creator = extras.menuContext.createdBy,
      !creator.id.isEmpty, creator.id != state.header.id
    else { return nil }
    var item = TabMenuEntry.Item(
      title: "Go to Creating Session", symbol: "arrow.turn.up.backward",
      identifier: "session-created-by"
    ) { open(creator.id) }
    item.subtitle = SessionOrigin.name(
      creator.title?.trimmingCharacters(in: .whitespacesAndNewlines))
    return item
  }

  func appendSessionActions(
    to menu: inout [TabMenuEntry], in context: NativeViewContext,
    showLogs: @escaping @MainActor () -> Void
  ) {
    if let route = extras.switchHost {
      menu.append(
        .action(
          .init(
            title: "Switch Host…", symbol: "arrow.left.arrow.right",
            identifier: "header-switch-host"
          ) { [context] in
            HostMoveSheet.present(route.kind, actions: route.actions, in: context)
          }))
    }
    if let export = extras.exportTranscript {
      menu.append(
        .action(
          .init(
            title: "Export…", symbol: "square.and.arrow.down",
            identifier: "header-export-conversation", run: export)))
    }
    if extras.executionLogs != nil {
      menu.append(
        .action(
          .init(
            title: "Execution Logs", symbol: "doc.text.magnifyingglass",
            identifier: "header-execution-logs", run: showLogs)))
    }
    if let open = actions.openSession, let parent = state.parentSessionID ?? state.sideChatSourceID
    {
      menu.append(
        .action(.init(title: "Go to Parent Session", symbol: "chevron.backward") { open(parent) })
      )
    }
  }
}

extension NativeViewContext {
  /// Publishes the selected session’s title and status to the window header.
  public var sessionTitle: (@MainActor (String, String) -> Void)? {
    get { self[SessionTitleKey.self] }
    set { self[SessionTitleKey.self] = newValue }
  }

  private enum SessionTitleKey: NativeContextKey {
    static let defaultValue: (@MainActor (String, String) -> Void)? = nil
  }
}

extension SessionRowMenu.Entry {
  var toolbarItem: TabMenuEntry {
    switch self {
    case .action(let title, let symbol, let enabled, let reason, let help, _, let perform):
      .action(
        .init(title: title, symbol: symbol, help: reason ?? help, enabled: enabled, run: perform))
    case .submenu(let title, let symbol, let children):
      .submenu(title, children().map(\.toolbarItem), symbol: symbol)
    case .divider: .divider
    case .label(let text): .action(.init(title: text, enabled: false) {})
    }
  }
}

// MARK: - SessionChromeView

/// One owner for a window's selected session, or for an independent conversation.
public final class SessionChromeView: NativeSlot {
  private let ownsSession: Bool
  private let column = NativeStack(.vertical)
  private let row = NativeStack(.horizontal, alignment: .fill)
  private let toolbar = NativeSlot(frame: .zero)
  private let overview = NativeSlot(frame: .zero)
  private let inspector = NativeSlot(frame: .zero)
  private let observation = NativeObservation()
  private let noPanel = NativeValue.local(false)
  private let noTab = NativeValue.local(InspectorTab.files)
  private let overviewKey = "omnigent:session-overview-docked"
  private let overviewOpen = NativeValue.local(true)
  private var cachedDefaults: UserDefaults?
  private var context = NativeViewContext()
  private var chrome: SessionChrome?
  private var panelShown: NativeValue<Bool>?
  private var sheet: NativeSheet?
  private weak var sheetContent: NativeView?
  private var sheetContext: NativeViewContext?
  private var sheetSession: String?
  private var forkID: String?
  private var sharing = false
  private var viewingLogs = false

  /// The context for nested panes whose toolbar and inspector are hosted here.
  public private(set) var childContext = NativeViewContext()

  /// Wraps a conversation or tab group with its toolbar and inspector.
  public init(content main: NativeView, ownsSession: Bool = false) {
    self.ownsSession = ownsSession
    super.init(frame: .zero)
    row.append(main, share: 1)
    row.append(overview, fixed: 256)
    overview.isHidden = true
    column.append(toolbar)
    column.append(inspector, share: 1)
    content = column
    attachmentDidChange = { [weak self] attached in
      if attached { self?.watch() } else { self?.observation.cancel() }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// Applies the selected session and an optional window-wide panel binding.
  public func update(
    _ chrome: SessionChrome?, panelShown: NativeValue<Bool>? = nil, in context: NativeViewContext
  ) {
    self.chrome = chrome
    self.panelShown = panelShown
    self.context = context
    self.context.presentationAnchor = self
    if cachedDefaults !== context.settingsDefaults {
      cachedDefaults = context.settingsDefaults
      overviewOpen.value = context.settingsDefaults.string(forKey: overviewKey) != "closed"
    }
    watch()
  }

  private struct Display: Equatable {
    var mode: SessionViewMode?
    var panel: Bool
    var wide: Bool
    var overview: Bool
    var fork: ForkViewState?
  }

  private func watch() {
    let session = chrome
    let shown = panelShown ?? session?.showsInspector ?? noPanel
    observation.bind { [space = context.sessionOverviewSpace, overviewOpen] in
      Display(
        mode: session?.mode.value, panel: shown.value, wide: space?.isWide == true,
        overview: overviewOpen.value, fork: session?.fork.value)
    } update: { [weak self] display in
      self?.display(display, shown: shown)
    }
  }

  private var layoutWidth: LayoutWidth { context.layoutWidth }
  private var hasHinge: Bool { context.hasDeviceHinge }
  private var tabsInTitlebar: Bool { context.tabsInTitlebar }

  private var dockedOverview: NativeValue<Bool>? {
    guard context.offersSessionOverview, !hasHinge, let chrome, chrome.mode.value == .chat,
      !(panelShown ?? chrome.showsInspector).value, !viewingLogs,
      context.sessionOverviewSpace?.isWide == true
    else { return nil }
    return NativeValue(
      get: { [overviewOpen] in overviewOpen.value },
      set: { [overviewOpen, overviewKey, defaults = context.settingsDefaults] opened in
        overviewOpen.value = opened
        defaults.set(opened ? "open" : "closed", forKey: overviewKey)
      })
  }

  private func display(_ display: Display, shown: NativeValue<Bool>) {
    var nested = context
    nested.hostsSessionChrome = true
    let items = chrome.map(toolbarItems)
    nested.setComposerLayout(for: items)
    if context.isShownTabPane {
      if let state = chrome?.state {
        context.sessionTitle?(state.header.title, SessionStatusLine(state).text)
      }
      let count = chrome.map { trailingItems($0) + (items?.creatorShortcut == nil ? 0 : 1) }
      context.titlebarTrailingItems?(count)
      if !ownsSession {
        nested.titlebarTrailingItems = { [publish = context.titlebarTrailingItems] additional in
          publish?((count ?? 0) + (additional ?? 0))
        }
      }
      context.publishConversationToolbar?(items)
    }
    childContext = nested
    updateToolbar(items)
    let config = WorkspaceInspectorPresentation(
      state: chrome?.state ?? ConversationViewState(header: .init(id: "", title: "")),
      actions: chrome?.actions ?? ConversationActions(),
      slots: chrome?.extras.slots ?? WorkspaceSlots(),
      isPresented: shown, tab: chrome?.inspectorTab ?? noTab, hasSession: chrome != nil,
      holdsTabSize: ownsSession, preferredWidth: chrome?.inspectorWidth)
    if let mounted = inspector.content {
      config.update(mounted, in: context)
    } else {
      inspector.content = config.makeView(content: row, in: context)
    }
    if let dock = dockedOverview, display.overview, let chrome {
      let input = SessionOverviewView(
        state: chrome.state, costs: chrome.extras.agentCosts,
        changes: chrome.extras.overviewChanges, docked: true
      ) { dock.value = false }
      if let mounted = overview.content {
        input.update(mounted, in: context)
      } else {
        overview.content = input.makeView(in: context)
      }
      overview.isHidden = false
    } else {
      overview.content = nil
      overview.isHidden = true
    }
    row.requestLayout()
    if contentIsAttached { syncSheet(fork: display.fork) }
  }

  private func updateToolbar(_ items: ConversationToolbarItems?) {
    if context.publishConversationToolbar == nil, let items, context.isShownTabPane {
      if let view = toolbar.content {
        ConversationToolbar(items: items).update(view, in: context)
      } else {
        toolbar.content = ConversationToolbar(items: items).makeView(in: context)
      }
    } else {
      toolbar.content = nil
    }
  }
}

extension SessionChromeView {
  private func syncSheet(fork: ForkViewState?) {
    if sheet != nil, sheetSession != chrome?.state.header.id || forkID != nil && forkID != fork?.id
    {
      sheet?.dismiss()
      return
    }
    if let content = sheetContent, let sheetContext {
      if sharing, let share = chrome?.extras.share {
        ShareSheet(state: share.state, actions: share.actions, done: sheetContext.dismiss)
          .update(content, in: sheetContext)
      } else if let fork, fork.id == forkID, let actions = chrome?.extras.forkActions?() {
        ForkSheet(state: fork, actions: actions).update(content, in: sheetContext)
      }
    } else if context.isShownTabPane, let fork, sheet == nil,
      let actions = chrome?.extras.forkActions?()
    {
      let binding = chrome?.fork
      forkID = fork.id
      present(
        title: fork.title, size: ForkSheet.preferredSize,
        onDismiss: {
          if binding?.value?.id == fork.id { binding?.value = nil }
        },
        body: { sheet in ForkSheet(state: fork, actions: actions).makeView(in: sheet) })
    }
  }

  private func share() {
    guard let value = chrome?.extras.share, sheet == nil else { return }
    sharing = true
    present(title: "Share this session", size: .init(width: 520, height: 520)) { sheet in
      ShareSheet(state: value.state, actions: value.actions, done: sheet.dismiss).makeView(
        in: sheet)
    }
    if sheet != nil { chrome?.extras.shareOpened?() }
  }

  private func logs() {
    guard let source = chrome?.extras.executionLogs, sheet == nil else { return }
    viewingLogs = true
    present(title: "Execution Logs", size: .init(width: 860, height: 680)) { sheet in
      ExecutionLogsView(source: source, close: sheet.dismiss).makeView(in: sheet)
    }
    watch()
  }

  private func present(
    title: String, size: CGSize, onDismiss: @escaping @MainActor () -> Void = {},
    body: (NativeViewContext) -> NativeView
  ) {
    sheetSession = chrome?.state.header.id
    sheet = context.presentSheet(
      title, size: size, showsDone: false,
      onDismiss: { [weak self] in
        onDismiss()
        self?.clearSheet()
        self?.watch()
      },
      content: { values in
        let view = body(values)
        self.sheetContent = view
        self.sheetContext = values
        return view
      })
    if sheet == nil { clearSheet() }
  }

  private func clearSheet() {
    sheet = nil
    sheetContext = nil
    sheetContent = nil
    sheetSession = nil
    forkID = nil
    sharing = false
    viewingLogs = false
  }
}

extension SessionChromeView {
  private enum Prompt { case rename, delete, stop, leave }

  private func prompt(_ prompt: Prompt, _ session: SessionSummary) {
    guard let chrome else { return }
    SessionMenuDialogs(
      renaming: .local(prompt == .rename ? session : nil),
      renameText: .local(session.title),
      confirmingDelete: .local(prompt == .delete ? session : nil),
      confirmingLeave: .local(prompt == .leave ? session : nil),
      confirmingStop: .local(prompt == .stop ? session : nil),
      actions: chrome.extras.sessionActions,
      branch: chrome.extras.menuContext.branch
    ).present(in: context)
  }

  /// Only a chat whose harness has a terminal offers the terminal view.
  private func offersTerminal(_ chrome: SessionChrome) -> Bool {
    chrome.state.terminalAvailable && context.offersTerminalView
  }

  /// The session's chat tab in the titlebar's strip carries the Chat / Terminal switch.
  private var tabCarriesViewSwitch: Bool { tabsInTitlebar && context.tabCarriesViewSwitch }

  /// The Chat / Terminal switch shows among the trailing toolbar items, beside the tabs.
  private func showsViewSwitch(_ chrome: SessionChrome) -> Bool {
    offersTerminal(chrome) && tabsInTitlebar && layoutWidth == .regular && !tabCarriesViewSwitch
  }

  private func trailingItems(_ chrome: SessionChrome) -> Int {
    TitlebarTrailingItems.count(
      chrome.state, hasShare: chrome.extras.share != nil, tabsInTitlebar: tabsInTitlebar,
      isRegular: layoutWidth == .regular)
      + (showsViewSwitch(chrome) ? TitlebarTrailingItems.viewSwitch : 0)
      + (showsTerminalSplit(chrome) ? TerminalSplitToolbarItems.width : 0)
  }

  /// The Terminal view shows its split actions among the trailing items.
  private func showsTerminalSplit(_ chrome: SessionChrome) -> Bool {
    chrome.extras.terminalSplit != nil && offersTerminal(chrome) && layoutWidth == .regular
      && chrome.mode.wrappedValue == .terminal
  }

  private func toolbarItems(_ chrome: SessionChrome) -> ConversationToolbarItems {
    let creator = chrome.creatorAction
    return ConversationToolbarItems(
      state: chrome.state, extras: chrome.extras, offersTerminal: offersTerminal(chrome),
      tabsInTitlebar: tabsInTitlebar, isRegular: layoutWidth == .regular, hasHinge: hasHinge,
      usesVerticalSessionToolbar: context.usesVerticalSessionToolbar,
      harnessMenus: chrome.harnessMenus,
      tabCarriesViewSwitch: tabCarriesViewSwitch, mode: chrome.mode,
      showsInspector: panelShown ?? chrome.showsInspector, dockedOverview: dockedOverview,
      showsInfo: .local(false),
      showShare: { [weak self] in self?.share() },
      creatorAction: creator,
      titleMenu: { [weak self] in self?.titleMenu(chrome, creator: creator) ?? [] })
  }

  private func titleMenu(_ chrome: SessionChrome, creator: TabMenuEntry.Item?) -> [TabMenuEntry] {
    let state = chrome.state
    var menu = [TabMenuEntry]()
    if let creator { menu += [.action(creator), .divider] }
    if offersTerminal(chrome), hasHinge || layoutWidth == .compact || tabCarriesViewSwitch {
      menu += CompactViewModeItems(mode: chrome.mode).entries + [.divider]
    }
    if let summary = state.summary {
      menu += sessionMenu(summary, chrome).entries(
        locale: context.locale,
        copy: context.copyWithConfirmation, gadgets: context.openGadgets
      ).map(\.toolbarItem)
    } else {
      let copy = context.copyWithConfirmation
      menu.append(
        .action(
          .init(title: "Copy Session ID", symbol: "number") {
            copy(state.header.id, confirmation: "Session ID copied")
          }))
    }
    #if os(iOS)
      if let browser = state.browserTarget, let choose = chrome.extras.chooseBrowserTarget {
        menu.append(BrowserTargetMenuItems(state: browser, choose: choose).submenu)
      }
    #endif
    chrome.appendSessionActions(to: &menu, in: context) { [weak self] in self?.logs() }
    if hasHinge || layoutWidth == .compact {
      let panels = CompactPanelItems(
        labels: InspectorTabLabels(state: state, slots: chrome.extras.slots)
      ) {
        chrome.showPanel($0)
      }
      menu += [.divider, .submenu("Right Panel", panels.entries, symbol: "sidebar.trailing")]
    }
    menu += transcriptTitleMenuItems(
      TranscriptTitleMenu(
        window: context.transcriptWindow,
        openAppearance: context.openAppearanceSettings))
    return menu
  }

  /// The sidebar row's menu for this session (as the web's header menu mirrors its row), with
  /// Share opening this chrome's sheet.
  private func sessionMenu(_ summary: SessionSummary, _ chrome: SessionChrome) -> SessionRowMenu {
    var actions = chrome.extras.sessionActions
    actions.share = nil
    // Nests are the sidebar's, as on the web; the header files into projects only.
    actions.moveToNest = nil
    if chrome.extras.share != nil {
      let present: @MainActor (SessionSummary) -> Void = { [weak self] _ in self?.share() }
      actions.share = present
    }
    let context = chrome.extras.menuContext
    var menu = SessionRowMenu(
      session: summary, isUnread: false, isShared: context.isShared, pinLimitReached: false,
      projects: context.projects, actions: actions,
      rename: { [weak self] in self?.prompt(.rename, summary) },
      confirmDelete: { [weak self] in self?.prompt(.delete, summary) },
      confirmLeave: { [weak self] in self?.prompt(.leave, summary) },
      confirmStop: { [weak self] in self?.prompt(.stop, summary) },
      project: context.projects.first { $0.id == context.projectID })
    menu.shareUnavailableReason = chrome.state.shareUnavailableReason
    return menu
  }
}

// MARK: - SessionHeaderParts

/// A sub-agent or side chat links back to its parent above the transcript.
struct SessionOriginBar {
  enum Relation {
    case subagentOf
    case sideChatOf

    var label: String {
      switch self {
      case .subagentOf: "Sub-agent of"
      case .sideChatOf: "Side chat of"
      }
    }

    var help: String {
      switch self {
      case .subagentOf: "Go back to the session that started this sub-agent"
      case .sideChatOf: "Go back to the conversation this side chat is about"
      }
    }

    var identifier: String {
      switch self {
      case .subagentOf: "session-open-parent"
      case .sideChatOf: "sidechat-open-parent"
      }
    }
  }

  let relation: Relation
  let origin: CreatingSession
  let open: @MainActor (String) -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(.vertical)
    let line = NativeStack(
      .horizontal, spacing: Theme.Spacing.extraSmall,
      insets: .init(horizontal: Theme.Spacing.large, vertical: Theme.Spacing.small),
      alignment: .center)
    line.append(
      contentLabel(relation.label, font: context.font(.caption1), color: .secondaryText, lines: 1))
    let button = ContentAction(origin.title ?? "another session", in: context) { open(origin.id) }
    button.identify(relation.identifier)
    button.explain(relation.help)
    #if os(macOS)
      button.font = context.font(.caption1)
      button.lineBreakMode = .byTruncatingTail
      button.alignment = .left
    #else
      button.contentHorizontalAlignment = .leading
      button.configuration?.titleLineBreakMode = .byTruncatingTail
      button.configuration?.titleTextAttributesTransformer = .init { incoming in
        var attributes = incoming
        attributes.font = context.font(.caption1)
        return attributes
      }
    #endif
    line.append(button, share: 1)
    stack.backdrop = ThemeBackdrop(.canvas, in: context)
    stack.append(line)
    stack.append(contentDivider())
    return stack
  }
}

// MARK: - SessionOriginViews

/// A message another session sent with `sys_session_message`, as the web shows it by default:
/// collapsed to "From @sender" and its first line until the reader opens it.
nonisolated enum SessionOrigin {
  /// Where the reader's open or closed choice for message `rowID` is kept.
  static func disclosureKey(_ rowID: String) -> String { "origin-\(rowID)" }

  /// The first non-blank line of `text`, which a collapsed message shows.
  static func preview(_ text: String) -> String {
    text.split(separator: "\n", omittingEmptySubsequences: false)
      .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
      .map(String.init) ?? ""
  }

  /// The sender's name as the line shows it: its title, "Untitled session" for a blank one.
  static func name(_ title: String?) -> String? {
    guard let title else { return nil }
    return title.isEmpty ? "Untitled session" : title
  }
}

/// "From @sender" over a message another session sent (the web's `SessionMessageOriginLine`).
/// The sender opens its session; one this app can't name reads "another session".
struct SessionOriginLine {
  let sessionID: String
  var verb = "From"
  var symbol = "arrow.turn.down.right"
  var identifier = "message-origin"
  var stacksRecipient = false

  func makeView(in context: NativeViewContext) -> NativeView {
    let actions = context.conversationActions
    let line = NativeStack(
      stacksRecipient ? .vertical : .horizontal, spacing: Theme.Spacing.tiny,
      alignment: stacksRecipient ? .start : .center)
    line.append(
      NativeStack(
        .horizontal, spacing: Theme.Spacing.tiny, alignment: .center,
        views: [
          contentIcon(symbol, size: 12),
          contentLabel(verb, font: context.font(.caption1), color: .secondaryText),
        ]))
    let name = SessionOrigin.name(actions.sessionTitle?(sessionID))
    if let name, let open = actions.openSession {
      let button = ContentAction("@\(name)", in: context) { open(sessionID) }
      button.explain("Open \(name)")
      line.append(button.named("\(identifier)-open-\(sessionID)"))
    } else {
      line.append(
        contentLabel(
          name.map { "@\($0)" } ?? "another session", font: context.font(.caption1),
          color: .secondaryText, lines: 1))
    }
    return line.named(identifier)
  }
}

struct SessionOriginHeader {
  let sessionID: String
  let collapse: @MainActor () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    NativeStack(
      .horizontal, spacing: Theme.Spacing.medium, alignment: .center,
      views: [
        SessionOriginLine(sessionID: sessionID).makeView(in: context),
        ContentAction(
          "Collapse message", symbol: "chevron.up", iconOnly: true, in: context, action: collapse
        ).named("collapse-session-message"),
      ])
  }
}

struct CollapsedSessionMessage {
  let sessionID: String
  let preview: String
  let expand: @MainActor () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    line.append(SessionOriginLine(sessionID: sessionID).makeView(in: context))
    let button = ContentAction(preview, symbol: "chevron.right", in: context, action: expand)
    button.describeContent("Show message")
    button.explain(preview)
    line.append(button.named("expand-session-message"), share: 1)
    return line.named("collapsed-session-message")
  }
}

extension MessageRowView {
  /// Who VoiceOver says sent the message.
  var speaker: String {
    if row.originSessionId != nil { return "Another session said" }
    return decoration.showsAvatar ? "\(row.author ?? "Someone") said" : "You said"
  }
}

// MARK: - ChatTasksPreview

/// The chat's one-line task preview (the web's `ChatTasksPreview`): "Tasks 3/7 · Profiling the
/// request".
nonisolated public struct ChatTasksPreviewState: Hashable, Sendable {
  /// The words that lead a task waiting for the user.
  public static let waitingForYou = "Waiting for you"

  /// Tasks finished, failed ones included.
  public var finished: Int
  /// All the tasks.
  public var total: Int
  /// The task waiting, running or next, or how they finished; `nil` says nothing more.
  public var text: String?
  /// The plan's name, which the preview's tooltip shows.
  public var planName: String?

  /// Creates a preview.
  /// - Parameters:
  ///   - finished: Finished tasks.
  ///   - total: All tasks.
  ///   - text: The line after the count.
  ///   - planName: The plan's name.
  public init(finished: Int, total: Int, text: String?, planName: String?) {
    self.finished = finished
    self.total = total
    self.text = text
    self.planName = planName
  }

  /// A task waits for the user, which the line names first.
  var isWaiting: Bool { text?.hasPrefix("\(Self.waitingForYou):") == true }

  /// What VoiceOver reads.
  var accessibilityLabel: String {
    let plan = planName.map { " for \($0)" } ?? ""
    let rest = text.map { ": \($0)" } ?? ""
    return "Tasks\(plan), \(finished) of \(total) finished\(rest)"
  }
}

/// The preview pinned above the chat while the session has tasks; a click opens the Tasks tab.
/// It reads the tasks itself, so their changes draw it and not the conversation.
struct ChatTasksPreviewBar {
  let read: @MainActor () -> ChatTasksPreviewState?
  let open: @MainActor () -> Void
  func makeView(in context: NativeViewContext) -> NativeView {
    ObservedContent(reading: read) { state in
      guard let state else { return nil }
      let row = NativeStack(
        .horizontal, spacing: Theme.Spacing.small,
        insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small),
        alignment: .center)
      row.backdrop = ThemeBackdrop(
        .card(tint: .controlTint.opacity(0.1), stroke: .controlTint.opacity(0.25)),
        in: context, radius: Theme.Radius.large)
      row.append(contentIcon("checklist", color: context.controlAccent))
      row.append(contentLabel("Tasks", font: context.font(.callout, weight: .medium), lines: 1))
      row.append(
        contentLabel(
          "\(state.finished)/\(state.total)",
          font: .monospacedDigitSystemFont(
            ofSize: context.font(.callout).pointSize, weight: .regular), color: .secondaryText,
          lines: 1))
      if let text = state.text {
        row.append(contentLabel("·", font: context.font(.callout), color: .secondaryText))
        row.append(description(text, waiting: state.isWaiting, in: context), share: 1)
      } else {
        row.appendSpace()
      }
      row.append(contentIcon("chevron.right", size: 12))
      let button = PressableContent(row, label: state.accessibilityLabel, in: context, action: open)
      button.button.identify("tasks-preview")
      button.button.explain(state.planName ?? "Show the Tasks tab")
      let width =
        context.hasDeviceHinge
        ? context.transcriptAppearance.contentWidth.maxWidth : Theme.transcriptWidth
      return ContentColumn(
        button, maximum: width,
        insets: .init(
          horizontal: Theme.Spacing.medium,
          vertical: Theme.Spacing.extraSmall))
    }
  }

  private func description(_ text: String, waiting: Bool, in context: NativeViewContext)
    -> NativeView
  {
    let detail = contentLabel(text, font: context.font(.callout), lines: 1)
    if waiting {
      let attributed = NSMutableAttributedString(string: text)
      let lead = ChatTasksPreviewState.waitingForYou
      attributed.addAttributes(
        [
          .foregroundColor: Theme.attention.resolve(in: context),
          .font: context.font(.callout, weight: .medium),
        ], range: NSRange(location: 0, length: lead.utf16.count))
      #if os(macOS)
        detail.attributedStringValue = attributed
      #else
        detail.attributedText = attributed
      #endif
    }
    return detail
  }
}
