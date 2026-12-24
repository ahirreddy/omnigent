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

struct SearchResultFonts: Equatable {
  let body = CodeTypography.shared.nativeFont(size: 12)
  let gutter = CodeTypography.shared.nativeFont(size: 11)
  let bold: NativeFont

  init() { bold = body.boldVariant() }

  var rowHeight: CGFloat { ceil(max(body.lineHeight, gutter.lineHeight)) + 6 }
}

/// Cross-platform grouped content-search results backed by ``NativeListView``.
final class SearchResultsTable: NativeLayoutView {
  private static let headerHeight: CGFloat = 24

  let list = NativeListView<Int, SearchResultRowID>(style: .plain, scrolls: true)
  private var files: [ContentSearchFile] = []
  private var locations: [String: SearchResultRowID] = [:]
  private var content: SearchResultsContent?
  private var currentSelection: String?
  private var hasUpdated = false
  private var updating = false
  private var scheme: InterfaceScheme = .light
  private var fonts = SearchResultFonts()

  override init(frame: CGRect) {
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
    list.preserveScrollAnchor = true
    list.reuseID = { _ in "search-line" }
    list.rowHeight = .fixed(fonts.rowHeight)
    list.tableView.configureAccessibility(id: "workspace.search.results", label: "Search results")
    #if os(iOS)
      list.tableView.sectionHeaderHeight = Self.headerHeight
      list.tableView.estimatedSectionHeaderHeight = 0
      list.tableView.sectionFooterHeight = 0
      list.tableView.estimatedSectionFooterHeight = 0
      list.tableView.estimatedRowHeight = 0
    #endif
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
    list.makeHeader = { _ in SearchFileHeaderView(frame: .zero) }
    list.configureHeader = { [weak self] view, section in
      guard let self, let header = view as? SearchFileHeaderView, files.indices.contains(section)
      else { return }
      header.show(files[section])
      #if os(iOS)
        header.pathMenu = { [weak self] path in self?.pathMenu(for: path) }
      #endif
    }
    list.makeRow = { _ in SearchMatchRowView(frame: .zero) }
    list.configureRow = { [weak self] view, id, _ in
      guard let self, let cell = view as? SearchMatchRowView, let match = match(for: id) else {
        return
      }
      cell.open = { [weak self] in self?.open($0) }
      #if os(iOS)
        cell.pathMenu = { [weak self] path in self?.pathMenu(for: path) }
      #endif
      cell.show(match, fonts: fonts, scheme: scheme)
    }
    list.onSelectionChanged = { [weak self] selected in
      guard let self, !updating else { return }
      content?.model.selection = selected.first.flatMap { match(for: $0)?.id }
    }
    list.onActivate = { [weak self] id, activation in
      guard let self, !updating else { return }
      if activation.trigger == .keyboard && activation.commandModifier { return }
      if let match = match(for: id) {
        list.requestFocus()
        open(match)
      }
    }
    list.onKeyDown = { [weak self] key in
      guard let self else { return false }
      switch key {
      case .up:
        content?.model.moveSelection(by: -1)
        return true
      case .down:
        content?.model.moveSelection(by: 1)
        return true
      case .activate:
        guard let id = content?.model.selection, let row = locations[id], let match = match(for: row)
        else { return false }
        open(match)
        return true
      default: return false
      }
    }
  }

  func update(_ next: SearchResultsContent, environment: NativeViewContext) {
    updating = true
    defer { updating = false }

    let selectionChanged = !hasUpdated || currentSelection != next.model.selection
    hasUpdated = true
    currentSelection = next.model.selection
    content = next

    let filesChanged = files != next.result.files
    let reshaped =
      filesChanged
      && (files.count != next.result.files.count
        || zip(files, next.result.files).contains { $0.matches.count != $1.matches.count })

    let nextFonts = SearchResultFonts()
    let resized = fonts != nextFonts
    let styleChanged = resized || scheme != environment.colorScheme
    fonts = nextFonts
    scheme = environment.colorScheme

    if filesChanged {
      files = next.result.files
      locations.removeAll(keepingCapacity: true)
      for (section, file) in files.enumerated() {
        for (row, match) in file.matches.enumerated() where locations[match.id] == nil {
          locations[match.id] = SearchResultRowID(section: section, match: row)
        }
      }
    }

    if resized { list.rowHeight = .fixed(fonts.rowHeight) }

    let sections = files.enumerated().map { section, file in
      NativeListSection(
        id: section,
        header: .custom(reuseID: "search-file", height: Self.headerHeight),
        rows: file.matches.indices.map { SearchResultRowID(section: section, match: $0) })
    }
    list.apply(sections: sections)
    if resized { list.invalidateRowHeights() }
    if styleChanged && !reshaped { list.reconfigureVisible() }

    #if os(iOS)
      if filesChanged || styleChanged { refreshVisibleTouchHeaders() }
    #endif

    let target = next.model.selection.flatMap { locations[$0] }
    list.setSelection(target.map { [$0] } ?? [])
    if selectionChanged, let target { list.reveal(target, position: .nearest) }
  }

  override func arrange(in rect: CGRect) { list.place(in: rect) }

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
    private func pathMenu(for path: String) -> PathMenu? {
      guard let content else { return nil }
      return PathMenu(path: path, source: content.source, actions: content.actions)
    }

    private func refreshVisibleTouchHeaders() {
      let tableView = list.tableView
      for section in Set((tableView.indexPathsForVisibleRows ?? []).map(\.section)) {
        guard files.indices.contains(section),
          let host = tableView.headerView(forSection: section),
          let header = host.contentView.subviews.first(where: { $0 is SearchFileHeaderView })
            as? SearchFileHeaderView
        else { continue }
        header.show(files[section])
      }
    }
  #endif
}

