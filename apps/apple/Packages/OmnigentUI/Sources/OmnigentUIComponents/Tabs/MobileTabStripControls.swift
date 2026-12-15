#if os(iOS)
  import OmnigentPlatform
  import UIKit

  final class MobileTabStripControls: NativeLayoutView {
    private let primary = NativeSlot()
    private let pane = NativeSlot()
    private let overview = NativeSlot()
    private let issue = UIImageView(image: UIImage(systemName: "exclamationmark.triangle"))
    private let more = NativeSlot()
    private var primaryKind: Primary?
    private var rtl = false

    private enum Primary { case launcher, create, switcher }

    override init(frame: CGRect) {
      super.init(frame: frame)
      for view in [primary, pane, overview, more] { addSubview(view) }
      issue.isAccessibilityElement = true
      issue.accessibilityIdentifier = "tab-issue"
      issue.contentMode = .scaleAspectFit
      addSubview(issue)
    }

    func show(
      _ model: TabStripControls, in context: NativeViewContext, open: @escaping () -> Void,
      arrange: (() -> Void)?
    ) {
      rtl = context.isRightToLeft
      primary.isHidden = model.usesMoreMenu
      more.isHidden = !model.usesMoreMenu
      overview.isHidden = model.usesMoreMenu || model.showsTabSwitcher
      pane.isHidden = model.usesMoreMenu || (arrange ?? model.actions.toggleSplit) == nil
      issue.isHidden = model.usesMoreMenu || model.state.issue == nil
      if model.usesMoreMenu {
        more.content = PhoneSessionMenu(items: model.session).makeView(in: context) {
          model.workspaceMenu(in: context, open: open, arrange: arrange)
        }
      } else {
        showPrimary(model, in: context)
        if !pane.isHidden {
          showPaneButton(model, in: context, arrange: arrange)
        }
        if !overview.isHidden {
          let menu = MobileTabOverviewMenu(
            state: model.state, actions: model.actions, showAll: open)
          overview.mount(menu, in: context)
        }
        issue.accessibilityLabel = model.state.issue
        issue.accessibilityHint = model.state.issue
        issue.tintColor = Theme.warning.resolve(in: context)
      }
      requestLayout()
    }

    private func showPrimary(_ model: TabStripControls, in context: NativeViewContext) {
      if model.showsTabSwitcher {
        let source = TabSwitcherButton(state: model.state, actions: model.actions)
        if primaryKind == .switcher, let button = primary.content {
          source.update(button, in: context)
        } else {
          primary.content = source.makeView(in: context)
        }
        primaryKind = .switcher
        let menu = [
          TabMenuEntry.action(.init(title: "New Tab", symbol: "plus", run: model.actions.newTab))
        ]
        (primary.content as? UIButton)?.menu = MobileTabMenu.menu(
          menu + model.additionalActions(in: context))
      } else if let entries = model.actions.newTabEntries(
        store: context.settingsDefaults, locale: context.locale)
      {
        primary.mount(MobileNewTabMenu(entries: entries), in: context)
        primaryKind = .launcher
      } else {
        if primaryKind == .create, let button = primary.content as? ContentAction {
          button.invoke = model.actions.newTab
          button.isEnabled = context.isEnabled
        } else {
          let button = ContentAction(
            "New tab", symbol: "plus", iconOnly: true, in: context, action: model.actions.newTab)
          button.explain("New tab (Command-T)")
          primary.content = button.named("tab-new")
        }
        primaryKind = .create
      }
    }

    private func showPaneButton(
      _ model: TabStripControls, in context: NativeViewContext, arrange: (() -> Void)?
    ) {
      guard let action = arrange ?? model.actions.toggleSplit else { return }
      let symbol = arrange == nil ? "rectangle.split.2x1" : "rectangle.3.group"
      let title = arrange == nil ? model.toggleTitle : "Layout"
      let button =
        pane.content as? ContentAction
        ?? ContentAction(title, symbol: symbol, iconOnly: true, in: context, action: { action() })
      button.accessibilityIdentifier = arrange == nil ? "tab-toggle-split" : "arrange-panes"
      button.accessibilityLabel = title
      button.configuration?.image = UIImage(systemName: symbol)
      button.toolTip = arrange == nil ? title : "Arrange Panes"
      button.invoke = { action() }
      button.isEnabled = context.isEnabled
      pane.content = button
    }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let width = subviews.lazy.filter { !$0.isHidden }.reduce(CGFloat.zero) { $0 + itemWidth($1) }
      return CGSize(width: width, height: TabMetrics.touchTarget)
    }

    override func arrange(in rect: CGRect) {
      var offset: CGFloat = 0
      for child in subviews where !child.isHidden {
        let width = itemWidth(child)
        let left = rtl ? rect.maxX - offset - width : rect.minX + offset
        child.place(in: CGRect(x: left, y: rect.minY, width: width, height: rect.height))
        offset += width
      }
    }

    private func itemWidth(_ view: UIView) -> CGFloat {
      view === issue ? 20 : TabMetrics.touchTarget
    }
  }

  extension TabStripControls {
    fileprivate var toggleTitle: String {
      state.split == nil ? "Show Split View" : "Hide Split View"
    }

    fileprivate func workspaceMenu(
      in context: NativeViewContext, open: @escaping () -> Void, arrange: (() -> Void)?
    ) -> [TabMenuEntry] {
      var entries: [TabMenuEntry] = [
        .action(
          .init(
            title: "Show All Tabs (\(state.tabs.count))", symbol: "square.on.square",
            identifier: "tab-switcher", run: { open() }))
      ]
      if let arrange {
        entries.append(
          .action(
            .init(
              title: "Layout", symbol: "rectangle.3.group",
              identifier: "arrange-panes", run: { arrange() })))
      } else if let toggle = actions.toggleSplit {
        entries.append(
          .action(
            .init(
              title: toggleTitle, symbol: "rectangle.split.2x1",
              identifier: "tab-toggle-split", run: toggle)))
      }
      if let issue = state.issue {
        entries.append(
          .action(.init(title: issue, symbol: "exclamationmark.triangle", enabled: false, run: {})))
      }
      if let selected = state.selected {
        let menu = TabContextMenu(
          tab: selected, actions: actions, canCloseToRight: state.unpinned.last?.id != selected.id,
          isSplit: state.split != nil, numberedPanes: state.numberedPanes)
        entries.append(
          .submenu(
            "Tab Actions", menu.commands(copy: context.copyWithConfirmation),
            symbol: "rectangle.on.rectangle"))
      }
      return entries + additionalActions(in: context)
    }
  }
#endif
