#if os(iOS)
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  struct MobilePullRequestSummaryList: NativeControlConfiguration {
    let summary: PullRequestSummaryView

    typealias Coordinator = Void
    typealias Control = MobilePullRequestSummaryController

    func makeControl(context: Context) -> MobilePullRequestSummaryController {
      MobilePullRequestSummaryController(style: .plain)
    }

    func refresh(_ controller: MobilePullRequestSummaryController, context: Context) {
      controller.update(summary, environment: context.environment)
    }
  }

  /// Keep each editable section alive when the table recycles a cell during CI updates.
  private final class SummarySections {
    var summary: PullRequestSummaryView
    var environment: NativeViewContext
    let people = RequestPeopleContent(frame: .zero)
    let details = RequestSummaryFooter(frame: .zero)
    private let padding = ContentInsets(
      horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small)
    lazy var editRow = NativeStack(
      spacing: Theme.Spacing.large, insets: padding, views: [people, contentDivider()])
    lazy var detailRow = NativeStack(insets: padding, views: [details])

    init(_ summary: PullRequestSummaryView, environment: NativeViewContext) {
      self.summary = summary
      self.environment = environment
    }

    func refresh() {
      if summary.editsPeople { people.show(summary, in: environment) }
      details.show(summary, in: environment)
    }
  }

  final class MobilePullRequestSummaryController: UITableViewController {
    private var rows: [PullRequestCheckRow] = []
    private var sections: SummarySections?
    private var prURL: String?
    private var groups: [PullRequestCheckGroup] = []
    private var expanded: Set<PullRequestCheckGroup.Bucket> = []
    private enum Intro { case editable, people, checks }
    private var intro: [Intro] = []
    private var palette: [PullRequestCheckGroup.Bucket: UIColor] = [:]
    private var heights: [PullRequestCheckRow: (width: CGFloat, height: CGFloat)] = [:]
    private var font = UIFont.preferredFont(forTextStyle: .body)
    private var open: (@MainActor (URL) -> Void)?
    override func numberOfSections(in tableView: UITableView) -> Int { 3 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      switch section {
      case 0: intro.count
      case 1: rows.count
      default: 1
      }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath)
      -> UITableViewCell
    {
      if let check = check(at: path) {
        let cell = tableView.dequeueReusableCell(withIdentifier: "check", for: path)
        if let cell = cell as? MobilePullRequestCheckCell {
          show(cell, check: check)
          cell.press = { [weak self, weak cell] in
            guard let self, let cell, let path = self.tableView.indexPath(for: cell) else {
              return false
            }
            return self.activate(at: path)
          }
        }
        return cell
      }
      if path.section == 0, intro[path.row] != .editable {
        let cell = tableView.dequeueReusableCell(withIdentifier: "native-intro", for: path)
        if let cell = cell as? MobilePullRequestIntroCell { show(cell, part: intro[path.row]) }
        return cell
      }
      let editingPeople = path.section == 0
      let cell = tableView.dequeueReusableCell(
        withIdentifier: editingPeople ? "edit-people" : "details", for: path)
      if let cell = cell as? MobileInspectorContentCell, let sections {
        cell.show(editingPeople ? sections.editRow : sections.detailRow)
      }
      return cell
    }

    private func show(_ cell: MobilePullRequestIntroCell, part: Intro) {
      guard let sections else { return }
      let summary = sections.summary
      cell.show(
        part == .checks ? .checks(note: summary.state.checksNote) : summary.readOnlyPeople,
        in: sections.environment, width: tableView.bounds.width)
    }

    private func check(at path: IndexPath) -> PullRequestCheckRow? {
      path.section == 1 && rows.indices.contains(path.row) ? rows[path.row] : nil
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.register(MobilePullRequestCheckCell.self, forCellReuseIdentifier: "check")
      tableView.register(MobilePullRequestIntroCell.self, forCellReuseIdentifier: "native-intro")
      tableView.selfSizingInvalidation = .enabledIncludingConstraints
      for name in ["edit-people", "details"] {
        tableView.register(MobileInspectorContentCell.self, forCellReuseIdentifier: name)
      }
      tableView.backgroundColor = .clear
      tableView.separatorStyle = .none
      tableView.rowHeight = UITableView.automaticDimension
      tableView.estimatedRowHeight = 36
      tableView.selectionFollowsFocus = true
      tableView.accessibilityLabel = "Pull request summary"
    }

    func update(_ summary: PullRequestSummaryView, environment: NativeViewContext) {
      loadViewIfNeeded()
      if let sections {
        sections.summary = summary
        sections.environment = environment
      } else {
        sections = SummarySections(summary, environment: environment)
      }
      sections?.refresh()
      open = summary.open
      let nextFont = UIFont.preferredFont(
        forTextStyle: .body, compatibleWith: tableView.traitCollection)
      let resized = font != nextFont
      if resized {
        font = nextFont
        heights.removeAll(keepingCapacity: true)
      }
      let switched = prURL != summary.state.url
      var parts: [Intro] = []
      if summary.showsPeople { parts.append(summary.editsPeople ? .editable : .people) }
      if summary.showsChecks { parts.append(.checks) }
      let changed = switched || groups != summary.state.checks || parts != intro
      let colors = summary.state.checks.reduce(into: [PullRequestCheckGroup.Bucket: UIColor]()) {
        $0[$1.bucket] = PullRequestChecksSection.color($1.bucket).resolve(in: environment)
      }
      let recolor = colors != palette
      palette = colors
      if changed {
        let selected = switched ? nil : selectedCheck
        let reveal =
          tableView.indexPathForSelectedRow.map {
            tableView.indexPathsForVisibleRows?.contains($0) == true
          } ?? false
        heights.removeAll(keepingCapacity: true)
        if switched { expanded.removeAll() }
        prURL = summary.state.url
        groups = summary.state.checks
        display(selected: selected, introduction: parts, reset: switched, reveal: reveal)
      }
      if resized && !changed {
        tableView.performBatchUpdates(nil)
      }
      if changed || recolor || resized { refreshVisibleChecks() }
      for case let cell as MobilePullRequestIntroCell in tableView.visibleCells {
        guard let path = tableView.indexPath(for: cell), intro.indices.contains(path.row) else {
          continue
        }
        show(cell, part: intro[path.row])
      }
    }

    private var selectedCheck: PullRequestCheckRow? {
      tableView.indexPathForSelectedRow.flatMap(check)
    }

    private func display(
      selected: PullRequestCheckRow?, introduction: [Intro], reset: Bool = false,
      reveal: Bool = false
    ) {
      let next = PullRequestCheckRow.visible(in: groups, expanded: expanded)
      if reset {
        rows = next
        intro = introduction
        tableView.reloadData()
      } else if next != rows || introduction != intro {
        var removed: [IndexPath] = []
        var inserted: [IndexPath] = []
        func record<Item>(_ changes: CollectionDifference<Item>, section: Int) {
          for change in changes {
            switch change {
            case .remove(let index, _, _): removed.append(IndexPath(row: index, section: section))
            case .insert(let index, _, _): inserted.append(IndexPath(row: index, section: section))
            }
          }
        }
        record(introduction.difference(from: intro), section: 0)
        record(next.difference(from: rows), section: 1)
        UIView.performWithoutAnimation {
          tableView.performBatchUpdates {
            rows = next
            intro = introduction
            tableView.deleteRows(at: removed, with: .none)
            tableView.insertRows(at: inserted, with: .none)
          }
        }
      }
      if let restored = selected?.restored(in: groups, expanded: expanded),
        let index = rows.firstIndex(of: restored)
      {
        let path = IndexPath(row: index, section: 1)
        tableView.selectRow(at: path, animated: false, scrollPosition: .none)
        if reveal { tableView.scrollToRow(at: path, at: .none, animated: false) }
      }
    }

    private func refreshVisibleChecks() {
      for case let cell as MobilePullRequestCheckCell in tableView.visibleCells {
        if let path = tableView.indexPath(for: cell), let check = check(at: path) {
          show(cell, check: check)
        }
      }
    }

    private func show(_ cell: MobilePullRequestCheckCell, check: PullRequestCheckRow) {
      guard let group = groups.first(where: { $0.bucket == check.bucket }) else { return }
      cell.show(
        check, group: group, expanded: expanded.contains(group.bucket),
        color: palette[group.bucket], font: font)
    }

    override func tableView(_ tableView: UITableView, heightForRowAt path: IndexPath) -> CGFloat {
      guard let row = check(at: path) else { return UITableView.automaticDimension }
      let width = tableView.bounds.width
      if let measure = heights[row], measure.width == width { return measure.height }
      guard let group = groups.first(where: { $0.bucket == row.bucket }) else {
        return tableView.estimatedRowHeight
      }
      let title = row.job?.name ?? "\(group.count) \(group.bucket.rawValue)"
      let height = MobilePullRequestCheckCell.height(
        title, isGroup: row.job == nil, width: width, font: font)
      heights[row] = (width, height)
      return height
    }

    override func tableView(_ tableView: UITableView, estimatedHeightForRowAt path: IndexPath)
      -> CGFloat
    {
      guard let row = check(at: path) else { return tableView.estimatedRowHeight }
      if let measure = heights[row] { return measure.height }
      return self.tableView(tableView, heightForRowAt: path)
    }

    private func canActivate(_ path: IndexPath) -> Bool {
      guard let check = check(at: path) else { return false }
      if let run = check.job { return run.url != nil }
      return groups.first { $0.bucket == check.bucket }?.runs.isEmpty == false
    }

    @discardableResult private func activate(at path: IndexPath) -> Bool {
      guard canActivate(path), let check = check(at: path) else { return false }
      tableView.selectRow(at: path, animated: false, scrollPosition: .none)
      if let url = check.job?.url {
        open?(url)
      } else {
        if !expanded.insert(check.bucket).inserted { expanded.remove(check.bucket) }
        display(selected: check, introduction: intro)
        refreshVisibleChecks()
      }
      return true
    }

    override func tableView(
      _ tableView: UITableView, canPerformPrimaryActionForRowAt path: IndexPath
    ) -> Bool {
      canActivate(path)
    }
    override func tableView(_ tableView: UITableView, performPrimaryActionForRowAt path: IndexPath)
    {
      activate(at: path)
    }
    override func tableView(_ tableView: UITableView, shouldHighlightRowAt path: IndexPath) -> Bool
    {
      canActivate(path)
    }
    override func tableView(_ tableView: UITableView, canFocusRowAt path: IndexPath) -> Bool {
      canActivate(path)
    }
    override func indexPathForPreferredFocusedView(in tableView: UITableView) -> IndexPath? {
      tableView.indexPathForSelectedRow
    }
  }

  // MARK: - MobilePullRequestCheckCell

  final class MobilePullRequestCheckCell: UITableViewCell {
    var press: (() -> Bool)?
    private let label = UILabel()
    private var icon: UIImageView?
    private var disclosure: UIImageView?
    private var showsGroup = false
    private static let iconWidth: CGFloat = 18
    private static var inset: CGFloat { Theme.Spacing.medium }
    private static var jobIndent: CGFloat { inset + iconWidth + Theme.Spacing.extraSmall }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      backgroundColor = .clear
      isAccessibilityElement = true
      label.isAccessibilityElement = false
      label.numberOfLines = 0
      label.lineBreakMode = .byWordWrapping
      contentView.addSubview(label)
    }

    @available(*, unavailable) required init?(coder: NSCoder) {
      fatalError("init(coder:) is unavailable")
    }

    static func height(_ title: String, isGroup: Bool, width: CGFloat, font: UIFont) -> CGFloat {
      let trailing = isGroup ? inset + iconWidth : inset
      let available = max(1, width - jobIndent - trailing)
      let bounds = title.boundingRect(
        with: CGSize(width: available, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font],
        context: nil)
      return ceil(max(font.lineHeight, bounds.height)) + 2 * Theme.Spacing.extraSmall
    }

    func show(
      _ row: PullRequestCheckRow, group: PullRequestCheckGroup, expanded: Bool, color: UIColor?,
      font: UIFont
    ) {
      let run = row.job
      showsGroup = run == nil
      let title = run?.name ?? "\(group.count) \(group.bucket.rawValue)"
      let actionable = run.map { $0.url != nil } ?? !group.runs.isEmpty
      label.text = title
      label.font = font
      label.textColor = showsGroup ? color ?? .label : actionable ? .label : .tertiaryLabel
      if showsGroup, icon == nil {
        icon = addIcon()
        disclosure = addIcon()
      }
      icon?.isHidden = !showsGroup
      disclosure?.isHidden = !showsGroup || !actionable
      if showsGroup {
        let symbols = UIImage.SymbolConfiguration(textStyle: .footnote)
        icon?.image = UIImage(
          systemName: PullRequestChecksSection.symbol(group.bucket), withConfiguration: symbols)
        icon?.tintColor = color
        disclosure?.image = UIImage(
          systemName: expanded ? "chevron.down" : "chevron.forward", withConfiguration: symbols)
        disclosure?.tintColor = .secondaryLabel
      }
      accessibilityLabel = title
      accessibilityHint = run?.url?.absoluteString
      accessibilityValue = showsGroup && actionable ? (expanded ? "Expanded" : "Collapsed") : nil
      accessibilityTraits = showsGroup ? .button : .link
      if !actionable { accessibilityTraits.insert(.notEnabled) }
      setNeedsLayout()
    }

    private func addIcon() -> UIImageView {
      let view = UIImageView()
      view.contentMode = .scaleAspectFit
      view.isAccessibilityElement = false
      contentView.addSubview(view)
      return view
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let bounds = contentView.bounds
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      let trailing = showsGroup ? Self.inset + Self.iconWidth : Self.inset
      let inset = Theme.Spacing.extraSmall
      label.frame = CGRect(
        x: rtl ? trailing : Self.jobIndent, y: inset,
        width: max(0, bounds.width - Self.jobIndent - trailing),
        height: max(0, bounds.height - 2 * inset))
      guard showsGroup else { return }
      let far = max(0, bounds.width - Self.inset - Self.iconWidth)
      icon?.frame = CGRect(
        x: rtl ? far : Self.inset, y: 0, width: Self.iconWidth, height: bounds.height)
      disclosure?.frame = CGRect(
        x: rtl ? Self.inset : far, y: 0, width: Self.iconWidth, height: bounds.height)
    }

    override func accessibilityActivate() -> Bool { press?() ?? false }

    override func prepareForReuse() {
      super.prepareForReuse()
      press = nil
    }
  }

  // MARK: - MobilePullRequestFileOutline

  struct PullRequestFileOutline: NativeControlConfiguration {
    let files: [PullRequestTreeFile]
    let activePath: String?
    let viewedPaths: Set<String>
    @NativeValue var collapsed: Set<String>
    let jump: (@MainActor (String) -> Void)?

    typealias Coordinator = Void
    typealias Control = MobilePullRequestFileOutlineView
    func makeControl(context: Context) -> MobilePullRequestFileOutlineView {
      MobilePullRequestFileOutlineView()
    }
    func refresh(_ view: MobilePullRequestFileOutlineView, context: Context) {
      view.update(self, environment: context.environment)
    }
  }

  final class MobilePullRequestFileOutlineView: NativeLayoutView {
    let list = NativeListView<Int, String>(style: .plain, rowHeight: .automatic(estimated: 30))
    private var outline = PullRequestOutlineRows()
    private var rowsByID: [String: PullRequestOutlineRows.Row] = [:]
    private var source: PullRequestFileOutline?
    private var style = MobilePullRequestOutlineCell.Style(.init())

    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(list)
      list.showsSeparators = false
      list.selectionMode = .none
      list.activationPolicy = .singleClick
      list.tableView.accessibilityLabel = "Changed files"
      list.reuseID = { _ in "path" }
      list.makeUIKitCell = { _, key in
        MobilePullRequestOutlineCell(style: .default, reuseIdentifier: key)
      }
      list.configureUIKitCell = { [weak self] cell, id, _ in
        guard let self, let source = self.source, let row = self.rowsByID[id],
          let cell = cell as? MobilePullRequestOutlineCell
        else { return }
        cell.press = { [weak self] in self?.activate(id: id) ?? false }
        cell.show(row, source: source, collapsed: self.outline.collapsed, style: self.style)
      }
      list.onActivate = { [weak self] id, _ in
        _ = self?.activate(id: id)
      }
    }

    func update(_ next: PullRequestFileOutline, environment: NativeViewContext) {
      source = next
      style = .init(environment)
      let changed = outline.update(files: next.files, collapsed: next.collapsed)
      rowsByID = Dictionary(
        outline.rows.map { ($0.node.id, $0) }, uniquingKeysWith: { first, _ in first })
      if changed {
        list.apply(rows: outline.rows.map(\.node.id), forceReload: true)
      } else {
        list.reconfigureVisible()
      }
    }

    private func activate(id: String) -> Bool {
      guard let source, let index = outline.rows.firstIndex(where: { $0.node.id == id }) else {
        return false
      }
      switch outline.rows[index].node {
      case .file(_, let file):
        guard let jump = source.jump else { return false }
        jump(file.path)
      case .folder:
        guard outline.toggle(row: index) != nil else { return false }
        source.collapsed = outline.collapsed
        rowsByID = Dictionary(
          outline.rows.map { ($0.node.id, $0) }, uniquingKeysWith: { first, _ in first })
        list.apply(rows: outline.rows.map(\.node.id))
      }
      return true
    }
  }

  // MARK: - MobilePullRequestIntroCell

  final class MobilePullRequestIntroCell: UITableViewCell {
    let face = PullRequestIntroView()
    private let divider = UIView()
    private lazy var height = contentView.heightAnchor.constraint(equalToConstant: 1)
    private let inset = Theme.Spacing.medium

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      selectionStyle = .none
      backgroundColor = .clear
      divider.backgroundColor = .separator
      contentView.addSubview(face)
      contentView.addSubview(divider)
      height.priority = .defaultHigh
      height.isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ part: PullRequestSummaryIntro, in values: NativeViewContext, width: CGFloat) {
      face.show(part, in: values)
      if case .people = part { divider.isHidden = false } else { divider.isHidden = true }
      measure(width)
    }

    override func layoutSubviews() {
      if bounds.width > 0 { measure(bounds.width) }
      super.layoutSubviews()
    }

    private func measure(_ width: CGFloat) {
      let column = max(1, width - 2 * inset)
      face.frame = CGRect(
        x: inset, y: Theme.Spacing.small, width: column, height: face.height(for: column))
      var bottom = face.frame.maxY
      if !divider.isHidden {
        divider.frame = CGRect(
          x: inset, y: bottom + Theme.Spacing.large, width: column,
          height: 1 / max(1, traitCollection.displayScale))
        bottom = divider.frame.maxY
      }
      let size = ceil(bottom + Theme.Spacing.small)
      if height.constant != size { height.constant = size }
    }
  }

  // MARK: - MobilePullRequestOutlineCell

  final class MobilePullRequestOutlineCell: UITableViewCell {
    struct Style: Equatable {
      let fileFont: UIFont
      let folderFont: UIFont
      let statFont: UIFont
      let added: UIColor
      let removed: UIColor
      let selection: UIColor

      init(_ environment: NativeViewContext) {
        let traits = UITraitCollection(
          preferredContentSizeCategory: environment.dynamicTypeSize.category)
        fileFont = .preferredFont(forTextStyle: .callout, compatibleWith: traits)
        folderFont = .systemFont(ofSize: fileFont.pointSize, weight: .medium)
        let caption = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
        statFont = .monospacedDigitSystemFont(ofSize: caption.pointSize, weight: .regular)
        added = ThemeColor.diffAdded.resolve(in: environment)
        removed = ThemeColor.diffRemoved.resolve(in: environment)
        selection = Theme.selection.resolve(in: environment)
      }
    }

    private enum Content: Equatable {
      case folder(String, path: String, expanded: Bool)
      case file(String, PullRequestTreeFile, viewed: Bool, active: Bool, canJump: Bool)
    }

    private let mark = UIImageView()
    private let glyph = UIImageView()
    private let name = UILabel()
    private let added = UILabel()
    private let removed = UILabel()
    private let tooltip = UIToolTipInteraction()
    private var leading: NSLayoutConstraint?
    private var shown: Content?
    private var style: Style?
    var press: (() -> Bool)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      isAccessibilityElement = true
      selectionStyle = .none
      backgroundColor = .clear
      addInteraction(tooltip)
      let stack = UIStackView(arrangedSubviews: [mark, glyph, name, added, removed])
      stack.alignment = .center
      stack.spacing = Theme.Spacing.extraSmall
      stack.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(stack)
      let indent = stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor)
      indent.priority = .defaultHigh
      leading = indent
      NSLayoutConstraint.activate([
        indent,
        stack.trailingAnchor.constraint(
          equalTo: contentView.trailingAnchor, constant: -Theme.Spacing.small),
        stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Theme.Spacing.tiny),
        stack.bottomAnchor.constraint(
          equalTo: contentView.bottomAnchor, constant: -Theme.Spacing.tiny),
        mark.widthAnchor.constraint(equalToConstant: 12),
      ])
      for image in [mark, glyph] {
        image.contentMode = .scaleAspectFit
        image.setContentHuggingPriority(.required, for: .horizontal)
      }
      name.setContentHuggingPriority(.defaultLow, for: .horizontal)
      name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      for label in [added, removed] {
        label.setContentHuggingPriority(.required, for: .horizontal)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ row: PullRequestOutlineRows.Row, source: PullRequestFileOutline, collapsed: Set<String>,
      style: Style
    ) {
      let indent = CGFloat(row.depth) * 10 + 8
      if leading?.constant != indent { leading?.constant = indent }
      let content: Content
      switch row.node {
      case .folder(let title, let path, _):
        content = .folder(title, path: path, expanded: !collapsed.contains(path))
      case .file(let title, let file):
        content = .file(
          title, file, viewed: source.viewedPaths.contains(file.path),
          active: source.activePath == file.path,
          canJump: source.jump != nil)
      }
      guard shown != content || self.style != style else { return }
      shown = content
      self.style = style
      for label in [added, removed] { label.font = style.statFont }
      added.textColor = style.added
      removed.textColor = style.removed
      mark.tintColor = .secondaryLabel
      glyph.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: style.fileFont)
      mark.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: style.statFont)
      apply(content, style: style)
    }

    private func apply(_ content: Content, style: Style) {
      accessibilityTraits = .button
      var background = UIBackgroundConfiguration.clear()
      switch content {
      case .folder(let title, let path, let expanded):
        tooltip.defaultToolTip = path
        mark.image = UIImage(systemName: expanded ? "chevron.down" : "chevron.forward")
        glyph.image = UIImage(systemName: "folder")
        glyph.tintColor = .secondaryLabel
        name.text = title
        name.font = style.folderFont
        name.textColor = .label
        name.lineBreakMode = .byTruncatingHead
        added.isHidden = true
        removed.isHidden = true
        accessibilityIdentifier = "pr-tree-folder-\(path)"
        accessibilityLabel = title
        accessibilityValue = expanded ? "Expanded" : "Collapsed"
      case .file(let title, let file, let viewed, let active, let canJump):
        tooltip.defaultToolTip = file.path
        mark.image = viewed ? UIImage(systemName: "checkmark") : nil
        glyph.image = UIImage(systemName: PullRequestFileGlyph.symbol(file.kind))
        glyph.tintColor = PullRequestFileGlyph.color(file.kind)
        name.text = title
        name.font = style.fileFont
        name.textColor = viewed ? .secondaryLabel : .label
        name.lineBreakMode = .byTruncatingMiddle
        added.text = file.added.map { "+\($0)" }
        removed.text = file.removed.map { "−\($0)" }
        added.isHidden = added.text == nil
        removed.isHidden = removed.text == nil
        accessibilityIdentifier = "pr-tree-file-\(file.path)"
        accessibilityLabel = viewed ? "Viewed, \(file.path)" : file.path
        accessibilityValue = [added.text, removed.text].compactMap { $0 }.joined(separator: " ")
        if !canJump { accessibilityTraits.insert(.notEnabled) }
        if active {
          accessibilityTraits.insert(.selected)
          background.backgroundColor = style.selection
          background.cornerRadius = Theme.Radius.small / 2
        }
      }
      backgroundConfiguration = background
    }

    override func accessibilityActivate() -> Bool { press?() ?? false }
  }
#endif
