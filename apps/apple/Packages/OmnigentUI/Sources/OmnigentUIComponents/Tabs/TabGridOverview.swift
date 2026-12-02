#if os(iOS)
  import SwiftUI
  import UIKit

  /// The window presents this overview above the tab pages. The collection keeps the card zoom.
  struct TabGridOverview: UIViewControllerRepresentable {
    let state: TabsState
    let actions: TabActions
    let dismiss: @MainActor () -> Void

    func makeUIViewController(context: Context) -> MobileTabOverviewController {
      MobileTabOverviewController()
    }

    func updateUIViewController(_ controller: MobileTabOverviewController, context: Context) {
      controller.show(self, environment: context.environment)
    }

    @discardableResult
    func move(_ source: String, onto target: String) -> Bool {
      state.reorder(source, onto: target, using: actions)
    }
  }

  final class MobileTabOverviewController: UIViewController {
    private let grid = MobileTabGridController(collectionViewLayout: MobileTabGridLayout())
    private let bars = MobileTabOverviewBars()
    private var searchCoordinator: SearchField.Coordinator?
    private var presentation: TabGridOverview?
    private var environment = EnvironmentValues()
    private var searchIndex = TabOverviewSearchIndex()
    private var query = ""
    private var matches: [TabItemState] = []
    private var isClosing = false

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = .systemGroupedBackground
      view.accessibilityIdentifier = "tab-overview-sheet"
      view.accessibilityContainerType = .semanticGroup
      let search = SearchField(
        "Search tabs",
        text: Binding(
          get: { [weak self] in self?.query ?? "" },
          set: { [weak self] in self?.search($0) }), identifier: "tab-overview-search",
        submit: { [weak self] in self?.submit() })
      let coordinator = search.makeCoordinator()
      searchCoordinator = coordinator
      addChild(grid)
      bars.install(
        in: view, collection: grid.view, search: search.makeTextField(delegate: coordinator),
        actions: .init(
          newTab: { [weak self] in self?.newTab() }, done: { [weak self] in self?.done() },
          reopen: { [weak self] in self?.reopen() }))
      grid.didMove(toParent: self)
    }

    func show(_ next: TabGridOverview, environment: EnvironmentValues) {
      loadViewIfNeeded()
      let changed = presentation?.state.tabs != next.state.tabs
      self.environment = environment
      presentation = next
      if changed {
        searchIndex.replaceTabs(next.state.tabs)
        matches = searchIndex.matches(query)
      }
      refresh(next)
    }

    private func search(_ query: String) {
      guard query != self.query, let presentation else { return }
      self.query = query
      matches = searchIndex.matches(query)
      refresh(presentation)
    }

    private func refresh(_ next: TabGridOverview) {
      grid.update(
        MobileTabGrid(
          state: next.state, matches: matches, actions: next.actions,
          open: { [weak self] in self?.open($0) }, move: next.move),
        environment: environment)
      bars.update(
        query: query, total: next.state.tabs.count, matches: matches.count,
        canReopen: next.actions.reopenClosed != nil && !next.state.recentlyClosed.isEmpty,
        environment: environment)
    }

    private func submit() {
      guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        let first = matches.first
      else { return }
      open(first.id)
    }

    private func done() {
      open(presentation?.state.selectedID ?? presentation?.state.tabs.first?.id)
    }

    private func open(_ tabID: String?) {
      guard !isClosing, let presentation else { return }
      isClosing = true
      guard let tabID, grid.tabs[tabID] != nil else {
        presentation.dismiss()
        return
      }
      if tabID != presentation.state.selectedID { presentation.actions.select(tabID) }
      grid.zoom(id: tabID, opening: false, completion: presentation.dismiss)
    }

    private func newTab() {
      guard !isClosing, let presentation else { return }
      isClosing = true
      presentation.actions.newTab()
      presentation.dismiss()
    }

    private func reopen() {
      guard !isClosing, let presentation, !presentation.state.recentlyClosed.isEmpty,
        let reopen = presentation.actions.reopenClosed
      else { return }
      isClosing = true
      reopen()
      presentation.dismiss()
    }
  }
#endif
