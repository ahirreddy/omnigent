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
