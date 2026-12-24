import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// What the server's title search found for the Nests picker.
nonisolated public struct NestSearchResults: Hashable, Sendable {
  /// Sessions the viewer owns whose title matches ``query``.
  public var found: [SessionSummary]
  /// The text ``found`` answers; they show only while it is still the text typed.
  public var query: String
  /// A page is being read.
  public var isSearching: Bool
  /// The last read failed; it can be tried again.
  public var failed: Bool
  /// More matches remain.
  public var hasMore: Bool

  /// Creates results.
  /// - Parameters:
  ///   - found: Owned matches.
  ///   - query: The text they answer.
  ///   - isSearching: A page is being read.
  ///   - failed: The last read failed.
  ///   - hasMore: More matches remain.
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

/// The Nests picker's actions.
public struct NestPickerActions {
  /// Moves the session into the nest of the chosen session.
  public var join: @MainActor (SessionSummary) -> Void
  /// Takes it out of its nest; `nil` when it is in none.
  public var leave: (@MainActor () -> Void)?
  /// Reads the next page of matches, or the failed one again.
  public var more: @MainActor () -> Void
  /// Closes the picker.
  public var dismiss: @MainActor () -> Void

  /// Creates actions.
  /// - Parameters:
  ///   - join: Join a nest.
  ///   - leave: Leave the session's nest.
  ///   - more: Read more matches.
  ///   - dismiss: Close.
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

/// Moves a session into another nest, searching the server beyond the loaded rows (the web's
/// `NestPickerMenu`): the loaded nests whose title matches, then the server's matches.
public struct NestPickerSheet {
  private let session: SessionSummary
  private let local: [SessionSummary]
  private let isShared: (String) -> Bool
  private let results: NestSearchResults
  @NativeValue private var query: String
  private let actions: NestPickerActions

  /// Creates the picker.
  /// - Parameters:
  ///   - session: The session that moves.
  ///   - local: The loaded rows.
  ///   - isShared: Whether a loaded row is someone else's.
  ///   - results: What the server found.
  ///   - query: The typed text.
  ///   - actions: The actions.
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

  /// The nests to offer, one session of each: loaded rows matching `query`, then the server's
  /// matches while they answer it.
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

  /// A nest's name: its representative's title.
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

  /// Creates the picker with a persistent search field and a native, reusable table.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let pane = NestPickerPane(context: context)
    update(pane, in: context)
    return pane
  }

  /// Refreshes server results while preserving the keyboard and scroll position.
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
      #if os(macOS)
        pane.list.show(entries, actions: actions, in: context)
      #else
        pane.list.mount(MobileNestPickerList(entries: entries, actions: actions), in: context)
      #endif
    }
  }
}

private final class NestPickerPane: NativeLayoutView {
  let observation = NativeObservation()
  let search = NativeSlot(frame: .zero)
  #if os(macOS)
    let focus = NativeValue.local(true)
    let list = MacNestPickerList()
  #else
    let focus = NativeValue.local(false)
    let list = NativeSlot(frame: .zero)
  #endif
  private let content = NativeStack(
    spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large))
  private let cancel: ContentAction
  private let leave: ContentAction

  init(context: NativeViewContext) {
    cancel = SidebarDialog.button("Cancel", role: .cancel, in: context) {}
    leave = ContentAction("Remove from Nest", in: context) {}
    super.init(frame: .zero)
    addSubview(content)
    identify("nest-picker")
    let title = contentLabel("Move to Nest", font: context.font(.headline))
    let footer = NativeStack(.horizontal)
    #if os(macOS)
      setAccessibilityRole(.group)
      setAccessibilityLabel("Move to nest")
      content.append(title)
      footer.append(leave)
      footer.appendSpace()
      footer.append(cancel)
    #else
      accessibilityLabel = "Move to nest"
      let header = NativeStack(.horizontal)
      header.append(cancel)
      header.appendSpace()
      header.append(title)
      header.appendSpace()
      content.append(header)
      footer.appendSpace()
      footer.append(leave)
      footer.appendSpace()
    #endif
    content.append(search)
    content.append(list, share: 1)
    content.append(footer)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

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
}