// MARK: - Cells

final class SearchMatchRowView: NativeLayoutView {
  private let number = WorkspaceLabel(lines: 1)
  private let previewLabel = WorkspaceLabel(lines: 1)
  private(set) var match: ContentMatch?
  private var fonts: SearchResultFonts?
  private var scheme: InterfaceScheme?
  var open: ((ContentMatch) -> Void)?
  #if os(iOS)
    var pathMenu: ((String) -> PathMenu?)?
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    number.textColor = .tertiaryLabel
    previewLabel.lineBreakMode = .byTruncatingTail
    for child in [number, previewLabel] {
      child.configureAccessibility(isElement: false)
      addSubview(child)
    }
    configureAccessibility(role: .button, isElement: true)
    #if os(iOS)
      accessibilityCustomActionsBlock = { [weak self] in
        guard let self, let path = match?.path else { return [] }
        return pathMenu?(path)?.mobileAccessibilityActions ?? []
      }
    #endif
  }

  func show(_ match: ContentMatch, fonts: SearchResultFonts, scheme: InterfaceScheme) {
    guard self.match != match || self.fonts != fonts || self.scheme != scheme else { return }
    self.match = match
    self.fonts = fonts
    self.scheme = scheme
    number.font = fonts.gutter
    number.value = String(match.line)
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    let text = NSMutableAttributedString(
      string: match.text,
      attributes: [
        .font: fonts.body, .foregroundColor: NativeColor.primaryLabel, .paragraphStyle: paragraph,
      ])
    if let range = match.match.utf16Range(in: match.text) {
      text.addAttributes(
        [.backgroundColor: WorkspaceTheme.matchBackground(scheme), .font: fonts.bold],
        range: NSRange(range, in: match.text))
    }
    previewLabel.attributedText = text
    configureAccessibility(label: "Line \(match.line): \(match.text)")
    requestLayout()
  }

  #if os(macOS)
    override func accessibilityPerformPress() -> Bool {
      guard let match, let open else { return false }
      open(match)
      return true
    }
  #else
    override func accessibilityActivate() -> Bool {
      guard let match, let open else { return false }
      open(match)
      return true
    }
  #endif

  override func arrange(in rect: CGRect) {
    let rtl = isLayoutRightToLeft
    let gutter = max(28, number.lineWidth)
    let numberHeight = ceil(fonts?.gutter.lineHeight ?? 14)
    let bodyHeight = ceil(fonts?.body.lineHeight ?? 16)
    number.align(rtl ? .left : .right)
    number.place(
      x: rtl ? rect.width - 10 - gutter : 10, y: floor((rect.height - numberHeight) / 2),
      width: gutter, height: numberHeight)
    let leading = 10 + gutter + 8
    previewLabel.place(
      x: rtl ? 10 : leading, y: floor((rect.height - bodyHeight) / 2),
      width: max(0, rect.width - leading - 10), height: bodyHeight)
  }
}

final class SearchFileHeaderView: NativeLayoutView {
  private let icon = NativeIcon()
  private let name = WorkspaceLabel(lines: 1)
  private let folder = WorkspaceLabel(secondary: true, lines: 1)
  private let count = WorkspaceLabel(lines: 1)
  private(set) var path: String?
  private var matchCount = 0
  private var symbol: String?
  #if os(iOS)
    var pathMenu: ((String) -> PathMenu?)?
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(iOS)
      setSurface(background: .surfaceFill)
      accessibilityCustomActionsBlock = { [weak self] in
        guard let self, let path else { return [] }
        return pathMenu?(path)?.mobileAccessibilityActions ?? []
      }
    #endif
    name.font = .systemFont(ofSize: 12, weight: .semibold)
    folder.font = .systemFont(ofSize: 11)
    folder.lineBreakMode = .byTruncatingHead
    count.font = .systemFont(ofSize: 10, weight: .semibold)
    count.align(.center)
    count.setSurface(background: .quaternaryFill, cornerRadius: 7)
    #if os(iOS)
      count.clipsToBounds = true
    #endif
    for child in [icon, name, folder, count] as [NativeView] {
      child.configureAccessibility(isElement: false)
      addSubview(child)
    }
    configureAccessibility(role: .header, isElement: true)
  }

  func show(_ file: ContentSearchFile) {
    guard path != file.path || matchCount != file.matches.count else { return }
    path = file.path
    matchCount = file.matches.count
    name.value = WorkspacePaths.name(of: file.path)
    folder.value = WorkspacePaths.directory(of: file.path)
    count.value = String(matchCount)
    let nextSymbol = FileIcons.symbol(forName: name.value)
    if nextSymbol != symbol {
      symbol = nextSymbol
      icon.show(symbol: nextSymbol, tintColor: .secondaryLabel)
    }
    configureAccessibility(label: file.path, value: count.value)
    requestLayout()
  }

  #if os(macOS)
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      count.setSurface(background: .quaternaryFill, cornerRadius: 7)
    }
  #endif

  override func arrange(in rect: CGRect) {
    let rtl = isLayoutRightToLeft
    func place(_ view: NativeView, leading: CGFloat, width: CGFloat, height: CGFloat) {
      view.place(
        x: rtl ? rect.width - leading - width : leading, y: floor((rect.height - height) / 2),
        width: max(0, width), height: height)
    }
    let badgeWidth = count.lineWidth + 10
    let trailing = max(0, rect.width - 10 - badgeWidth)
    let nameWidth = min(name.lineWidth, max(0, trailing - 34))
    place(icon, leading: 10, width: 13, height: 14)
    place(name, leading: 29, width: nameWidth, height: 17)
    place(folder, leading: 35 + nameWidth, width: trailing - nameWidth - 39, height: 16)
    place(count, leading: trailing, width: badgeWidth, height: 15)
  }
}
