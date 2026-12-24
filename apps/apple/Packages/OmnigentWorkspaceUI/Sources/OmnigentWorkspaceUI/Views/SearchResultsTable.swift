import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct SearchResultsContent {
  let result: ContentSearchResult
  let model: ContentSearchModel
  let source: any WorkspaceDataSource
  let actions: WorkspaceActions
  let onOpen: (ContentMatch) -> Void
}

nonisolated struct SearchResultRowID: Hashable, Sendable {
  let section: Int
  let match: Int
}

/// Cross-platform grouped content-search results backed by ``NativeListView``.
final class SearchResultsTable: NativeLayoutView {
  private static let headerHeight: CGFloat = 24

  let list: NativeListView<Int, SearchResultRowID>
  private var files: [ContentSearchFile] = []
  private var locations: [String: SearchResultRowID] = [:]
  private var content: SearchResultsContent?
  private var currentSelection: String?
  private var hasUpdated = false
  private var updating = false
  private var scheme: InterfaceScheme = .light
  #if os(macOS)
    private var fonts = SearchResultFonts()
  #else
    private var bodyFont = CodeTypography.shared.nativeFont(size: 12)
    private var gutterFont = CodeTypography.shared.nativeFont(size: 11)
    private var reveal = WorkspaceTableReveal()
  #endif

  override init(frame: CGRect) {
    list = NativeListView<Int, SearchResultRowID>(style: .plain, scrolls: true)
    super.init(frame: frame)
    addSubview(list)
    configureList()
  }

  private func configureList() {
    list.floatsGroupRows = true
    list.headerHeight = Self.headerHeight
    list.selectionMode = .single(allowsEmpty: true)
    list.activationPolicy = .singleClick
    list.activatesOnReturn = true
    list.sectionContextMenu = { [weak self] section in
      guard let self, let content, files.indices.contains(section) else { return [] }
      return PathMenu(path: files[section].path, source: content.source, actions: content.actions)
        .listActions
    }
    list.contextMenu = { [weak self] id in
      guard let self, let content, let match = match(for: id) else { return [] }
      return PathMenu(path: match.path, source: content.source, actions: content.actions)
        .listActions
    }
    #if os(macOS)
      list.reuseID = { _ in MacSearchMatchCell.reuseID.rawValue }
      list.rowHeight = .fixed(fonts.rowHeight)
      list.makeHeader = { _ in MacSearchFileCell() }
      list.configureHeader = { [weak self] view, section in
        guard let self, let cell = view as? MacSearchFileCell, files.indices.contains(section)
        else { return }
        cell.show(files[section])
      }
      list.makeRow = { _ in MacSearchMatchCell() }
      list.configureRow = { [weak self] view, id, _ in
        guard let self, let cell = view as? MacSearchMatchCell, let match = match(for: id) else {
          return
        }
        cell.open = { [weak self] in self?.open($0) }
        cell.show(match, fonts: fonts, scheme: scheme)
      }
      list.onSelectionChanged = { [weak self] selected in
        guard let self, !updating else { return }
        content?.model.selection = selected.first.flatMap { match(for: $0)?.id }
      }
      list.onActivate = { [weak self] id, activation in
        guard let self, !updating else { return }
        if activation.trigger == .keyboard && activation.commandModifier { return }
        if let match = match(for: id) { open(match) }
      }
      list.tableView.setAccessibilityLabel("Search results")
    #else
      list.reuseID = { _ in "match" }
      applyTouchRowHeight()
      list.tableView.sectionHeaderHeight = Self.headerHeight
      list.tableView.estimatedSectionHeaderHeight = 0
      list.tableView.sectionFooterHeight = 0
      list.tableView.estimatedSectionFooterHeight = 0
      list.tableView.accessibilityLabel = "Search results"
      list.tableView.accessibilityIdentifier = "workspace.search.results"
      list.makeHeader = { _ in MobileSearchFileHeader() }
      list.configureHeader = { [weak self] view, section in
        guard let self, let header = view as? MobileSearchFileHeader,
          files.indices.contains(section)
        else { return }
        header.show(files[section])
        header.pathMenu = { [weak self] path in self?.pathMenu(for: path) }
      }
      list.makeUIKitCell = { _, id in
        MobileSearchMatchCell(style: .default, reuseIdentifier: id)
      }
      list.configureUIKitCell = { [weak self] cell, id, _ in
        guard let self, let cell = cell as? MobileSearchMatchCell, let match = match(for: id) else {
          return
        }
        cell.show(match, body: bodyFont, gutter: gutterFont, scheme: scheme)
        cell.pathMenu = { [weak self] path in self?.pathMenu(for: path) }
        cell.open = { [weak self, weak cell] in
          guard let self, let cell, let index = list.tableView.indexPath(for: cell) else {
            return false
          }
          activate(SearchResultRowID(section: index.section, match: index.row))
          return true
        }
      }
      list.onActivate = { [weak self] id, _ in
        guard let self, !updating else { return }
        activate(id)
      }
    #endif
  }

