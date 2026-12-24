#if os(iOS)
  import CoreTransferable
  import OmnigentCoreFFI
  public import OmnigentPlatform
  public import UIKit

  final class MobileTabIcon: UIView {
    private let image = UIImageView()
    private struct Marks {
      let pinned = UIView()
      let profile = UIView()
      let agent = UIImageView()

      init(in icon: UIView) {
        for child in [pinned, profile] { child.layer.cornerRadius = 3 }
        profile.layer.borderWidth = 1
        agent.contentMode = .center
        agent.layer.cornerRadius = 5.5
        agent.layer.borderWidth = 0.5
        for child in [pinned, profile, agent] { icon.addSubview(child) }
      }
    }

    private var marks: Marks?
    private var favicon: Data?
    private var kind: TabKind?
    private var control: TabAgentControl?

    override init(frame: CGRect) {
      super.init(frame: frame)
      image.contentMode = .scaleAspectFit
      addSubview(image)
      setContentCompressionResistancePriority(.required, for: .horizontal)
      isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: CGSize {
      CGSize(width: Theme.Control.icon, height: Theme.Control.icon)
    }

    func apply(_ tab: TabItemState, selected: Bool, environment: NativeViewContext) {
      if favicon != tab.favicon || kind != tab.kind {
        kind = tab.kind
        favicon = tab.favicon
        image.image =
          favicon.flatMap { UIImage(data: $0)?.withRenderingMode(.alwaysOriginal) }
          ?? UIImage(
            systemName: tab.kind.systemImage,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .medium))
      }
      image.tintColor = selected ? .label : .secondaryLabel
      let dot = tab.isPinned ? tab.status.pinnedDotColor : nil
      if marks == nil, dot != nil || tab.profileColor != nil || tab.agentControl != nil {
        marks = Marks(in: self)
        setNeedsLayout()
      }
      guard let marks else { return }
      let surface = ThemeColor.surface.resolve(in: environment).cgColor
      marks.pinned.isHidden = dot == nil
      marks.pinned.layer.backgroundColor =
        dot?.resolve(in: environment).cgColor
      marks.profile.isHidden = tab.profileColor == nil
      marks.profile.layer.backgroundColor = tab.profileColor?.resolved(in: environment).cgColor
      marks.profile.layer.borderColor = surface
      marks.agent.isHidden = tab.agentControl == nil
      if let next = tab.agentControl {
        if control != next {
          marks.agent.image = UIImage(
            systemName: next.badgeSymbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 7, weight: .bold))
        }
        marks.agent.tintColor = next == .active ? .white : .secondaryLabel
        marks.agent.layer.backgroundColor = next == .active ? tintColor.cgColor : surface
        marks.agent.layer.borderColor = UIColor.separator.cgColor
      }
      control = tab.agentControl
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      image.frame = bounds
      guard let marks else { return }
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      marks.pinned.frame = CGRect(x: rtl ? -3 : bounds.maxX - 3, y: -2, width: 6, height: 6)
      marks.profile.frame = CGRect(
        x: rtl ? -3 : bounds.maxX - 3, y: bounds.maxY - 4, width: 6, height: 6)
      marks.agent.frame = CGRect(x: rtl ? bounds.maxX - 7 : -4, y: -3, width: 11, height: 11)
    }
  }

  // MARK: - MobileTabModeSwitch

  final class MobileTabModeSwitch: UIView {
    private var choices: [UIButton] = []
    var choose: ((SessionViewMode) -> Void)?
    var accessibilityButtons: [UIButton] { choices }

    override init(frame: CGRect) {
      super.init(frame: frame)
      layer.cornerRadius = TabViewModeSwitch.radius + 1
      accessibilityIdentifier = TabViewModeSwitch.groupIdentifier
      accessibilityLabel = TabViewModeSwitch.label
      for side in SessionViewMode.allCases {
        let button = TouchPrimaryActionButton(type: .system)
        button.isPointerInteractionEnabled = true
        button.accessibilityLabel = side.title
        button.accessibilityIdentifier = TabViewModeSwitch.identifier(side)
        button.toolTip = TabViewModeSwitch.help(side)
        button.setImage(
          UIImage(
            systemName: side.systemImage,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)),
          for: .normal)
        button.layer.cornerRadius = TabViewModeSwitch.radius
        button.addAction(
          UIAction { [weak self] _ in self?.choose?(side) }, for: .primaryActionTriggered)
        addSubview(button)
        choices.append(button)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ mode: SessionViewMode, in environment: NativeViewContext) {
      let accent = Theme.accent.resolve(in: environment)
      backgroundColor = ThemeColor.hover.resolve(in: environment)
      for (side, button) in zip(SessionViewMode.allCases, choices) {
        let selected = side == mode
        button.accessibilityValue = selected ? TabViewModeSwitch.shown : nil
        button.accessibilityTraits = selected ? [.button, .selected] : [.button]
        button.tintColor = selected ? accent : .tertiaryLabel
        button.backgroundColor = selected ? accent.withAlphaComponent(0.18) : .clear
        button.layer.borderWidth = selected ? 1 : 0
        button.layer.borderColor = accent.withAlphaComponent(0.45).cgColor
      }
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let side = TabViewModeSwitch.side
      for (index, button) in choices.enumerated() {
        let column =
          effectiveUserInterfaceLayoutDirection == .rightToLeft ? choices.count - index - 1 : index
        button.frame = CGRect(
          x: 1 + CGFloat(column) * side.width, y: 1, width: side.width, height: side.height)
      }
    }
  }

  // MARK: - MobileTabMenu

  extension TabReorderDrag {
    @MainActor func dragItem() -> UIDragItem {
      let provider = NSItemProvider()
      provider.register(self)
      let item = UIDragItem(itemProvider: provider)
      item.localObject = self
      return item
    }
  }

  @MainActor enum MobileTabMenu {
    static func menu(_ entries: [TabMenuEntry]) -> UIMenu? {
      entries.isEmpty ? nil : UIMenu(children: elements(entries))
    }
    static func accessible(_ entries: [TabMenuEntry]) -> [TabMenuEntry.Item] {
      func actions(_ entries: [TabMenuEntry], prefix: String) -> [TabMenuEntry.Item] {
        entries.flatMap { entry -> [TabMenuEntry.Item] in
          switch entry {
          case .action(let item):
            guard item.enabled else { return [] }
            return [.init(title: prefix + item.title, run: item.run)]
          case .submenu(let title, let children, _, _):
            return actions(children, prefix: prefix + title + ", ")
          case .divider: return []
          }
        }
      }
      return actions(entries, prefix: "")
    }

    static func elements(_ entries: [TabMenuEntry]) -> [UIMenuElement] {
      let sections = entries.split { if case .divider = $0 { true } else { false } }
      let children: [[UIMenuElement]] = sections.map { section in
        section.compactMap { entry in
          switch entry {
          case .action(let item):
            let action = UIAction(
              title: item.title, image: item.symbol.flatMap { UIImage(systemName: $0) },
              attributes: item.enabled ? [] : [.disabled]
            ) { _ in item.run() }
            action.subtitle = item.subtitle
            action.accessibilityHint = item.help
            action.accessibilityIdentifier = item.identifier
            return action
          case .submenu(let title, let children, let symbol, let identifier):
            let menu = UIMenu(
              title: title, image: symbol.flatMap { UIImage(systemName: $0) },
              children: elements(children))
            menu.accessibilityIdentifier = identifier
            return menu
          case .divider: return nil
          }
        }
      }
      return children.count == 1
        ? children[0] : children.map { UIMenu(options: .displayInline, children: $0) }
    }
  }

  // MARK: - MobileNewTabMenu

  struct MobileNewTabMenu: NativeControlConfiguration {
    let entries: () -> [TabMenuEntry]

    typealias Coordinator = Void
    typealias Control = Button
    func makeControl(context: Context) -> Button {
      let button = Button(type: .system)
      button.setImage(
        UIImage(
          systemName: "plus",
          withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)),
        for: .normal)
      button.tintColor = .secondaryLabel
      button.accessibilityIdentifier = "tab-new"
      button.showsMenuAsPrimaryAction = true
      button.isPointerInteractionEnabled = true
      button.menu = UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak button] complete in
          complete(button?.menuElements() ?? [])
        }
      ])
      return button
    }

    func measure(_ proposal: ControlSizeLimit, control uiView: Button, context: Context) -> CGSize?
    {
      CGSize(width: TabMetrics.touchTarget, height: TabMetrics.touchTarget)
    }

    func refresh(_ button: Button, context: Context) {
      button.entries = entries
      button.isEnabled = context.environment.isEnabled
      button.accessibilityLabel = String(localized: "New tab", locale: context.environment.locale)
    }

    final class Button: UIButton {
      var entries: () -> [TabMenuEntry] = { [] }

      override func accessibilityActivate() -> Bool {
        guard isEnabled else { return false }
        performPrimaryAction()
        return true
      }

      func menuElements() -> [UIMenuElement] { MobileTabMenu.elements(entries()) }
    }
  }

  // MARK: - MobileTabOverviewBars

  /// Search and actions stay on screen while the collection scrolls or the keyboard opens.
  final class MobileTabOverviewBars {
    private let header = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    private let footer = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    private let add = TouchPrimaryActionButton(type: .system)
    private let done = TouchPrimaryActionButton(type: .system)
    private let count = UILabel()
    private var field: UISearchTextField?
    private var empty: UIContentUnavailableView?
    private var grid: UIView?
    private var reopen: (() -> Void)?
    private var locale: Locale?

    struct Actions {
      let newTab: () -> Void
      let done: () -> Void
      let reopen: () -> Void
    }

    func install(in view: UIView, collection: UIView, search: UISearchTextField, actions: Actions) {
      reopen = actions.reopen
      field = search
      grid = collection
      for child in [collection, header, footer] {
        child.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(child)
      }
      for bar in [header, footer] { bar.cornerConfiguration = .capsule() }
      search.backgroundColor = .clear
      header.contentView.addSubview(search)
      search.translatesAutoresizingMaskIntoConstraints = false
      for child in [add, count, done] {
        child.translatesAutoresizingMaskIntoConstraints = false
        footer.contentView.addSubview(child)
      }
      add.setImage(UIImage(systemName: "plus"), for: .normal)
      add.setPreferredSymbolConfiguration(
        UIImage.SymbolConfiguration(textStyle: .title3), forImageIn: .normal)
      add.accessibilityIdentifier = "tab-overview-new"
      add.addAction(UIAction { _ in actions.newTab() }, for: .primaryActionTriggered)
      count.font = .preferredFont(forTextStyle: .headline)
      count.adjustsFontForContentSizeCategory = true
      count.textAlignment = .center
      count.lineBreakMode = .byTruncatingTail
      done.titleLabel?.font = .preferredFont(forTextStyle: .headline)
      done.titleLabel?.adjustsFontForContentSizeCategory = true
      done.accessibilityIdentifier = "tab-overview-done"
      done.addAction(UIAction { _ in actions.done() }, for: .primaryActionTriggered)
      layout(in: view, collection: collection, search: search)
    }

    private func layout(in view: UIView, collection: UIView, search: UISearchTextField) {
      let safe = view.safeAreaLayoutGuide
      NSLayoutConstraint.activate([
        header.topAnchor.constraint(equalTo: search.topAnchor, constant: -4),
        header.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 8),
        header.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -8),
        search.topAnchor.constraint(equalTo: safe.topAnchor, constant: Theme.Spacing.small),
        search.leadingAnchor.constraint(
          equalTo: safe.leadingAnchor, constant: TabGridLayout.spacing),
        search.trailingAnchor.constraint(
          equalTo: safe.trailingAnchor, constant: -TabGridLayout.spacing),
        search.heightAnchor.constraint(equalToConstant: 36),
        header.bottomAnchor.constraint(equalTo: search.bottomAnchor, constant: 4),
        collection.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 4),
        collection.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
        collection.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
        collection.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -4),
        footer.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 8),
        footer.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -8),
        footer.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -6),
        footer.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
        count.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
        count.topAnchor.constraint(equalTo: footer.topAnchor, constant: 8),
        done.heightAnchor.constraint(lessThanOrEqualTo: footer.heightAnchor),
        add.heightAnchor.constraint(lessThanOrEqualTo: footer.heightAnchor),
        count.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
        count.leadingAnchor.constraint(greaterThanOrEqualTo: add.trailingAnchor, constant: 4),
        count.trailingAnchor.constraint(lessThanOrEqualTo: done.leadingAnchor, constant: -4),
        add.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 6),
        add.centerYAnchor.constraint(equalTo: count.centerYAnchor),
        add.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
        add.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        done.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -12),
        done.centerYAnchor.constraint(equalTo: count.centerYAnchor),
        done.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
        done.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      ])
    }

    func update(
      query: String, total: Int, matches: Int, canReopen: Bool, environment: NativeViewContext
    ) {
      let locale = environment.locale
      let enabled = environment.isEnabled
      let languageChanged = self.locale != locale
      self.locale = locale
      if languageChanged {
        add.accessibilityLabel = String(localized: "New Tab", locale: locale)
        done.setTitle(String(localized: "Done", locale: locale), for: .normal)
        field?.placeholder = String(localized: "Search tabs", locale: locale)
      }
      let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
      let label =
        trimmed.isEmpty
        ? (total == 1
          ? String(localized: "1 Tab", locale: locale)
          : String(localized: "\(total) Tabs", locale: locale))
        : String(localized: "\(matches) of \(total) Tabs", locale: locale)
      if label != count.text { count.text = label }
      field?.isEnabled = enabled
      add.isEnabled = enabled
      done.isEnabled = enabled
      if (add.menu != nil) != canReopen || (languageChanged && canReopen) {
        add.menu =
          canReopen
          ? UIMenu(children: [
            UIAction(
              title: String(localized: "Reopen Closed Tab", locale: locale),
              image: UIImage(systemName: "arrow.uturn.backward")
            ) { [weak self] _ in self?.reopen?() }
          ]) : nil
      }
      updateEmpty(query: query, show: !query.isEmpty && matches == 0, locale: locale)
    }

    private func updateEmpty(query: String, show: Bool, locale: Locale) {
      guard show, let grid, let container = grid.superview else {
        empty?.removeFromSuperview()
        empty = nil
        return
      }
      var configuration = UIContentUnavailableConfiguration.search()
      configuration.text = String(localized: "No Results for “\(query)”", locale: locale)
      if let empty {
        empty.configuration = configuration
      } else {
        let placeholder = UIContentUnavailableView(configuration: configuration)
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        container.insertSubview(placeholder, aboveSubview: grid)
        NSLayoutConstraint.activate([
          placeholder.topAnchor.constraint(equalTo: grid.topAnchor),
          placeholder.bottomAnchor.constraint(equalTo: grid.bottomAnchor),
          placeholder.leadingAnchor.constraint(equalTo: grid.leadingAnchor),
          placeholder.trailingAnchor.constraint(equalTo: grid.trailingAnchor),
        ])
        empty = placeholder
      }
    }
  }

  // MARK: - MobileTabOverviewMenu

  /// A tab switch updates the menu's source. UIKit requests its choices when the menu opens.
  struct MobileTabOverviewMenu: NativeControlConfiguration {
    let state: TabsState
    let actions: TabActions
    let showAll: () -> Void

    typealias Coordinator = Void
    typealias Control = Button
    func makeControl(context: Context) -> Button {
      let button = Button(type: .system)
      button.setImage(UIImage(systemName: "chevron.down"), for: .normal)
      button.setPreferredSymbolConfiguration(
        UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold), forImageIn: .normal)
      button.tintColor = .secondaryLabel
      button.accessibilityIdentifier = "tab-overview"
      button.showsMenuAsPrimaryAction = true
      button.isPointerInteractionEnabled = true
      button.menu = UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak button] completion in
          completion(button?.sections() ?? [])
        }
      ])
      return button
    }

    func refresh(_ button: Button, context: Context) {
      button.show(self, locale: context.environment.locale)
    }

    final class Button: UIButton {
      private var source: MobileTabOverviewMenu?
      private var locale = Locale.current

      func show(_ next: MobileTabOverviewMenu, locale: Locale) {
        if source?.state.tabs.count != next.state.tabs.count || self.locale != locale {
          accessibilityLabel = String(
            localized: "Tab overview, \(next.state.tabs.count) tabs", locale: locale)
          toolTip = String(localized: "Search and switch tabs", locale: locale)
        }
        source = next
        self.locale = locale
      }

      func sections() -> [UIMenu] {
        guard let source else { return [] }
        let open = source.state.tabs.map { tab in
          let id = tab.id
          return UIAction(
            title: tab.displayTitle, image: UIImage(systemName: tab.kind.systemImage),
            state: id == source.state.selectedID ? .on : .off
          ) { [weak self] _ in self?.source?.actions.select(id) }
        }
        var commands = [
          UIAction(
            title: String(localized: "Show All Tabs", locale: locale),
            image: UIImage(systemName: "square.grid.2x2")
          ) { [weak self] _ in self?.source?.showAll() }
        ]
        if source.actions.reopenClosed != nil {
          commands.append(
            UIAction(
              title: String(localized: "Reopen Closed Tab", locale: locale),
              image: UIImage(systemName: "arrow.uturn.backward")
            ) { [weak self] _ in self?.source?.actions.reopenClosed?() })
        }
        var groups = [
          UIMenu(options: .displayInline, children: open),
          UIMenu(options: .displayInline, children: commands),
        ]
        if !source.state.recentlyClosed.isEmpty {
          let recent = source.state.recentlyClosed.prefix(8).map { tab in
            let id = tab.id
            let action = UIAction(
              title: tab.displayTitle, image: UIImage(systemName: tab.kind.systemImage),
              attributes: source.actions.reopenTab == nil ? .disabled : []
            ) { [weak self] _ in self?.source?.actions.reopenTab?(id) }
            action.accessibilityIdentifier = "reopen-tab-\(id)"
            return action
          }
          groups.append(
            UIMenu(
              title: String(localized: "Recently Closed", locale: locale),
              options: .displayInline, children: recent))
        }
        return groups
      }
    }
  }

  // MARK: - MobileTabOverviewPresentation

  /// Presents the tab collection directly above the requesting workspace window.
  struct MobileTabOverviewPresentation: NativeControlConfiguration {
    let overview: TabGridOverview
    let fallback: TabPreviewCapture

    typealias Coordinator = Void
    typealias Control = Anchor
    func makeControl(context: Context) -> Anchor {
      let anchor = Anchor()
      anchor.isUserInteractionEnabled = false
      anchor.accessibilityElementsHidden = true
      return anchor
    }

    func refresh(_ anchor: Anchor, context: Context) {
      anchor.update(overview, environment: context.environment, fallback: fallback)
    }

    static func releaseControl(_ anchor: Anchor, coordinator: ()) { anchor.stop() }

    final class Anchor: UIView, UIAdaptivePresentationControllerDelegate {
      private var overview: TabGridOverview?
      private var environment = NativeViewContext()
      private var capture: TabPreviewCapture?
      private var grid: MobileTabOverviewController?
      private var scheduled = false

      func update(
        _ next: TabGridOverview, environment: NativeViewContext, fallback: TabPreviewCapture
      ) {
        overview = next
        self.environment = environment
        capture = environment.tabPreviewCapture
        self.environment.tabPreviewCapture = capture ?? fallback
        if let grid {
          configure(grid, for: next)
        } else {
          schedulePresentation()
        }
      }

      override func didMoveToWindow() {
        super.didMoveToWindow()
        schedulePresentation()
      }

      private func schedulePresentation() {
        guard !scheduled, grid == nil, overview != nil, window != nil else { return }
        scheduled = true
        MainRunLoop.perform { [weak self] in
          MainActor.assumeIsolated { self?.presentGrid() }
        }
      }

      private func presentGrid() {
        scheduled = false
        guard grid == nil, let overview, let window, window.rootViewController != nil else {
          return
        }
        if let selected = overview.state.selected {
          if let capture {
            capture.capture(selected.id)
          } else {
            environment.tabPreviewCapture?.captureOverview(selected, in: window)
          }
        }
        let controller = MobileTabOverviewController()
        controller.modalPresentationStyle = .overFullScreen
        configure(controller, for: overview)
        grid = controller
        // The collection animates its selected card between the two layouts.
        presentFromFront(controller, animated: false)
        controller.presentationController?.delegate = self
      }

      private func configure(
        _ controller: MobileTabOverviewController, for overview: TabGridOverview
      ) {
        controller.overrideUserInterfaceStyle = environment.colorScheme == .dark ? .dark : .light
        controller.show(overview, environment: environment)
        controller.view.tintColor = ThemeColor.controlTint.resolve(in: environment)
      }

      func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if presentationController.presentedViewController === grid { overview?.dismiss() }
      }

      func stop() {
        overview = nil
        if let grid, grid.presentingViewController != nil, !grid.isBeingDismissed {
          grid.dismiss(animated: false)
        }
        grid = nil
      }
    }
  }

  // MARK: - TabPreviewCapture

  /// The last visible pane pictures for one connected window and signed-in viewer.
  @MainActor
  public final class TabPreviewCapture {
    private let namespace = UUID().uuidString + "/"
    private let images: TabThumbnails
    /// Whether this window has a known viewer. A signed-out window shows placeholders.
    private var enabled: Bool
    private weak var source: UIView?
    private var sourceID: String?

    /// Creates a window scope sharing the app's bounded in-memory picture cache.
    /// - Parameter enabled: Whether this scope may retain pictures.
    public init(enabled: Bool = true) {
      images = .shared
      self.enabled = enabled
    }

    isolated deinit { images.remove(namespace: namespace) }

    /// The retained picture for a tab in this window.
    public func image(for id: String) -> CGImage? { images.image(for: namespace + id) }

    /// Erases a closed or replaced tab.
    public func forget(_ id: String) {
      images.remove(namespace + id)
      if sourceID == id {
        source = nil
        sourceID = nil
      }
    }

    /// Releases this scope's pictures on a memory warning.
    public func removePictures() { images.remove(namespace: namespace) }

    /// Releases the captured pictures and the current pane.
    public func clear() {
      removePictures()
      source = nil
      sourceID = nil
    }

    /// Prevents a departing account's still-mounted views from adding pictures.
    public func invalidate() {
      enabled = false
      clear()
    }

    /// Records the visible pane immediately before navigation or overview presentation.
    public func capture(_ id: String) {
      guard enabled, sourceID == id, let source, Self.isVisible(source), let window = source.window,
        window.isKeyWindow, window.windowScene?.activationState == .foregroundActive,
        window.traitCollection.sceneCaptureState != .active,
        window.rootViewController?.presentedViewController == nil
      else { return }
      let bounds = source.convert(source.bounds, to: window).intersection(window.bounds)
      guard !bounds.isEmpty, !bounds.isNull else { return }
      guard !Self.containsSecureField(in: window, intersecting: bounds, window: window) else {
        forget(id)
        return
      }
      let format = UIGraphicsImageRendererFormat()
      let scale = images.scale(for: bounds.size, screenScale: window.traitCollection.displayScale)
      format.scale = 1
      format.opaque = true
      let pixels = CGSize(
        width: max(1, floor(bounds.width * scale)), height: max(1, floor(bounds.height * scale)))
      let renderer = UIGraphicsImageRenderer(size: pixels, format: format)
      var drawn = false
      let image = renderer.image { context in
        context.cgContext.scaleBy(x: scale, y: scale)
        context.cgContext.translateBy(x: -bounds.minX, y: -bounds.minY)
        drawn = window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
      }
      if drawn, let picture = image.cgImage { store(picture, for: id) }
    }

    func store(_ picture: CGImage, for id: String) {
      if enabled { images.store(picture, for: namespace + id) }
    }

    func register(_ view: UIView, id: String, visible: Bool) {
      if visible && enabled {
        sourceID = id
        source = view
      } else if source === view {
        source = nil
        sourceID = nil
      }
    }

    /// The generic overview outside a connected tab host captures only its current eligible window.
    func captureOverview(_ tab: TabItemState, in window: UIWindow?) {
      guard tab.kind.allowsOverviewPicture, tab.viewMode != .terminal, let window else { return }
      register(window, id: tab.id, visible: true)
      capture(tab.id)
      register(window, id: tab.id, visible: false)
    }

    private static func isVisible(_ view: UIView) -> Bool {
      guard !view.isHidden, view.alpha > 0.01 else { return false }
      return view.superview.map(isVisible) ?? (view is UIWindow)
    }

    private static func containsSecureField(
      in view: UIView, intersecting bounds: CGRect, window: UIWindow
    ) -> Bool {
      guard !view.isHidden, view.alpha > 0.01 else { return false }
      if let field = view as? UITextField, field.isSecureTextEntry,
        field.convert(field.bounds, to: window).intersects(bounds)
      {
        return true
      }
      return view.subviews.contains {
        containsSecureField(in: $0, intersecting: bounds, window: window)
      }
    }
  }

  extension TabKind {
    /// Web pages, extensions, terminals and composite grids can display sensitive external content.
    public var allowsOverviewPicture: Bool {
      switch self {
      case .browser, .agentBrowser, .remoteBrowser, .terminal, .agentTerminal, .extensionPage,
        .grid:
        false
      case .chat, .sideChat, .newTab, .pullRequest, .newSession, .inbox, .canvas, .automations,
        .workflows, .usage, .project:
        true
      }
    }
  }

  extension NativeViewContext {
    /// The active window's account-scoped tab overview pictures.
    public var tabPreviewCapture: TabPreviewCapture? {
      get { self[TabPreviewCaptureOption.self] }
      set { self[TabPreviewCaptureOption.self] = newValue }
    }

    private enum TabPreviewCaptureOption: NativeContextKey {
      static let defaultValue: TabPreviewCapture? = nil
    }
  }

  extension NativeViewContext {
    /// Only the focused, visible pane can contribute a picture. Forget content that became private.
    public func registerTabPreview(of view: UIView, id: String, allowed: Bool) {
      guard let capture = tabPreviewCapture else { return }
      if !allowed { capture.forget(id) }
      capture.register(view, id: id, visible: allowed && isActiveTabPane && !isTabContentHidden)
    }
  }
#endif
