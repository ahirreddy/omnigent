import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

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
