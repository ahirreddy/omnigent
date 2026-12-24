#if os(iOS)
  import CoreTransferable
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  struct MobileProjectDirectory: NativeControlConfiguration {
    nonisolated struct Key: Hashable, Sendable {
      let project: String
      let entry: ProjectFolderEntry.ID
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
              let place = sidebar.rowPlace(session, in: project, layout: folder.layout)
              return sidebar.tableSession(session, place: place, box: folder.boxPart(for: session))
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
    func makeControl(context: Context) -> MobileProjectDirectoryController {
      MobileProjectDirectoryController(style: .plain)
    }

    func refresh(_ controller: MobileProjectDirectoryController, context: Context) {
      controller.show(self, environment: context.environment)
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
      tableView.accessibilityIdentifier = "phone-project-list"
      search.placeholder = String(localized: "Find a project")
      search.accessibilityIdentifier = "phone-project-search"
      search.returnKeyType = .search
      search.autocorrectionType = .no
      search.adjustsFontForContentSizeCategory = true
      search.font = .preferredFont(forTextStyle: .body)
      search.addTarget(self, action: #selector(filterProjects), for: .editingChanged)
      search.addTarget(self, action: #selector(endSearch), for: .editingDidEndOnExit)
      let header = UIView(frame: CGRect(x: 0, y: 0, width: tableView.bounds.width, height: 48))
      header.addSubview(search)
      tableView.tableHeaderView = header
      empty.textColor = .secondaryLabel
      empty.numberOfLines = 0
      empty.textAlignment = .center
      empty.font = .preferredFont(forTextStyle: .body)
      empty.adjustsFontForContentSizeCategory = true
      tableView.backgroundView = empty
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
      self.environment = environment
      directory = model
      filterProjects()
      refreshVisibleCells()
    }

    override func refresh(_ cell: UITableViewCell, at path: IndexPath) {
      guard let key = source.itemIdentifier(for: path) else { return }
      configure(cell, key: key)
    }

    @objc private func endSearch() { search.resignFirstResponder() }

    @objc private func filterProjects() {
      guard let directory else { return }
      let query = (search.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let keys = directory.matching(query)
      empty.isHidden = !keys.isEmpty
      if keys.isEmpty {
        empty.text =
          query.isEmpty
          ? String(localized: "No projects") : String(localized: "No matching projects")
      }
      guard displayed != keys else { return }
      displayed = keys
      var snapshot = NSDiffableDataSourceSnapshot<Int, Key>()
      snapshot.appendSections([0])
      snapshot.appendItems(keys)
      source.apply(snapshot, animatingDifferences: false)
    }

    private func configure(_ cell: UITableViewCell, key: Key) {
      didConfigure(cell)
      directory?.configure(cell, key: key, environment: environment)
      (cell as? MobileSidebarHomeController.Cell)?.open = { [weak self, weak cell] in
        guard let self, let cell, let path = tableView.indexPath(for: cell),
          source.itemIdentifier(for: path) == key
        else { return false }
        return directory?.open(cell, key: key, environment: environment) ?? false
      }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
      tableView.deselectRow(at: path, animated: false)
      guard let key = source.itemIdentifier(for: path), let cell = tableView.cellForRow(at: path)
      else { return }
      directory?.open(cell, key: key, environment: environment)
    }

    override func tableView(
      _ tableView: UITableView, contextMenuConfigurationForRowAt path: IndexPath, point: CGPoint
    ) -> UIContextMenuConfiguration? {
      let cell = tableView.cellForRow(at: path)
      return (cell as? MobileProjectHeaderCell)?.menuConfiguration()
        ?? (cell as? MobileRecentSessionCell)?.menuConfiguration()
    }
  }

  extension MobileProjectDirectory.Key {
    nonisolated var reuseID: String {
      switch entry {
      case .folder: "folder"
      case .session: "sidebar-recent"
      case .more: "more"
      case .notice, .composing: "note"
      }
    }
  }

  extension MobileSessionTableController {
    func registerProjectCells() {
      tableView.register(MobileProjectHeaderCell.self, forCellReuseIdentifier: "folder")
      tableView.register(MobileProjectMoreCell.self, forCellReuseIdentifier: "more")
      tableView.register(MobileSidebarHomeController.Cell.self, forCellReuseIdentifier: "note")
    }
  }

  extension MobileProjectDirectory {
    func configure(_ cell: UITableViewCell, key: Key, environment: NativeViewContext) {
      guard let item = items[key] else { return }
      cell.selectionStyle = .none
      var box = SidebarBoxPart.bottom
      var selected = false
      switch item {
      case .header(let resolve):
        let header = resolve()
        box = header.box
        selected = header.opensBoard && header.pages.isBoardShown
        (cell as? MobileProjectHeaderCell)?.show(
          header, account: sidebar.state.disclosureAccount, environment: environment)
      case .session(let summary, let resolve):
        let model = resolve()
        box = model.box ?? .bottom
        selected = sidebar.rowIsSelected(summary)
        (cell as? MobileRecentSessionCell)?.show(model, environment: environment)
      case .more(let more):
        (cell as? MobileProjectMoreCell)?.show(more, environment: environment)
      case .composing(let part):
        selected = true
        box = part
        cell.showProjectNote(title: String(localized: "New session"), composing: key.project)
      case .notice(let loading):
        cell.showProjectNote(title: loading ? nil : String(localized: "No sessions"))
      }
      cell.showProjectBox(box, selected: selected)
    }

    @discardableResult
    func open(_ cell: UITableViewCell, key: Key, environment: NativeViewContext) -> Bool {
      guard environment.isEnabled, let item = items[key] else {
        return false
      }
      switch item {
      case .header:
        guard let header = (cell as? MobileProjectHeaderCell)?.source else { return false }
        if header.opensBoard {
          sidebar.select(.project(key.project))
        } else {
          header.toggle()
        }
      case .session(let session, _):
        sidebar.select(sidebar.state.destination(of: session))
      case .composing: sidebar.select(.newSession)
      case .more(let more) where !more.isWaiting: more.more()
      default: return false
      }
      return true
    }
  }

  // MARK: - MobileProjectHeaderCell

  final class MobileProjectHeaderCell: MobileSidebarHomeController.Cell {
    private let name = TouchPrimaryActionButton(type: .system)
    private let mute = UIImageView(image: UIImage(systemName: "bell.slash"))
    private let activity = MobileProjectActivityButton()
    private let toggle = TouchPrimaryActionButton(type: .system)
    private var hoverActions: UIStackView?
    private let pager = SidebarProjectSource.Pager()
    private var account: String?
    private(set) var source: SidebarProjectSource?
    private var environment = NativeViewContext()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      name.contentHorizontalAlignment = .leading
      name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      name.addAction(UIAction { [weak self] _ in _ = self?.open?() }, for: .primaryActionTriggered)
      mute.tintColor = .secondaryLabel
      mute.contentMode = .scaleAspectFit
      toggle.tintColor = .secondaryLabel
      toggle.isPointerInteractionEnabled = true
      toggle.addAction(
        UIAction { [weak self] _ in self?.source?.toggle() }, for: .primaryActionTriggered)
      let line = UIStackView(arrangedSubviews: [name, mute, activity, toggle])
      line.alignment = .center
      line.spacing = Theme.Spacing.extraSmall
      line.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(line)
      NSLayoutConstraint.activate([
        line.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 28),
        line.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
        line.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
        line.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2),
        mute.widthAnchor.constraint(equalToConstant: 16),
        toggle.widthAnchor.constraint(equalToConstant: 44),
        toggle.heightAnchor.constraint(equalToConstant: 44),
      ])
      addInteraction(UIDragInteraction(delegate: self))
      addInteraction(UIDropInteraction(delegate: self))
      addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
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
      self.account = account
      self.environment = environment
      let project = header.project
      let id = project.id
      let expanded = header.expanded
      if source?.project.name != project.name || source?.project.icon != project.icon {
        updateName(project)
      }
      source = header
      if hoverActions != nil { showHoverActions(true) }
      name.accessibilityLabel = project.name
      name.accessibilityIdentifier = "sidebar-project-\(id)"
      name.accessibilityValue = project.isMuted ? String(localized: "Muted project") : nil
      name.isEnabled = environment.isEnabled
      if header.opensBoard && header.pages.isBoardShown {
        name.accessibilityTraits.insert(.selected)
      } else {
        name.accessibilityTraits.remove(.selected)
      }
      name.accessibilityCustomActions = nil
      if !project.isPlaceholder, header.menu.actions.newSessionInProject != nil {
        let title = String(localized: "New session in project")
        name.accessibilityCustomActions = [
          UIAccessibilityCustomAction(name: title) { [weak self] _ in
            guard let self, matches(id, account: account), let source,
              let newSession = source.menu.actions.newSessionInProject
            else { return false }
            newSession(source.project)
            return true
          }
        ]
      }
      mute.isHidden = !project.isMuted
      activity.show(.init(projectID: id, hidden: header.marker), environment: environment)
      let symbol = expanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical"
      toggle.setImage(UIImage(systemName: symbol), for: .normal)
      toggle.accessibilityIdentifier = "sidebar-project-toggle-\(id)"
      toggle.accessibilityLabel =
        expanded ? String(localized: "Collapse project") : String(localized: "Expand project")
      toggle.accessibilityValue =
        expanded ? String(localized: "Expanded") : String(localized: "Collapsed")
      toggle.isEnabled = environment.isEnabled
      pager.update(header)
    }

    private func updateName(_ project: SessionProject) {
      var label = UIButton.Configuration.plain()
      label.title = (project.icon.map { "\($0)  " } ?? "") + project.name
      label.image = project.icon == nil ? UIImage(systemName: "folder") : nil
      label.imagePadding = Theme.Spacing.small
      label.baseForegroundColor = PhoneSidebarStyle.ink
      label.titleLineBreakMode = .byTruncatingTail
      label.contentInsets = .zero
      label.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { input in
        var output = input
        output.font = .preferredFont(forTextStyle: .body)
        return output
      }
      name.configuration = label
    }

    private func matches(_ id: String, account: String?) -> Bool {
      self.account == account && source?.project.id == id
        && source?.project.isPlaceholder == false && environment.isEnabled
    }

    func menuConfiguration() -> UIContextMenuConfiguration? {
      guard let id = source?.project.id, matches(id, account: account) else { return nil }
      let account = account
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        self?.menu(id, account: account)
      }
    }

    private func menu(_ id: String, account: String?) -> UIMenu? {
      guard matches(id, account: account), let source else { return nil }
      return source.menu.nativeMenu(in: environment) { [weak self] in
        self?.matches(id, account: account) == true
      }
    }
  }

  extension MobileProjectHeaderCell {
    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
      showHoverActions(gesture.state == .began || gesture.state == .changed)
    }

    func showHoverActions(_ visible: Bool) {
      guard visible, let source, matches(source.project.id, account: account),
        let line = activity.superview as? UIStackView
      else {
        hoverActions?.removeFromSuperview()
        hoverActions = nil
        activity.isHidden = false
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
      create.accessibilityIdentifier = "project-new-session"
      create.accessibilityLabel = String(localized: "New session in project")
      create.addAction(
        UIAction { [weak self, account] _ in
          guard let self, matches(id, account: account), let header = self.source else { return }
          header.menu.actions.newSessionInProject?(header.project)
        }, for: .primaryActionTriggered)
      create.isHidden = !canCreate
      let actions = UIButton(type: .system)
      actions.setImage(UIImage(systemName: "ellipsis"), for: .normal)
      actions.accessibilityLabel = String(localized: "Project actions")
      actions.showsMenuAsPrimaryAction = true
      actions.menu = UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak self, account] complete in
          complete(self?.menu(id, account: account)?.children ?? [])
        }
      ])
      let controls = UIStackView(arrangedSubviews: [create, actions])
      controls.tintColor = .secondaryLabel
      controls.spacing = Theme.Spacing.small
      hoverActions = controls
      activity.isHidden = true
      line.insertArrangedSubview(controls, at: line.arrangedSubviews.count - 1)
    }
  }

  extension MobileProjectHeaderCell: UIDragInteractionDelegate, UIDropInteractionDelegate {
    func dragInteraction(
      _ interaction: UIDragInteraction, itemsForBeginning session: any UIDragSession
    ) -> [UIDragItem] {
      guard let id = source?.project.id, matches(id, account: account) else { return [] }
      let provider = NSItemProvider()
      provider.register(SidebarDragItem.project(id).payload)
      return [UIDragItem(itemProvider: provider)]
    }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession)
      -> Bool
    {
      guard let id = source?.project.id else { return false }
      return matches(id, account: account) && session.canLoadObjects(ofClass: String.self)
    }

    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession
    ) -> UIDropProposal {
      isHighlighted = true
      return UIDropProposal(operation: .copy)
    }

    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidExit session: any UIDropSession
    ) {
      isHighlighted = false
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
      isHighlighted = false
      guard let id = source?.project.id else { return }
      _ = session.loadObjects(ofClass: String.self) { [weak self, account] objects in
        guard let self, matches(id, account: account), let payload = objects.first,
          let item = SidebarDragItem(payload: payload)
        else { return }
        _ = source?.drop(item)
      }
    }
  }

  // MARK: - MobileProjectActivity

  /// Hidden activity on a project header or its full-width paging button.
  struct MobileProjectActivity {
    let projectID: String
    let hidden: SidebarHiddenMarker?
    var more: SidebarProjectMore?
  }

  final class MobileProjectActivityButton: UIButton {
    private let name = UILabel()
    private let indicator = MobileSessionIndicatorView()
    private let observation = SidebarHiddenActivity()
    private let tooltip = UIToolTipInteraction()
    private var source: MobileProjectActivity?
    private var marker: SidebarMarker?
    private var environment = NativeViewContext()

    override init(frame: CGRect) {
      super.init(frame: frame)
      name.textColor = .secondaryLabel
      name.lineBreakMode = .byTruncatingTail
      for view in [name, indicator] as [UIView] {
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.accessibilityElementsHidden = true
        addSubview(view)
      }
      accessibilityElements = []
      addInteraction(tooltip)
      addTarget(self, action: #selector(loadMore), for: .primaryActionTriggered)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ next: MobileProjectActivity, environment: NativeViewContext) {
      if next.projectID != source?.projectID {
        observation.cancel()
        marker = nil
      }
      source = next
      self.environment = environment
      semanticContentAttribute =
        environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      isUserInteractionEnabled = next.more != nil
      isEnabled = environment.isEnabled && next.more?.isWaiting != true
      name.text = next.more?.title
      name.isHidden = next.more == nil
      accessibilityIdentifier = next.more.map { "project-show-more-\($0.projectID)" }
      render(marker)
      if window != nil { observe() }
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil { observation.cancel() } else { observe() }
    }

    func clear() {
      observation.cancel()
      source = nil
    }

    private func observe() {
      observation.show(source?.hidden) { [weak self] marker in self?.render(marker) }
    }

    @objc private func loadMore() { source?.more?.more() }

    override func accessibilityActivate() -> Bool {
      guard isEnabled, let more = source?.more else { return false }
      more.more()
      return true
    }

    private func render(_ next: SidebarMarker?) {
      marker = next
      let traits = UITraitCollection {
        $0.preferredContentSizeCategory = environment.dynamicTypeSize.category
        $0.legibilityWeight = environment.legibilityWeight == .bold ? .bold : .regular
      }
      name.font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
      name.alpha = isEnabled ? 1 : 0.5
      indicator.show(
        next.map { MobileSessionIndicator(marker: $0, in: environment) } ?? .none,
        caption: .preferredFont(forTextStyle: .caption1, compatibleWith: traits),
        small: .preferredFont(forTextStyle: .caption2, compatibleWith: traits),
        bold: environment.legibilityWeight == .bold)
      accessibilityTraits = source?.more == nil ? .staticText : .button
      if !isEnabled { accessibilityTraits.insert(.notEnabled) }
      isAccessibilityElement = source?.more != nil || next != nil
      accessibilityLabel = [source?.more?.title, next?.accessibilityText].compactMap(\.self)
        .joined(separator: ", ")
      if case .needsYou(let count) = next {
        tooltip.defaultToolTip = NeedsYouCapsule.help(requests: count)
      } else {
        tooltip.defaultToolTip = nil
      }
      invalidateIntrinsicContentSize()
      setNeedsLayout()
    }

    private var badgeSize: CGSize {
      indicator.isHidden
        ? .zero : indicator.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
    }

    override var intrinsicContentSize: CGSize {
      let badge = badgeSize
      guard !name.isHidden else { return badge }
      return CGSize(
        width: SessionFamilyMetrics.folderNoteIndent + name.intrinsicContentSize.width + 4
          + badge.width,
        height: max(badge.height, name.intrinsicContentSize.height))
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      let badge = badgeSize
      indicator.frame = CGRect(
        x: rtl ? 0 : bounds.width - badge.width, y: (bounds.height - badge.height) / 2,
        width: badge.width, height: badge.height)
      let inset = SessionFamilyMetrics.folderNoteIndent
      name.frame = CGRect(
        x: rtl ? badge.width + 4 : inset, y: 0,
        width: max(0, bounds.width - inset - 4 - badge.width), height: bounds.height)
    }
  }

  // MARK: - MobileProjectMenu

  extension ProjectMenu {
    func nativeMenu(in environment: NativeViewContext, isCurrent: @escaping @MainActor () -> Bool)
      -> UIMenu
    {
      func localized(_ title: String) -> String {
        String(localized: String.LocalizationValue(title), locale: environment.locale)
      }
      func action(_ command: PagePaletteAction, destructive: Bool = false) -> UIAction {
        UIAction(
          title: localized(command.title), image: UIImage(systemName: command.symbol),
          attributes: destructive ? .destructive : []
        ) { _ in if isCurrent() { command.run() } }
      }
      var children: [UIMenuElement] = commands.map { action($0) }
      if let sortPicker {
        let choices = SessionGroupSort.allCases.map { sort in
          UIAction(title: localized(sort.title), state: sort == sortPicker.sort ? .on : .off) { _ in
            if isCurrent() { sortPicker.selection.wrappedValue = sort }
          }
        }
        children.append(UIMenu(title: localized(sortPicker.title), children: choices))
      }
      if let showAll {
        children.append(
          UIAction(title: localized("Show All Sessions"), state: showAll.wrappedValue ? .on : .off)
          { _ in
            if isCurrent() { showAll.wrappedValue.toggle() }
          })
      }
      if let moveMenu {
        let projects = moveMenu.items()
        let choices = ProjectMove.allCases.map { move in
          let moved = projects.moved(moveMenu.id, move)
          return UIAction(title: localized(move.title), attributes: moved.isEmpty ? .disabled : [])
          { _ in
            if isCurrent(), !moved.isEmpty { moveMenu.save(moved) }
          }
        }
        children.append(
          UIMenu(
            title: localized(moveMenu.title), image: UIImage(systemName: "arrow.up.arrow.down"),
            children: choices))
      }
      if let deleteCommand { children.append(action(deleteCommand, destructive: true)) }
      return UIMenu(children: children)
    }
  }

  // MARK: - MobileProjectRows

  final class MobileProjectMoreCell: UITableViewCell {
    private let action = MobileProjectActivityButton()
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      action.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(action)
      NSLayoutConstraint.activate([
        action.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 28),
        action.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -28),
        action.topAnchor.constraint(equalTo: contentView.topAnchor),
        action.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        action.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
      ])
    }

    required init?(coder: NSCoder) { nil }

    override func prepareForReuse() {
      super.prepareForReuse()
      action.clear()
    }

    func show(_ more: SidebarProjectMore, environment: NativeViewContext) {
      action.show(
        .init(projectID: more.projectID, hidden: more.marker, more: more), environment: environment)
    }
  }

  extension UITableViewCell {
    func showProjectBox(_ part: SidebarBoxPart, selected: Bool) {
      var fill = UIBackgroundConfiguration.clear()
      fill.backgroundInsets = NSDirectionalEdgeInsets(
        top: part.opens ? SidebarBoxMetrics.gap : 0, leading: 12,
        bottom: part.closes ? SidebarBoxMetrics.gap : 0, trailing: 12)
      let box = backgroundConfiguration?.customView ?? UIView()
      box.backgroundColor = selected ? .tertiarySystemFill : .quaternarySystemFill
      var corners: CACornerMask = []
      if part.opens { corners.formUnion([.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
      if part.closes { corners.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
      box.layer.cornerRadius = SidebarBoxMetrics.radius
      box.layer.cornerCurve = .continuous
      box.layer.maskedCorners = corners
      fill.customView = box
      fill.edgesAddingLayoutMarginsToBackgroundInsets = []
      if backgroundConfiguration != fill { backgroundConfiguration = fill }
      if selected {
        accessibilityTraits.insert(.selected)
      } else {
        accessibilityTraits.remove(.selected)
      }
    }

    func showProjectNote(title: String?, composing: String? = nil) {
      var note = UIListContentConfiguration.cell()
      note.text = title
      note.directionalLayoutMargins = .init(
        top: 12, leading: 28 + SessionFamilyMetrics.folderNoteIndent, bottom: 12, trailing: 28)
      if let composing {
        note.image = UIImage(systemName: "plus.bubble")
        note.textProperties.font = .italicSystemFont(
          ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize)
        accessibilityIdentifier = "sidebar-project-new-session-\(composing)"
        accessibilityTraits = .button
      } else {
        accessibilityIdentifier = nil
        note.textProperties.color = .secondaryLabel
        accessibilityTraits = .staticText
      }
      if let title {
        accessoryView = nil
        accessibilityLabel = title
      } else {
        let spinner =
          (accessoryView as? UIActivityIndicatorView) ?? UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        accessoryView = spinner
        accessibilityLabel = String(localized: "Loading sessions")
      }
      if contentConfiguration as? UIListContentConfiguration != note { contentConfiguration = note }
    }
  }
#endif
