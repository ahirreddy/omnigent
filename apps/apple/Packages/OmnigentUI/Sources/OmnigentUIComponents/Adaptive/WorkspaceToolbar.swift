#if os(macOS)
  import AppKit
  import OmnigentPlatform

  enum WorkspaceToolbarIcon {
    static let side: CGFloat = 28
    static let gap: CGFloat = 4
    static let points: CGFloat = 14

    static func style(_ button: NSButton) {
      button.symbolConfiguration = .init(pointSize: points, weight: .medium)
      button.contentTintColor = .labelColor
    }

    static func slot(_ view: NSView) -> NSView {
      guard let button = view as? ContentAction, button.imagePosition == .imageOnly else {
        return view
      }
      style(button)
      return SizedContent(button, width: side, height: side)
    }
  }

  /// Maintains stable item views while the window changes selection, width or column visibility.
  final class WorkspaceToolbar: NSObject, NSToolbarDelegate {
    typealias ID = NSToolbarItem.Identifier
    private static let sidebar = ID("workspace.sidebar")
    private static let separator = ID("workspace.separator")
    private static let tabs = ID("workspace.tabs")
    private static let controls = ID("workspace.controls")
    private static let actions = ID("workspace.actions")
    private let bar = NSToolbar(identifier: "workspace.toolbar")
    private let split: NSSplitView
    private let space: TitlebarStripSpace
    private let anchor = TitlebarStripAnchorView()
    private let strip = ToolbarSlot(frame: .zero)
    private let controls = ToolbarSlot(frame: .zero)
    private let actions = ToolbarSlot(frame: .zero)
    private let sizing = NativeObservation()
    private let overflow = NativeObservation()
    private weak var host: NSWindow?
    private var context = NativeViewContext()
    private var hasTabs = false
    private var compact = false
    private var sessionTitle: (name: String, subtitle: String)?
    private var savedTitleVisibility = NSWindow.TitleVisibility.visible
    private var savedTransparency = false
    private(set) var showsStrip = false
    var toggle: (() -> Void)?

    init(split: NSSplitView, space: TitlebarStripSpace) {
      self.split = split
      self.space = space
      super.init()
      bar.displayMode = .iconOnly
      bar.delegate = self
      anchor.space = space
      strip.addSubview(anchor)
      sizing.start {
        Measurement(
          width: space.stripWidth(sidebarHidden: space.isSidebarHidden),
          hidden: space.isSidebarHidden)
      } deliver: { [weak self] measurement in
        guard let self else { return }
        self.strip.fixedWidth = measurement.width
        self.anchor.isSidebarHidden = measurement.hidden
        self.anchor.sizeItem()
      }
      overflow.bind {
        space.stripOffer
      } update: { [weak self] _ in
        guard let self, self.showsStrip, self.host != nil,
          let index = self.bar.items.firstIndex(where: { $0.itemIdentifier == Self.tabs })
        else { return }
        self.bar.removeItem(at: index)
        self.bar.insertItem(withItemIdentifier: Self.tabs, at: index)
      }
    }

    private struct Measurement: Equatable {
      var width: CGFloat
      var hidden: Bool
    }

    /// Reserve the returning sidebar before AppKit decides which toolbar items to fold.
    func prepareForSidebar(span: CGFloat) {
      guard showsStrip else { return }
      let target = TitlebarMetrics.stripWidth(
        detailWidth: space.detailWidth - span, isSidebarHidden: false,
        trailingItems: space.trailingItems, controlWidth: space.controlWidth)
      anchor.narrow(to: target)
    }

    func install(in window: NSWindow) {
      guard host !== window || window.toolbar !== bar else { return }
      host = window
      savedTitleVisibility = window.titleVisibility
      savedTransparency = window.titlebarAppearsTransparent
      window.titlebarAppearsTransparent = true
      window.toolbar = bar
      synchronize()
    }

    func uninstall() {
      anchor.cancelOffer()
      if let host, host.toolbar === bar {
        host.toolbar = nil
        host.titlebarAppearsTransparent = savedTransparency
        host.titleVisibility = savedTitleVisibility
        host.subtitle = ""
      }
      host = nil
    }

    func title(_ title: String, subtitle: String) {
      sessionTitle = (title, subtitle)
      applyTitle()
    }

    private func applyTitle() {
      // The Window menu and accessibility clients still use the title behind a tab strip.
      guard let host, let sessionTitle else { return }
      if !sessionTitle.name.isEmpty, host.title != sessionTitle.name {
        host.title = sessionTitle.name
      }
      let subtitle = showsStrip ? "" : sessionTitle.subtitle
      if host.subtitle != subtitle { host.subtitle = subtitle }
    }

    func show(_ tabs: TabStripContent?, compact: Bool, in context: NativeViewContext) {
      let wasCompact = self.compact
      let hadTabs = hasTabs
      self.compact = compact
      hasTabs = tabs != nil
      showsStrip = hasTabs && !compact
      self.context = context.setting(\.tabsInTitlebar, showsStrip)
      strip.showStrip(showsStrip ? tabs : nil, in: self.context)
      if let tabs, compact {
        controls.content = TabSwitcherButton(state: tabs.state, actions: tabs.actions).makeView(
          in: self.context)
      } else if let tabs {
        #if DEBUG
          RenderTally.count("tab controls")
        #endif
        let buttons = TabStripControls(state: tabs.state, actions: tabs.actions)
        if let mounted = controls.content, hadTabs, !wasCompact {
          buttons.update(mounted, in: self.context)
        } else {
          controls.content = buttons.makeView(in: self.context)
        }
      } else {
        controls.content = context.sessionlessNewTab?(context)
      }
      synchronize()
    }

    func conversation(_ items: ConversationToolbarItems?) {
      actions.showConversation(items, in: context)
      synchronize()
    }

    private var identifiers: [ID] {
      var ids = [Self.sidebar, Self.separator]
      if showsStrip { ids.append(Self.tabs) }
      ids.append(.flexibleSpace)
      if controls.content != nil { ids.append(Self.controls) }
      if actions.content != nil { ids.append(Self.actions) }
      return ids
    }

    // Reserve new buttons before AppKit can fold the strip at its previous width.
    private func reserveControls() {
      let width =
        controls.fittingSize.width + actions.fittingSize.width
        + TitlebarMetrics.trailingWidth(items: 0) + Theme.Spacing.small
      guard space.controlWidth != width else { return }
      space.controlWidth = width
      space.measuredRoom = nil
      let target = space.stripWidth(sidebarHidden: space.isSidebarHidden)
      strip.fixedWidth = target
      anchor.narrow(to: target)
    }

    private func synchronize() {
      guard let host, host.toolbar === bar else { return }
      if showsStrip { reserveControls() }
      let visibility: NSWindow.TitleVisibility = showsStrip ? .hidden : savedTitleVisibility
      if host.titleVisibility != visibility { host.titleVisibility = visibility }
      applyTitle()
      let desired = identifiers
      for index in bar.items.indices.reversed()
      where !desired.contains(bar.items[index].itemIdentifier) {
        bar.removeItem(at: index)
      }
      for (index, identifier) in desired.enumerated() {
        if index >= bar.items.count || bar.items[index].itemIdentifier != identifier {
          bar.insertItem(withItemIdentifier: identifier, at: index)
        }
      }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [ID] {
      [Self.sidebar, Self.separator, Self.tabs, .flexibleSpace, Self.controls, Self.actions]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [ID] { identifiers }

    func toolbar(
      _ toolbar: NSToolbar, itemForItemIdentifier id: ID,
      willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
      if id == Self.separator {
        return NSTrackingSeparatorToolbarItem(identifier: id, splitView: split, dividerIndex: 0)
      }
      let item = NSToolbarItem(itemIdentifier: id)
      switch id {
      case Self.sidebar:
        item.label = String(localized: "Toggle Sidebar", locale: context.locale)
        let action = ContentAction(
          item.label, symbol: "sidebar.leading", iconOnly: true, in: context
        ) { [weak self] in self?.toggle?() }
        item.view = WorkspaceToolbarIcon.slot(action.named("sidebar-toggle"))
        item.visibilityPriority = .high
      case Self.tabs:
        item.label = String(localized: "Tabs", locale: context.locale)
        item.view = strip
        item.isNavigational = true
      case Self.controls:
        item.label = String(localized: "Tab controls", locale: context.locale)
        item.view = controls
        item.visibilityPriority = .high
      case Self.actions:
        item.label = String(localized: "Conversation", locale: context.locale)
        item.view = actions
      default: return nil
      }
      item.paletteLabel = item.label
      return item
    }
  }

  private final class ToolbarSlot: NativeSlot {
    var fixedWidth: CGFloat? {
      didSet { if oldValue != fixedWidth { invalidateIntrinsicContentSize() } }
    }

    override var intrinsicContentSize: NSSize {
      NSSize(width: fixedWidth ?? content?.contentSizeThatFits().width ?? 0, height: 32)
    }

    override var fittingSize: NSSize { intrinsicContentSize }
  }
#endif
