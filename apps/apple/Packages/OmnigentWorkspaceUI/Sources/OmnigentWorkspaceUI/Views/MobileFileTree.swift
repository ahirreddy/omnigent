#if os(iOS)
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  // MARK: - Table

  struct MobileFileTreeTable {
    let model: FileTreeModel
    let source: any WorkspaceDataSource
    let actions: WorkspaceActions
    let openFile: ((WorkspaceEntry) -> Void)?
  }

  final class MobileFileTreeController: UITableViewController {
    private var tree: MobileFileTreeTable?
    private var rows: [FileTreeModel.Row] = []
    private var selection: String?

    override func loadView() {
      let list = MobileFileTreeList(frame: .zero, style: .plain)
      list.command = { [weak self] key in self?.navigate(key) }
      tableView = list
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.delegate = self
      tableView.dataSource = self
      tableView.backgroundColor = .clear
      tableView.separatorStyle = .none
      tableView.estimatedRowHeight = 0
      tableView.contentInset = UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
      tableView.accessibilityLabel = String(localized: "Files")
      tableView.accessibilityIdentifier = "workspace.tree"
      tableView.register(MobileFileTreeCell.self, forCellReuseIdentifier: "entry")
      tableView.register(MobileFileTreeStatusCell.self, forCellReuseIdentifier: "status")
      updateHeight()
      registerForTraitChanges(
        [UITraitPreferredContentSizeCategory.self], action: #selector(updateHeight))
    }

    @objc private func updateHeight() {
      tableView.rowHeight = ceil(
        UIFontMetrics(forTextStyle: .caption1).scaledValue(
          for: 22, compatibleWith: traitCollection))
    }

    func update(_ next: MobileFileTreeTable) {
      loadViewIfNeeded()
      tree = next
      let newRows = next.model.rows
      if rows != newRows { replaceRows(newRows) }
      let path = next.model.selection
      let moved = path != selection
      selection = path
      if let selected = tableView.indexPathForSelectedRow, rows.indices.contains(selected.row),
        rows[selected.row].entry?.path == path
      {
        return
      }
      if let path, let index = rows.firstIndex(where: { $0.entry?.path == path }) {
        let target = IndexPath(row: index, section: 0)
        tableView.selectRow(at: target, animated: false, scrollPosition: .none)
        if moved && !(tableView.indexPathsForVisibleRows?.contains(target) ?? false) {
          tableView.scrollToRow(at: target, at: .none, animated: false)
        }
      } else if let old = tableView.indexPathForSelectedRow {
        tableView.deselectRow(at: old, animated: false)
      }
    }

    private func replaceRows(_ next: [FileTreeModel.Row]) {
      let previous = rows
      let visible = tableView.indexPathsForVisibleRows ?? []
      let anchor = visible.first.flatMap { path in
        previous.indices.contains(path.row)
          ? (previous[path.row].id, tableView.rectForRow(at: path).minY - tableView.contentOffset.y)
          : nil
      }
      rows = next
      if previous.count != next.count {
        tableView.reloadData()
        if let (id, offset) = anchor, let index = next.firstIndex(where: { $0.id == id }),
          index != visible.first?.row
        {
          tableView.layoutIfNeeded()
          let origin = tableView.rectForRow(at: IndexPath(row: index, section: 0)).minY - offset
          let lower = -tableView.adjustedContentInset.top
          let upper = max(
            lower,
            tableView.contentSize.height - tableView.bounds.height
              + tableView.adjustedContentInset.bottom)
          tableView.contentOffset.y = min(upper, max(lower, origin))
        }
        return
      }
      var replaced: [IndexPath] = []
      for path in visible where previous[path.row] != next[path.row] {
        if let cell = tableView.cellForRow(at: path), configure(cell, row: next[path.row]) {
          continue
        }
        replaced.append(path)
      }
      if !replaced.isEmpty { tableView.reloadRows(at: replaced, with: .none) }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      rows.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath)
      -> UITableViewCell
    {
      let row = rows[path.row]
      let cell = tableView.dequeueReusableCell(
        withIdentifier: row.entry == nil ? "status" : "entry", for: path)
      _ = configure(cell, row: row)
      return cell
    }

    private func configure(_ cell: UITableViewCell, row: FileTreeModel.Row) -> Bool {
      if let entry = row.entry, let cell = cell as? MobileFileTreeCell {
        cell.show(row, entry: entry)
        cell.press = { [weak self] in self?.activate(row) ?? false }
        cell.disclose = { [weak self] in
          guard let model = self?.tree?.model else { return }
          Task { await model.toggle(entry.path) }
        }
        cell.pathActions = { [weak self] in
          self?.menu(for: entry)?.mobileAccessibilityActions ?? []
        }
        return true
      }
      if let status = FileTreeStatus(row.content), let cell = cell as? MobileFileTreeStatusCell {
        cell.show(status, depth: row.depth)
        cell.press = { [weak self] in self?.activate(row) ?? false }
        return true
      }
      return false
    }

    private func activate(_ row: FileTreeModel.Row) -> Bool {
      guard let tree else { return false }
      if let entry = row.entry {
        tree.model.selection = entry.path
        tableView.becomeFirstResponder()
        Task { await tree.model.activate(entry, openFile: tree.openFile) }
      } else if let action = FileTreeStatus(row.content)?.action {
        Task { await action.perform(in: row.directory, model: tree.model) }
      } else {
        return false
      }
      return true
    }

    override func tableView(_ tableView: UITableView, willSelectRowAt path: IndexPath) -> IndexPath?
    {
      let row = rows[path.row]
      if row.entry != nil { return path }
      _ = activate(row)
      return nil
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
      _ = activate(rows[path.row])
    }

    private func navigate(_ key: String) {
      guard let tree else { return }
      switch key {
      case UIKeyCommand.inputUpArrow: tree.model.moveSelection(by: -1)
      case UIKeyCommand.inputDownArrow: tree.model.moveSelection(by: 1)
      case UIKeyCommand.inputLeftArrow: tree.model.stepOut()
      case UIKeyCommand.inputRightArrow: Task { await tree.model.stepIn() }
      case "\r": Task { await tree.model.activateSelection(openFile: tree.openFile) }
      default: break
      }
    }

    private func menu(for entry: WorkspaceEntry) -> PathMenu? {
      guard let tree else { return nil }
      return PathMenu(entry: entry, model: tree.model, source: tree.source, actions: tree.actions)
    }

    override func tableView(
      _ tableView: UITableView, contextMenuConfigurationForRowAt path: IndexPath,
      point: CGPoint
    ) -> UIContextMenuConfiguration? {
      rows[path.row].entry.flatMap(menu(for:))?.mobileConfiguration
    }
  }

  private final class MobileFileTreeList: UITableView {
    var command: ((String) -> Void)?
    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand] {
      [
        UIKeyCommand.inputDownArrow, UIKeyCommand.inputUpArrow, UIKeyCommand.inputLeftArrow,
        UIKeyCommand.inputRightArrow, "\r",
      ].map { input in
        let key = UIKeyCommand(input: input, modifierFlags: [], action: #selector(navigate(_:)))
        key.wantsPriorityOverSystemBehavior = true
        return key
      } + (super.keyCommands ?? [])
    }

    @objc private func navigate(_ sender: UIKeyCommand) {
      if let input = sender.input { command?(input) }
    }
  }

  // MARK: - Row Cell

  final class MobileFileTreeCell: UITableViewCell {
    private let chevron = UIButton(type: .system)
    private let icon = UIImageView()
    private let name = UILabel()
    private let detail = UILabel()
    private var row: FileTreeModel.Row?
    private var match = false
    var press: (() -> Bool)?
    var disclose: (() -> Void)?
    var pathActions: (() -> [UIAccessibilityCustomAction])?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      backgroundColor = .clear
      selectedBackgroundView = UIView()
      selectedBackgroundView?.backgroundColor = tintColor.withAlphaComponent(0.22)
      isAccessibilityElement = true
      accessibilityCustomActionsBlock = { [weak self] in self?.accessibilityActions() ?? [] }
      for child in [chevron, icon, name, detail] {
        child.isAccessibilityElement = false
        contentView.addSubview(child)
      }
      chevron.addTarget(self, action: #selector(toggleFolder), for: .touchUpInside)
      icon.contentMode = .scaleAspectFit
      name.font = .preferredFont(forTextStyle: .caption1)
      name.adjustsFontForContentSizeCategory = true
      detail.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(
        for: .monospacedDigitSystemFont(ofSize: 10, weight: .regular))
      detail.adjustsFontForContentSizeCategory = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ next: FileTreeModel.Row, entry: WorkspaceEntry) {
      guard next != row else { return }
      row = next
      let expanded: Bool
      if case .entry(_, let open) = next.content {
        match = false
        expanded = open
      } else {
        match = true
        expanded = false
      }
      chevron.isHidden = match || !entry.kind.isDirectory
      if !chevron.isHidden {
        chevron.setImage(
          UIImage(
            systemName: expanded ? "chevron.down" : "chevron.forward",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)),
          for: .normal)
        chevron.accessibilityLabel =
          expanded
          ? String(localized: "Collapse \(entry.name)") : String(localized: "Expand \(entry.name)")
      }
      icon.image = UIImage(systemName: entry.treeSymbol(expanded: expanded))
      icon.tintColor = entry.kind.isDirectory ? nil : .secondaryLabel
      name.text = entry.name
      name.lineBreakMode = match ? .byTruncatingTail : .byTruncatingMiddle
      detail.text = match ? next.directory : next.sizeLabel
      detail.textColor = match ? .secondaryLabel : .tertiaryLabel
      detail.lineBreakMode = match ? .byTruncatingHead : .byClipping
      accessibilityLabel = entry.name
      accessibilityValue = [
        detail.text,
        chevron.isHidden
          ? nil : (expanded ? String(localized: "Expanded") : String(localized: "Collapsed")),
      ].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
      accessibilityIdentifier = "workspace.tree.row." + entry.path
      updateTraits()
      setNeedsLayout()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let width = contentView.bounds.width
      let height = contentView.bounds.height
      let leading = min(CGFloat(row?.depth ?? 0) * 14 + 4, max(4, width - 78))
      let labelStart = leading + 46
      let available = max(0, width - labelStart - 8)
      func place(_ child: UIView, _ start: CGFloat, _ size: CGFloat, _ high: CGFloat) {
        let origin =
          effectiveUserInterfaceLayoutDirection == .rightToLeft ? width - start - size : start
        child.frame = CGRect(x: origin, y: floor((height - high) / 2), width: size, height: high)
      }
      place(chevron, leading, 24, height)
      place(icon, leading + 26, 16, min(18, height))
      let detailWidth = min(
        available * (match ? 0.45 : 0.5), max(0, ceil(detail.intrinsicContentSize.width)))
      let nameWidth = max(0, available - (detailWidth > 0 ? detailWidth + 4 : 0))
      place(name, labelStart, nameWidth, height)
      place(detail, labelStart + nameWidth + 4, max(0, detailWidth), height)
    }

    override func setSelected(_ selected: Bool, animated: Bool) {
      super.setSelected(selected, animated: animated)
      updateTraits()
    }

    private func updateTraits() {
      accessibilityTraits = isSelected ? [.button, .selected] : .button
    }

    @objc private func toggleFolder() { disclose?() }

    override func accessibilityActivate() -> Bool { press?() ?? false }

    private func accessibilityActions() -> [UIAccessibilityCustomAction] {
      var actions = pathActions?() ?? []
      if !chevron.isHidden, let title = chevron.accessibilityLabel {
        actions.insert(
          UIAccessibilityCustomAction(name: title) { [weak self] _ in
            guard let self else { return false }
            toggleFolder()
            return true
          }, at: 0)
      }
      return actions
    }
  }

  final class MobileFileTreeStatusCell: UITableViewCell {
    var press: (() -> Bool)?
    private let spinner = UIActivityIndicatorView(style: .medium)

    func show(_ status: FileTreeStatus, depth: Int) {
      backgroundColor = .clear
      selectionStyle = .none
      isAccessibilityElement = true
      indentationWidth = 14
      indentationLevel = depth
      var face = defaultContentConfiguration()
      face.directionalLayoutMargins = .init(top: 0, leading: 8, bottom: 0, trailing: 8)
      face.text = [status.text, status.action?.title].compactMap { $0 }.filter { !$0.isEmpty }
        .joined(separator: "   ")
      face.textProperties.font = .preferredFont(forTextStyle: .caption1)
      face.textProperties.color = status.action == nil ? .secondaryLabel : tintColor
      face.textProperties.numberOfLines = 1
      face.image = status.symbol.flatMap(UIImage.init(systemName:))
      face.imageProperties.tintColor = .systemOrange
      contentConfiguration = face
      if status.loading {
        accessoryView = spinner
        spinner.startAnimating()
      } else {
        spinner.stopAnimating()
        accessoryView = nil
      }
      accessibilityLabel = face.text
      accessibilityTraits = status.action == nil ? .staticText : .button
    }

    override func accessibilityActivate() -> Bool { press?() ?? false }
  }

  // MARK: - Toolbar

  final class MobileFileTreeControls: UIView, UITextFieldDelegate {
    let rootLabel = UILabel()
    let search = UITextField()
    let include = UITextField()
    let exclude = UITextField()
    let path = UITextField()
    let filters = UIButton(type: .system)
    let order = WorkspaceMenuButton()
    let hiddenFiles = UIButton(type: .system)
    let refresh = UIButton(type: .system)
    let folder = WorkspaceMenuButton()
    let open = UIButton(type: .system)
    let cancel = UIButton(type: .system)
    private var content: FileTreeToolbar?
    private var focusFolder = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      rootLabel.font = .preferredFont(forTextStyle: .caption1)
      rootLabel.adjustsFontForContentSizeCategory = true
      rootLabel.lineBreakMode = .byTruncatingHead
      rootLabel.accessibilityIdentifier = "workspace.tree.root"
      addSubview(rootLabel)
      field(search, "workspace.tree.filter", String(localized: "Find files by name"))
      field(
        include, "workspace.tree.include", String(localized: "Files to include, e.g. src/**, *.ts"))
      field(
        exclude, "workspace.tree.exclude", String(localized: "Files to exclude, e.g. **/test/**"))
      field(path, "workspace.tree.folderPath", String(localized: "Folder path"))
      search.returnKeyType = .search
      path.returnKeyType = .go
      button(
        filters, "searchFilters", String(localized: "Search filters"),
        "line.3.horizontal.decrease.circle")
      button(order, "sort", String(localized: "Sort files"), "arrow.up.arrow.down")
      button(hiddenFiles, "hidden", String(localized: "Show hidden files"), "eye")
      button(refresh, "refresh", String(localized: "Refresh files"), "arrow.clockwise")
      button(folder, "folder", String(localized: "Folder actions"), "folder")
      filters.setImage(
        UIImage(systemName: "line.3.horizontal.decrease.circle.fill"), for: .selected)
      hiddenFiles.setImage(UIImage(systemName: "eye.slash"), for: .selected)
      for (button, title) in [
        (open, String(localized: "Open")), (cancel, String(localized: "Cancel")),
      ] {
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .preferredFont(forTextStyle: .callout)
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        connect(button)
        addSubview(button)
      }
      order.commands = { [weak self] in
        guard let model = self?.content?.model else { return [] }
        return FileTreeSort.allCases.map { sort in
          WorkspaceCommand(
            title: sort.title, symbol: sort.symbol, selected: sort == model.sort
          ) { model.sort = sort }
        }
      }
      folder.commands = { [weak self] in self?.content?.folderMenu.items ?? [] }
      registerForTraitChanges(
        [UITraitPreferredContentSizeCategory.self], action: #selector(metricsChanged))
    }
    @objc private func metricsChanged() {
      invalidateIntrinsicContentSize()
      setNeedsLayout()
    }
    required init?(coder: NSCoder) { nil }

    private func field(_ field: UITextField, _ id: String, _ placeholder: String) {
      field.borderStyle = .roundedRect
      field.placeholder = placeholder
      field.font = .preferredFont(forTextStyle: .body)
      field.adjustsFontForContentSizeCategory = true
      field.autocorrectionType = .no
      field.autocapitalizationType = .none
      field.accessibilityIdentifier = id
      field.accessibilityLabel = placeholder
      field.delegate = self
      field.addTarget(self, action: #selector(edited(_:)), for: .editingChanged)
      addSubview(field)
    }
    private func button(_ button: UIButton, _ id: String, _ name: String, _ symbol: String) {
      button.accessibilityIdentifier = "workspace.tree." + id
      button.accessibilityLabel = name
      button.setImage(UIImage(systemName: symbol), for: .normal)
      if !(button is WorkspaceMenuButton) {
        connect(button)
      }
      addSubview(button)
    }

    private func connect(_ button: UIButton) {
      button.addTarget(self, action: #selector(pressed(_:)), for: .primaryActionTriggered)
      button.accessibilityActivateBlock = { [weak button] in
        guard let button, button.isEnabled, !button.isHidden else { return false }
        button.performPrimaryAction()
        return true
      }
    }

    func show(_ next: FileTreeToolbar, direction: UIUserInterfaceLayoutDirection) {
      let hadFolder = content?.folderDraft != nil
      content = next
      let model = next.model
      let uiDirection: UISemanticContentAttribute =
        direction == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      let entering = next.folderDraft != nil
      let hasMenu = next.folderMenu.isAvailable
      let layoutChanged =
        semanticContentAttribute != uiDirection || rootLabel.isHidden != next.root.isEmpty
        || folder.isHidden == hasMenu || path.isHidden == entering
        || include.isHidden == next.showsFilters
      if semanticContentAttribute != uiDirection { semanticContentAttribute = uiDirection }
      if rootLabel.text != next.root { rootLabel.text = next.root }
      rootLabel.isHidden = next.root.isEmpty
      folder.isHidden = !hasMenu
      for field in [include, exclude] {
        if !next.showsFilters && field.isFirstResponder { field.resignFirstResponder() }
        field.isHidden = !next.showsFilters
      }
      showFolder(next.folderDraft, wasShowing: hadFolder)
      for (field, value) in [
        (search, model.filter), (include, model.include), (exclude, model.exclude),
      ] {
        if field.text != value && field.markedTextRange == nil { field.text = value }
      }
      filters.isSelected = next.showsFilters
      filters.accessibilityValue =
        next.showsFilters ? String(localized: "On") : String(localized: "Off")
      hiddenFiles.isSelected = model.showsHidden
      hiddenFiles.accessibilityLabel =
        model.showsHidden
        ? String(localized: "Hide hidden files") : String(localized: "Show hidden files")
      order.accessibilityLabel = String(localized: "Sort files: \(model.sort.title)")
      refresh.isEnabled = !next.isRefreshing
      if layoutChanged {
        accessibilityElements = [
          rootLabel, search, filters, order, hiddenFiles, refresh, folder, path, open, cancel,
          include, exclude,
        ]
        .filter { !$0.isHidden }
        invalidateIntrinsicContentSize()
        setNeedsLayout()
      }
    }

    private func showFolder(_ draft: String?, wasShowing: Bool) {
      let entering = draft != nil
      for view in [path, open, cancel] { view.isHidden = !entering }
      if entering && !wasShowing {
        path.text = draft
        focusFolder = true
        requestFolderFocus()
      } else if !entering {
        focusFolder = false
        if path.isFirstResponder { path.resignFirstResponder() }
      }
    }

    @objc private func edited(_ field: UITextField) {
      guard let model = content?.model else { return }
      let text = field.text ?? ""
      switch field {
      case search: model.filter = text
      case include: model.include = text
      case exclude: model.exclude = text
      default: break
      }
    }
    @objc private func pressed(_ button: UIButton) {
      guard let content else { return }
      switch button {
      case filters: content.model.showsSearchFilters.toggle()
      case hiddenFiles: content.model.showsHidden.toggle()
      case refresh:
        if refresh.isEnabled {
          refresh.isEnabled = false
          content.refresh()
        }
      case open: content.openFolder(path.text ?? "")
      case cancel: content.cancelFolder()
      default: break
      }
    }
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      if textField === search, let model = content?.model { Task { await model.searchNow() } }
      if textField === path { content?.openFolder(path.text ?? "") }
      textField.resignFirstResponder()
      return false
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window != nil { requestFolderFocus() }
    }
    private func requestFolderFocus() {
      guard focusFolder, window != nil else { return }
      DispatchQueue.main.async { [weak self] in
        guard let self, focusFolder, !path.isHidden, window != nil else { return }
        focusFolder = false
        path.becomeFirstResponder()
      }
    }
  }

  // MARK: - Toolbar Layout

  extension MobileFileTreeControls {
    private var fieldHeight: CGFloat {
      ceil(search.sizeThatFits(CGSize(width: 240, height: 200)).height)
    }
    private var rootHeight: CGFloat { ceil(rootLabel.font.lineHeight) }
    private func separateButtons(width: CGFloat, count: Int) -> Bool {
      let minimumQuery = max(76, (search.font?.pointSize ?? 17) * 5)
      return width - 16 < minimumQuery + CGFloat(count) * 26
    }

    func height(width: CGFloat, root: Bool, folder: Bool, filters: Bool, folderMenu: Bool)
      -> CGFloat
    {
      let fields = 1 + (folder ? 1 : 0) + (filters ? 2 : 0)
      let rows = fields + (separateButtons(width: width, count: folderMenu ? 5 : 4) ? 1 : 0)
      return 12 + CGFloat(rows) * fieldHeight + CGFloat(rows - 1) * 4 + (root ? rootHeight + 4 : 0)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let width = max(0, bounds.width - 16)
      let line = fieldHeight
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      var top: CGFloat = 6
      func place(_ view: UIView, _ leading: CGFloat, _ size: CGFloat, _ height: CGFloat) {
        view.frame = CGRect(
          x: rtl ? bounds.width - 8 - leading - size : 8 + leading, y: top, width: max(0, size),
          height: height)
      }
      if !rootLabel.isHidden {
        place(rootLabel, 0, width, rootHeight)
        top += rootHeight + 4
      }
      let buttons = [filters, order, hiddenFiles, refresh, folder].filter { !$0.isHidden }
      let stacked = separateButtons(width: bounds.width, count: buttons.count)
      let inlineWidth = UIFontMetrics(forTextStyle: .body).scaledValue(
        for: 23, compatibleWith: traitCollection)
      let buttonWidth = min(
        stacked ? max(44, line) : inlineWidth, width / CGFloat(max(1, buttons.count)))
      let trailing = CGFloat(buttons.count) * buttonWidth
      let queryWidth = stacked ? width : max(0, width - trailing - 4)
      place(search, 0, queryWidth, line)
      if stacked { top += line + 4 }
      var leading = stacked ? 0 : width - trailing
      for button in buttons {
        place(button, leading, buttonWidth, line)
        leading += buttonWidth
      }
      top += line + 4
      if !path.isHidden {
        let cancelWidth = min(ceil(cancel.intrinsicContentSize.width) + 6, width / 3)
        let openWidth = min(ceil(open.intrinsicContentSize.width) + 6, width / 3)
        let pathWidth = max(0, width - cancelWidth - openWidth - 8)
        place(path, 0, pathWidth, line)
        place(open, pathWidth + 4, openWidth, line)
        place(cancel, width - cancelWidth, cancelWidth, line)
        top += line + 4
      }
      for field in [include, exclude] where !field.isHidden {
        place(field, 0, width, line)
        top += line + 4
      }
    }
  }
#endif
