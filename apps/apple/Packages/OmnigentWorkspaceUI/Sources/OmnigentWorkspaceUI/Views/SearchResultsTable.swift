import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
nonisolated struct SearchResultRowID: Hashable, Sendable { let section, match: Int }
private struct SearchResultFonts: Equatable {
  let body = WorkspaceTheme.code, gutter = WorkspaceTheme.gutter, bold = WorkspaceTheme.code.boldVariant()
  var rowHeight: CGFloat { ceil(max(body.lineHeight, gutter.lineHeight)) + 6 }
}
final class SearchResultsTable: NativeLayoutView {
  private static let headerHeight: CGFloat = 24
  let list = NativeListView<Int, SearchResultRowID>(style: .plain, scrolls: true)
  private var files: [ContentSearchFile] = [], locations: [String: SearchResultRowID] = [:]
  private var model: ContentSearchModel?, source: (any WorkspaceDataSource)?, actions = WorkspaceActions.none
  private var onOpen: ((ContentMatch) -> Void)?, currentSelection: String?, hasUpdated = false, updating = false
  private var scheme: InterfaceScheme = .light, fonts = SearchResultFonts()
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(list)
    list.configureSingleSelection(id: "workspace.search.results", label: "Search results")
    (list.floatsGroupRows, list.headerHeight, list.activatesOnReturn, list.rowHeight) = (true, Self.headerHeight, true, .fixed(fonts.rowHeight))
    list.reuseID = { _ in "search-line" }
    list.disableTouchEstimates(sectionHeaderHeight: Self.headerHeight)
    list.sectionContextMenu = { [weak self] section in
      guard let self, files.indices.contains(section) else { return [] }
      return pathMenu(for: files[section].path)?.listActions ?? []
    }
    list.contextMenu = { [weak self] id in self?.match(for: id).flatMap { self?.pathMenu(for: $0.path)?.listActions } ?? [] }
    list.makeHeader = { _ in SearchFileHeaderView(frame: .zero) }
    list.configureHeader = { [weak self] view, section in
      guard let self, let header = view as? SearchFileHeaderView, files.indices.contains(section) else { return }
      header.show(files[section])
      header.pathMenu = { [weak self] in self?.pathMenu(for: $0) }
    }
    list.makeRow = { _ in SearchMatchRowView(frame: .zero) }
    list.configureRow = { [weak self] view, id, _ in
      guard let self, let cell = view as? SearchMatchRowView, let match = match(for: id) else { return }
      (cell.open, cell.pathMenu) = ({ [weak self] in self?.open($0) }, { [weak self] in self?.pathMenu(for: $0) })
      cell.show(match, fonts: fonts, scheme: scheme)
    }
    list.onSelectionChanged = { [weak self] selected in
      guard let self, !updating else { return }
      model?.selection = selected.first.flatMap { match(for: $0)?.id }
    }
    list.onActivate = { [weak self] id, activation in
      guard let self, !updating, !(activation.trigger == .keyboard && activation.commandModifier), let match = match(for: id) else { return }
      list.requestFocus()
      open(match)
    }
    list.onKeyDown = { [weak self] key in
      guard let self else { return false }
      switch key {
      case .up: model?.moveSelection(by: -1)
      case .down: model?.moveSelection(by: 1)
      case .activate:
        guard let id = model?.selection, let row = locations[id], let match = match(for: row) else { return false }
        open(match)
      default: return false
      }
      return true
    }
  }
  func update(result: ContentSearchResult, model: ContentSearchModel, source: any WorkspaceDataSource, actions: WorkspaceActions, onOpen: @escaping (ContentMatch) -> Void, environment: NativeViewContext) {
    updating = true
    defer { updating = false }
    let selectionChanged = !hasUpdated || currentSelection != model.selection
    (hasUpdated, currentSelection, self.model, self.source, self.actions, self.onOpen) = (true, model.selection, model, source, actions, onOpen)
    let filesChanged = files != result.files
    let reshaped = filesChanged && (files.count != result.files.count || zip(files, result.files).contains { $0.matches.count != $1.matches.count })
    let nextFonts = SearchResultFonts(), resized = fonts != nextFonts, styleChanged = resized || scheme != environment.colorScheme
    (fonts, scheme) = (nextFonts, environment.colorScheme)
    if filesChanged {
      files = result.files
      locations.removeAll(keepingCapacity: true)
      for (section, file) in files.enumerated() {
        for (row, match) in file.matches.enumerated() where locations[match.id] == nil { locations[match.id] = SearchResultRowID(section: section, match: row) }
      }
    }
    if resized { list.rowHeight = .fixed(fonts.rowHeight) }
    list.apply(sections: files.enumerated().map { section, file in
      NativeListSection(id: section, header: .custom(reuseID: "search-file", height: Self.headerHeight), rows: file.matches.indices.map { SearchResultRowID(section: section, match: $0) })
    })
    if resized { list.invalidateRowHeights() }
    if styleChanged && !reshaped { list.reconfigureVisible() }
    if filesChanged || styleChanged {
      list.refreshVisibleTouchHeaders(as: SearchFileHeaderView.self) { [weak self] header, section in if let self, files.indices.contains(section) { header.show(files[section]) } }
    }
    list.syncSelection(model.selection.flatMap { locations[$0] }, moved: selectionChanged)
  }
  private func match(for id: SearchResultRowID) -> ContentMatch? {
    files.indices.contains(id.section) && files[id.section].matches.indices.contains(id.match) ? files[id.section].matches[id.match] : nil
  }
  private func open(_ match: ContentMatch) {
    model?.selection = match.id
    onOpen?(match)
  }
  private func pathMenu(for path: String) -> PathMenu? { source.map { PathMenu(path: path, source: $0, actions: actions) } }
}
private final class SearchMatchRowView: WorkspaceInteractiveRow {
  private let number = WorkspaceLabel(lines: 1), previewLabel = WorkspaceLabel(lines: 1)
  private(set) var match: ContentMatch?
  private var fonts: SearchResultFonts?, scheme: InterfaceScheme?
  var open: ((ContentMatch) -> Void)?, pathMenu: ((String) -> PathMenu?)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    (number.textColor, previewLabel.lineBreakMode) = (.tertiaryLabel, .byTruncatingTail)
    addHiddenChildren([number, previewLabel])
    configureAccessibility(role: .button, isElement: true)
    setMobileAccessibilityActions { [weak self] in self?.match.flatMap { self?.pathMenu?($0.path)?.menuItems } ?? [] }
  }
  func show(_ match: ContentMatch, fonts: SearchResultFonts, scheme: InterfaceScheme) {
    guard self.match != match || self.fonts != fonts || self.scheme != scheme else { return }
    (self.match, self.fonts, self.scheme, number.font, number.value) = (match, fonts, scheme, fonts.gutter, String(match.line))
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    let text = NSMutableAttributedString(string: match.text, attributes: [.font: fonts.body, .foregroundColor: NativeColor.primaryLabel, .paragraphStyle: paragraph])
    if let range = match.match.utf16Range(in: match.text) {
      text.addAttributes([.backgroundColor: WorkspaceTheme.matchBackground(scheme), .font: fonts.bold], range: NSRange(range, in: match.text))
    }
    previewLabel.attributedText = text
    configureAccessibility(label: "Line \(match.line): \(match.text)")
    requestLayout()
  }
  override func performAccessibilityActivate() -> Bool {
    guard let match, let open else { return false }
    open(match)
    return true
  }
  override func arrange(in rect: CGRect) {
    let gutter = max(28, number.lineWidth)
    number.align(isLayoutRightToLeft ? .left : .right)
    placeCentered(number, leading: 10, width: gutter, height: ceil(fonts?.gutter.lineHeight ?? 14), in: rect)
    placeCentered(previewLabel, leading: 18 + gutter, width: rect.width - gutter - 28, height: ceil(fonts?.body.lineHeight ?? 16), in: rect)
  }
}
private final class SearchFileHeaderView: NativeLayoutView {
  private let icon = NativeIcon(), name = WorkspaceLabel(lines: 1), folder = WorkspaceLabel(secondary: true, lines: 1), count = WorkspaceLabel(lines: 1)
  private(set) var path: String?
  private var matchCount = 0, symbol: String?
  var pathMenu: ((String) -> PathMenu?)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    applyTouchSurfaceFill()
    setMobileAccessibilityActions { [weak self] in self?.path.flatMap { self?.pathMenu?($0)?.menuItems } ?? [] }
    (name.font, folder.font, folder.lineBreakMode, count.font) = (
      .systemFont(ofSize: 12, weight: .semibold), .systemFont(ofSize: 11), .byTruncatingHead, .systemFont(ofSize: 10, weight: .semibold))
    count.align(.center)
    count.setSurface(background: .quaternaryFill, cornerRadius: 7)
    count.enableClipping()
    onAppearanceChange { [weak self] in self?.count.setSurface(background: .quaternaryFill, cornerRadius: 7) }
    addHiddenChildren([icon, name, folder, count])
    configureAccessibility(role: .header, isElement: true)
  }
  func show(_ file: ContentSearchFile) {
    guard path != file.path || matchCount != file.matches.count else { return }
    (path, matchCount, name.value, folder.value, count.value) = (
      file.path, file.matches.count, WorkspacePaths.name(of: file.path), WorkspacePaths.directory(of: file.path), String(file.matches.count))
    let nextSymbol = FileIcons.symbol(forName: name.value)
    if nextSymbol != symbol {
      symbol = nextSymbol
      icon.show(symbol: nextSymbol, tintColor: .secondaryLabel)
    }
    configureAccessibility(label: file.path, value: count.value)
    requestLayout()
  }
  override func arrange(in rect: CGRect) {
    let badgeWidth = count.lineWidth + 10, trailing = max(0, rect.width - 10 - badgeWidth), nameWidth = min(name.lineWidth, max(0, trailing - 34))
    placeCentered(icon, leading: 10, width: 13, height: 14, in: rect)
    placeCentered(name, leading: 29, width: nameWidth, height: 17, in: rect)
    placeCentered(folder, leading: 35 + nameWidth, width: trailing - nameWidth - 39, height: 16, in: rect)
    placeCentered(count, leading: trailing, width: badgeWidth, height: 15, in: rect)
  }
}