  func update(_ next: SearchResultsContent, environment: NativeViewContext) {
    updating = true
    defer { updating = false }

    let previousSelection = currentSelection
    let selectionChanged = !hasUpdated || previousSelection != next.model.selection
    hasUpdated = true
    currentSelection = next.model.selection
    content = next

    let filesChanged = files != next.result.files
    let reshaped =
      filesChanged
      && (files.count != next.result.files.count
        || zip(files, next.result.files).contains { $0.matches.count != $1.matches.count })

    #if os(macOS)
      let nextFonts = SearchResultFonts()
      let resized = fonts != nextFonts
      let styleChanged = resized || scheme != environment.colorScheme
      fonts = nextFonts
      scheme = environment.colorScheme
      let origin = list.scrollView?.contentView.bounds.origin ?? .zero
    #else
      let nextBody = CodeTypography.shared.nativeFont(size: 12)
      let nextGutter = CodeTypography.shared.nativeFont(size: 11)
      let resized = bodyFont != nextBody || gutterFont != nextGutter
      let styleChanged = resized || scheme != environment.colorScheme
      let anchor = reshaped || resized ? touchScrollAnchor() : nil
      bodyFont = nextBody
      gutterFont = nextGutter
      scheme = environment.colorScheme
    #endif

    if filesChanged {
      files = next.result.files
      locations.removeAll(keepingCapacity: true)
      for (section, file) in files.enumerated() {
        for (row, match) in file.matches.enumerated() where locations[match.id] == nil {
          locations[match.id] = SearchResultRowID(section: section, match: row)
        }
      }
    }

    if resized {
      #if os(macOS)
        list.rowHeight = .fixed(fonts.rowHeight)
      #else
        applyTouchRowHeight()
      #endif
    }

    let sections = files.enumerated().map { section, file in
      NativeListSection(
        id: section,
        header: .custom(reuseID: Self.headerReuseID, height: Self.headerHeight),
        rows: file.matches.indices.map { SearchResultRowID(section: section, match: $0) })
    }
    list.apply(sections: sections)
    if resized { list.invalidateRowHeights() }
    if styleChanged && !reshaped { list.reconfigureVisible() }

    #if os(iOS)
      if filesChanged || styleChanged { refreshVisibleTouchHeaders() }
      if reshaped || resized, !selectionChanged, let (id, delta) = anchor, let row = locations[id] {
        let tableView = list.tableView
        tableView.layoutIfNeeded()
        let index = IndexPath(row: row.match, section: row.section)
        tableView.setContentOffset(
          CGPoint(x: 0, y: tableView.rectForRow(at: index).minY + delta), animated: false)
      }
    #endif

    let target = next.model.selection.flatMap { locations[$0] }
    list.setSelection(target.map { [$0] } ?? [])
    if selectionChanged, let target {
      #if os(macOS)
        list.reveal(target, position: .nearest)
      #else
        reveal.reveal(
          IndexPath(row: target.match, section: target.section), in: list.tableView,
          headerHeight: Self.headerHeight)
        setNeedsLayout()
      #endif
    }

    #if os(macOS)
      if reshaped, !selectionChanged, let scrollView = list.scrollView,
        scrollView.contentView.bounds.origin != origin
      {
        scrollView.contentView.scroll(to: origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
      }
    #endif
  }

  override func arrange(in rect: CGRect) {
    list.place(in: rect)
    #if os(iOS)
      list.tableView.layoutIfNeeded()
      reveal.didLayout(tableView: list.tableView, headerHeight: Self.headerHeight)
    #endif
  }

  private static var headerReuseID: String {
    #if os(macOS)
      MacSearchFileCell.reuseID.rawValue
    #else
      "file"
    #endif
  }

  private func match(for id: SearchResultRowID) -> ContentMatch? {
    guard files.indices.contains(id.section),
      files[id.section].matches.indices.contains(id.match)
    else { return nil }
    return files[id.section].matches[id.match]
  }

  private func open(_ match: ContentMatch) {
    content?.model.selection = match.id
    content?.onOpen(match)
  }

  #if os(iOS)
    private func applyTouchRowHeight() {
      let height = ceil(max(bodyFont.lineHeight, gutterFont.lineHeight)) + 6
      list.rowHeight = .fixed(height)
      list.tableView.estimatedRowHeight = 0
    }

    private func pathMenu(for path: String) -> PathMenu? {
      guard let content else { return nil }
      return PathMenu(path: path, source: content.source, actions: content.actions)
    }

    private func touchScrollAnchor() -> (String, CGFloat)? {
      let tableView = list.tableView
      guard let index = tableView.indexPathsForVisibleRows?.first,
        let match = match(for: SearchResultRowID(section: index.section, match: index.row))
      else { return nil }
      return (match.id, tableView.contentOffset.y - tableView.rectForRow(at: index).minY)
    }

    private func refreshVisibleTouchHeaders() {
      let tableView = list.tableView
      for section in Set((tableView.indexPathsForVisibleRows ?? []).map(\.section)) {
        guard files.indices.contains(section),
          let host = tableView.headerView(forSection: section),
          let header = host.contentView.subviews.first(where: { $0 is MobileSearchFileHeader })
            as? MobileSearchFileHeader
        else { continue }
        header.show(files[section])
      }
    }

    private func activate(_ id: SearchResultRowID) {
      guard let match = match(for: id) else { return }
      becomeFirstResponder()
      open(match)
    }

    override var canBecomeFirstResponder: Bool { true }
    override var keyCommands: [UIKeyCommand] {
      [
        (UIKeyCommand.inputUpArrow, #selector(previousMatch)),
        (UIKeyCommand.inputDownArrow, #selector(nextMatch)),
        ("\r", #selector(openMatch)),
      ].map { input, action in
        let command = UIKeyCommand(input: input, modifierFlags: [], action: action)
        command.wantsPriorityOverSystemBehavior = true
        return command
      }
    }

    @objc private func previousMatch() { content?.model.moveSelection(by: -1) }
    @objc private func nextMatch() { content?.model.moveSelection(by: 1) }
    @objc private func openMatch() {
      guard let id = content?.model.selection, let row = locations[id] else { return }
      activate(row)
    }
  #endif
}

#if os(macOS)
  // MARK: - macOS Cells

  struct SearchResultFonts: Equatable {
    let body = CodeTypography.shared.nativeFont(size: 12)
    let gutter = CodeTypography.shared.nativeFont(size: 11)
    let bold: NSFont

    init() {
      bold = NSFontManager.shared.convert(body, toHaveTrait: .boldFontMask)
    }

    var rowHeight: CGFloat {
      ceil(max(body.ascender - body.descender, gutter.ascender - gutter.descender)) + 6
    }
  }

  final class MacSearchMatchCell: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("search-line")
    private(set) var match: ContentMatch?
    private(set) var preview = NSAttributedString()
    private var number = NSAttributedString()
    private var fonts: SearchResultFonts?
    private var scheme: InterfaceScheme?
    var open: ((ContentMatch) -> Void)?

    func show(_ match: ContentMatch, fonts: SearchResultFonts, scheme: InterfaceScheme) {
      guard self.match != match || self.fonts != fonts || self.scheme != scheme else { return }
      self.match = match
      self.fonts = fonts
      self.scheme = scheme
      number = NSAttributedString(
        string: String(match.line),
        attributes: [
          .font: fonts.gutter, .foregroundColor: NSColor.tertiaryLabelColor,
        ])
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakMode = .byTruncatingTail
      let text = NSMutableAttributedString(
        string: match.text,
        attributes: [
          .font: fonts.body, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
        ])
      if let range = match.match.utf16Range(in: match.text) {
        text.addAttributes(
          [.backgroundColor: WorkspaceTheme.matchBackground(scheme), .font: fonts.bold],
          range: NSRange(range, in: match.text))
      }
      preview = text
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      setAccessibilityLabel("Line \(match.line): \(match.text)")
      needsDisplay = true
    }

    override func accessibilityPerformPress() -> Bool {
      guard let match, let open else { return false }
      open(match)
      return true
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      guard let fonts else { return }
      let numberSize = number.size()
      let gutter = max(28, ceil(numberSize.width))
      let leading = 10 + gutter + 8
      let width = max(0, bounds.width - leading - 10)
      let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
      let bodyHeight = ceil(fonts.body.ascender - fonts.body.descender + fonts.body.leading)
      let top = floor((bounds.height - bodyHeight) / 2)
      let numberX = rightToLeft ? bounds.width - 10 - gutter : 10 + gutter - numberSize.width
      number.draw(at: .init(x: numberX, y: top + fonts.body.ascender - fonts.gutter.ascender))
      preview.draw(
        in: .init(x: rightToLeft ? 10 : leading, y: top, width: width, height: bounds.height - top))
    }
  }

  final class MacSearchFileCell: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("search-file")
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let folder = NSTextField(labelWithString: "")
    private let count = NSTextField(labelWithString: "")
    private(set) var path: String?
    private var matchCount = 0
    private var symbol: String?

    override init(frame: NSRect) {
      super.init(frame: frame)
      icon.contentTintColor = .secondaryLabelColor
      addSubview(icon)
      name.font = .systemFont(ofSize: 12, weight: .semibold)
      name.lineBreakMode = .byTruncatingTail
      folder.font = .systemFont(ofSize: 11)
      folder.textColor = .secondaryLabelColor
      folder.lineBreakMode = .byTruncatingHead
      count.font = .systemFont(ofSize: 10, weight: .semibold)
      count.alignment = .center
      count.wantsLayer = true
      count.layer?.cornerRadius = 7
      for label in [name, folder, count] {
        label.maximumNumberOfLines = 1
        label.setAccessibilityElement(false)
        addSubview(label)
      }
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ file: ContentSearchFile) {
      guard path != file.path || matchCount != file.matches.count else { return }
      path = file.path
      matchCount = file.matches.count
      name.stringValue = WorkspacePaths.name(of: file.path)
      folder.stringValue = WorkspacePaths.directory(of: file.path)
      count.stringValue = String(matchCount)
      let nextSymbol = FileIcons.symbol(forName: name.stringValue)
      if nextSymbol != symbol {
        symbol = nextSymbol
        icon.image = NSImage(systemSymbolName: nextSymbol, accessibilityDescription: nil)
      }
      setAccessibilityLabel(file.path)
      setAccessibilityValue(count.stringValue)
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
      func place(_ view: NSView, leading: CGFloat, width: CGFloat, height: CGFloat) {
        view.frame = .init(
          x: rightToLeft ? bounds.width - leading - width : leading,
          y: floor((bounds.height - height) / 2), width: max(0, width), height: height)
      }
      let badgeWidth = ceil(count.intrinsicContentSize.width) + 10
      let trailing = max(0, bounds.width - 10 - badgeWidth)
      let nameWidth = min(ceil(name.intrinsicContentSize.width), max(0, trailing - 34))
      place(icon, leading: 10, width: 13, height: 14)
      place(name, leading: 29, width: nameWidth, height: 17)
      place(folder, leading: 35 + nameWidth, width: trailing - nameWidth - 39, height: 16)
      place(count, leading: trailing, width: badgeWidth, height: 15)
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      count.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
    }
  }
#endif

#if os(iOS)
  // MARK: - iOS Cells

  final class MobileSearchMatchCell: UITableViewCell {
    let preview = UILabel()
    private let number = UILabel()
    private var path = ""
    var pathMenu: ((String) -> PathMenu?)?
    var open: (() -> Bool)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      isAccessibilityElement = true
      accessibilityCustomActionsBlock = { [weak self] in
        guard let self else { return [] }
        return pathMenu?(path)?.mobileAccessibilityActions ?? []
      }
      accessibilityTraits = .button
      backgroundColor = .clear
      let highlight = UIView()
      highlight.backgroundColor = tintColor.withAlphaComponent(0.22)
      selectedBackgroundView = highlight
      number.textColor = .tertiaryLabel
      preview.lineBreakMode = .byTruncatingTail
      contentView.addSubview(number)
      contentView.addSubview(preview)
    }
    required init?(coder: NSCoder) { nil }

    func show(_ match: ContentMatch, body: UIFont, gutter: UIFont, scheme: InterfaceScheme) {
      path = match.path
      number.font = gutter
      number.text = String(match.line)
      let text = NSMutableAttributedString(
        string: match.text, attributes: [.font: body, .foregroundColor: UIColor.label])
      if let range = match.match.utf16Range(in: match.text) {
        let bold = body.fontDescriptor.withSymbolicTraits(
          body.fontDescriptor.symbolicTraits.union(.traitBold))
        text.addAttributes(
          [
            .font: bold.map { UIFont(descriptor: $0, size: body.pointSize) } ?? body,
            .backgroundColor: WorkspaceTheme.matchBackground(scheme),
          ], range: NSRange(range, in: match.text))
      }
      preview.attributedText = text
      accessibilityLabel = "Line \(match.line): \(match.text)"
      setNeedsLayout()
    }

    override func tintColorDidChange() {
      super.tintColorDidChange()
      selectedBackgroundView?.backgroundColor = tintColor.withAlphaComponent(0.22)
    }
    override func accessibilityActivate() -> Bool { open?() ?? false }

    override func layoutSubviews() {
      super.layoutSubviews()
      let bounds = contentView.bounds
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      let gutter = max(28, ceil(number.intrinsicContentSize.width))
      number.textAlignment = rtl ? .left : .right
      number.frame = CGRect(
        x: rtl ? bounds.width - gutter - 10 : 10, y: 0, width: gutter, height: bounds.height)
      preview.frame = CGRect(
        x: rtl ? 10 : 18 + gutter, y: 0, width: max(0, bounds.width - gutter - 28),
        height: bounds.height)
    }
  }

