import CoreGraphics
public import OmnigentPlatform

/// Content search: a query with case and regex toggles, optional include and exclude globs,
/// and results grouped by file with the match highlighted. Partial results and server
/// warnings are labeled; failures (an invalid regex, search turned off) show the server's
/// reason. Selecting a match opens the file at its line.
public struct ContentSearchPanel: WorkspaceScreen {
  let model: ContentSearchModel
  let source: any WorkspaceDataSource
  let actions: WorkspaceActions
  let onOpen: (ContentMatch) -> Void

  /// A panel.
  /// - Parameters:
  ///   - model: The search state.
  ///   - source: Used for absolute paths.
  ///   - actions: Host hooks.
  ///   - onOpen: Opens a match's file at its line.
  public init(
    model: ContentSearchModel, source: any WorkspaceDataSource, actions: WorkspaceActions,
    onOpen: @escaping (ContentMatch) -> Void
  ) {
    self.model = model
    self.source = source
    self.actions = actions
    self.onOpen = onOpen
  }

  #if os(macOS)
    private typealias Panel = MacContentSearchView
  #else
    private typealias Panel = MobileContentSearchView
  #endif

  /// Creates the native content search panel.
  public func makeView() -> NativeView {
    let panel = Panel(frame: .zero)
    update(panel)
    return panel
  }

  /// Updates an existing content search panel in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    guard let panel = view as? Panel else { return }
    panel.bind(context) { [weak panel] in
      guard let panel else { return }
      panel.show(
        model: model, source: source, actions: actions, onOpen: onOpen, environment: panel.context)
    }
  }
}

struct ContentSearchStatus: Equatable {
  var symbol: String?
  var title = ""
  var message = ""
  var busy = false
  var selectable = false

  init(_ model: ContentSearchModel) {
    switch model.state {
    case .idle:
      symbol = "text.magnifyingglass"
      title = "Search File Contents"
      message = "Find text across the session's workspace."
    case .loading:
      busy = true
      title = "Searching"
    case .failed(let error):
      symbol = error.symbol
      title = error.presentationTitle
      message = error.displayMessage
      selectable = true
    case .loaded(let result):
      symbol = "magnifyingglass"
      title = "No Matches"
      message =
        result.truncated
        ? "The search stopped early, so a match may still exist."
        : "Nothing matches \"\(model.searchedQuery?.query ?? "")\"."
    }
  }
}
