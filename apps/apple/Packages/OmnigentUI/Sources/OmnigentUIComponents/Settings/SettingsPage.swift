import OmnigentPlatform

#if os(macOS)
  public import SwiftUI

  /// One category of the Mac's Settings page: its row in the sidebar and its pane.
  public struct SettingsPageCategory: Identifiable {
    /// The category's title, also its identity.
    public let id: String
    /// An SF Symbol.
    public let systemImage: String
    /// The pane lays itself out over the whole content area (a split view) instead of the
    /// readable column.
    public let isWide: Bool
    /// The pane, usually a grouped `Form`.
    public var content: AnyView { makeContent() }
    private let makeContent: @MainActor () -> AnyView

    /// Creates a category.
    /// - Parameters:
    ///   - title: The title, also its identity.
    ///   - systemImage: An SF Symbol.
    ///   - isWide: The pane lays itself out over the whole content area.
    ///   - content: The pane.
    public init(_ title: String, systemImage: String, isWide: Bool = false, content: AnyView) {
      self.init(title, systemImage: systemImage, isWide: isWide) { content }
    }

    /// Builds the pane when this category is shown.
    public init(
      _ title: String, systemImage: String, isWide: Bool = false,
      content: @escaping @MainActor () -> AnyView
    ) {
      id = title
      self.systemImage = systemImage
      self.isWide = isWide
      makeContent = content
    }

    /// The title.
    public var title: String { id }
  }

  /// The Mac's Settings, in the whole window: the categories in a sidebar on the left under a
  /// Back control, and the selected category's pane in a readable column beside it. Escape and
  /// Command-W go back, as Back does.
  public struct SettingsPage: View {
    private let categories: [SettingsPageCategory]
    @Binding private var selection: String
    private let back: @MainActor () -> Void
    private let search: SettingsSearchConfiguration?
    @State private var reveal: SettingsReveal?
    @State private var showsShortcuts = false

    /// Creates the page.
    /// - Parameters:
    ///   - categories: The categories, in sidebar order.
    ///   - selection: The shown category's id; one the page does not have shows the first.
    ///   - search: Settings search in the sidebar; `nil` leaves it out.
    ///   - back: Leaves Settings for the window's own content.
    public init(
      categories: [SettingsPageCategory], selection: Binding<String>,
      search: SettingsSearchConfiguration? = nil, back: @escaping @MainActor () -> Void
    ) {
      self.categories = categories
      _selection = selection
      self.search = search
      self.back = back
    }

    /// The category whose pane shows.
    private var shown: SettingsPageCategory? {
      categories.first { $0.id == selection } ?? categories.first
    }

    /// The page.
    public var body: some View {
      HStack(spacing: 0) {
        SettingsPageSidebar(
          categories: categories, shownID: shown?.id,
          select: { category in
            guard selection != category else { return }
            reveal = nil
            selection = category
          }, back: back, search: search, pick: pick,
          beginSearch: { if reveal != nil { reveal = nil } })
        pane
      }
      .themeCanvas()
      .keyboardShortcutSheet(isPresented: $showsShortcuts) { KeyboardShortcutsSheet() }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("settings-page")
    }

    /// Opens a result's category or pane and scrolls to its row; a shortcut opens the
    /// Keyboard Shortcuts sheet.
    private func pick(_ entry: SettingsSearchEntry) {
      switch entry.target {
      case .category(let category): selection = category
      case .serverPane(let pane): search?.openServerPane(pane)
      case .shortcut:
        showsShortcuts = true
        return
      }
      reveal = entry.anchor.map { SettingsReveal(anchor: $0) }
    }

    @ViewBuilder private var pane: some View {
      if let category = shown {
        Group {
          if category.isWide {
            category.content
          } else {
            VStack(alignment: .leading, spacing: 0) {
              // As the titles of the window's own pages (Usage, Automations).
              Text(category.title)
                .font(.largeTitle.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, SettingsPageMetrics.formInset)
                .padding(.top, Theme.Spacing.large)
              category.content
            }
            .frame(maxWidth: SettingsPageMetrics.columnWidth)
          }
        }
        .revealsSettingsRows($reveal)
        // The panes are grouped forms; the theme's canvas shows behind their groups.
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .id(category.id)
      }
    }
  }

  /// The Settings page's sizes.
  enum SettingsPageMetrics {
    /// The widest a form pane's column gets, so its rows stay readable in a wide window.
    static let columnWidth: CGFloat = 680
    /// A grouped form's own leading inset on the Mac, which the pane's heading lines up with.
    static let formInset: CGFloat = 20
  }

  /// The page's sidebar, drawn as the session sidebar is: a panel of glass at the window's
  /// leading edge, reaching under the title bar, with the theme's selection behind the shown row.
  private struct SettingsPageSidebar: View {
    let categories: [SettingsPageCategory]
    let shownID: String?
    let select: @MainActor (String) -> Void
    let back: @MainActor () -> Void
    let search: SettingsSearchConfiguration?
    let pick: @MainActor (SettingsSearchEntry) -> Void
    let beginSearch: @MainActor () -> Void
    @Environment(\.locale) private var locale
    @State private var query = ""
    @State private var searchFocus = 0

    var body: some View {
      let activeQuery = search == nil ? "" : query
      let results =
        activeQuery.isEmpty
        ? [] : SettingsSearchIndex.results(activeQuery, in: search?.entries ?? [])
      let rows: [MacSettingsNavigation.Row] =
        activeQuery.isEmpty
        ? categories.map { .category($0.id, symbol: $0.systemImage) }
        : results.map(MacSettingsNavigation.Row.result)
      MacSettingsNavigation(
        rows: rows, query: activeQuery, shownCategory: shownID, back: back,
        search: search.map { _ in
          MacSearchField(
            text: $query, placeholder: String(localized: "Search Settings", locale: locale),
            identifier: "settings-search",
            focusToken: searchFocus, submit: { if let first = results.first { open(first) } })
        }
      ) { row in
        switch row {
        case .category(let id, _): select(id)
        case .result(let entry): open(entry)
        }
      }
      .onChange(of: query.isEmpty) { _, empty in
        if !empty { beginSearch() }
      }
      .task(id: query.isEmpty) {
        guard !query.isEmpty, !Task.isCancelled else { return }
        await search?.loadServerPanes()
      }
      .task(id: search?.focusRequest.wrappedValue) {
        guard let request = search?.focusRequest, request.wrappedValue else { return }
        searchFocus += 1
        request.wrappedValue = false
      }
      .frame(width: AppShellMetrics.sidebarIdealWidth)
      .frame(maxHeight: .infinity)
      .background {
        // Only the panel reaches under the title bar; its rows start below it.
        Color.clear
          .glassSurface(in: RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous))
          .padding(.top, Theme.Spacing.small)
          .ignoresSafeArea(.container, edges: .top)
      }
      .padding([.horizontal, .bottom], Theme.Spacing.small)
    }

    private func open(_ entry: SettingsSearchEntry) {
      query = ""
      pick(entry)
    }
  }
#endif
