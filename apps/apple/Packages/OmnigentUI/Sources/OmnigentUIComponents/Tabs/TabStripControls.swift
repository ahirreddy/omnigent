public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// New Tab, the tab overview menu and the tabs' issue: after the tabs in a strip of their own, or
/// beside the titlebar's trailing items when the strip sits in the titlebar.
public struct TabStripControls {
  let state: TabsState
  let actions: TabActions
  #if os(iOS)
    var showsTabSwitcher = false
    var usesMoreMenu = false
    var session: ConversationToolbarItems?
  #endif

  /// Creates the controls.
  /// - Parameters:
  ///   - state: The window's tabs.
  ///   - actions: What the tabs do.
  public init(state: TabsState, actions: TabActions) {
    self.state = state
    self.actions = actions
  }

  /// Creates the overview, launcher and layout controls.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = TabStripButtons()
    view.show(self, in: context)
    return view
  }

  /// Refreshes menu commands without closing an open overview or pane editor.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? TabStripButtons)?.show(self, in: context)
  }

  #if os(iOS)
    init(menuFor tabs: TabStripContent, session: ConversationToolbarItems?) {
      self.init(state: tabs.state, actions: tabs.actions)
      usesMoreMenu = true
      self.session = session
    }

    init(switcherFor tabs: TabStripContent) {
      self.init(state: tabs.state, actions: tabs.actions)
      showsTabSwitcher = true
    }

    func additionalActions(in context: NativeViewContext) -> [TabMenuEntry] {
      var items: [TabMenuEntry] = []
      if let entries = actions.newTabEntries(
        store: context.settingsDefaults, locale: context.locale)
      {
        items.append(.submenu("Open Tab", entries(), symbol: "plus.rectangle"))
      }
      if let reopen = actions.reopenTab, !state.recentlyClosed.isEmpty {
        let recent: [TabMenuEntry] = state.recentlyClosed.prefix(8).map { tab in
          .action(
            .init(
              title: tab.displayTitle, symbol: tab.kind.systemImage,
              identifier: "reopen-tab-\(tab.id)"
            ) { reopen(tab.id) })
        }
        items.append(.submenu("Recently Closed", recent, symbol: "clock.arrow.circlepath"))
      }
      return items
    }
  #endif

  var arranger: PaneArrangerButton? {
    if let apply = actions.arrangePanes, let layout = state.paneLayout, let id = state.selectedID {
      return PaneArrangerButton(
        layout: layout, focused: id,
        title: { id in state.tabs.first { $0.id == id }?.displayTitle ?? id },
        select: actions.select, apply: apply, split: actions.splitPane,
        available: state.tabs.filter { !layout.keys.contains($0.id) },
        insert: actions.movePane, hide: actions.hidePane,
        closeTab: closeFocusedTab)
    }
    return nil
  }

  private var closeFocusedTab: ((String) -> Void)? {
    guard state.tabs.first(where: { $0.id == state.selectedID })?.isClosable == true else {
      return nil
    }
    return { id in actions.close(id) }
  }
}

private final class TabStripButtons: NativeLayoutView {
  private let overview = TabOverviewAnchor()
  private let arrangement = PaneArrangementAnchor()
  #if os(macOS)
    private let buttons = MacTabStripControls.Controls()
  #else
    private let buttons = MobileTabStripControls()
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(buttons)
    addSubview(overview)
    addSubview(arrangement)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    buttons.contentSizeThatFits(width: limit.width, height: limit.height)
  }

  override func arrange(in rect: CGRect) {
    let size = preferredSize(in: .init(rect.size))
    buttons.place(
      in: CGRect(
        x: rect.minX, y: rect.midY - size.height / 2, width: rect.width, height: size.height))
  }

  func show(_ model: TabStripControls, in context: NativeViewContext) {
    overview.show(state: model.state, actions: model.actions, in: context)
    let source = model.arranger
    arrangement.show(source, in: context)
    let open: () -> Void = { [weak overview] in overview?.open() }
    let arrange: (() -> Void)? = source.map { _ in { [weak arrangement] in arrangement?.open() } }
    let old = intrinsicContentSize
    #if os(macOS)
      let entries = model.actions.newTabEntries(
        store: context.settingsDefaults, locale: context.locale)
      let menu = MacTabOverviewMenu(state: model.state, actions: model.actions, showAll: open)
      buttons.show(.init(overview: menu, entries: entries, arrange: arrange), in: context)
    #else
      buttons.show(model, in: context, open: open, arrange: arrange)
    #endif
    if old != intrinsicContentSize { invalidateMeasurement() }
  }
}
