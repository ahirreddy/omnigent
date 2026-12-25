#if os(iOS)
  import CoreTransferable
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  struct MobileProjectDirectory: NativeControlConfiguration {
    nonisolated struct Key: Hashable, Sendable {
      let project: String
      let entry: ProjectFolderEntry.ID
      nonisolated var reuseID: String {
        switch entry {
        case .folder: "folder"
        case .session: "sidebar-recent"
        case .more: "more"
        case .notice, .composing: "note"
        }
      }
    }
    enum Item {
      case header(() -> SidebarProjectSource)
      case session(SessionSummary, () -> SidebarSessionSource)
      case composing(SidebarBoxPart)
      case notice(loading: Bool)
      case more(SidebarProjectMore)
    }
    let sidebar: SidebarView
    private(set) var items: [Key: Item] = [:]
    private(set) var groups: [(name: String, keys: [Key])] = []

    init(sidebar: SidebarView, index: SidebarFamilies.Index? = nil) {
      self.sidebar = sidebar
      let index = index ?? SidebarFamilies.Index(sidebar.state.list.sessions)
      let expanded = sidebar.expandedProjects
      for project in sidebar.state.projects {
        let listed = sidebar.listedProject(
          project, index: index, expanded: expanded.contains(project.id))
        var keys: [Key] = []
        for entry in listed.entries {
          let key = Key(project: project.id, entry: entry.id)
          guard items[key] == nil else { continue }
          switch entry {
          case .folder: items[key] = .header { listed.resolve().nativeHeader }
          case .composing: items[key] = .composing(listed.entries.count > 2 ? .middle : .bottom)
          case .notice: items[key] = .notice(loading: listed.folder?.pages.waitsForSessions == true)
          case .more: items[key] = listed.folder.map { .more($0.nativeMore) }
          case .session(let session):
            guard let folder = listed.folder else { continue }
            items[key] = .session(session) {
              sidebar.tableSession(
                session, place: sidebar.rowPlace(session, in: project, layout: folder.layout),
                box: folder.boxPart(for: session))
            }
          }
          keys.append(key)
        }
        groups.append((project.name, keys))
      }
    }

    func matching(_ query: String) -> [Key] {
      groups.flatMap { query.isEmpty || $0.name.localizedStandardContains(query) ? $0.keys : [] }
    }

    typealias Coordinator = Void
    typealias Control = MobileProjectDirectoryController
    func makeControl(context: Context) -> MobileProjectDirectoryController { .init(style: .plain) }
    func refresh(_ controller: MobileProjectDirectoryController, context: Context) {
      controller.show(self, environment: context.environment)
    }

    func configure(_ cell: UITableViewCell, key: Key, environment: NativeViewContext) {
      guard let item = items[key] else { return }
      cell.selectionStyle = .none
      var (box, selected) = (SidebarBoxPart.bottom, false)
      switch item {
      case .header(let resolve):
        let header = resolve()
        (box, selected) = (header.box, header.opensBoard && header.pages.isBoardShown)
        (cell as? MobileProjectHeaderCell)?.show(
          header, account: sidebar.state.disclosureAccount, environment: environment)
      case .session(let summary, let resolve):
        let model = resolve()
        (box, selected) = (model.box ?? .bottom, sidebar.rowIsSelected(summary))
        (cell as? MobileRecentSessionCell)?.show(model, environment: environment)
      case .more(let more):
        (cell as? MobileProjectMoreCell)?.show(more, environment: environment)
      case .composing(let part):
        (selected, box) = (true, part)
        cell.showProjectNote(title: String(localized: "New session"), composing: key.project)
      case .notice(let loading):
        cell.showProjectNote(title: loading ? nil : String(localized: "No sessions"))
      }
      cell.showProjectBox(box, selected: selected)
    }

    @discardableResult
    func open(_ cell: UITableViewCell, key: Key, environment: NativeViewContext) -> Bool {
      guard environment.isEnabled, let item = items[key] else { return false }
      switch item {
      case .header:
        guard let header = (cell as? MobileProjectHeaderCell)?.source else { return false }
        if header.opensBoard { sidebar.select(.project(key.project)) } else { header.toggle() }
      case .session(let session, _): sidebar.select(sidebar.state.destination(of: session))
      case .composing: sidebar.select(.newSession)
      case .more(let more) where !more.isWaiting: more.more()
      default: return false
      }
      return true
    }
  }

  final class MobileProjectDirectoryController: MobileSessionTableController {
    private typealias Key = MobileProjectDirectory.Key
    private var directory: MobileProjectDirectory?
    private var environment = NativeViewContext()
    private let search = UISearchTextField()
    private let empty = UILabel()
    private var displayed: [Key] = []
    private lazy var source = UITableViewDiffableDataSource<Int, Key>(
      tableView: tableView
    ) { [weak self] table, path, key in
      let cell = table.dequeueReusableCell(withIdentifier: key.reuseID, for: path)
      self?.configure(cell, key: key)
      return cell
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      registerProjectCells()
      (
        tableView.accessibilityIdentifier, search.placeholder, search.accessibilityIdentifier,
        search.returnKeyType, search.autocorrectionType, search.adjustsFontForContentSizeCategory,
        search.font
      ) = (
        "phone-project-list", String(localized: "Find a project"), "phone-project-search", .search,
        .no, true, .preferredFont(forTextStyle: .body)
      )
      search.addTarget(self, action: #selector(filterProjects), for: .editingChanged)
      search.addTarget(self, action: #selector(endSearch), for: .editingDidEndOnExit)
      let header = UIView(frame: CGRect(x: 0, y: 0, width: tableView.bounds.width, height: 48))
      header.addSubview(search)
      (
        tableView.tableHeaderView, empty.textColor, empty.numberOfLines, empty.textAlignment,
        empty.font, empty.adjustsFontForContentSizeCategory, tableView.backgroundView
      ) = (header, .secondaryLabel, 0, .center, .preferredFont(forTextStyle: .body), true, empty)
      _ = source
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      guard let header = tableView.tableHeaderView else { return }
      let height = max(48, search.intrinsicContentSize.height + 12)
      if header.frame.height != height {
        header.frame.size.height = height
        tableView.tableHeaderView = header
      }
      search.frame = header.bounds.insetBy(dx: 24, dy: 6)
    }

    func show(_ model: MobileProjectDirectory, environment: NativeViewContext) {
      loadViewIfNeeded()
      beginCellUpdates()
      if directory?.sidebar.state.disclosureAccount != model.sidebar.state.disclosureAccount {
        search.text = ""
      }
      (self.environment, directory) = (environment, model)
      filterProjects()
      refreshVisibleCells()
    }

    override func refresh(_ cell: UITableViewCell, at path: IndexPath) {
      if let key = source.itemIdentifier(for: path) { configure(cell, key: key) }
    }

    @objc private func endSearch() { search.resignFirstResponder() }

    @objc private func filterProjects() {
      guard let directory else { return }
      let query = (search.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let keys = directory.matching(query)
      empty.isHidden = !keys.isEmpty
      if keys.isEmpty {
        empty.text = String(localized: query.isEmpty ? "No projects" : "No matching projects")
      }
      guard displayed != keys else { return }
      displayed = keys
      applySnapshot(to: source, sections: [(0, keys)])
    }

    private func configure(_ cell: UITableViewCell, key: Key) {
      didConfigure(cell)
      directory?.configure(cell, key: key, environment: environment)
      bindOpen(
        cell, key: key, lookup: { [weak self] in self?.source.itemIdentifier(for: $0) },
        open: { [weak self] cell, key in
          guard let self else { return false }
          return directory?.open(cell, key: key, environment: environment) ?? false
        })
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
      tableView.deselectRow(at: path, animated: false)
      if let key = source.itemIdentifier(for: path), let cell = tableView.cellForRow(at: path) {
        directory?.open(cell, key: key, environment: environment)
      }
    }

    override func tableView(
      _ tableView: UITableView, contextMenuConfigurationForRowAt path: IndexPath, point: CGPoint
    ) -> UIContextMenuConfiguration? { defaultContextMenu(at: path) }
  }

  final class MobileProjectHeaderCell: MobileSidebarHomeController.Cell {
    private let name = TouchPrimaryActionButton(type: .system)
    private let mute = NativeIcon(symbol: "bell.slash")
    private let activity = SidebarHiddenBadgeView(frame: .zero)
    private let toggle = TouchPrimaryActionButton(type: .system)
    private var hoverActions: UIStackView?
    private let pager = SidebarProjectSource.Pager()
    private let dragDrop = MobileStringDragDrop()
    private var account: String?
    private(set) var source: SidebarProjectSource?
    private var environment = NativeViewContext()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      name.contentHorizontalAlignment = .leading
      name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      name.addAction(UIAction { [weak self] _ in _ = self?.open?() }, for: .primaryActionTriggered)
      (toggle.tintColor, toggle.isPointerInteractionEnabled) = (.secondaryLabel, true)
      toggle.addAction(
        UIAction { [weak self] _ in self?.source?.toggle() }, for: .primaryActionTriggered)
      let line = UIStackView(arrangedSubviews: [name, mute, activity, toggle])
      (line.alignment, line.spacing) = (.center, Theme.Spacing.extraSmall)
      pinToContentView(line, leading: 28, trailing: 16, top: 2, bottom: 2)
      NSLayoutConstraint.activate([
        mute.widthAnchor.constraint(equalToConstant: 16),
        toggle.widthAnchor.constraint(equalToConstant: 44),
        toggle.heightAnchor.constraint(equalToConstant: 44),
      ])
      dragDrop.configure(
        on: self, drag: true, drop: true,
        dragProvider: { [weak self] in
          guard let self, let id = source?.project.id, matches(id, account: account) else {
            return nil
          }
          let provider = NSItemProvider()
          provider.register(SidebarDragItem.project(id).payload)
          return provider
        },
        canDrop: { [weak self] in
          guard let self, let id = source?.project.id else { return false }
          return matches(id, account: account)
        },
        highlight: { [weak self] in self?.isHighlighted = $0 },
        prepareDrop: { [weak self] in
          guard let self, let id = source?.project.id else { return nil }
          let account = self.account
          return { [weak self] item, _ in
            if let self, matches(id, account: account) { _ = source?.drop(item) }
          }
        })
      onHover { [weak self] in self?.showHoverActions($0) }
      isAccessibilityElement = false
    }
    required init?(coder: NSCoder) { nil }

    override func prepareForReuse() {
      super.prepareForReuse()
      showHoverActions(false)
      activity.clear()
      pager.update(nil)
      source = nil
    }

    func show(_ header: SidebarProjectSource, account: String?, environment: NativeViewContext) {
      if self.account != account || source?.project.id != header.project.id {
        showHoverActions(false)
        activity.clear()
        pager.update(nil)
      }
      (self.account, self.environment) = (account, environment)
      let (project, expanded, id) = (header.project, header.expanded, header.project.id)
      if source?.project.name != project.name || source?.project.icon != project.icon {
        var label = UIButton.Configuration.plain()
        (
          label.title, label.image, label.imagePadding, label.baseForegroundColor,
          label.titleLineBreakMode, label.contentInsets
        ) = (
          (project.icon.map { "\($0)  " } ?? "") + project.name,
          project.icon == nil ? UIImage(systemName: "folder") : nil, Theme.Spacing.small,
          PhoneSidebarStyle.ink, .byTruncatingTail, .zero
        )
        label.setFont(.preferredFont(forTextStyle: .body))
        name.configuration = label
      }
      source = header
      if hoverActions != nil { showHoverActions(true) }
      (name.isEnabled, mute.isHidden, toggle.isEnabled) = (
        environment.isEnabled, !project.isMuted, environment.isEnabled
      )
      name.configureAccessibility(
        id: "sidebar-project-\(id)", label: project.name,
        value: project.isMuted ? String(localized: "Muted project") : nil,
        selected: header.opensBoard && header.pages.isBoardShown)
      name.accessibilityCustomActions =
        !project.isPlaceholder && header.menu.actions.newSessionInProject != nil
        ? [
          UIAccessibilityCustomAction(name: String(localized: "New session in project")) {
            [weak self] _ in
            guard let self, matches(id, account: account), let source,
              let newSession = source.menu.actions.newSessionInProject
            else { return false }
            newSession(source.project)
            return true
          }
        ] : nil
      activity.show(key: id, hidden: header.marker, in: environment)
      toggle.setImage(
        UIImage(systemName: expanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical"),
        for: .normal)
      toggle.configureAccessibility(
        id: "sidebar-project-toggle-\(id)",
        label: String(localized: expanded ? "Collapse project" : "Expand project"),
        value: String(localized: expanded ? "Expanded" : "Collapsed"))
      pager.update(header)
    }

    private func matches(_ id: String, account: String?) -> Bool {
      self.account == account && source?.project.id == id
        && source?.project.isPlaceholder == false && environment.isEnabled
    }

    func menuConfiguration() -> UIContextMenuConfiguration? {
      guard let id = source?.project.id, matches(id, account: account) else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) {
        [weak self, account] _ in self?.menu(id, account: account)
      }
    }

    private func menu(_ id: String, account: String?) -> UIMenu? {
      guard matches(id, account: account), let source else { return nil }
      return source.menu.nativeMenu(in: environment) { [weak self] in
        self?.matches(id, account: account) == true
      }
    }

    func showHoverActions(_ visible: Bool) {
      guard visible, let source, matches(source.project.id, account: account),
        let line = activity.superview as? UIStackView
      else {
        hoverActions?.removeFromSuperview()
        hoverActions = nil
        activity.isHidden = activity.activity.isEmpty
        return
      }
      let canCreate = source.menu.actions.newSessionInProject != nil
      if let hoverActions {
        hoverActions.arrangedSubviews.first?.isHidden = !canCreate
        return
      }
      let id = source.project.id
      let create = TouchPrimaryActionButton(type: .system)
      create.setImage(UIImage(systemName: "plus.bubble"), for: .normal)
      create.configureAccessibility(
        id: "project-new-session", label: String(localized: "New session in project"))
      create.addAction(
        UIAction { [weak self, account] _ in
          if let self, matches(id, account: account), let header = self.source {
            header.menu.actions.newSessionInProject?(header.project)
          }
        }, for: .primaryActionTriggered)
      create.isHidden = !canCreate
      let actions = UIButton(type: .system)
      actions.setImage(UIImage(systemName: "ellipsis"), for: .normal)
      (actions.accessibilityLabel, actions.showsMenuAsPrimaryAction) = (
        String(localized: "Project actions"), true
      )
      actions.menu = UIMenu.deferred { [weak self, account] in
        self?.menu(id, account: account)?.children ?? []
      }
      let controls = UIStackView(arrangedSubviews: [create, actions])
      (controls.tintColor, controls.spacing, hoverActions, activity.isHidden) = (
        .secondaryLabel, Theme.Spacing.small, controls, true
      )
      line.insertArrangedSubview(controls, at: line.arrangedSubviews.count - 1)
    }
  }

  final class MobileProjectMoreCell: UITableViewCell {
    private let moreView = SidebarMoreView(frame: .zero)
    private let observation = SidebarHiddenActivity()
    private var projectID: String?
    private var hidden: SidebarHiddenMarker?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      moreView.horizontalInset = 28
      pinToContentView(moreView, leading: 0, trailing: 0, minHeight: 48)
    }
    required init?(coder: NSCoder) { nil }

    override func prepareForReuse() {
      super.prepareForReuse()
      observation.cancel()
      (projectID, hidden) = (nil, nil)
    }
    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil { observation.cancel() } else { observe() }
    }

    func show(_ more: SidebarProjectMore, environment: NativeViewContext) {
      let changed = projectID != more.projectID
      if changed { observation.cancel() }
      (projectID, hidden) = (more.projectID, more.marker)
      moreView.show(more, environment: environment, resetMarker: changed)
      if window != nil { observe() }
    }

    private func observe() {
      observation.show(hidden) { [weak self] in self?.moreView.showMarker($0) }
    }
  }

  final class MobileSidebarHeadingCell: UITableViewCell {
    private let disclosure = TouchPrimaryActionButton(type: .system)
    private let activity = SidebarHiddenBadgeView(frame: .zero)
    private let line = UIStackView()
    let actions = MobileSidebarHeadingActions(frame: .zero)
    private let dragDrop = MobileStringDragDrop()
    private var source: SidebarHeadingSource?
    private var account: String?
    private var environment = NativeViewContext()
    private let inset = Theme.Spacing.medium

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      (
        isAccessibilityElement, selectionStyle, backgroundColor,
        disclosure.contentHorizontalAlignment, disclosure.isPointerInteractionEnabled,
        line.alignment, contentView.layer.cornerRadius
      ) = (false, .none, .clear, .leading, true, .center, Theme.Radius.small)
      disclosure.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      disclosure.addAction(
        UIAction { [weak self] _ in self?.source?.toggle() }, for: .primaryActionTriggered)
      for view in [disclosure, activity, UIView(), actions] { line.addArrangedSubview(view) }
      pinToContentView(line, leading: inset, trailing: inset)
      disclosure.heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.Control.target)
        .isActive = true
      dragDrop.configure(
        on: self,
        canDrop: { [weak self] in self?.source?.drop != nil && self?.environment.isEnabled == true },
        highlight: { [weak self] in self?.target($0) },
        prepareDrop: { [weak self] in
          guard let self, let title = source?.title else { return nil }
          let account = self.account
          return { [weak self] item, _ in
            if let self, self.account == account, source?.title == title, environment.isEnabled {
              _ = source?.drop?(item)
            }
          }
        })
    }
    required init?(coder: NSCoder) { nil }

    override func prepareForReuse() {
      super.prepareForReuse()
      source = nil
      actions.clear()
      activity.clear()
      target(false)
    }

    func show(
      _ section: SidebarSections.Section, sidebar: SidebarView, environment: NativeViewContext
    ) {
      show(
        sidebar.heading(section, expanded: sidebar.expansion(of: section.title)),
        account: sidebar.state.disclosureAccount, environment: environment)
    }

    func showGrids(sidebar: SidebarView, environment: NativeViewContext) {
      show(
        .init(title: "Grids", expansion: sidebar.expansion(of: "Grids")),
        account: sidebar.state.disclosureAccount, environment: environment)
    }

    func show(_ next: SidebarHeadingSource, account: String?, environment: NativeViewContext) {
      if self.account != account || source?.title != next.title {
        activity.clear()
        target(false)
      }
      let refresh =
        source?.title != next.title || source?.expanded != next.expanded
        || self.environment.layoutDirection != environment.layoutDirection
        || self.environment.dynamicTypeSize != environment.dynamicTypeSize
        || self.environment.legibilityWeight != environment.legibilityWeight
        || self.environment.locale != environment.locale
      (self.account, self.environment, source) = (account, environment, next)
      if next.drop == nil || !environment.isEnabled { target(false) }
      (line.tintColor, disclosure.isEnabled) = (
        Theme.mutedText.resolve(in: environment), environment.isEnabled
      )
      if refresh { showDisclosure(next) }
      if let marker = next.marker {
        activity.show(key: next.title, hidden: marker, in: environment)
      } else {
        activity.clear()
      }
      actions.show(next.controls, title: next.title, account: account, environment: environment)
      setNeedsLayout()
    }

    private func showDisclosure(_ next: SidebarHeadingSource) {
      line.applyDirection(environment)
      let font = UIFont.systemFont(
        ofSize: environment.font(.caption1).pointSize,
        weight: environment.legibilityWeight == .bold ? .semibold : .medium)
      let control = next.disclosure
      var config = UIButton.Configuration.plain()
      (config.contentInsets, config.imagePadding, config.title, config.titleLineBreakMode) = (
        .zero, Theme.Spacing.extraSmall, next.title, .byTruncatingTail
      )
      config.image = UIImage(
        systemName: control.symbol, withConfiguration: UIImage.SymbolConfiguration(font: font))
      config.setFont(font)
      (disclosure.configuration, disclosure.semanticContentAttribute) = (
        config, line.semanticContentAttribute
      )
      disclosure.configureAccessibility(
        id: control.id, label: next.title,
        value: String(localized: next.expanded ? "Expanded" : "Collapsed", locale: environment.locale))
      (disclosure.accessibilityTraits, disclosure.toolTip) = ([.button, .header], control.title)
    }

    private func target(_ active: Bool) {
      if active {
        contentView.layer.borderColor = ThemeColor.border.resolve(in: environment).cgColor
      }
      contentView.layer.borderWidth = active ? 1.5 : 0
    }

    override func layoutSubviews() {
      actions.fit(
        in: bounds.width - 2 * inset - disclosure.intrinsicContentSize.width
          - (activity.isHidden ? 0 : activity.intrinsicContentSize.width))
      super.layoutSubviews()
    }
  }

  final class MobileSidebarHeadingActions: UIStackView {
    private var controls: [UIButton] = []
    private lazy var overflow = makeButton()
    private var inlineCount = 0
    private var title: String?
    private var buttons: [SidebarHeadingSource.Control] = []
    private var account: String?
    private var environment = NativeViewContext()

    override init(frame: CGRect) {
      super.init(frame: frame)
      overflow.isHidden = true
      addArrangedSubview(overflow)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    func clear() {
      (title, buttons) = (nil, [])
      if !isHidden { isHidden = true }
    }

    func show(
      _ buttons: [SidebarHeadingSource.Control], title: String, account: String?,
      environment: NativeViewContext
    ) {
      (self.buttons, self.title, self.account, self.environment) = (
        buttons, title, account, environment
      )
      applyDirection(environment)
      if isHidden != buttons.isEmpty { isHidden = buttons.isEmpty }
      while controls.count > buttons.count { controls.removeLast().removeFromSuperview() }
      while controls.count < buttons.count {
        let button = makeButton(index: controls.count)
        insertArrangedSubview(button, at: arrangedSubviews.count - 1)
        controls.append(button)
      }
      for (button, control) in zip(controls, buttons) { configure(button, control) }
      if controls.count > 1 {
        configure(
          overflow,
          .init(
            id: SidebarHeadingSource.overflowID(for: title),
            title: SidebarHeadingSource.overflowTitle(for: title, locale: environment.locale),
            symbol: "ellipsis"))
      }
    }

    var idealWidth: CGFloat { CGFloat(buttons.count) * Theme.Control.target }

    @discardableResult
    func fit(in room: CGFloat) -> CGFloat {
      guard !isHidden else { return 0 }
      inlineCount = SidebarHeadingSource.inlineCount(
        total: controls.count, room: room, slotWidth: Theme.Control.target)
      for (index, control) in controls.enumerated() where control.isHidden != (index >= inlineCount)
      { control.isHidden = index >= inlineCount }
      if overflow.isHidden != (inlineCount == controls.count) {
        overflow.isHidden = inlineCount == controls.count
      }
      return min(
        idealWidth, CGFloat(max(1, Int(floor(room / Theme.Control.target)))) * Theme.Control.target)
    }

    private func makeButton(index: Int? = nil) -> UIButton {
      let button = UIButton(type: .system)
      button.isPointerInteractionEnabled = true
      let width = button.widthAnchor.constraint(equalToConstant: Theme.Control.target)
      width.priority = UILayoutPriority(999)
      NSLayoutConstraint.activate([
        width, button.heightAnchor.constraint(equalToConstant: Theme.Control.target),
      ])
      if let index {
        button.addAction(
          UIAction { [weak self] _ in
            if let self, environment.isEnabled, buttons.indices.contains(index) {
              buttons[index].press?()
            }
          }, for: .primaryActionTriggered)
      }
      return button
    }

    private func configure(_ button: UIButton, _ control: SidebarHeadingSource.Control) {
      let menu = button === overflow || control.menu != nil
      let localized = String(
        localized: String.LocalizationValue(control.title), locale: environment.locale)
      if button.accessibilityIdentifier != control.id {
        button.setImage(UIImage(systemName: control.symbol), for: .normal)
      }
      button.configureAccessibility(id: control.id, label: localized, help: control.hint)
      (button.toolTip, button.isEnabled, button.showsMenuAsPrimaryAction) = (
        localized, environment.isEnabled, menu
      )
      if menu, button.menu == nil {
        button.menu = UIMenu.deferred { [weak self, weak button] in
          button?.accessibilityIdentifier.flatMap { self?.menuItems(for: $0) } ?? []
        }
      } else if !menu {
        button.menu = nil
      }
    }

    func menuItems(for id: String) -> [UIMenuElement] {
      guard let title else { return [] }
      let locale = environment.locale
      let valid = { [weak self, account, ids = buttons.map(\.id)] in
        guard let self else { return false }
        return self.account == account && self.title == title && self.environment.isEnabled
          && self.buttons.map(\.id) == ids
      }
      if let control = buttons.first(where: { $0.id == id }) {
        return control.menu?(locale).elements(valid) ?? []
      }
      guard id == SidebarHeadingSource.overflowID(for: title) else { return [] }
      return buttons.dropFirst(inlineCount).map { control in
        let title = String(localized: String.LocalizationValue(control.title), locale: locale)
        let image = UIImage(systemName: control.symbol)
        if let menu = control.menu?(locale) {
          return UIMenu(title: title, image: image, children: menu.elements(valid))
        }
        let action = UIAction(title: title, image: image) { [weak self] _ in
          if valid() { self?.buttons.first { $0.id == control.id }?.press?() }
        }
        action.accessibilityIdentifier = control.id
        return action
      }
    }
  }

  final class SidebarHeadingMenu {
    var title = ""
    private var items: [(@escaping () -> Bool) -> UIMenuElement] = []
    static func sidebarMenu() -> SidebarHeadingMenu { SidebarHeadingMenu() }
    func addSidebarSeparator() {}
    func addSidebarHeader(_ heading: String) { title = heading }

    func sidebarSubmenu(_ title: String, symbol: String? = nil, enabled: Bool = true)
      -> SidebarHeadingMenu
    {
      let submenu = SidebarHeadingMenu()
      items.append { valid in
        UIMenu(
          title: title, image: symbol.flatMap { UIImage(systemName: $0) },
          children: submenu.elements { enabled && valid() })
      }
      return submenu
    }

    func sidebarAction(
      _ title: String, symbol: String? = nil, checked: Bool = false, enabled: Bool = true,
      destructive: Bool = false, perform: @escaping @MainActor () -> Void
    ) {
      items.append { valid in
        var attributes: UIMenuElement.Attributes = destructive ? .destructive : []
        if !enabled { attributes.insert(.disabled) }
        return UIAction(
          title: title, image: symbol.flatMap { UIImage(systemName: $0) },
          attributes: attributes, state: checked ? .on : .off
        ) { _ in if enabled && valid() { perform() } }
      }
    }

    func elements(_ valid: @escaping () -> Bool) -> [UIMenuElement] {
      let children = items.map { $0(valid) }
      return title.isEmpty
        ? children : [UIMenu(title: title, options: .displayInline, children: children)]
    }
  }

  struct MobilePhoneSidebarHeader: NativeControlConfiguration {
    let sidebar: SidebarView
    let page: PhoneSidebarSection
    let back: () -> Void
    typealias Coordinator = Void
    typealias Control = MobilePhoneSidebarHeaderView
    func makeControl(context: Context) -> MobilePhoneSidebarHeaderView { .init() }
    func refresh(_ view: MobilePhoneSidebarHeaderView, context: Context) {
      view.show(self, environment: context.environment)
    }
    func measure(
      _ proposal: ControlSizeLimit, control uiView: MobilePhoneSidebarHeaderView, context: Context
    ) -> CGSize? { uiView.size(width: proposal.width) }
  }

  final class MobilePhoneSidebarHeaderView: UIView {
    private let home = SidebarHeaderView()
    private let back = TouchPrimaryActionButton(type: .system)
    private let title = NativeLabel("", lines: 1)
    private let actions = MobileSidebarHeadingActions(frame: .zero)
    private let close = TouchPrimaryActionButton(type: .system)
    private var goBack: (() -> Void)?
    private var dismiss: (() -> Void)?
    private let closeSize: CGFloat = 48
    private let homeInset: CGFloat = 28

    override init(frame: CGRect) {
      super.init(frame: frame)
      (title.textColor, title.isHeading, actions.tintColor) = (
        PhoneSidebarStyle.ink, true, PhoneSidebarStyle.ink
      )
      for (button, symbol, id, fire): (TouchPrimaryActionButton, String, String, () -> Void) in [
        (back, "chevron.backward", "phone-sidebar-back", { [weak self] in self?.goBack?() }),
        (close, "sidebar.left", "phone-sidebar-close", { [weak self] in self?.dismiss?() }),
      ] {
        button.setImage(UIImage(systemName: symbol), for: .normal)
        button.identify(id)
        button.addAction(UIAction { _ in fire() }, for: .primaryActionTriggered)
        (button.tintColor, button.isPointerInteractionEnabled) = (PhoneSidebarStyle.ink, true)
      }
      for view in [home, back, title, actions, close] as [UIView] { addSubview(view) }
    }
    required init?(coder: NSCoder) { nil }

    func show(_ next: MobilePhoneSidebarHeader, environment: NativeViewContext) {
      let (sidebar, isHome) = (next.sidebar, next.page == .home)
      applyDirection(environment)
      goBack = isHome ? nil : next.back
      dismiss = sidebar.closePhoneSidebar
      (
        home.isHidden, back.isHidden, title.isHidden, close.isHidden, back.isEnabled,
        close.isEnabled, back.accessibilityLabel, close.accessibilityLabel
      ) = (
        !isHome, isHome, isHome, dismiss == nil, environment.isEnabled, environment.isEnabled,
        String(localized: "Back", locale: environment.locale),
        String(localized: "Close sidebar", locale: environment.locale)
      )
      close.setSurface(
        background: .systemBackground, border: PhoneSidebarStyle.divider.resolved(in: environment),
        borderWidth: 1, cornerRadius: closeSize / 2, continuous: false)
      if isHome {
        home.show(state: sidebar.state, actions: sidebar.actions, in: environment)
      } else {
        title.font = environment.font(.headline)
        title.align(environment.layoutDirection == .rightToLeft ? .right : .left)
        title.value = String(
          localized: next.page == .projects ? "Projects" : "All sessions",
          locale: environment.locale)
      }
      if next.page == .projects {
        actions.show(
          sidebar.projectHeadingControls, title: "Projects",
          account: sidebar.state.disclosureAccount, environment: environment)
      } else {
        actions.clear()
      }
      invalidateIntrinsicContentSize()
      setNeedsLayout()
    }

    override var intrinsicContentSize: CGSize { size(width: nil) }

    func size(width: CGFloat?) -> CGSize {
      let proposed = width.flatMap { $0.isFinite ? max(0, $0) : nil }
      let button = close.isHidden ? 0 : closeSize
      let content: CGSize
      if home.isHidden {
        content = CGSize(
          width: Theme.Control.target + title.intrinsicContentSize.width + actions.idealWidth,
          height: max(Theme.Control.target, title.intrinsicContentSize.height))
      } else {
        let padding = homeInset + Theme.Spacing.small
        let brand = home.frames(width: proposed.map { max(0, $0 - button - padding) }).size
        content = CGSize(
          width: brand.width + padding, height: brand.height + 2 * Theme.Spacing.small)
      }
      return CGSize(
        width: proposed ?? (content.width + button), height: max(content.height, button))
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let (rtl, end) = (isLayoutRightToLeft, bounds.width - (close.isHidden ? 0 : closeSize))
      if !close.isHidden {
        close.place(in: bounds.horizontalSlot(end, width: closeSize, height: closeSize, rtl: rtl))
      }
      if home.isHidden {
        let target = Theme.Control.target
        let width = actions.fit(in: end - target - title.intrinsicContentSize.width)
        back.place(in: bounds.horizontalSlot(0, width: target, height: target, rtl: rtl))
        title.place(
          in: bounds.horizontalSlot(
            target, width: max(0, end - width - target), height: bounds.height, rtl: rtl))
        if !actions.isHidden {
          actions.place(
            in: bounds.horizontalSlot(end - width, width: width, height: target, rtl: rtl))
        }
      } else {
        let width = max(0, end - homeInset - Theme.Spacing.small)
        home.place(
          in: bounds.horizontalSlot(
            homeInset, width: width, height: home.frames(width: width).size.height, rtl: rtl))
      }
    }
  }

  struct MobileSidebarSearchBar: NativeControlConfiguration {
    let text: String
    let relay: SearchTextRelay
    func makeCoordinator() -> Coordinator { Coordinator(relay) }
    typealias Control = UISearchBar

    func makeControl(context: Context) -> UISearchBar {
      let bar = UISearchBar()
      (bar.searchBarStyle, bar.autocapitalizationType, bar.autocorrectionType, bar.delegate) = (
        .minimal, .none, .no, context.coordinator
      )
      bar.searchTextField.adjustsFontForContentSizeCategory = true
      bar.searchTextField.identify("sidebar-session-search")
      return bar
    }

    func measure(_ proposal: ControlSizeLimit, control bar: UISearchBar, context: Context)
      -> CGSize?
    {
      guard let width = proposal.width, width.isFinite else { return nil }
      let size = bar.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
      return CGSize(width: width, height: max(Theme.Control.target, size.height))
    }

    func refresh(_ bar: UISearchBar, context: Context) {
      let (environment, field) = (context.environment, bar.searchTextField)
      let prompt = String(localized: "Search sessions", locale: environment.locale)
      bar.applyDirection(environment)
      let size = environment.dynamicTypeSize.category
      if bar.traitCollection.preferredContentSizeCategory != size {
        bar.traitOverrides.preferredContentSizeCategory = size
      }
      if bar.placeholder != prompt {
        (bar.placeholder, field.accessibilityLabel) = (prompt, prompt)
      }
      if field.isEnabled != environment.isEnabled { field.isEnabled = environment.isEnabled }
      if bar.text != text, field.markedTextRange == nil { bar.text = text }
    }

    final class Coordinator: NSObject, UISearchBarDelegate {
      private let relay: SearchTextRelay
      init(_ relay: SearchTextRelay) { self.relay = relay }
      func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        if relay.latest.wrappedValue != searchText { relay.latest.wrappedValue = searchText }
      }
      func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) {
        searchBar.setShowsCancelButton(true, animated: true)
      }
      func searchBarTextDidEndEditing(_ searchBar: UISearchBar) {
        searchBar.setShowsCancelButton(false, animated: true)
      }
      func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        let field = searchBar.searchTextField
        if field.markedTextRange != nil { field.unmarkText() } else { field.resignFirstResponder() }
      }
      func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
        searchBar.text = ""
        searchBar(searchBar, textDidChange: "")
        searchBar.searchTextField.resignFirstResponder()
      }
    }
  }
#endif