  final class MobileSearchFileHeader: UIView {
    private let icon = UIImageView()
    private let name = UILabel()
    private let directory = UILabel()
    private let count = UILabel()
    private var path = ""
    var pathMenu: ((String) -> PathMenu?)?

    override init(frame: CGRect) {
      super.init(frame: frame)
      backgroundColor = .secondarySystemBackground
      isAccessibilityElement = true
      accessibilityCustomActionsBlock = { [weak self] in
        guard let self else { return [] }
        return pathMenu?(path)?.mobileAccessibilityActions ?? []
      }
      accessibilityTraits = .header
      icon.tintColor = .secondaryLabel
      icon.contentMode = .scaleAspectFit
      name.font = .systemFont(ofSize: 12, weight: .semibold)
      directory.font = .systemFont(ofSize: 11)
      directory.textColor = .secondaryLabel
      directory.lineBreakMode = .byTruncatingHead
      count.font = .systemFont(ofSize: 10, weight: .semibold)
      count.textAlignment = .center
      count.backgroundColor = .quaternarySystemFill
      count.layer.cornerRadius = 7
      count.clipsToBounds = true
      for view in [icon, name, directory, count] { addSubview(view) }
    }
    required init?(coder: NSCoder) { nil }

    func show(_ file: ContentSearchFile) {
      path = file.path
      name.text = WorkspacePaths.name(of: path)
      directory.text = WorkspacePaths.directory(of: path)
      icon.image = UIImage(systemName: FileIcons.symbol(forName: name.text ?? ""))
      count.text = String(file.matches.count)
      accessibilityLabel = path
      accessibilityValue = String(localized: "\(file.matches.count) results")
      setNeedsLayout()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      func place(_ view: UIView, _ leading: CGFloat, _ width: CGFloat, height: CGFloat) {
        view.frame = CGRect(
          x: rtl ? bounds.width - leading - width : leading, y: floor((bounds.height - height) / 2),
          width: max(0, width), height: height)
      }
      let badge = count.intrinsicContentSize.width.rounded(.up) + 12
      let trailing = max(0, bounds.width - 10 - badge)
      let title = min(name.intrinsicContentSize.width.rounded(.up), max(0, trailing - 34))
      place(icon, 10, 13, height: 14)
      place(name, 29, title, height: 18)
      place(directory, 35 + title, trailing - title - 39, height: 16)
      place(count, trailing, badge, height: 15)
    }
  }
#endif
