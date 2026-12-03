import OmnigentPlatform
public import SwiftUI

/// Content search: a query with case and regex toggles, optional include and exclude globs,
/// and results grouped by file with the match highlighted. Partial results and server
/// warnings are labeled; failures (an invalid regex, search turned off) show the server's
/// reason. Selecting a match opens the file at its line.
public struct ContentSearchPanel: View {
  @Bindable private var model: ContentSearchModel
  private let source: any WorkspaceDataSource
  private let actions: WorkspaceActions
  private let onOpen: (ContentMatch) -> Void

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

  /// The view.
  public var body: some View {
    #if os(macOS)
      MacContentSearchPanel(panel: self)
    #else
      VStack(spacing: 0) {
        form
        Divider()
        results
      }
      .accessibilityIdentifier("workspace.search")
    #endif
  }

  #if os(macOS)
    /// Applies the current search, available file actions and appearance to its native panel.
    public func update(_ view: MacContentSearchView, environment: EnvironmentValues) {
      view.show(
        model: model, source: source, actions: actions, onOpen: onOpen, environment: environment)
    }
  #else

    private var form: some View {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 6) {
          TextField("Search file contents", text: $model.query.query)
            .textFieldStyle(.roundedBorder)
            .onSubmit { submit() }
            .accessibilityIdentifier("workspace.search.query")
          Toggle(isOn: $model.query.caseSensitive) {
            Text("Aa").font(.system(size: 11, weight: .semibold))
          }
          .toggleStyle(.button)
          .help("Match case")
          .accessibilityLabel("Match case")
          Toggle(isOn: $model.query.regex) {
            Text(".*").font(.system(size: 11, weight: .semibold, design: .monospaced))
          }
          .toggleStyle(.button)
          .help("Use regular expression")
          .accessibilityLabel("Use regular expression")
          Button {
            model.showsFilters.toggle()
          } label: {
            Image(
              systemName: model.query.hasFilters
                ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
          }
          .buttonStyle(.borderless)
          .help("Filter files")
          .accessibilityLabel("Filter files")
        }
        if model.showsFilters {
          TextField(
            "Include", text: $model.query.include,
            prompt: Text(verbatim: "Include, e.g. src/**, *.{ts,tsx}")
          )
          .textFieldStyle(.roundedBorder)
          .onSubmit { submit() }
          TextField(
            "Exclude", text: $model.query.exclude,
            prompt: Text(verbatim: "Exclude, e.g. **/tests/**")
          )
          .textFieldStyle(.roundedBorder)
          .onSubmit { submit() }
        }
      }
      .font(.system(size: 12))
      .padding(10)
    }

    @ViewBuilder private var results: some View {
      switch model.state {
      case .idle:
        ContentUnavailableView(
          "Search File Contents", systemImage: "text.magnifyingglass",
          description: Text("Find text across the session's workspace."))
      case .loading:
        LoadingCaption(title: "Searching")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      case .failed(let failure):
        FailureView(failure: failure)
      case .loaded(let result):
        if result.files.isEmpty {
          ContentUnavailableView {
            Label("No Matches", systemImage: "magnifyingglass")
          } description: {
            Text(
              result.truncated
                ? "The search stopped early, so a match may still exist."
                : "Nothing matches \"\(model.searchedQuery?.query ?? "")\".")
          }
        } else {
          matches(result)
        }
      }
    }

    private func matches(_ result: ContentSearchResult) -> some View {
      VStack(spacing: 0) {
        if let warning = result.warning ?? (result.truncated ? "Results are partial." : nil) {
          NoticeBar(symbol: "exclamationmark.triangle", text: warning)
        }
        HStack {
          Text("\(result.matchCount) results in \(result.files.count) files")
          Spacer()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        matchList(result)
      }
    }

    private func matchList(_ result: ContentSearchResult) -> some View {
      MobileSearchResultsTable(
        result: result, model: model, selection: model.selection,
        bodyFont: CodeTypography.shared.nativeFont(size: 12),
        gutterFont: CodeTypography.shared.nativeFont(size: 11),
        pathMenu: { PathMenu(path: $0, source: source, actions: actions) },
        open: {
          model.selection = $0.id
          onOpen($0)
        })

    }

    private func submit() {
      Task { await model.search() }
    }
  #endif
}

#Preview("Content search") {
  @Previewable @State var model = WorkspaceSamples.searchedModel()
  ContentSearchPanel(
    model: model, source: SampleWorkspaceDataSource(), actions: .none, onOpen: { _ in }
  )
  .frame(width: 340, height: 480)
}
