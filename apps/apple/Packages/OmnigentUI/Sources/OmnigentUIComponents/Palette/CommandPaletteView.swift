import Foundation
public import OmnigentPlatform
import QuartzCore

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

private enum PaletteListSectionID: Hashable {
  case group(Int, String)
  case status
}
private enum PaletteListRowID: Hashable {
  case entry(String)
  case status
}
@MainActor
private final class PaletteResultsList {
  private let list: NativeListView<PaletteListSectionID, PaletteListRowID>
  private let measureResult = PaletteResultRowView(frame: .zero)
  private let measureStatus = PaletteStatusRowView(frame: .zero)
  private var results: PaletteResultList?
  private var entriesByID: [String: PaletteEntry] = [:]
  private var selectionColor: NativeColor = .clear
  var view: NativeView { list }
  init() {
    list = NativeListView(style: .plain, scrolls: true, rowHeight: .fixed(44))
    (list.acceptsFirstResponder, list.floatsGroupRows, list.selectionMode, list.highlightStyle) = (
      false, true, .none, .none
    )
    list.activationPolicy = .singleClick
    list.tableView.identify("palette-results")
    #if os(iOS)
      list.tableView.selectionFollowsFocus = false
    #endif
    list.canSelect = { [weak self] row in
      guard case .entry(let id) = row else { return false }
      return self?.entriesByID[id]?.isEnabled == true
    }
    list.onActivate = { [weak self] row, _ in
      if case .entry(let id) = row { _ = self?.activateEntry(id) }
    }
    list.reuseID = { if case .status = $0 { "palette-status" } else { "palette-result" } }
    list.rowHeight = .measured(estimated: 48) { [weak self] in
      self?.measureHeight(for: $0, width: $1) ?? 48
    }
    list.makeRow = {
      $0 == "palette-status"
        ? PaletteStatusRowView(frame: .zero) : PaletteResultRowView(frame: .zero)
    }
    list.configureRow = { [weak self] view, row, _ in self?.configure(view, for: row) }
  }
  func update(_ next: PaletteResultList, color: NativeColor) {
    let (previous, colorChanged) = (results, selectionColor != color)
    (selectionColor, results) = (color, next)
    entriesByID = Dictionary(
      next.sections.flatMap(\.entries).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let sectionsChanged = previous?.sections != next.sections
    let statusPresenceChanged = (previous?.status == nil) != (next.status == nil)
    if previous == nil || sectionsChanged || statusPresenceChanged {
      var sections = next.sections.enumerated().map { index, section in
        NativeListSection<PaletteListSectionID, PaletteListRowID>(
          id: .group(index, section.title), header: .title(section.title),
          rows: section.entries.map { .entry($0.id) })
      }
      if next.status != nil { sections.append(NativeListSection(id: .status, rows: [.status])) }
      list.apply(sections: sections, forceReload: previous == nil || sectionsChanged)
    } else {
      let highlightChanged = previous?.query != next.query || previous?.quickPick != next.quickPick
      let statusContentChanged = previous?.status?.content != next.status?.content
      if highlightChanged || colorChanged || statusContentChanged {
        list.reconfigureVisible()
        if statusContentChanged { list.invalidateRowHeights([.status]) }
      } else if previous?.selection != next.selection {
        markSelection(previous?.selection, selected: false)
        markSelection(next.selection, selected: true)
      }
    }
    if previous?.selection != next.selection, let id = next.selection {
      list.reveal(.entry(id), position: .nearest)
    }
  }
  private func configure(_ view: NativeView, for row: PaletteListRowID) {
    switch row {
    case .entry(let id):
      guard let cell = view as? PaletteResultRowView, let entry = entriesByID[id], let results
      else { return }
      cell.show(
        entry, highlighted: results.highlighted(entry), selected: entry.id == results.selection,
        selectionColor: selectionColor
      ) { [weak self] in self?.activateEntry(id) ?? false }
    case .status:
      guard let cell = view as? PaletteStatusRowView, let status = results?.status else { return }
      cell.show(status)
    }
  }
  private func measureHeight(for row: PaletteListRowID, width: CGFloat) -> CGFloat {
    switch row {
    case .entry(let id):
      guard let entry = entriesByID[id], let results else { return 48 }
      measureResult.show(
        entry, highlighted: results.highlighted(entry), selected: false, selectionColor: .clear)
      return ceil(measureResult.preferredSize(in: .init(width: width)).height)
    case .status:
      guard let status = results?.status else { return 36 }
      measureStatus.show(status)
      return ceil(measureStatus.preferredSize(in: .init(width: width)).height)
    }
  }
  @discardableResult
  private func activateEntry(_ id: String) -> Bool {
    guard let entry = entriesByID[id], entry.isEnabled, let results else { return false }
    results.activate(entry)
    return true
  }
  private func markSelection(_ id: String?, selected: Bool) {
    if let id, let view = list.visibleRowView(for: .entry(id)) as? PaletteResultRowView {
      view.mark(selected, color: selectionColor)
    }
  }
}
final class CommandPaletteView: NativeSlot {
  private var surface: PaletteSurface?
  private let searchField = NativeSearchField("", id: "palette-search")
  private let results = PaletteResultsList()
  private let back = NativeButton(
    "Back", symbol: "chevron.backward", id: "palette-back", iconOnly: true)
  private let close = NativeButton("Close", symbol: "xmark", id: "palette-close", iconOnly: true)
  private let scope = NativeSegments(label: "Search scope", id: "palette-scope")
  private let location = NativeLabel(
    font: .preferredFont(forTextStyle: .caption1), secondary: true, lines: 1)
  private let unavailable = NativeLabel(font: .preferredFont(forTextStyle: .caption1))
  private let help = NativeLabel(font: .preferredFont(forTextStyle: .caption1), secondary: true)
  private let shortcut = NativeLabel(
    font: .preferredFont(forTextStyle: .caption1), secondary: true, lines: 1)
  private let actions = NativeButton("", role: .link, id: "palette-show-actions")
  private let emptyIcon = NativeIcon(pointSize: 32, tintColor: .secondaryLabel)
  private let emptyTitle = NativeLabel(font: .preferredFont(forTextStyle: .title2))
  private let emptyDetail = NativeLabel(secondary: true)
  private let emptyStack: NativeStack
  private let resultArea: PaletteResultArea
  private let rootStack = NativeStack(.vertical)
  private var (emptyState, lastLocale): (PaletteEmptyState?, Locale?) = (nil, nil)
  private var needsSearchFocus = true
  override init(frame: CGRect) {
    emptyTitle.align(.center)
    emptyDetail.align(.center)
    emptyStack = NativeStack(
      .vertical, spacing: Theme.Spacing.small, alignment: .center,
      views: [emptyIcon, emptyTitle, emptyDetail])
    emptyStack.isHidden = true
    resultArea = PaletteResultArea(resultsView: results.view, emptyView: emptyStack)
    super.init(frame: frame)
    configureAccessibility(id: "command-palette", role: .group, isElement: true)
    configurePlatformControls()
    searchField.onChange = { [weak self] in self?.surface?.onQueryChange($0) }
    searchField.onSubmit = { [weak self] in self?.surface?.onSubmit() }
    searchField.onEscape = { [weak self] in _ = self?.surface?.onEscape() }
    searchField.onMoveSelection = { [weak self] in self?.surface?.onMoveSelection($0) }
    back.onPress = { [weak self] in self?.surface?.back?() }
    close.onPress = { [weak self] in self?.surface?.dismiss() }
    actions.onPress = { [weak self] in self?.surface?.showActions?() }
    scope.onSelect = { [weak self] index in
      if PaletteScope.allCases.indices.contains(index) {
        self?.surface?.changeScope(PaletteScope.allCases[index])
      }
    }
    let inset = Theme.Spacing.large
    let header = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(top: inset, leading: inset, bottom: Theme.Spacing.small, trailing: inset),
      alignment: .center)
    header.append(back)
    header.append(searchField, share: 1)
    header.append(close)
    let contextBar = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(
        top: Theme.Spacing.extraSmall, leading: inset, bottom: Theme.Spacing.small, trailing: inset),
      alignment: .center, views: [scope, unavailable])
    contextBar.appendSpace()
    contextBar.append(location)
    let footer = NativeStack(
      .horizontal, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium),
      alignment: .center, views: [help])
    footer.appendSpace()
    footer.append(actions)
    footer.append(shortcut)
    rootStack.setViews([header, contextBar, NativeRule(.horizontal)])
    rootStack.append(resultArea, share: 1)
    rootStack.append(NativeRule(.horizontal))
    rootStack.append(footer)
    content = rootStack
    attachmentDidChange = { [weak self] attached in if attached { self?.focusSearchIfNeeded() } }
  }
  func update(_ next: PaletteSurface, environment: NativeViewContext) {
    let (previous, enabled) = (surface, environment.isEnabled)
    surface = next
    if searchField.placeholder != next.placeholder { searchField.placeholder = next.placeholder }
    if searchField.value != next.query { searchField.value = next.query }
    if searchField.isEnabled != enabled { searchField.isEnabled = enabled }
    if next.searchFocused {
      needsSearchFocus = true
      focusSearchIfNeeded()
    }
    if lastLocale != next.locale {
      lastLocale = next.locale
      back.setTitle(String(localized: "Back", locale: next.locale))
      close.setTitle(String(localized: "Close", locale: next.locale))
      scope.configureAccessibility(label: String(localized: "Search scope", locale: next.locale))
      actions.setTitle(next.actionsTitle)
      shortcut.value = next.shortcut
    }
    if previous == nil || (previous?.back == nil) != (next.back == nil)
      || previous?.locale != next.locale
    {
      (back.isHidden, help.value) = (next.back == nil, next.keyHelp)
    }
    if previous == nil || previous?.scope != next.scope {
      scope.isHidden = next.scope == nil
      scope.show(
        PaletteScope.allCases.map(\.rawValue),
        selected: next.scope.flatMap { PaletteScope.allCases.firstIndex(of: $0) } ?? -1)
    }
    if previous == nil || previous?.unavailableAction != next.unavailableAction {
      unavailable.isHidden = next.unavailableAction == nil
      unavailable.value = next.unavailableAction ?? ""
    }
    if previous?.contextTitle != next.contextTitle { location.value = next.contextTitle }
    if previous == nil || (previous?.showActions == nil) != (next.showActions == nil) {
      (actions.isHidden, shortcut.isHidden) = (next.showActions == nil, next.showActions != nil)
    }
    for button in [back, close, actions] where button.isEnabled != enabled {
      button.isEnabled = enabled
    }
    if scope.isEnabled != enabled { scope.isEnabled = enabled }
    results.update(next.list, color: ThemeColor.selection.resolve(in: environment))
    if emptyState != next.empty {
      (emptyState, emptyStack.isHidden) = (next.empty, next.empty == nil)
      if let state = next.empty {
        (emptyTitle.value, emptyDetail.value, emptyDetail.isHidden) = (
          state.title, state.detail ?? "", state.detail == nil
        )
        emptyIcon.show(symbol: state.symbol, pointSize: 32, tintColor: .secondaryLabel)
      }
      resultArea.requestLayout()
    }
    rootStack.invalidateMeasurement()
  }
  private func focusSearchIfNeeded() {
    guard needsSearchFocus, isAttachedToWindow else { return }
    guard !isSearchFocused else {
      needsSearchFocus = false
      return
    }
    RunLoop.main.perform { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.needsSearchFocus, self.isAttachedToWindow else { return }
        self.needsSearchFocus = false
        self.searchField.focus()
      }
    }
  }
  #if os(macOS)
    private var isSearchFocused: Bool { searchField.searchField.currentEditor() != nil }
    private func configurePlatformControls() {
      (searchField.searchField.controlSize, actions.font) = (.large, help.font)
      (actions.keyEquivalent, actions.keyEquivalentModifierMask) = ("\r", .command)
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      if let editor = unsafe window?.firstResponder as? NSTextView, editor.hasMarkedText() {
        return super.performKeyEquivalent(with: event)
      }
      if let input = event.charactersIgnoringModifiers, let surface,
        surface.handle(
          input, modifiers: event.modifierFlags.intersection([.command, .control, .option, .shift]))
      {
        return true
      }
      return super.performKeyEquivalent(with: event)
    }
  #else
    private var isSearchFocused: Bool { searchField.searchField.isFirstResponder }
    private func configurePlatformControls() { actions.titleLabel?.font = help.font }
    override var keyCommands: [UIKeyCommand]? {
      guard let surface else { return nil }
      var shortcuts: [AppShortcut] = [
        .init(.upArrow, modifiers: []), .init(.downArrow, modifiers: []),
        .init(.escape, modifiers: []),
      ]
      if surface.showActions != nil {
        shortcuts += [.init(.return), .init(.return, modifiers: .control)]
      }
      if surface.switchRecent != nil {
        shortcuts += [.init("[", modifiers: .control), .init("]", modifiers: .control)]
      }
      return shortcuts.map { shortcut in
        let command = UIKeyCommand(
          input: shortcut.key.input, modifierFlags: shortcut.modifiers,
          action: #selector(handleKeyCommand(_:)))
        command.wantsPriorityOverSystemBehavior = true
        return command
      }
    }
    @objc private func handleKeyCommand(_ key: UIKeyCommand) {
      if let input = key.input { _ = surface?.handle(input, modifiers: key.modifierFlags) }
    }
  #endif
}
private final class PaletteResultArea: NativeLayoutView {
  private let resultsView: NativeView
  private let emptyView: NativeView
  init(resultsView: NativeView, emptyView: NativeView) {
    (self.resultsView, self.emptyView) = (resultsView, emptyView)
    super.init(frame: .zero)
    addSubviews([resultsView, emptyView])
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  override func arrange(in rect: CGRect) {
    resultsView.place(in: rect)
    guard !emptyView.isHidden else { return }
    let size = emptyView.contentSizeThatFits(width: max(0, rect.width - 2 * Theme.Spacing.large))
    emptyView.place(
      x: floor(rect.midX - size.width / 2), y: floor(rect.midY - size.height / 2),
      width: size.width, height: size.height)
  }
}
private final class PaletteResultRowView: NativeLayoutView {
  private let icon = NativeIcon(pointSize: 16, tintColor: .primaryLabel)
  private let name = NativeLabel(lines: 0)
  private let breadcrumb = NativeLabel(secondary: true, lines: 1)
  private let detail = NativeLabel(secondary: true, lines: 2)
  private let shortcut = NativeLabel(secondary: true, lines: 1)
  private let line: NativeStack
  private var entry: PaletteEntry?
  var activate: (() -> Bool)?
  override init(frame: CGRect) {
    let labels = NativeStack(
      .vertical, spacing: Theme.Spacing.tiny, views: [name, breadcrumb, detail])
    line = NativeStack(
      .horizontal, spacing: Theme.Spacing.medium,
      insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small),
      alignment: .center)
    line.append(icon, fixed: 24)
    line.append(labels, share: 1)
    line.append(shortcut)
    super.init(frame: frame)
    for child: NativeView in [line, labels, icon, name, breadcrumb, detail, shortcut] {
      child.configureAccessibility(isElement: false)
    }
    addSubview(line)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let measured = line.preferredSize(in: limit)
    return CGSize(width: measured.width, height: max(32, Theme.Control.target, measured.height))
  }
  func show(
    _ next: PaletteEntry, highlighted: (title: AttributedString, detail: AttributedString),
    selected: Bool, selectionColor: NativeColor, activate: (() -> Bool)? = nil
  ) {
    self.activate = activate
    let labelFont = NativeFont.preferredFont(forTextStyle: .callout)
    let captionFont = NativeFont.preferredFont(forTextStyle: .caption1)
    if entry?.symbol != next.symbol {
      icon.show(symbol: next.symbol, pointSize: labelFont.pointSize, tintColor: .primaryLabel)
    }
    (name.attributedText, detail.attributedText, detail.isHidden) = (
      PaletteEntry.styled(highlighted.title, size: labelFont.pointSize, weight: .medium),
      PaletteEntry.styled(highlighted.detail, size: captionFont.pointSize, weight: .regular),
      next.detail.isEmpty
    )
    if let crumb = next.breadcrumb {
      breadcrumb.attributedText = crumb.attributedCaption(font: captionFont)
    }
    (breadcrumb.isHidden, shortcut.font, shortcut.value, shortcut.isHidden) = (
      next.breadcrumb == nil, .monospaced(size: captionFont.pointSize, weight: .regular),
      next.shortcut, next.shortcut.isEmpty
    )
    setOpacity(next.isEnabled ? 1 : 0.45)
    configureAccessibility(
      id: "palette-result-\(next.id)", label: next.accessibilityLabel, role: .button,
      isElement: true, selected: selected)
    updateEnabledAccessibility(next.isEnabled)
    mark(selected, color: selectionColor)
    entry = next
    invalidateMeasurement()
  }
  func mark(_ selected: Bool, color: NativeColor) {
    setSurface(background: selected ? color : nil)
    configureAccessibility(selected: selected)
  }
  #if os(macOS)
    private func updateEnabledAccessibility(_ enabled: Bool) {}
    override func accessibilityPerformPress() -> Bool { activate?() ?? false }
  #else
    private func updateEnabledAccessibility(_ enabled: Bool) {
      if enabled {
        accessibilityTraits.remove(.notEnabled)
      } else {
        accessibilityTraits.insert(.notEnabled)
      }
    }
    override func accessibilityActivate() -> Bool { activate?() ?? false }
  #endif
}
private final class PaletteStatusRowView: NativeLayoutView {
  private let spinner = NativeSpinner(size: .small, spinning: false)
  private let warning = NativeIcon(
    symbol: "exclamationmark.triangle", pointSize: 16, tintColor: .secondaryLabel)
  private let message = NativeLabel(font: .preferredFont(forTextStyle: .callout), secondary: true)
  private let detail = NativeLabel(
    font: .preferredFont(forTextStyle: .caption1), secondary: true, lines: 2)
  private let button = NativeButton("", role: .link)
  private let labels: NativeStack
  private let line = NativeStack(
    .horizontal, spacing: Theme.Spacing.small,
    insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small),
    alignment: .center)
  private var content: PaletteSearchStatus.Content?
  override init(frame: CGRect) {
    labels = NativeStack(.vertical, spacing: Theme.Spacing.tiny, views: [message, detail])
    super.init(frame: frame)
    spinner.configureAccessibility(isElement: false)
    warning.configureAccessibility(isElement: false)
    line.append(spinner)
    line.append(warning)
    line.append(labels, share: 1)
    line.append(button)
    addSubview(line)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let measured = line.preferredSize(in: limit)
    return CGSize(width: measured.width, height: max(36, measured.height))
  }
  func show(_ status: PaletteSearchStatus) {
    button.onPress = status.action
    let next = status.content
    guard content != next else { return }
    content = next
    (spinner.isHidden, spinner.isSpinning, message.value, labels.isHidden) = (
      next != .searching, next == .searching, next.message ?? "", next.message == nil
    )
    message.identify(next == .searching ? "palette-searching" : nil)
    (warning.isHidden, detail.isHidden, detail.value, button.isHidden, button.buttonRole) = (
      next.failure == nil, next.failure == nil, next.failure ?? "", next.button == nil,
      next.failure != nil ? .standard : .link
    )
    button.setTitle(next.button?.title ?? "")
    button.identify(next.button?.identifier)
    invalidateMeasurement()
  }
}
/// Session entry offered by the recent-sessions switcher.
nonisolated public struct RecentSessionRow: Hashable, Sendable, Identifiable {
  /// Session identifier.
  public var id: String
  /// Display title.
  public var title: String
  /// Agent label.
  public var agent: String
  /// Creates a recent-session row.
  public init(id: String, title: String, agent: String) {
    (self.id, self.title, self.agent) = (id, title, agent)
  }
}
/// Selection state for the Control-Tab recent-sessions switcher.
nonisolated public struct RecentSessionsSwitcherState: Hashable, Sendable {
  /// Recently active sessions, newest first.
  public var rows: [RecentSessionRow]
  /// Currently highlighted row index.
  public var selected: Int
  /// Default number of rows offered by the Control-Tab switcher.
  public static let limit = 5
  /// Maximum number of session visits persisted per account.
  public static let historyLimit = 50
  /// Initializes the switcher with selection stepped from `active` by `offset`, or `nil` if empty.
  public init?(rows: [RecentSessionRow], active: String?, offset: Int) {
    guard !rows.isEmpty else { return nil }
    self.rows = rows
    if let index = rows.firstIndex(where: { $0.id == active }) {
      selected = Self.wrapped(index + offset, count: rows.count)
    } else {
      selected = offset < 0 ? rows.count - 1 : 0
    }
  }
  /// Moves the selection by `offset`, wrapping at the ends.
  public mutating func step(by offset: Int) {
    guard !rows.isEmpty else { return }
    selected = Self.wrapped(selected + offset, count: rows.count)
  }
  /// Drops unavailable sessions while preserving order and advancing selection in `direction`.
  public mutating func keepAvailable(direction: Int, _ available: (String) -> Bool) {
    guard !rows.isEmpty else { return }
    var (index, next): (Int, String?) = (rows.indices.contains(selected) ? selected : 0, nil)
    for _ in rows.indices {
      if available(rows[index].id) {
        next = rows[index].id
        break
      }
      index = Self.wrapped(index + direction, count: rows.count)
    }
    rows.removeAll { !available($0.id) }
    selected = rows.firstIndex { $0.id == next } ?? 0
  }
  /// Identifier of the currently selected session.
  public var selectedID: String? { rows.indices.contains(selected) ? rows[selected].id : nil }
  private static func wrapped(_ index: Int, count: Int) -> Int { ((index % count) + count) % count }
}
/// Handler opening or stepping the window's recent-sessions switcher.
public struct RecentSessionsAction {
  /// Opens the switcher or moves selection (`1` down, `-1` up).
  public let step: @MainActor (Int) -> Void
  /// Whether QuickPick should offer opening the session picker.
  public var canChoose: @MainActor () -> Bool = { false }
  /// Opens the picker until confirmed or dismissed.
  public var choose: (@MainActor () -> Void)?
  /// Whether direct sidebar stepping is available.
  public var canStepSidebar: @MainActor () -> Bool = { false }
  /// Steps directly through displayed sidebar sessions.
  public var stepSidebar: (@MainActor (Int) -> Void)?
  /// Creates the recent-sessions action.
  public init(_ step: @escaping @MainActor (Int) -> Void) { self.step = step }
  func open(holdingDirection: Int?) {
    if let direction = holdingDirection { step(direction) } else { choose?() }
  }
}
extension NativeViewContext {
  /// Switches from the current window's palette to its recent sessions.
  public var paletteRecentSessions: RecentSessionsAction? {
    get { self[PaletteRecentSessionsOption.self] }
    set { self[PaletteRecentSessionsOption.self] = newValue }
  }
  private enum PaletteRecentSessionsOption: NativeContextKey {
    static let defaultValue: RecentSessionsAction? = nil
  }
  /// Key window's recent-sessions switcher action.
  public var recentSessions: RecentSessionsAction? {
    get { self[RecentSessionsOption.self] }
    set { self[RecentSessionsOption.self] = newValue }
  }
  private enum RecentSessionsOption: NativeContextKey {
    static let defaultValue: RecentSessionsAction? = nil
  }
}
/// Floating recent-sessions switcher panel.
public struct RecentSessionsSwitcherView {
  let state: RecentSessionsSwitcherState
  let select: @MainActor (Int) -> Void
  let commit: @MainActor () -> Void
  static let heading: LocalizedStringResource = "Recent Sessions"
  static let help: LocalizedStringResource =
    "Press Tab to cycle · Release Control to switch · Esc to cancel"
  /// Creates the switcher panel.
  public init(
    state: RecentSessionsSwitcherState, select: @escaping @MainActor (Int) -> Void,
    commit: @escaping @MainActor () -> Void
  ) { (self.state, self.select, self.commit) = (state, select, commit) }
  /// Builds the native switcher view for a window.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let panel = RecentSessionsPanel(frame: .zero)
    panel.show(self, in: context)
    return panel
  }
  /// Updates selection without losing list position or keyboard focus.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? RecentSessionsPanel)?.show(self, in: context)
  }
  var listHeight: CGFloat { min(CGFloat(state.rows.count) * RecentSessionsListView.rowStep, 250) }
}
private final class RecentSessionsListView: NativeSlot {
  let list: NativeListView<Int, String>
  private var source: RecentSessionsSwitcherView?
  private var rowsByID: [String: (index: Int, row: RecentSessionRow)] = [:]
  override init(frame: CGRect) {
    list = NativeListView(style: .plain, scrolls: true, rowHeight: Self.initialRowHeight)
    super.init(frame: frame)
    content = list
    (list.selectionMode, list.highlightStyle, list.allowsInnerControlFocus) = (.none, .none, true)
    configurePlatform()
  }
  func update(_ next: RecentSessionsSwitcherView) {
    let (previous, state) = (source?.state, next.state)
    source = next
    rowsByID = Dictionary(
      state.rows.enumerated().map { ($0.element.id, ($0.offset, $0.element)) },
      uniquingKeysWith: { first, _ in first })
    list.apply(rows: state.rows.map(\.id))
    if previous?.rows.count != state.rows.count { invalidateMeasurement() }
    if previous?.selected != state.selected || previous?.selectedID != state.selectedID,
      let id = state.selectedID
    {
      list.reveal(id, position: .nearest)
    }
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? 480, height: source?.listHeight ?? 0)
  }
  #if os(macOS)
    static let rowStep: CGFloat = 34
    private static let initialRowHeight: NativeListRowHeight<String> = .fixed(
      RecentSessionButton.rowHeight)
    private func configurePlatform() {
      list.intercellSpacing = CGSize(width: 0, height: Theme.Spacing.tiny)
      list.tableView.setAccessibilityLabel("Recent Sessions")
      list.reuseID = { _ in "recent-session" }
      list.makeRow = { [weak self] _ in
        let button = RecentSessionButton()
        button.choose = { [weak self, weak button] commit in
          guard let self, let id = button?.session?.id, let entry = rowsByID[id], let source
          else { return }
          source.select(entry.index)
          if commit { source.commit() }
        }
        return button
      }
      list.configureRow = { [weak self] view, id, _ in
        guard let self, let button = view as? RecentSessionButton, let entry = rowsByID[id],
          let source
        else { return }
        button.update(entry.row, selected: entry.index == source.state.selected)
      }
    }
  #else
    static let rowStep: CGFloat = 44
    private static let initialRowHeight: NativeListRowHeight<String> = .automatic(estimated: 44)
    private func configurePlatform() {
      setContentHuggingPriority(.defaultLow, for: .vertical)
      setContentCompressionResistancePriority(.defaultLow, for: .vertical)
      (list.showsSeparators, list.activationPolicy) = (false, .singleClick)
      list.reuseID = { _ in "session" }
      list.makeUIKitCell = { _, key in UITableViewCell(style: .default, reuseIdentifier: key) }
      list.configureUIKitCell = { [weak self] cell, id, _ in
        guard let self, let entry = rowsByID[id], let source else { return }
        let selected = source.state.selected == entry.index
        (cell.selectionStyle, cell.accessibilityIdentifier, cell.accessibilityTraits) = (
          .none, "recent-session-\(entry.row.id)", selected ? [.button, .selected] : .button
        )
        var configuration = UIListContentConfiguration.valueCell()
        (configuration.text, configuration.secondaryText) = (entry.row.title, entry.row.agent)
        configuration.textProperties.color = selected ? .white : .label
        configuration.secondaryTextProperties.color = selected ? .white : .secondaryLabel
        var background = UIBackgroundConfiguration.clear()
        (background.backgroundColor, background.cornerRadius) = (selected ? tintColor : .clear, 6)
        (cell.contentConfiguration, cell.backgroundConfiguration) = (configuration, background)
      }
      list.onActivate = { [weak self] id, _ in
        guard let self, let entry = rowsByID[id], let source else { return }
        source.select(entry.index)
        source.commit()
      }
      list.tableView.addGestureRecognizer(
        UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
    }
    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
      guard gesture.state == .changed || gesture.state == .began,
        let path = list.tableView.indexPathForRow(at: gesture.location(in: list.tableView)),
        let source, source.state.selected != path.row
      else { return }
      source.select(path.row)
    }
  #endif
}
private final class RecentSessionsPanel: NativeLayoutView {
  private static let radius: CGFloat = 12
  private let heading = NativeLabel(
    String(localized: RecentSessionsSwitcherView.heading),
    font: .preferredFont(forTextStyle: .headline))
  private let help = NativeLabel(
    String(localized: RecentSessionsSwitcherView.help),
    font: .preferredFont(forTextStyle: .caption1), secondary: true)
  private let list = RecentSessionsListView(frame: .zero)
  private let surface: NativeBlurSurface
  private var rowCount = 0
  override init(frame: CGRect) {
    heading.isHeading = true
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium),
      views: [heading, list, help])
    surface = NativeBlurSurface(style: .popover, cornerRadius: Self.radius, content: stack)
    super.init(frame: frame)
    configureAccessibility(id: "recent-sessions-switcher", role: .group, isElement: true)
    surface.configureAccessibility(isElement: false)
    clipsToBounds = false
    setLayerShadow(opacity: 0.2, radius: 20, offset: CGSize(width: 0, height: 8))
    setAccessibleElements([heading, list, help])
    addSubview(surface)
    onAppearanceChange { [weak self] in self?.applyBorder() }
    applyBorder()
  }
  func show(_ source: RecentSessionsSwitcherView, in context: NativeViewContext) {
    let alignment: NSTextAlignment = context.isRightToLeft ? .right : .left
    heading.align(alignment)
    help.align(alignment)
    list.update(source)
    if rowCount != source.state.rows.count {
      rowCount = source.state.rows.count
      invalidateMeasurement()
    }
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    surface.preferredSize(
      in: .init(width: max(0, min(limit.width ?? 480, 480)), height: limit.height))
  }
  override func arrange(in rect: CGRect) {
    surface.place(in: rect)
    setLayerShadow(
      opacity: 0.2, radius: 20, offset: CGSize(width: 0, height: 8),
      path: unsafe CGPath(
        roundedRect: rect, cornerWidth: Self.radius, cornerHeight: Self.radius, transform: nil))
  }
  private func applyBorder() {
    surface.effectView.setSurface(border: .separator, borderWidth: 1, cornerRadius: Self.radius)
  }
}
#if os(macOS)
  final class RecentSessionButton: MacPressButton {
    var choose: ((_ commit: Bool) -> Void)?
    private(set) var session: RecentSessionRow?
    private var selected = false
    private var (nameWidth, agentWidth): (CGFloat, CGFloat) = (0, 0)
    private var name = NSAttributedString(string: "")
    private var agent = NSAttributedString(string: "")
    private static let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    private static let textHeight = ceil("M".size(withAttributes: [.font: font]).height)
    static let rowHeight = textHeight + 2 * Theme.Spacing.extraSmall
    private static let paragraph: NSParagraphStyle = {
      let style = NSMutableParagraphStyle()
      style.lineBreakMode = .byTruncatingTail
      return style
    }()
    override init(frame: NSRect) {
      super.init(frame: frame)
      (title, isBordered, target, action) = ("", false, self, #selector(activate))
      onHover { [weak self] inside in if inside { self?.choose?(false) } }
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    func update(_ row: RecentSessionRow, selected: Bool) {
      let changed = session != row
      guard changed || self.selected != selected else { return }
      if changed {
        if session?.id != row.id { cancelPress() }
        session = row
        setAccessibilityIdentifier("recent-session-\(row.id)")
        setAccessibilityLabel("\(row.title), \(row.agent)")
      }
      self.selected = selected
      (name, agent) = (
        Self.text(row.title, color: selected ? .white : .labelColor),
        Self.text(
          row.agent, color: selected ? .white.withAlphaComponent(0.85) : .secondaryLabelColor)
      )
      if changed { (nameWidth, agentWidth) = (ceil(name.size().width), ceil(agent.size().width)) }
      setAccessibilitySelected(selected)
      needsDisplay = true
    }
    private static func text(_ string: String, color: NSColor) -> NSAttributedString {
      NSAttributedString(
        string: string,
        attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
    }
    override func draw(_ dirtyRect: NSRect) {
      if selected {
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
      }
      let content = bounds.insetBy(dx: Theme.Spacing.small, dy: 0)
      let width = min(agentWidth, max(0, content.width * 0.5))
      let visibleNameWidth = min(nameWidth, max(0, content.width - width - Theme.Spacing.medium))
      let (leftToRight, height) = (userInterfaceLayoutDirection == .leftToRight, Self.textHeight)
      let textOriginY = (bounds.height - height) * 0.5
      name.draw(
        in: NSRect(
          x: leftToRight ? content.minX : content.maxX - visibleNameWidth, y: textOriginY,
          width: visibleNameWidth, height: height))
      agent.draw(
        in: NSRect(
          x: leftToRight ? content.maxX - width : content.minX, y: textOriginY, width: width,
          height: height))
    }
    @objc private func activate() { choose?(true) }
  }
#endif
