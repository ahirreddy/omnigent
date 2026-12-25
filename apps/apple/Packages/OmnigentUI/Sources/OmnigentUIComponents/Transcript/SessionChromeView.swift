public import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
extension NativeViewContext {
  private enum HostsChromeTag {}
  private enum TitleTag {}
  private typealias TitleFn = @MainActor (String, String) -> Void
  var hostsSessionChrome: Bool {
    get { self[FalseContextKey<HostsChromeTag>.self] }
    set { self[FalseContextKey<HostsChromeTag>.self] = newValue }
  }
  /// Publishes the selected session’s title and status to the window header.
  public var sessionTitle: (@MainActor (String, String) -> Void)? {
    get { self[NilContextKey<TitleTag, TitleFn>.self] }
    set { self[NilContextKey<TitleTag, TitleFn>.self] = newValue }
  }
}
/// Session toolbar controls and right-panel presentation state.
public struct SessionChrome {
  let state: ConvState
  let extras: ConversationExtras
  let actions: ConversationActions
  let mode: NativeValue<SessionViewMode>
  let showsInspector: NativeValue<Bool>
  let inspectorWidth: NativeValue<CGFloat?>?
  let inspectorTab: NativeValue<InspectorTab>
  let fork: NativeValue<ForkViewState?>
  /// Whether this chrome hosts the legacy docked inspector drawer (disabled when workspace opens as split tabs).
  public var hostsInspectorDrawer = true
  var harnessMenus: SessionHarnessMenus?
  /// Creates session chrome configuration.
  public init(
    state: ConversationViewState, extras: ConversationExtras, actions: ConversationActions,
    mode: NativeValue<SessionViewMode>, showsInspector: NativeValue<Bool>,
    inspectorWidth: NativeValue<CGFloat?>? = nil, inspectorTab: NativeValue<InspectorTab>,
    fork: NativeValue<ForkViewState?>
  ) {
    (self.state, self.extras, self.actions) = (state, extras, actions)
    (self.mode, self.showsInspector) = (mode, showsInspector)
    (self.inspectorWidth, self.inspectorTab, self.fork) = (inspectorWidth, inspectorTab, fork)
  }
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
    item.subtitle = SessionOrigin.name(creator.title?.trimmed)
    return item
  }
  func appendSessionActions(
    to menu: inout [TabMenuEntry], in ctx: TabCtx, showLogs: @escaping @MainActor () -> Void
  ) {
    let entries: [TabMenuEntry?] = [
      extras.switchHost.map { route in
        .item("Switch Host…", symbol: "arrow.left.arrow.right", id: "header-switch-host") {
          [ctx] in HostMoveSheet.present(route.kind, actions: route.actions, in: ctx)
        }
      },
      extras.exportTranscript.map {
        .item("Export…", symbol: "square.and.arrow.down", id: "header-export-conversation", run: $0)
      },
      extras.executionLogs == nil
        ? nil
        : .item(
          "Execution Logs", symbol: "doc.text.magnifyingglass", id: "header-execution-logs",
          run: showLogs),
      actions.openSession.flatMap { open in
        (state.parentSessionID ?? state.sideChatSourceID).map { parent in
          .item("Go to Parent Session", symbol: "chevron.backward") { open(parent) }
        }
      },
    ]
    menu += entries.compactMap(\.self)
  }
}
extension SessionRowMenu.Entry {
  var toolbarItem: TabMenuEntry {
    switch self {
    case .action(let title, let symbol, let enabled, let reason, let help, _, let perform):
      .item(title, symbol: symbol, help: reason ?? help, enabled: enabled, run: perform)
    case .submenu(let title, let symbol, let children):
      .submenu(title, children().map(\.toolbarItem), symbol: symbol)
    case .divider: .divider
    case .label(let text): .item(text, enabled: false) {}
    }
  }
}
/// One owner for a window's selected session, or for an independent conversation.
public final class SessionChromeView: NativeSlot {
  private enum Prompt { case rename, delete, stop, leave }
  private struct Display: Equatable {
    var mode: SessionViewMode?
    var panel, wide, overview: Bool
    var fork: ForkViewState?
  }
  private let ownsSession: Bool
  private let (column, row) = (vCol(0), hRow(0, alignment: .fill))
  private let (toolbar, overview, inspector) = (NativeSlot(), NativeSlot(), NativeSlot())
  private let (observation, overviewOpen) = (NativeObservation(), NativeValue.local(true))
  private let (noPanel, noTab) = (NativeValue.local(false), NativeValue.local(InspectorTab.files))
  private let overviewKey = "omnigent:session-overview-docked"
  private var (cachedDefaults, chrome) = (nil as UserDefaults?, nil as SessionChrome?)
  private var (context, sheetContext) = (TabCtx(), nil as TabCtx?)
  private var (panelShown, sheet) = (nil as NativeValue<Bool>?, nil as NativeSheet?)
  private weak var sheetContent: NativeView?
  private var (sheetSession, forkID): (String?, String?) = (nil, nil)
  private var (sharing, viewingLogs) = (false, false)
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
    attachmentDidChange = { [weak self] in
      if $0 { self?.watch() } else { self?.observation.cancel() }
    }
  }
  required init?(coder: NSCoder) { nil }
  /// Applies the selected session and an optional window-wide panel binding.
  public func update(
    _ chrome: SessionChrome?, panelShown: NativeValue<Bool>? = nil, in context: NativeViewContext
  ) {
    (self.chrome, self.panelShown, self.context) = (chrome, panelShown, context)
    self.context.presentationAnchor = self
    if cachedDefaults !== context.settingsDefaults {
      cachedDefaults = context.settingsDefaults
      overviewOpen.value = context.settingsDefaults.string(forKey: overviewKey) != "closed"
    }
    watch()
  }
  private func watch() {
    let (session, shown) = (chrome, panelShown ?? chrome?.showsInspector ?? noPanel)
    observation.bind(
      { [space = context.sessionOverviewSpace, overviewOpen] in
        Display(
          mode: session?.mode.value, panel: shown.value, wide: space?.isWide == true,
          overview: overviewOpen.value, fork: session?.fork.value)
      }, update: { [weak self] display in self?.display(display, shown: shown) })
  }
  private var tabCarriesViewSwitch: Bool { context.tabsInTitlebar && defaultTabCarriesViewSwitch }
  private var dockedOverview: NativeValue<Bool>? {
    guard context.offersSessionOverview, !context.hasDeviceHinge, let chrome,
      chrome.mode.value == .chat, !(panelShown ?? chrome.showsInspector).value, !viewingLogs,
      context.sessionOverviewSpace?.isWide == true
    else { return nil }
    return NativeValue(
      { [overviewOpen] in overviewOpen.value },
      { [overviewOpen, overviewKey, defaults = context.settingsDefaults] opened in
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
      let count = chrome.map { chr -> Int in
        let (reg, term) = (context.layoutWidth == .regular, offersTerminal(chr))
        let viewSwitch = term && context.tabsInTitlebar && reg && !tabCarriesViewSwitch
        let split =
          chr.extras.terminalSplit != nil && term && reg && chr.mode.wrappedValue == .terminal
        return TitlebarTrailingItems.count(
          chr.state, hasShare: chr.extras.share != nil, tabsInTitlebar: context.tabsInTitlebar,
          isRegular: reg) + (viewSwitch ? TitlebarTrailingItems.viewSwitch : 0)
          + (split ? TerminalSplitToolbarItems.width : 0) + (items?.creatorShortcut == nil ? 0 : 1)
      }
      context.titlebarTrailingItems?(count)
      if !ownsSession {
        nested.titlebarTrailingItems = { [publish = context.titlebarTrailingItems] extra in
          publish?((count ?? 0) + (extra ?? 0))
        }
      }
      context.publishConversationToolbar?(items)
    }
    childContext = nested
    if context.publishConversationToolbar == nil, let items, context.isShownTabPane {
      toolbar.show(ConversationToolbar(items: items), in: context)
    } else {
      toolbar.content = nil
    }
    let drawerShown = chrome?.hostsInspectorDrawer == false ? noPanel : shown
    let config = WorkspaceInspectorPresentation(
      state: chrome?.state ?? ConvState(header: .init(id: "", title: "")),
      actions: chrome?.actions ?? ConversationActions(),
      slots: chrome?.extras.slots ?? WorkspaceSlots(), isPresented: drawerShown,
      tab: chrome?.inspectorTab ?? noTab, hasSession: chrome != nil, holdsTabSize: ownsSession,
      preferredWidth: chrome?.inspectorWidth)
    inspector.apply(
      update: { config.update($0, in: context) },
      make: { config.makeView(content: row, in: context) })
    if let dock = dockedOverview, display.overview, let chrome {
      let ovw = SessionOverviewView(
        state: chrome.state, costs: chrome.extras.agentCosts,
        changes: chrome.extras.overviewChanges,
        docked: true
      ) { dock.value = false }
      overview.show(ovw, in: context)
      overview.isHidden = false
    } else {
      overview.display(nil)
    }
    row.requestLayout()
    if contentIsAttached { syncSheet(fork: display.fork) }
  }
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
        onDismiss: { if binding?.value?.id == fork.id { binding?.value = nil } },
        body: { ForkSheet(state: fork, actions: actions).makeView(in: $0) })
    }
  }
  private func share() {
    guard let val = chrome?.extras.share, sheet == nil else { return }
    sharing = true
    present(title: "Share this session", size: cgSize(520, 520)) {
      ShareSheet(state: val.state, actions: val.actions, done: $0.dismiss).makeView(in: $0)
    }
    if sheet != nil { chrome?.extras.shareOpened?() }
  }
  private func logs() {
    guard let src = chrome?.extras.executionLogs, sheet == nil else { return }
    viewingLogs = true
    present(title: "Execution Logs", size: cgSize(860, 680)) {
      ExecutionLogsView(source: src, close: $0.dismiss).makeView(in: $0)
    }
    watch()
  }
  private func present(
    title: String, size: CGSize, onDismiss: @escaping @MainActor () -> Void = {},
    body: (TabCtx) -> NativeView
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
        (self.sheetContent, self.sheetContext) = (view, values)
        return view
      })
    if sheet == nil { clearSheet() }
  }
  private func clearSheet() {
    (sheet, sheetContext, sheetContent) = (nil, nil, nil)
    (sheetSession, forkID, sharing, viewingLogs) = (nil, nil, false, false)
  }
  private func prompt(_ prompt: Prompt, _ session: SessionSummary) {
    guard let chrome else { return }
    let info =
      prompt == .delete
      ? [session.id: SessionRowInfo(branch: chrome.extras.menuContext.branch)] : [:]
    _ = SessionDialogs(
      renaming: .local(prompt == .rename ? session : nil), renameText: .local(session.title),
      confirmingDelete: .local(prompt == .delete ? session : nil),
      confirmingBulkDelete: .constant([]),
      confirmingLeave: .local(prompt == .leave ? session : nil),
      confirmingStop: .local(prompt == .stop ? session : nil), rowInfo: info,
      actions: chrome.extras.sessionActions, deletedMany: {}
    ).present(in: context)
  }
  private func offersTerminal(_ chrome: SessionChrome) -> Bool {
    chrome.state.terminalAvailable && context.offersTerminalView
  }
  private func toolbarItems(_ chrome: SessionChrome) -> ConversationToolbarItems {
    let creator = chrome.creatorAction
    return ConversationToolbarItems(
      state: chrome.state, extras: chrome.extras, offersTerminal: offersTerminal(chrome),
      tabsInTitlebar: context.tabsInTitlebar, isRegular: context.layoutWidth == .regular,
      hasHinge: context.hasDeviceHinge,
      usesVerticalSessionToolbar: context.usesVerticalSessionToolbar,
      harnessMenus: chrome.harnessMenus, mode: chrome.mode,
      showsInspector: panelShown ?? chrome.showsInspector, dockedOverview: dockedOverview,
      showsInfo: .local(false), showShare: { [weak self] in self?.share() }, creatorAction: creator,
      titleMenu: { [weak self] in self?.titleMenu(chrome, creator: creator) ?? [] })
  }
  private func titleMenu(_ chrome: SessionChrome, creator: TabMenuEntry.Item?) -> [TabMenuEntry] {
    let (state, compact) = (chrome.state, context.hasDeviceHinge || context.layoutWidth == .compact)
    var menu: [TabMenuEntry] = creator.map { [.action($0), .divider] } ?? []
    if offersTerminal(chrome), compact || tabCarriesViewSwitch {
      let mode = chrome.mode
      menu +=
        SessionViewMode.allCases.map { choice in
          let sym = choice == mode.value ? "checkmark" : choice.systemImage
          return .item(choice.title, symbol: sym, id: "header-view-mode-\(choice.rawValue)") {
            mode.value = choice
          }
        } + [.divider]
    }
    if let summary = state.summary {
      var acts = chrome.extras.sessionActions
      (acts.share, acts.moveToNest) = (nil, nil)
      if chrome.extras.share != nil { acts.share = { [weak self] _ in self?.share() } }
      let meta = chrome.extras.menuContext
      var rowMenu = SessionRowMenu(
        session: summary, isUnread: false, isShared: meta.isShared, pinLimitReached: false,
        projects: meta.projects, actions: acts,
        rename: { [weak self] in self?.prompt(.rename, summary) },
        confirmDelete: { [weak self] in self?.prompt(.delete, summary) },
        confirmLeave: { [weak self] in self?.prompt(.leave, summary) },
        confirmStop: { [weak self] in self?.prompt(.stop, summary) },
        project: meta.projects.first { $0.id == meta.projectID })
      rowMenu.shareUnavailableReason = chrome.state.shareUnavailableReason
      menu += rowMenu.entries(
        locale: context.locale, copy: context.copyWithConfirmation, gadgets: context.openGadgets
      ).map(\.toolbarItem)
    } else {
      let copy = context.copyWithConfirmation
      let item = TabMenuEntry.item("Copy Session ID", symbol: "number") {
        copy(state.header.id, confirmation: "Session ID copied")
      }
      menu.append(item)
    }
    #if os(iOS)
      if let browser = state.browserTarget, let choose = chrome.extras.chooseBrowserTarget {
        menu.append(browser.submenu(choose: choose))
      }
    #endif
    chrome.appendSessionActions(to: &menu, in: context) { [weak self] in self?.logs() }
    if compact {
      let labels = InspectorTabLabels(state: state, slots: chrome.extras.slots)
      let entries: [TabMenuEntry] = labels.tabs.map { tab in
        .item(labels.label(for: tab), symbol: tab.systemImage, id: "header-panel-\(tab.rawValue)") {
          chrome.showPanel(tab)
        }
      }
      menu += [.divider, .submenu("Right Panel", entries, symbol: "sidebar.trailing")]
    }
    return menu + transcriptTitleMenuItems(in: context)
  }
}
struct SessionOriginBar {
  enum Relation {
    case subagentOf, sideChatOf
    var label: String { self == .subagentOf ? "Sub-agent of" : "Side chat of" }
    var help: String {
      self == .subagentOf
        ? "Go back to the session that started this sub-agent"
        : "Go back to the conversation this side chat is about"
    }
    var identifier: String { self == .subagentOf ? "session-open-parent" : "sidechat-open-parent" }
  }
  let relation: Relation
  let origin: CreatingSession
  let open: @MainActor (String) -> Void
  func makeView(in ctx: TabCtx) -> NativeView {
    let btn = ctx.button(
      origin.title ?? "another session", help: relation.help, id: relation.identifier
    ) { open(origin.id) }
    btn.styleCaptionLink(font: ctx.font(.caption1))
    let line = NativeStack.iconRow(
      ctx.muted(relation.label, style: .caption1, lines: 1), btn, spacing: Gap.extraSmall,
      insets: .edges(Gap.large, Gap.small), alignment: .center)
    return vCol(0, [line, contentDivider()]).card(.canvas, radius: 0, in: ctx)
  }
}
nonisolated enum SessionOrigin {
  static func disclosureKey(_ rowID: String) -> String { "origin-\(rowID)" }
  static func preview(_ text: String) -> String {
    text.rawLines.first { !$0.trimmedSpaces.isEmpty }.map(String.init) ?? ""
  }
  static func name(_ txt: String?) -> String? { txt.map { $0.isEmpty ? "Untitled session" : $0 } }
}
private func originLine(_ sessionID: String, in ctx: TabCtx) -> NativeView {
  let actions = ctx.conversationActions
  let lead = hRow(
    Gap.tiny, [contentIcon("arrow.turn.down.right", size: 12), ctx.muted("From", style: .caption1)])
  let name = SessionOrigin.name(actions.sessionTitle?(sessionID))
  let target: NativeView =
    if let name, let open = actions.openSession {
      ctx.button("@\(name)", help: "Open \(name)", id: "message-origin-open-\(sessionID)") {
        open(sessionID)
      }
    } else { ctx.muted(name.map { "@\($0)" } ?? "another session", style: .caption1, lines: 1) }
  return hRow(Gap.tiny, [lead, target]).named("message-origin")
}
struct SessionOriginHeader {
  let sessionID: String
  let collapse: @MainActor () -> Void
  func makeView(in ctx: TabCtx) -> NativeView {
    let btn = ctx.button(
      "Collapse message", symbol: "chevron.up", iconOnly: true, id: "collapse-session-message",
      action: collapse)
    return hRow(Gap.medium, [originLine(sessionID, in: ctx), btn])
  }
}
struct CollapsedSessionMessage {
  let sessionID, preview: String
  let expand: @MainActor () -> Void
  func makeView(in ctx: TabCtx) -> NativeView {
    let btn = ctx.button(
      preview, symbol: "chevron.right", help: preview, id: "expand-session-message", action: expand)
    btn.describeContent("Show message")
    return NativeStack.iconRow(
      originLine(sessionID, in: ctx), btn, spacing: Gap.small, alignment: .center
    ).named("collapsed-session-message")
  }
}
extension MessageRowView {
  var speaker: String {
    if row.originSessionId != nil { return "Another session said" }
    return decoration.showsAvatar ? "\(row.author ?? "Someone") said" : "You said"
  }
}
/// Summary of session tasks displayed in the preview bar above the transcript.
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
  /// Creates a task preview state.
  public init(finished: Int, total: Int, text: String?, planName: String?) {
    (self.finished, self.total, self.text, self.planName) = (finished, total, text, planName)
  }
  var isWaiting: Bool { text?.hasPrefix("\(Self.waitingForYou):") == true }
  var accessibilityLabel: String {
    let plan = planName.map { " for \($0)" } ?? ""
    return "Tasks\(plan), \(finished) of \(total) finished\(text.map { ": \($0)" } ?? "")"
  }
}
func chatTasksPreviewBar(
  read: @escaping @MainActor () -> ChatTasksPreviewState?, open: @escaping @MainActor () -> Void,
  in ctx: TabCtx
) -> NativeView {
  ObservedContent(read) { state in
    guard let state else { return nil }
    let countFont = NativeFont.monospacedDigitSystemFont(
      ofSize: ctx.font(.callout).pointSize, weight: .regular)
    let count = contentLabel(
      "\(state.finished)/\(state.total)", font: countFont, color: .secondaryText, lines: 1)
    let card = ThemeBackdrop.Style.card(
      tint: .controlTint.opacity(0.1), stroke: .controlTint.opacity(0.25))
    let icon = contentIcon("checklist", color: ctx.controlAccent)
    let title = ctx.text("Tasks", style: .callout, weight: .medium, lines: 1)
    let row = hRow(Gap.small, insets: .toolbar, [icon, title, count])
      .card(card, radius: Theme.Radius.large, in: ctx)
    if let text = state.text {
      row.append(ctx.muted("·"))
      let detail = NativeLabel(text, font: ctx.font(.callout), lines: 1)
      if state.isWaiting {
        let attr = MutAttrStr(string: text)
        let attrs: AttrMap = [
          .foregroundColor: ctx.tint(Theme.attention), .font: ctx.font(.callout, weight: .medium),
        ]
        attr.addAttributes(
          attrs, range: nsRange(0, ChatTasksPreviewState.waitingForYou.utf16.count))
        detail.attributedText = attr
      }
      row.append(detail, share: 1)
    } else {
      row.appendSpace()
    }
    row.append(contentIcon("chevron.right", size: 12))
    let btn = ctx.pressable(
      row, label: state.accessibilityLabel, id: "tasks-preview",
      help: state.planName ?? "Show the Tasks tab", action: open)
    let width =
      ctx.hasDeviceHinge ? ctx.transcriptAppearance.contentWidth.maxWidth : Theme.transcriptWidth
    return ContentColumn(btn, maximum: width, insets: .edges(Gap.medium, Gap.extraSmall))
  }
}
