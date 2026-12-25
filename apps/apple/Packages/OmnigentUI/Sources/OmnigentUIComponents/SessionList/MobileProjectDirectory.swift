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
      case header(() -> ProjectFolder)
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
      let idx = index ?? SidebarFamilies.Index(sidebar.state.list.sessions)
      let expanded = sidebar.expandedProjects
      for proj in sidebar.state.projects {
        let listed = sidebar.listedProject(proj, index: idx, expanded: expanded.contains(proj.id))
        var keys: [Key] = []
        for entry in listed.entries {
          let key = Key(project: proj.id, entry: entry.id)
          guard items[key] == nil else { continue }
          switch entry {
          case .folder: items[key] = .header { listed.resolve() }
          case .composing: items[key] = .composing(listed.entries.count > 2 ? .middle : .bottom)
          case .notice: items[key] = .notice(loading: listed.folder?.pages.waitsForSessions == true)
          case .more: items[key] = listed.folder.map { .more($0.nativeMore) }
          case .session(let row):
            guard let folder = listed.folder else { continue }
            items[key] = .session(row) {
              let place = sidebar.rowPlace(row, in: proj, layout: folder.layout)
              return sidebar.tableSession(row, place: place, box: folder.boxPart(for: row))
            }
          }
          keys.append(key)
        }
        groups.append((proj.name, keys))
      }
    }
    func matching(_ query: String) -> [Key] {
      groups.flatMap { query.isEmpty || $0.name.localizedStandardContains(query) ? $0.keys : [] }
    }
    typealias Control = MobileProjectDirectoryController
    typealias Coordinator = Void
    func makeControl(context: Context) -> MobileProjectDirectoryController { .init(style: .plain) }
    func refresh(_ ctrl: MobileProjectDirectoryController, context: Context) {
      ctrl.show(self, env: context.environment)
    }
    func configure(_ cell: UITableViewCell, key: Key, env: NativeViewContext) {
      guard let item = items[key] else { return }
      cell.selectionStyle = .none
      var (box, selected) = (SidebarBoxPart.bottom, false)
      switch item {
      case .header(let resolve):
        let hdr = resolve()
        (box, selected) = (hdr.box, hdr.boardsEnabled && hdr.pages.isBoardShown)
        let acc = sidebar.state.disclosureAccount
        (cell as? MobileProjectHeaderCell)?.show(hdr, account: acc, env: env)
      case .session(let row, let resolve):
        let model = resolve()
        (box, selected) = (model.box ?? .bottom, sidebar.rowIsSelected(row))
        (cell as? MobileRecentSessionCell)?.show(model, env: env)
      case .more(let more): (cell as? MobileProjectMoreCell)?.show(more, env: env)
      case .composing(let part):
        (selected, box) = (true, part)
        cell.showProjectNote(title: sloc("New session"), composing: key.project)
      case .notice(let loading): cell.showProjectNote(title: loading ? nil : sloc("No sessions"))
      }
      cell.showProjectBox(box, selected: selected)
    }
    @discardableResult func open(_ cell: UITableViewCell, key: Key, env: NativeViewContext) -> Bool
    {
      guard env.isEnabled, let item = items[key] else { return false }
      switch item {
      case .header:
        guard let hdr = (cell as? MobileProjectHeaderCell)?.source else { return false }
        if hdr.boardsEnabled { sidebar.select(.project(key.project)) } else { hdr.toggle() }
      case .session(let row, _): sidebar.select(sidebar.state.destination(of: row))
      case .composing: sidebar.select(.newSession)
      case .more(let more) where !more.isWaiting: more.more()
      default: return false
      }
      return true
    }
  }
  final class MobileProjectDirectoryController: MobileSessionTableController {
    private typealias Key = MobileProjectDirectory.Key
    private var (directory, env) = (nil as MobileProjectDirectory?, NativeViewContext())
    private let (search, empty) = (UISearchTextField(), UILabel())
    private var displayed: [Key] = []
    private lazy var source: UITableViewDiffableDataSource<Int, Key> = makeDataSource(
      reuse: \.reuseID, configure: { [weak self] cell, key in self?.configure(cell, key: key) })
    override func viewDidLoad() {
      super.viewDidLoad()
      registerProjectCells()
      tableView.accessibilityIdentifier = "phone-project-list"
      search.placeholder = sloc("Find a project")
      search.accessibilityIdentifier = "phone-project-search"
      (search.returnKeyType, search.autocorrectionType) = (.search, .no)
      search.adjustsFontForContentSizeCategory = true
      search.font = .preferredFont(forTextStyle: .body)
      search.addTarget(self, action: #selector(filterProjects), for: .editingChanged)
      search.addTarget(self, action: #selector(endSearch), for: .editingDidEndOnExit)
      let header = UIView(frame: CGRect(x: 0, y: 0, width: tableView.bounds.width, height: 48))
      header.addSubview(search)
      (tableView.tableHeaderView, tableView.backgroundView) = (header, empty)
      (empty.textColor, empty.numberOfLines, empty.textAlignment) = (.secondaryLabel, 0, .center)
      empty.font = .preferredFont(forTextStyle: .body)
      empty.adjustsFontForContentSizeCategory = true
      _ = source
    }
    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      guard let header = tableView.tableHeaderView else { return }
      let tall = max(48, search.intrinsicContentSize.height + 12)
      if header.frame.height != tall {
        header.frame.size.height = tall
        tableView.tableHeaderView = header
      }
      search.frame = header.bounds.insetBy(dx: 24, dy: 6)
    }
    func show(_ model: MobileProjectDirectory, env: NativeViewContext) {
      updateTable {
        if directory?.sidebar.state.disclosureAccount != model.sidebar.state.disclosureAccount {
          search.text = ""
        }
        (self.env, directory) = (env, model)
        filterProjects()
      }
    }
    override func refresh(_ cell: UITableViewCell, at path: IndexPath) {
      if let key = source.itemIdentifier(for: path) { configure(cell, key: key) }
    }
    @objc private func endSearch() { search.resignFirstResponder() }
    @objc private func filterProjects() {
      guard let directory else { return }
      let query = (search.text ?? "").trimmed
      let keys = directory.matching(query)
      empty.isHidden = !keys.isEmpty
      if keys.isEmpty { empty.text = sloc(query.isEmpty ? "No projects" : "No matching projects") }
      guard displayed != keys else { return }
      displayed = keys
      applySnapshot(to: source, sections: [(0, keys)])
    }
    private func configure(_ cell: UITableViewCell, key: Key) {
      didConfigure(cell)
      directory?.configure(cell, key: key, env: env)
      bindOpen(
        cell, key: key, lookup: { [weak self] in self?.source.itemIdentifier(for: $0) },
        open: { [weak self] cell, key in
          guard let self else { return false }
          return directory?.open(cell, key: key, env: env) ?? false
        })
    }
    override func openRow(at path: IndexPath) {
      if let key = source.itemIdentifier(for: path), let cell = tableView.cellForRow(at: path) {
        directory?.open(cell, key: key, env: env)
      }
    }
  }
  final class MobileProjectHeaderCell: MobileSidebarHomeController.Cell {
    private let name = TouchPrimaryActionButton(type: .system)
    private let toggle = TouchPrimaryActionButton(type: .system)
    private let mute = NativeIcon(symbol: "bell.slash")
    private let activity = SidebarHiddenBadgeView()
    private var hoverActions: UIStackView?
    private let (pager, dragDrop) = (ProjectFolder.Pager(), MobileStringDragDrop())
    private var (account, env) = (nil as String?, NativeViewContext())
    private(set) var source: ProjectFolder?
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      name.contentHorizontalAlignment = .leading
      name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      name.onTap { [weak self] in _ = self?.open?() }
      (toggle.tintColor, toggle.isPointerInteractionEnabled) = (.secondaryLabel, true)
      toggle.onTap { [weak self] in self?.source?.toggle() }
      let line = UIStackView(arrangedSubviews: [name, mute, activity, toggle])
      (line.alignment, line.spacing) = (.center, Space.extraSmall)
      pinToContentView(line, leading: 28, trailing: 16, top: 2, bottom: 2)
      mute.pinSize(16)
      toggle.pinSize(44, 44)
      dragDrop.configure(
        on: self, drag: true, drop: true,
        dragProvider: { [weak self] in
          guard let self, let id = source?.project.id, matches(id, account: account) else {
            return nil
          }
          return .sidebarString(SidebarDragItem.project(id).payload)
        },
        canDrop: { [weak self] in
          guard let self, let id = source?.project.id else { return false }
          return matches(id, account: account)
        }, highlight: { [weak self] in self?.isHighlighted = $0 },
        prepareDrop: { [weak self] in
          guard let self, let id = source?.project.id else { return nil }
          let acc = account
          return { [weak self] item, _ in
            if let self, matches(id, account: acc) { _ = source?.drop(item) }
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
    func show(_ header: ProjectFolder, account: String?, env: NativeViewContext) {
      if self.account != account || source?.project.id != header.project.id {
        showHoverActions(false)
        activity.clear()
        pager.update(nil)
      }
      (self.account, self.env) = (account, env)
      let (proj, expanded, id) = (header.project, header.isExpanded, header.project.id)
      if source?.project.name != proj.name || source?.project.icon != proj.icon {
        name.configuration = .sidebarPlain(
          title: (proj.icon.map { "\($0)  " } ?? "") + proj.name,
          image: proj.icon == nil ? .sym("folder") : nil, padding: Space.small,
          insets: .zero, color: PhoneSidebarStyle.ink, font: .preferredFont(forTextStyle: .body),
          lineBreak: .byTruncatingTail)
      }
      source = header
      if hoverActions != nil { showHoverActions(true) }
      (name.isEnabled, mute.isHidden, toggle.isEnabled) = (
        env.isEnabled, !proj.isMuted, env.isEnabled
      )
      name.configureAccessibility(
        id: "sidebar-project-\(id)", label: proj.name,
        value: proj.isMuted ? sloc("Muted project") : nil,
        selected: header.boardsEnabled && header.pages.isBoardShown)
      let newAct = UIAccessibilityCustomAction(name: sloc("New session in project")) {
        [weak self] _ in
        guard let self, matches(id, account: account), let src = source,
          let run = src.menu.actions.newSessionInProject
        else { return false }
        run(src.project)
        return true
      }
      let canNew = !proj.isPlaceholder && header.menu.actions.newSessionInProject != nil
      name.accessibilityCustomActions = canNew ? [newAct] : nil
      activity.show(key: id, hidden: header.folderMarker, in: env)
      let sym = expanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical"
      toggle.setImage(.sym(sym), for: .normal)
      let lbl = sloc(expanded ? "Collapse project" : "Expand project")
      let val = sloc(expanded ? "Expanded" : "Collapsed")
      toggle.configureAccessibility(id: "sidebar-project-toggle-\(id)", label: lbl, value: val)
      pager.update(header)
    }
    private func matches(_ id: String, account: String?) -> Bool {
      self.account == account && source?.project.id == id && source?.project.isPlaceholder == false
        && env.isEnabled
    }
    func menuConfiguration() -> UIContextMenuConfiguration? {
      guard let id = source?.project.id, matches(id, account: account) else { return nil }
      return .menu { [weak self, account] in self?.menu(id, account: account) }
    }
    private func menu(_ id: String, account: String?) -> UIMenu? {
      guard matches(id, account: account), let source else { return nil }
      return source.folderMenu.nativeMenu(in: env) { [weak self] in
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
      let (id, create) = (source.project.id, TouchPrimaryActionButton(type: .system))
      create.setImage(.sym("plus.bubble"), for: .normal)
      create.configureAccessibility(
        id: "project-new-session", label: sloc("New session in project"))
      create.onTap { [weak self, account] in
        if let self, matches(id, account: account), let hdr = self.source {
          hdr.menu.actions.newSessionInProject?(hdr.project)
        }
      }
      create.isHidden = !canCreate
      let actions = UIButton(type: .system)
      actions.setImage(.sym("ellipsis"), for: .normal)
      actions.accessibilityLabel = sloc("Project actions")
      actions.showsMenuAsPrimaryAction = true
      actions.menu = UIMenu.deferred { [weak self, account] in
        self?.menu(id, account: account)?.children ?? []
      }
      let controls = UIStackView(arrangedSubviews: [create, actions])
      (controls.tintColor, controls.spacing) = (.secondaryLabel, Space.small)
      (hoverActions, activity.isHidden) = (controls, true)
      line.insertArrangedSubview(controls, at: line.arrangedSubviews.count - 1)
    }
  }
  final class MobileProjectMoreCell: UITableViewCell {
    private let (moreView, observation) = (SidebarMoreView(), SidebarHiddenActivity())
    private var (projectID, hidden): (String?, SidebarHiddenMarker?) = (nil, nil)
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
    func show(_ more: SidebarProjectMore, env: NativeViewContext) {
      let changed = projectID != more.projectID
      if changed { observation.cancel() }
      (projectID, hidden) = (more.projectID, more.marker)
      moreView.show(more, env: env, resetMarker: changed)
      if window != nil { observe() }
    }
    private func observe() {
      observation.show(hidden) { [weak self] in self?.moreView.showMarker($0) }
    }
  }
  final class MobileSidebarHeadingCell: UITableViewCell {
    private let disclosure = TouchPrimaryActionButton(type: .system)
    private let (activity, line) = (SidebarHiddenBadgeView(), UIStackView())
    let actions = MobileSidebarHeadingActions()
    private let dragDrop = MobileStringDragDrop()
    private var source: SidebarHeadingSource?
    private var (account, env) = (nil as String?, NativeViewContext())
    private let inset = Space.medium
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      (isAccessibilityElement, selectionStyle, backgroundColor) = (false, .none, .clear)
      disclosure.contentHorizontalAlignment = .leading
      disclosure.isPointerInteractionEnabled = true
      (line.alignment, contentView.layer.cornerRadius) = (.center, Theme.Radius.small)
      disclosure.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      disclosure.onTap { [weak self] in self?.source?.toggle() }
      for view in [disclosure, activity, UIView(), actions] { line.addArrangedSubview(view) }
      pinToContentView(line, leading: inset, trailing: inset)
      disclosure.heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.Control.target)
        .isActive = true
      dragDrop.configure(
        on: self,
        canDrop: { [weak self] in self?.source?.drop != nil && self?.env.isEnabled == true },
        highlight: { [weak self] in self?.target($0) },
        prepareDrop: { [weak self] in
          guard let self, let title = source?.title else { return nil }
          let acc = account
          return { [weak self] item, _ in
            if let self, account == acc, source?.title == title, env.isEnabled {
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
    func show(_ section: SidebarSections.Section, sidebar: SidebarView, env: NativeViewContext) {
      let hdr = sidebar.heading(section, expanded: sidebar.expansion(of: section.title))
      show(hdr, account: sidebar.state.disclosureAccount, env: env)
    }
    func showGrids(sidebar: SidebarView, env: NativeViewContext) {
      let hdr = SidebarHeadingSource(title: "Grids", expansion: sidebar.expansion(of: "Grids"))
      show(hdr, account: sidebar.state.disclosureAccount, env: env)
    }
    func show(_ next: SidebarHeadingSource, account: String?, env: NativeViewContext) {
      if self.account != account || source?.title != next.title {
        activity.clear()
        target(false)
      }
      let refresh =
        source?.title != next.title || source?.expanded != next.expanded
        || SidebarTextEnv(self.env) != SidebarTextEnv(env)
      (self.account, self.env, source) = (account, env, next)
      if next.drop == nil || !env.isEnabled { target(false) }
      (line.tintColor, disclosure.isEnabled) = (env.tint(Theme.mutedText), env.isEnabled)
      if refresh { showDisclosure(next) }
      if let marker = next.marker {
        activity.show(key: next.title, hidden: marker, in: env)
      } else {
        activity.clear()
      }
      actions.show(next.controls, title: next.title, account: account, env: env)
      setNeedsLayout()
    }
    private func showDisclosure(_ next: SidebarHeadingSource) {
      line.applyDirection(env)
      let weight: UIFont.Weight = env.legibilityWeight == .bold ? .semibold : .medium
      let font = UIFont.systemFont(ofSize: env.font(.caption1).pointSize, weight: weight)
      let ctrl = next.disclosure
      let img = UIImage(
        systemName: ctrl.symbol, withConfiguration: UIImage.SymbolConfiguration(font: font))
      disclosure.configuration = .sidebarPlain(
        title: next.title, image: img, padding: Space.extraSmall, insets: .zero, font: font,
        lineBreak: .byTruncatingTail)
      disclosure.semanticContentAttribute = line.semanticContentAttribute
      let val = env.loc(next.expanded ? "Expanded" : "Collapsed")
      disclosure.configureAccessibility(id: ctrl.id, label: next.title, value: val)
      (disclosure.accessibilityTraits, disclosure.toolTip) = ([.button, .header], ctrl.title)
    }
    private func target(_ active: Bool) {
      if active { contentView.layer.borderColor = env.tint(.border).cgColor }
      contentView.layer.borderWidth = active ? 1.5 : 0
    }
    override func layoutSubviews() {
      let markW = activity.isHidden ? 0 : activity.intrinsicContentSize.width
      actions.fit(in: bounds.width - 2 * inset - disclosure.intrinsicContentSize.width - markW)
      super.layoutSubviews()
    }
  }
  final class MobileSidebarHeadingActions: UIStackView {
    private var controls: [UIButton] = []
    private lazy var overflow = makeButton()
    private var (inlineCount, title, account) = (0, nil as String?, nil as String?)
    private var (buttons, env) = ([SidebarHeadingSource.Control](), NativeViewContext())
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
      env: NativeViewContext
    ) {
      (self.buttons, self.title, self.account, self.env) = (buttons, title, account, env)
      applyDirection(env)
      if isHidden != buttons.isEmpty { isHidden = buttons.isEmpty }
      while controls.count > buttons.count { controls.removeLast().removeFromSuperview() }
      while controls.count < buttons.count {
        let btn = makeButton(index: controls.count)
        insertArrangedSubview(btn, at: arrangedSubviews.count - 1)
        controls.append(btn)
      }
      for (btn, ctrl) in zip(controls, buttons) { configure(btn, ctrl) }
      if controls.count > 1 {
        let label = SidebarHeadingSource.overflowTitle(for: title, locale: env.locale)
        let id = SidebarHeadingSource.overflowID(for: title)
        configure(overflow, .init(id: id, title: label, symbol: "ellipsis"))
      }
    }
    var idealWidth: CGFloat { CGFloat(buttons.count) * Theme.Control.target }
    @discardableResult func fit(in room: CGFloat) -> CGFloat {
      guard !isHidden else { return 0 }
      inlineCount = SidebarHeadingSource.inlineCount(
        total: controls.count, room: room, slotWidth: Theme.Control.target)
      for (idx, ctrl) in controls.enumerated() where ctrl.isHidden != (idx >= inlineCount) {
        ctrl.isHidden = idx >= inlineCount
      }
      if overflow.isHidden != (inlineCount == controls.count) {
        overflow.isHidden = inlineCount == controls.count
      }
      let slots = CGFloat(max(1, Int(floor(room / Theme.Control.target))))
      return min(idealWidth, slots * Theme.Control.target)
    }
    private func makeButton(index: Int? = nil) -> UIButton {
      let btn = UIButton(type: .system)
      btn.isPointerInteractionEnabled = true
      btn.pinSize(Theme.Control.target, Theme.Control.target, priority: UILayoutPriority(999))
      if let index {
        btn.onTap { [weak self] in
          if let self, env.isEnabled, buttons.indices.contains(index) { buttons[index].press?() }
        }
      }
      return btn
    }
    private func configure(_ button: UIButton, _ control: SidebarHeadingSource.Control) {
      let isMenu = button === overflow || control.menu != nil
      let localized = env.locale.locText(control.title)
      if button.accessibilityIdentifier != control.id {
        button.setImage(.sym(control.symbol), for: .normal)
      }
      button.configureAccessibility(id: control.id, label: localized, help: control.hint)
      button.toolTip = localized
      (button.isEnabled, button.showsMenuAsPrimaryAction) = (env.isEnabled, isMenu)
      if isMenu, button.menu == nil {
        button.menu = UIMenu.deferred { [weak self, weak button] in
          button?.accessibilityIdentifier.flatMap { self?.menuItems(for: $0) } ?? []
        }
      } else if !isMenu {
        button.menu = nil
      }
    }
    func menuItems(for id: String) -> [UIMenuElement] {
      guard let title else { return [] }
      let locale = env.locale
      let valid = { [weak self, account, ids = buttons.map(\.id)] in
        guard let self else { return false }
        return self.account == account && self.title == title && env.isEnabled
          && buttons.map(\.id) == ids
      }
      if let ctrl = buttons.first(where: { $0.id == id }) {
        return ctrl.menu?(locale).elements(valid) ?? []
      }
      guard id == SidebarHeadingSource.overflowID(for: title) else { return [] }
      return buttons.dropFirst(inlineCount).map { ctrl in
        let (label, img) = (locale.locText(ctrl.title), NativeImage.sym(ctrl.symbol))
        if let menu = ctrl.menu?(locale) {
          return UIMenu(title: label, image: img, children: menu.elements(valid))
        }
        let act = UIAction(title: label, image: img) { [weak self] _ in
          if valid() { self?.buttons.first { $0.id == ctrl.id }?.press?() }
        }
        act.accessibilityIdentifier = ctrl.id
        return act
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
      let sub = SidebarHeadingMenu()
      items.append { valid in
        let kids = sub.elements { enabled && valid() }
        return UIMenu(title: title, image: symbol.flatMap(NativeImage.sym), children: kids)
      }
      return sub
    }
    func sidebarAction(
      _ title: String, symbol: String? = nil, checked: Bool = false, enabled: Bool = true,
      destructive: Bool = false, perform: @escaping @MainActor () -> Void
    ) {
      items.append { valid in
        var attrs: UIMenuElement.Attributes = destructive ? .destructive : []
        if !enabled { attrs.insert(.disabled) }
        return UIAction(
          title: title, image: symbol.flatMap(NativeImage.sym), attributes: attrs,
          state: checked ? .on : .off
        ) { _ in if enabled && valid() { perform() } }
      }
    }
    func elements(_ valid: @escaping () -> Bool) -> [UIMenuElement] {
      let kids = items.map { $0(valid) }
      return title.isEmpty ? kids : [UIMenu(title: title, options: .displayInline, children: kids)]
    }
  }
  final class MobilePhoneSidebarHeaderView: NativeLayoutView {
    private let (home, back) = (SidebarHeaderView(), TouchPrimaryActionButton(type: .system))
    private let title = NativeLabel("", lines: 1)
    private let actions = MobileSidebarHeadingActions()
    private let close = TouchPrimaryActionButton(type: .system)
    private var (goBack, dismiss): ((() -> Void)?, (() -> Void)?) = (nil, nil)
    private let (closeSize, homeInset): (CGFloat, CGFloat) = (48, 28)
    override init(frame: CGRect) {
      super.init(frame: frame)
      title.textColor = PhoneSidebarStyle.ink
      (title.isHeading, actions.tintColor) = (true, PhoneSidebarStyle.ink)
      func setup(
        _ btn: TouchPrimaryActionButton, _ sym: String, _ id: String,
        _ fire: @escaping @MainActor () -> Void
      ) {
        btn.setImage(.sym(sym), for: .normal)
        btn.identify(id)
        btn.onTap(fire)
        (btn.tintColor, btn.isPointerInteractionEnabled) = (PhoneSidebarStyle.ink, true)
      }
      setup(back, "chevron.backward", "phone-sidebar-back") { [weak self] in self?.goBack?() }
      setup(close, "sidebar.left", "phone-sidebar-close") { [weak self] in self?.dismiss?() }
      addSubviews([home, back, title, actions, close])
    }
    func show(
      sidebar: SidebarView, page: PhoneSidebarSection, back backAction: @escaping () -> Void,
      env: NativeViewContext
    ) {
      let isHome = page == .home
      applyDirection(env)
      (goBack, dismiss) = (isHome ? nil : backAction, sidebar.closePhoneSidebar)
      (home.isHidden, back.isHidden, title.isHidden) = (!isHome, isHome, isHome)
      (close.isHidden, back.isEnabled, close.isEnabled) = (
        dismiss == nil, env.isEnabled, env.isEnabled
      )
      back.accessibilityLabel = env.loc("Back")
      close.accessibilityLabel = env.loc("Close sidebar")
      close.setSurface(
        background: .systemBackground, border: PhoneSidebarStyle.divider.resolved(in: env),
        borderWidth: 1, cornerRadius: closeSize / 2, continuous: false)
      if isHome {
        home.show(state: sidebar.state, actions: sidebar.actions, in: env)
      } else {
        title.font = env.font(.headline)
        title.align(env.isRightToLeft ? .right : .left)
        title.value = env.loc(page == .projects ? "Projects" : "All sessions")
      }
      if page == .projects {
        let acc = sidebar.state.disclosureAccount
        actions.show(sidebar.projectHeadingControls, title: "Projects", account: acc, env: env)
      } else {
        actions.clear()
      }
      invalidateMeasurement()
    }
    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let proposed = limit.width.flatMap { $0.isFinite ? max(0, $0) : nil }
      let btn = close.isHidden ? 0 : closeSize
      let content: CGSize
      if home.isHidden {
        let wide = Theme.Control.target + title.intrinsicContentSize.width + actions.idealWidth
        content = CGSize(
          width: wide, height: max(Theme.Control.target, title.intrinsicContentSize.height))
      } else {
        let pad = homeInset + Space.small
        let brand = home.frames(width: proposed.map { max(0, $0 - btn - pad) }).size
        content = CGSize(width: brand.width + pad, height: brand.height + 2 * Space.small)
      }
      return CGSize(width: proposed ?? (content.width + btn), height: max(content.height, btn))
    }
    override func arrange(in rect: CGRect) {
      let (rtl, end) = (isLayoutRightToLeft, rect.width - (close.isHidden ? 0 : closeSize))
      if !close.isHidden { close.place(in: rect.hSlot(end, closeSize, closeSize, rtl: rtl)) }
      if home.isHidden {
        let target = Theme.Control.target
        let wide = actions.fit(in: end - target - title.intrinsicContentSize.width)
        back.place(in: rect.hSlot(0, target, target, rtl: rtl))
        title.place(in: rect.hSlot(target, max(0, end - wide - target), rect.height, rtl: rtl))
        if !actions.isHidden { actions.place(in: rect.hSlot(end - wide, wide, target, rtl: rtl)) }
      } else {
        let wide = max(0, end - homeInset - Space.small)
        home.place(in: rect.hSlot(homeInset, wide, home.frames(width: wide).size.height, rtl: rtl))
      }
    }
  }
  final class MobileSidebarSearchBar: UISearchBar, UISearchBarDelegate, NativeMeasuring {
    private var relay: SearchTextRelay?
    override init(frame: CGRect) {
      super.init(frame: frame)
      (searchBarStyle, autocapitalizationType) = (.minimal, .none)
      (autocorrectionType, delegate) = (.no, self)
      searchTextField.adjustsFontForContentSizeCategory = true
      searchTextField.identify("sidebar-session-search")
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let wide = limit.width.flatMap { $0.isFinite ? $0 : nil } ?? bounds.width
      let size = sizeThatFits(CGSize(width: wide, height: .greatestFiniteMagnitude))
      return CGSize(width: wide, height: max(Theme.Control.target, size.height))
    }
    func show(text: String, relay: SearchTextRelay, env: NativeViewContext) {
      self.relay = relay
      let (field, prompt) = (searchTextField, env.loc("Search sessions"))
      applyTextScale(env)
      if placeholder != prompt { (placeholder, field.accessibilityLabel) = (prompt, prompt) }
      if field.isEnabled != env.isEnabled { field.isEnabled = env.isEnabled }
      if self.text != text, field.markedTextRange == nil { self.text = text }
    }
    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
      if relay?.latest.value != searchText { relay?.latest.value = searchText }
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
#endif
