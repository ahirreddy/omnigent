#if os(macOS)
  public import AppKit
  public import OmnigentPlatform

  /// A lazily built sidebar destination and its live pane.
  public struct SettingsPageCategory: Identifiable {
    /// The category title used as the sidebar selection key.
    public let id: String
    /// System symbol shown beside the category.
    public let systemImage: String
    /// Split panes fill the column. Forms are kept to a readable width.
    public let isWide: Bool
    fileprivate let make: @MainActor (NativeViewContext) -> NSView
    fileprivate let update: @MainActor (NSView, NativeViewContext) -> Void
    /// The text displayed in the sidebar.
    public var title: String { id }
    /// Creates the category pane using a default window context.
    public var content: NSView { make(.init()) }
    /// Uses an existing view as this category's content.
    public init(_ title: String, systemImage: String, isWide: Bool = false, content: NSView) {
      self.init(title, systemImage: systemImage, isWide: isWide) { content }
    }
    /// Builds the pane on demand from the supplied factory.
    public init(
      _ title: String, systemImage: String, isWide: Bool = false,
      content: @escaping @MainActor () -> NSView
    ) {
      self.init(
        title, systemImage: systemImage, isWide: isWide, make: { _ in content() },
        update: { _, _ in })
    }
    /// Provides separate callbacks to create and refresh a context-aware pane.
    public init(
      _ title: String, systemImage: String, isWide: Bool = false,
      make: @escaping @MainActor (NativeViewContext) -> NSView,
      update: @escaping @MainActor (NSView, NativeViewContext) -> Void
    ) {
      (id, self.systemImage, self.isWide, self.make, self.update) = (
        title, systemImage, isWide, make, update
      )
    }
  }

  /// The window's categories, search and selected Settings pane.
  public struct SettingsPage: SettingsContent {
    fileprivate let categories: [SettingsPageCategory]
    fileprivate let selection: NativeValue<String>
    fileprivate let back: @MainActor () -> Void
    fileprivate let search: SettingsSearchConfiguration?
    /// Binds the sidebar selection, optional search and back action to these categories.
    public init(
      categories: [SettingsPageCategory], selection: NativeValue<String>,
      search: SettingsSearchConfiguration? = nil, back: @escaping @MainActor () -> Void
    ) {
      (self.categories, self.selection, self.search, self.back) = (
        categories, selection, search, back
      )
    }
    /// Creates the settings sidebar and its selected pane.
    public func makeView(in context: NativeViewContext = .init()) -> NSView {
      SettingsPageView(self, in: context)
    }
    /// Updates the categories and selection in the existing settings window.
    public func update(_ view: NSView, in context: NativeViewContext) {
      (view as? SettingsPageView)?.apply(self, in: context)
    }
  }

  enum SettingsPageMetrics {
    static let columnWidth: CGFloat = 680
    static let formInset: CGFloat = 20
  }

  private final class SettingsPageView: NativeLayoutView {
    private var page: SettingsPage
    private var ctx: NativeViewContext
    private let canvas: ThemeBackdrop
    private let glass: ThemeBackdrop
    private let title = NativeLabel("", lines: 1)
    private let sidebar = MacSettingsSidebarView(frame: .zero)
    private var pane: NSView?
    private var categoryID: String?
    private let selection = NativeObservation()
    private let focusRequest = NativeObservation()
    private var query = ""
    private var searchFocus = 0
    private var load: Task<Void, Never>?
    private let request: NativeValue<SettingsReveal?> = .local(nil)
    private lazy var reveal = NativeSettingsReveal(request: request)

    init(_ page: SettingsPage, in ctx: NativeViewContext) {
      (self.page, self.ctx) = (page, ctx)
      canvas = ThemeBackdrop(.canvas, in: ctx)
      glass = ThemeBackdrop(.glass(), in: ctx, radius: Theme.Radius.large)
      super.init(frame: .zero)
      identify("settings-page")
      (title.font, title.isHeading) = (ctx.font(.largeTitle, weight: .semibold), true)
      for view in [canvas, glass, title, sidebar] { addSubview(view) }
      reveal.changed = { [weak self] in self?.showPane() }
      apply(page, in: ctx)
    }
    deinit { load?.cancel() }

    private var shown: SettingsPageCategory? {
      page.categories.first { $0.id == page.selection.value } ?? page.categories.first
    }

    func apply(_ next: SettingsPage, in ctx: NativeViewContext) {
      (page, self.ctx) = (next, ctx.setting(\.presentationAnchor, self))
      canvas.configure(.canvas, in: ctx)
      glass.configure(.glass(), in: ctx, radius: Theme.Radius.large)
      selection.bind(
        { next.selection.value },
        update: { [weak self] _ in
          self?.showPane()
          self?.showSidebar()
        })
      focusRequest.bind(
        { next.search?.focusRequest.value == true },
        update: { [weak self] focus in
          guard let self, focus else { return }
          searchFocus += 1
          next.search?.focusRequest.value = false
          showSidebar()
        })
    }

    private func showPane() {
      let dest = shown
      if dest?.id != categoryID {
        pane?.removeFromSuperview()
        (pane, categoryID) = (nil, dest?.id)
      }
      (title.isHidden, title.value) = (dest?.isWide != false, dest?.title ?? "")
      guard let dest else { return }
      var values = ctx
      reveal.update(&values)
      if let pane {
        dest.update(pane, values)
      } else {
        let next = dest.make(values)
        pane = next
        addSubview(next)
      }
      needsLayout = true
      if let pane { reveal.reveal(in: pane) }
    }

    private func showSidebar() {
      let active = page.search == nil ? "" : query
      let results =
        active.isEmpty ? [] : SettingsSearchIndex.results(active, in: page.search?.entries ?? [])
      let rows: [MacSettingsNavRow] =
        active.isEmpty
        ? page.categories.map { .category($0.id, symbol: $0.systemImage) }
        : results.map(MacSettingsNavRow.result)
      let field = page.search.map { _ in
        MacSearchField(
          text: NativeValue(
            { [weak self] in self?.query ?? "" }, { [weak self] in self?.search($0) }),
          placeholder: String(localized: "Search Settings", locale: ctx.locale),
          identifier: "settings-search", focusToken: searchFocus,
          submit: { [weak self] in if let first = results.first { self?.open(first) } })
      }
      sidebar.apply(
        rows: rows, query: active, shownCategory: shown?.id, back: page.back, search: field, in: ctx
      ) { [weak self] row in
        guard let self else { return }
        switch row {
        case .category(let id, _):
          guard page.selection.value != id else { return }
          (request.value, page.selection.value) = (nil, id)
          showPane()
          showSidebar()
        case .result(let entry): open(entry)
        }
      }
    }

    private func search(_ text: String) {
      guard query != text else { return }
      let starting = query.isEmpty && !text.isEmpty
      query = text
      if text.isEmpty { load?.cancel() }
      if starting {
        if request.value != nil {
          request.value = nil
          showPane()
        }
        load?.cancel()
        load = Task { [weak self, search = page.search] in
          await search?.loadServerPanes()
          if !Task.isCancelled { self?.showSidebar() }
        }
      }
      showSidebar()
    }

    private func open(_ entry: SettingsSearchEntry) {
      query = ""
      load?.cancel()
      switch entry.target {
      case .category(let category): page.selection.value = category
      case .serverPane(let pane): page.search?.openServerPane(pane)
      case .shortcut:
        showSidebar()
        KeyboardShortcutsSheet().present(in: ctx)
        return
      }
      request.value = entry.anchor.map { SettingsReveal(anchor: $0) }
      showSidebar()
      showPane()
    }

    override func arrange(in rect: CGRect) {
      canvas.place(in: rect)
      let (gap, top) = (Theme.Spacing.small, max(rect.minY, safeAreaRect.minY))
      let (height, left) = (max(0, rect.maxY - top), ctx.isRightToLeft)
      let width = min(AppShellMetrics.sidebarIdealWidth, rect.width * 0.45)
      let side = left ? rect.maxX - width - gap : rect.minX + gap
      glass.place(x: side, y: rect.minY + gap, width: width, height: max(0, rect.height - 2 * gap))
      sidebar.place(x: side, y: top, width: width, height: max(0, height - gap))
      let remaining = max(0, rect.width - width - 2 * gap)
      let column = title.isHidden ? remaining : min(remaining, SettingsPageMetrics.columnWidth)
      let start = floor((left ? rect.minX : rect.maxX - remaining) + (remaining - column) / 2)
      var offset = top
      if !title.isHidden {
        let inset = SettingsPageMetrics.formInset
        offset += Theme.Spacing.large
        title.place(
          x: start + inset, y: offset, width: max(0, column - 2 * inset),
          height: ceil(title.intrinsicContentSize.height))
        offset = title.frame.maxY
      }
      pane?.place(x: start, y: offset, width: column, height: max(0, rect.maxY - offset))
    }
  }
#endif
