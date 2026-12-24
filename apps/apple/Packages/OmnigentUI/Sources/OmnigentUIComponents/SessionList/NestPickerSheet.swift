import CoreGraphics
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Server title search results for the Nests picker.
nonisolated public struct NestSearchResults: Hashable, Sendable {
  /// Owned sessions whose title matches ``query``.
  public var found: [SessionSummary]
  /// Search text answered by ``found``.
  public var query: String
  /// Whether a search page is currently loading.
  public var isSearching: Bool
  /// Whether the last search request failed.
  public var failed: Bool
  /// Whether more matches can be loaded.
  public var hasMore: Bool

  /// Creates nest search results.
  public init(
    found: [SessionSummary] = [], query: String = "", isSearching: Bool = false,
    failed: Bool = false, hasMore: Bool = false
  ) {
    self.found = found
    self.query = query
    self.isSearching = isSearching
    self.failed = failed
    self.hasMore = hasMore
  }
}

/// Actions offered by ``NestPickerSheet``.
public struct NestPickerActions {
  /// Moves the session into the chosen session's nest.
  public var join: @MainActor (SessionSummary) -> Void
  /// Removes the session from its nest, or `nil` when not nested.
  public var leave: (@MainActor () -> Void)?
  /// Loads the next page of matches or retries a failed page.
  public var more: @MainActor () -> Void
  /// Closes the picker.
  public var dismiss: @MainActor () -> Void

  /// Creates nest picker actions.
  public init(
    join: @escaping @MainActor (SessionSummary) -> Void, leave: (@MainActor () -> Void)?,
    more: @escaping @MainActor () -> Void, dismiss: @escaping @MainActor () -> Void
  ) {
    self.join = join
    self.leave = leave
    self.more = more
    self.dismiss = dismiss
  }
}

/// Moves a session into another nest, combining matching local nests with server search results.
public struct NestPickerSheet {
  private let session: SessionSummary
  private let local: [SessionSummary]
  private let isShared: (String) -> Bool
  private let results: NestSearchResults
  @NativeValue private var query: String
  private let actions: NestPickerActions

  /// Creates the nest picker sheet.
  public init(
    session: SessionSummary, local: [SessionSummary], isShared: @escaping (String) -> Bool,
    results: NestSearchResults, query: NativeValue<String>, actions: NestPickerActions
  ) {
    self.session = session
    self.local = local
    self.isShared = isShared
    self.results = results
    _query = query
    self.actions = actions
  }

  static func destinations(
    for session: SessionSummary, local: [SessionSummary], results: NestSearchResults,
    query: String, isShared: (String) -> Bool
  ) -> [SessionSummary] {
    let text = query.trimmingCharacters(in: .whitespaces)
    let matching = local.filter { text.isEmpty || label($0).localizedCaseInsensitiveContains(text) }
    let found = results.query == text ? results.found : []
    return SidebarFamilies.nestDestinations(
      for: session, among: matching + found, isShared: isShared)
  }

  static func label(_ row: SessionSummary) -> String {
    row.family?.representativeTitle ?? row.title
  }

  var entries: [NestPickerEntry] {
    let destinations = Self.destinations(
      for: session, local: local, results: results, query: query, isShared: isShared)
    var entries = destinations.map(NestPickerEntry.destination)
    if results.isSearching {
      entries.append(.searching)
    } else if entries.isEmpty, results.query == query.trimmingCharacters(in: .whitespaces) {
      entries.append(.empty)
    }
    if results.hasMore || results.failed { entries.append(.page(retry: results.failed)) }
    return entries
  }

  /// Creates the picker with a persistent search field and reusable native list.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let pane = NestPickerPane(context: context)
    update(pane, in: context)
    return pane
  }

  /// Refreshes results while preserving keyboard focus and scroll position.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let pane = view as? NestPickerPane else { return }
    pane.update(actions, in: context)
    pane.observation.bind {
      query
    } update: { [weak pane] _ in
      guard let pane else { return }
      let search = SearchField(
        "Search nests", text: $query, identifier: "nest-search",
        isFocused: pane.focus,
        escape: {
          actions.dismiss()
          return true
        })
      pane.search.mount(search, in: context)
      pane.list.show(entries, actions: actions, in: context)
    }
  }
}

private final class NestPickerPane: NativeLayoutView {
  let observation = NativeObservation()
  let search = NativeSlot(frame: .zero)
  let list = NestPickerListView(frame: .zero)
  let focus: NativeValue<Bool>
  private let content = NativeStack(
    spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large))
  private let cancel: ContentAction
  private let leave: ContentAction

  init(context: NativeViewContext) {
    cancel = SidebarDialog.button("Cancel", role: .cancel, in: context) {}
    leave = ContentAction("Remove from Nest", in: context) {}
    focus = NativeValue.local(Self.initialFocus)
    super.init(frame: .zero)
    addSubview(content)
    configureAccessibility(id: "nest-picker", label: "Move to nest", role: .group)
    let title = contentLabel("Move to Nest", font: context.font(.headline))
    let footer = NativeStack(.horizontal)
    assembleLayout(title: title, footer: footer)
  }

  func update(_ actions: NestPickerActions, in context: NativeViewContext) {
    cancel.invoke = actions.dismiss
    cancel.isEnabled = context.isEnabled
    leave.invoke = actions.leave ?? {}
    leave.isHidden = actions.leave == nil
    leave.isEnabled = context.isEnabled
    content.invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? 420, height: limit.height ?? 450)
  }
}