extension NestPickerEntry {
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

// MARK: - MacNestPickerList

/// Cross-platform nest destination picker list backed by ``NativeListView``.
final class NestPickerListView: NativeSlot {
  let list: NativeListView<Int, NestPickerEntry.ID>
  private var entriesByID: [NestPickerEntry.ID: NestPickerEntry] = [:]
  private var actions: NestPickerActions?
  private var context = NativeViewContext()
  #if os(macOS)
    private var currentRowHeight: CGFloat = 28
  #endif

  override init(frame: CGRect) {
    #if os(macOS)
      list = NativeListView(style: .plain, scrolls: true, rowHeight: .fixed(28))
    #else
      list = NativeListView(style: .plain, scrolls: true, rowHeight: .automatic(estimated: 44))
    #endif
    super.init(frame: frame)
    content = list
    list.selectionMode = .none
    list.highlightStyle = .none
    configurePlatform()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func configurePlatform() {
    #if os(macOS)
      list.scrollView?.borderType = .bezelBorder
      list.allowsInnerControlFocus = true
      list.reuseID = { _ in "nest-entry" }
      list.makeRow = { _ in MacNestPickerCell() }
      list.configureRow = { [weak self] view, id, _ in
        guard let self, let cell = view as? MacNestPickerCell, let entry = entriesByID[id] else {
          return
        }
        cell.show(entry, in: context)
        cell.button.invoke = { [weak self] in _ = self?.activate(id) }
      }
    #else
      list.tableView.accessibilityIdentifier = "nest-picker-list"
      list.tableView.selectionFollowsFocus = false
      list.activationPolicy = .singleClick
      list.canSelect = { [weak self] id in self?.entriesByID[id]?.isAction == true }
      list.onActivate = { [weak self] id, _ in _ = self?.activate(id) }
      list.reuseID = { _ in "nest" }
      list.makeUIKitCell = { _, key in MobileNestPickerCell(style: .default, reuseIdentifier: key) }
      list.configureUIKitCell = { [weak self] cell, id, _ in
        guard let self, let cell = cell as? MobileNestPickerCell, let entry = entriesByID[id] else {
          return
        }
        cell.show(entry) { [weak self] in self?.activate(id) ?? false }
      }
    #endif
  }

  func show(_ next: [NestPickerEntry], actions: NestPickerActions, in context: NativeViewContext) {
    self.actions = actions
    self.context = context
    entriesByID = Dictionary(next.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    #if os(macOS)
      let height = max(28, context.font(.body).boundingRectForFont.height + 6)
      if currentRowHeight != height {
        currentRowHeight = height
        list.rowHeight = .fixed(height)
      }
    #endif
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

#if os(macOS)
  typealias MacNestPickerList = NestPickerListView

  private final class MacNestPickerCell: NSTableCellView {
    let button = ContentAction("", in: .init()) {}
    private let spinner = NSProgressIndicator()
    private let caption = NSTextField(labelWithString: "")
    private var searching = false

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      button.alignment = .natural
      button.cell?.lineBreakMode = .byTruncatingTail
      spinner.controlSize = .small
      spinner.style = .spinning
      spinner.isDisplayedWhenStopped = false
      caption.textColor = .secondaryLabelColor
      addSubview(button)
      addSubview(spinner)
      addSubview(caption)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ entry: NestPickerEntry, in context: NativeViewContext) {
      button.isHidden = !entry.isAction
      caption.isHidden = entry.isAction
      button.isEnabled = context.isEnabled && entry.isAction
      button.title = entry.title
      button.setAccessibilityLabel(entry.title)
      button.identify(entry.accessibilityID)
      button.font = context.font(.body)
      caption.font = button.font
      caption.stringValue = entry.title
      if case .destination = entry {
        button.image = NSImage(
          systemSymbolName: "square.on.square", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.contentTintColor = .labelColor
      } else {
        button.image = nil
        button.contentTintColor = context.controlAccent
      }
      searching = entry.id == .searching
      refreshSpinner()
      needsLayout = true
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      refreshSpinner()
    }

    private func refreshSpinner() {
      if searching, unsafe window != nil {
        spinner.startAnimation(nil)
      } else {
        spinner.stopAnimation(nil)
      }
    }

    override func layout() {
      super.layout()
      let rect = bounds.insetBy(dx: 6, dy: 0)
      let rtl = isLayoutRightToLeft
      button.place(in: rect)
      spinner.place(
        in: CGRect(
          x: rtl ? rect.maxX - 16 : rect.minX, y: rect.midY - 8,
          width: 16, height: 16))
      let text = ContentInsets(leading: searching ? 22 : 0).inset(rect, rtl: rtl)
      let height = caption.intrinsicContentSize.height
      caption.place(
        in: CGRect(
          x: text.minX, y: text.midY - height / 2,
          width: text.width, height: height))
    }
  }
#endif

// MARK: - MobileNestPickerList

#if os(iOS)

  struct MobileNestPickerList: NativeControlConfiguration {
    let entries: [NestPickerEntry]
    let actions: NestPickerActions

    typealias Coordinator = Void
    typealias Control = NestPickerListView
    func makeControl(context: Context) -> NestPickerListView { NestPickerListView() }

    func refresh(_ view: NestPickerListView, context: Context) {
      view.show(entries, actions: actions, in: context.environment)
    }
  }

  final class MobileNestPickerCell: UITableViewCell {
    private let symbol = UIImageView()
    private let title = UILabel()
    private let line = UIStackView()
    private var activity: UIActivityIndicatorView?
    private var activate: (() -> Bool)?
    private var isPage = false

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      isAccessibilityElement = true
      title.font = .preferredFont(forTextStyle: .body)
      title.adjustsFontForContentSizeCategory = true
      title.lineBreakMode = .byTruncatingTail
      symbol.image = UIImage(
        systemName: "square.on.square",
        withConfiguration: UIImage.SymbolConfiguration(textStyle: .body))
      symbol.adjustsImageSizeForAccessibilityContentSizeCategory = true
      symbol.tintColor = .secondaryLabel
      symbol.setContentHuggingPriority(.required, for: .horizontal)
      symbol.setContentCompressionResistancePriority(.required, for: .horizontal)
      line.alignment = .center
      line.spacing = Theme.Spacing.small
      line.addArrangedSubview(symbol)
      line.addArrangedSubview(title)
      line.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(line)
      let margins = contentView.layoutMarginsGuide
      let minimumHeight = contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
      minimumHeight.priority = .defaultHigh
      NSLayoutConstraint.activate([
        minimumHeight,
        line.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
        line.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
        line.topAnchor.constraint(equalTo: margins.topAnchor),
        line.bottomAnchor.constraint(equalTo: margins.bottomAnchor),
      ])
    }

    required init?(coder: NSCoder) { nil }

    func show(_ entry: NestPickerEntry, activate: @escaping () -> Bool) {
      self.activate = entry.isAction ? activate : nil
      title.text = entry.title
      accessibilityLabel = entry.title
      accessibilityIdentifier = entry.accessibilityID
      accessibilityTraits = entry.isAction ? .button : .staticText
      selectionStyle = entry.isAction ? .default : .none
      isPage = entry.id == .page
      if case .destination = entry { symbol.isHidden = false } else { symbol.isHidden = true }
      title.textColor = isPage ? tintColor : (entry.isAction ? .label : .secondaryLabel)
      if entry.id == .searching {
        if activity == nil {
          let spinner = UIActivityIndicatorView(style: .medium)
          line.insertArrangedSubview(spinner, at: 0)
          activity = spinner
        }
        activity?.startAnimating()
      } else {
        activity?.stopAnimating()
      }
    }

    override func tintColorDidChange() {
      super.tintColorDidChange()
      if isPage { title.textColor = tintColor }
    }

    override func accessibilityActivate() -> Bool { activate?() ?? false }

    override func prepareForReuse() {
      super.prepareForReuse()
      activate = nil
      activity?.stopAnimating()
    }
  }
#endif