enum NestPickerEntry: Identifiable {
  nonisolated enum ID: Hashable, Sendable {
    case family(String)
    case searching, empty, page
  }

  case destination(SessionSummary)
  case searching, empty
  case page(retry: Bool)

  var id: ID {
    switch self {
    case .destination(let row): .family(row.family?.id ?? row.id)
    case .searching: .searching
    case .empty: .empty
    case .page: .page
    }
  }

  var title: String {
    switch self {
    case .destination(let row): NestPickerSheet.label(row)
    case .searching: "Searching\u{2026}"
    case .empty: "No other nests"
    case .page(let retry): retry ? "Retry" : "Show More"
    }
  }

  var isAction: Bool {
    switch self {
    case .destination, .page: true
    case .searching, .empty: false
    }
  }

  var accessibilityID: String? {
    switch self {
    case .destination(let row): "nest-destination-\(row.id)"
    case .page: "nest-search-more"
    case .searching, .empty: nil
    }
  }
}

// MARK: - NestPickerListView

/// Cross-platform nest destination picker list backed by ``NativeListView``.
final class NestPickerListView: NativeSlot {
  let list: NativeListView<Int, NestPickerEntry.ID>
  private var entriesByID: [NestPickerEntry.ID: NestPickerEntry] = [:]
  private var actions: NestPickerActions?
  private var context = NativeViewContext()
  private var currentRowHeight: CGFloat = 28

  override init(frame: CGRect) {
    list = NativeListView(style: .plain, scrolls: true, rowHeight: Self.initialRowHeight)
    super.init(frame: frame)
    content = list
    list.selectionMode = .none
    list.highlightStyle = .none
    list.reuseID = { _ in "nest-entry" }
    list.makeRow = { _ in NestPickerRowView(frame: .zero) }
    list.configureRow = { [weak self] view, id, _ in
      guard let self, let row = view as? NestPickerRowView, let entry = entriesByID[id] else {
        return
      }
      row.show(entry, in: context) { [weak self] in self?.activate(id) ?? false }
    }
    configurePlatform()
  }

  func show(_ next: [NestPickerEntry], actions: NestPickerActions, in context: NativeViewContext) {
    self.actions = actions
    self.context = context
    entriesByID = Dictionary(next.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    updatePlatformRowHeight(in: context)
    list.isEnabled = context.isEnabled
    list.apply(rows: next.map(\.id))
  }

  @discardableResult
  private func activate(_ id: NestPickerEntry.ID) -> Bool {
    guard let actions, let entry = entriesByID[id] else { return false }
    switch entry {
    case .destination(let session): actions.join(session)
    case .page: actions.more()
    case .searching, .empty: return false
    }
    return true
  }
}

/// Cross-platform row view for ``NestPickerListView`` across macOS and iOS.
private final class NestPickerRowView: NativeLayoutView {
  fileprivate let icon = NativeIcon(symbol: "square.on.square")
  private let spinner = NativeSpinner(size: .small, spinning: false)
  fileprivate let title = NativeLabel("", lines: 1)
  fileprivate var onActivate: (() -> Bool)?
  private let platform = NestPickerRowPlatform()
  private var isSearching = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    spinner.configureAccessibility(isElement: false)
    for view in [icon, spinner, title] as [NativeView] { addSubview(view) }
    platform.install(in: self)
  }

  func show(
    _ entry: NestPickerEntry, in context: NativeViewContext,
    activate: @escaping () -> Bool
  ) {
    onActivate = entry.isAction ? activate : nil
    let isDestination = if case .destination = entry { true } else { false }
    isSearching = entry.id == .searching
    let isPage = entry.id == .page
    let font = context.font(.body)
    title.font = font
    title.value = entry.title
    spinner.isHidden = !isSearching
    spinner.isSpinning = isSearching
    platform.show(
      entry, in: self, isDestination: isDestination, isPage: isPage, font: font,
      context: context, activate: activate)
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let minHeight: CGFloat = Theme.Control.target
    let textHeight = ceil(title.intrinsicContentSize.height)
    return CGSize(
      width: limit.width ?? 300, height: max(minHeight, textHeight + Theme.Spacing.medium))
  }

  override func arrange(in rect: CGRect) {
    let area = platform.layoutArea(in: rect)
    let rtl = isLayoutRightToLeft
    var leading: CGFloat = 0
    if isSearching {
      let side = spinner.intrinsicContentSize.width
      spinner.place(
        x: rtl ? area.maxX - side : area.minX, y: area.midY - side / 2, width: side, height: side)
      leading = side + Theme.Spacing.small
    } else if !icon.isHidden {
      let size = icon.intrinsicContentSize
      let width = max(16, ceil(size.width))
      let height = max(16, ceil(size.height))
      icon.place(
        x: rtl ? area.maxX - width : area.minX, y: area.midY - height / 2,
        width: width, height: height)
      leading = width + Theme.Spacing.small
    }
    let textArea = ContentInsets(leading: leading).inset(area, rtl: rtl)
    let height = ceil(title.intrinsicContentSize.height)
    title.place(
      x: textArea.minX, y: textArea.midY - height / 2, width: textArea.width, height: height)
  }
}

#if os(macOS)
  extension NestPickerPane {
    fileprivate static let initialFocus = true

    fileprivate func assembleLayout(title: NativeView, footer: NativeStack) {
      content.append(title)
      footer.append(leave)
      footer.appendSpace()
      footer.append(cancel)
      content.append(search)
      content.append(list, share: 1)
      content.append(footer)
    }
  }

  private final class NestPickerRowPlatform {
    private let button = ContentAction("", in: .init()) {}

    func install(in row: NestPickerRowView) {
      button.alignment = .natural
      button.cell?.lineBreakMode = .byTruncatingTail
      row.addSubview(button)
    }

    func show(
      _ entry: NestPickerEntry, in row: NestPickerRowView, isDestination: Bool, isPage: Bool,
      font: NSFont, context: NativeViewContext, activate: @escaping () -> Bool
    ) {
      row.icon.isHidden = true
      row.title.isHidden = entry.isAction
      row.title.textColor = .secondaryLabel
      button.isHidden = !entry.isAction
      button.isEnabled = context.isEnabled && entry.isAction
      button.title = entry.title
      button.font = font
      button.identify(entry.accessibilityID)
      button.configureAccessibility(label: entry.title)
      button.image =
        isDestination
        ? NSImage(systemSymbolName: "square.on.square", accessibilityDescription: nil) : nil
      button.imagePosition = isDestination ? .imageLeading : .noImage
      button.contentTintColor = isDestination ? .labelColor : context.controlAccent
      button.invoke = { _ = activate() }
    }

    func layoutArea(in rect: CGRect) -> CGRect {
      let area = rect.insetBy(dx: 6, dy: 0)
      button.place(in: area)
      return area
    }
  }

  extension NestPickerListView {
    fileprivate static var initialRowHeight: NativeListRowHeight<NestPickerEntry.ID> { .fixed(28) }

    fileprivate func configurePlatform() {
      list.scrollView?.borderType = .bezelBorder
      list.allowsInnerControlFocus = true
    }

    fileprivate func updatePlatformRowHeight(in context: NativeViewContext) {
      let height = max(28, context.font(.body).boundingRectForFont.height + 6)
      if currentRowHeight != height {
        currentRowHeight = height
        list.rowHeight = .fixed(height)
      }
    }
  }
#else
  extension NestPickerPane {
    fileprivate static let initialFocus = false

    fileprivate func assembleLayout(title: NativeView, footer: NativeStack) {
      let header = NativeStack(.horizontal)
      header.append(cancel)
      header.appendSpace()
      header.append(title)
      header.appendSpace()
      content.append(header)
      footer.appendSpace()
      footer.append(leave)
      footer.appendSpace()
      content.append(search)
      content.append(list, share: 1)
      content.append(footer)
    }
  }

  private final class NestPickerRowPlatform {
    func install(in row: NestPickerRowView) {
      row.icon.configureAccessibility(isElement: false)
      row.title.configureAccessibility(isElement: false)
      row.accessibilityActivateBlock = { [weak row] in row?.onActivate?() ?? false }
    }

    func show(
      _ entry: NestPickerEntry, in row: NestPickerRowView, isDestination: Bool, isPage: Bool,
      font: UIFont, context: NativeViewContext, activate: @escaping () -> Bool
    ) {
      row.icon.isHidden = !isDestination
      row.icon.show(symbol: "square.on.square", pointSize: font.pointSize)
      row.title.isHidden = false
      row.title.textColor = isPage ? .tintColor : (entry.isAction ? .label : .secondaryLabel)
      row.identify(entry.accessibilityID)
      row.configureAccessibility(
        label: entry.title, role: entry.isAction ? .button : .staticText, isElement: true)
    }

    func layoutArea(in rect: CGRect) -> CGRect { rect.insetBy(dx: Theme.Spacing.large, dy: 0) }
  }

  extension NestPickerListView {
    fileprivate static var initialRowHeight: NativeListRowHeight<NestPickerEntry.ID> {
      .automatic(estimated: 44)
    }

    fileprivate func configurePlatform() {
      list.tableView.accessibilityIdentifier = "nest-picker-list"
      list.tableView.selectionFollowsFocus = false
      list.activationPolicy = .singleClick
      list.canSelect = { [weak self] id in self?.entriesByID[id]?.isAction == true }
      list.onActivate = { [weak self] id, _ in _ = self?.activate(id) }
    }

    fileprivate func updatePlatformRowHeight(in context: NativeViewContext) {}
  }
#endif
