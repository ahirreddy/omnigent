import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// An action a visible page contributes to QuickPick, using the handler from its own control.
public struct PagePaletteAction {
  let id: String
  let title: String
  let symbol: String
  let detail: String
  let keywords: [String]
  let isEnabled: Bool
  let run: @MainActor () -> Void

  /// Creates an action with a stable identifier within its page.
  public init(
    _ id: String, _ title: String, symbol: String, detail: String = "", keywords: [String] = [],
    enabled: Bool = true, run: @escaping @MainActor () -> Void
  ) {
    self.id = id
    self.title = title
    self.symbol = symbol
    self.detail = detail
    self.keywords = keywords
    isEnabled = enabled
    self.run = run
  }

  func entry(source: UUID, session: String? = nil) -> PaletteEntry {
    PaletteEntry(
      id: "page-\(source)-\(id)", title: title, detail: detail, symbol: symbol,
      isEnabled: isEnabled, keywords: keywords,
      target: session.map { .sessionCommand(source: source, session: $0, id: id) }
        ?? .pageCommand(source: source, id: id))
  }
}

/// Holds the latest view's handlers. Only an open palette asks for its list.
final class PagePaletteSource: Equatable {
  let id = UUID()
  var actions: @MainActor () -> [PagePaletteAction] = { [] }

  var sessionActions: (@MainActor (String) -> [PagePaletteAction])?

  nonisolated static func == (lhs: PagePaletteSource, rhs: PagePaletteSource) -> Bool {
    lhs === rhs
  }
}

/// The sources physically mounted in this window. A closed or hidden page loses its actions.
final class PagePaletteSources {
  private var providers: [PagePaletteSource] = []
  private var pages: [Page] = []
  var windowSessions: PagePaletteSource?

  private struct Page {
    weak var view: NativeView?
    let source: PagePaletteSource

    var isVisible: Bool {
      guard let view, view.isAttachedToWindow else { return false }
      #if os(macOS)
        return !view.isHiddenOrHasHiddenAncestor
      #else
        var ancestor: UIView? = view
        while let current = ancestor {
          if current.isHidden || current.alpha == 0 { return false }
          ancestor = current.superview
        }
        return true
      #endif
    }
  }

  var visible: [PagePaletteSource] {
    get {
      pages.removeAll { $0.view == nil }
      return providers + pages.filter(\.isVisible).map(\.source)
        + [windowSessions].compactMap { $0 }
    }
    set { providers = newValue }
  }

  func update(_ view: NativeView, actions: (@MainActor () -> [PagePaletteAction])?) {
    pages.removeAll { $0.view == nil || ($0.view === view && actions == nil) }
    guard let actions else { return }
    if let page = pages.first(where: { $0.view === view }) {
      page.source.actions = actions
    } else {
      let source = PagePaletteSource()
      source.actions = actions
      pages.append(Page(view: view, source: source))
    }
  }

  func entries(for state: PaletteViewState) -> [PaletteEntry] {
    guard state.quickPickAvailable, state.usesFuzzySearch else { return [] }
    return visible.flatMap { source in source.actions().map { $0.entry(source: source.id) } }
  }

  func sessionEntries(_ session: String, state: PaletteViewState) -> [PaletteEntry] {
    guard state.quickPickAvailable, state.usesFuzzySearch else { return [] }
    return visible.flatMap { source in
      (source.sessionActions?(session) ?? []).map { $0.entry(source: source.id, session: session) }
    }
  }

  /// Resolve again after the sheet closes, in case the row, its permission or its target changed.
  func perform(source: UUID, id: String, state: PaletteViewState, session: String? = nil) {
    guard state.quickPickAvailable, state.usesFuzzySearch,
      let provider = visible.first(where: { $0.id == source })
    else { return }
    let offered = session.map { provider.sessionActions?($0) ?? [] } ?? provider.actions()
    guard let action = offered.first(where: { $0.id == id }),
      action.isEnabled
    else { return }
    action.run()
  }
}

extension NativeViewContext {
  var pagePaletteSources: PagePaletteSources? {
    get { self[PaletteSourceKey.self] }
    set { self[PaletteSourceKey.self] = newValue }
  }

  private enum PaletteSourceKey: NativeContextKey {
    static let defaultValue: PagePaletteSources? = nil
  }

  /// Offers actions while the view is mounted in the active pane. Capture view owners weakly.
  public func pagePaletteActions(
    on view: NativeView, _ actions: @escaping @MainActor () -> [PagePaletteAction]
  ) {
    let active = isActiveTabPane && !isTabContentHidden
    pagePaletteSources?.update(view, actions: active ? actions : nil)
  }
}

// MARK: - SessionPaletteHost

extension NativeViewContext {
  /// Offers session actions throughout a window, even when its sidebar is hidden.
  public func sessionPaletteActions(
    state: @escaping @MainActor () -> SidebarViewState,
    actions: SidebarActions, row: @escaping @MainActor (String) -> SidebarRowContent?
  ) {
    guard let sources = pagePaletteSources else { return }
    let host = SessionPaletteHost(
      state: state, actions: actions, row: row, context: setting(\.pagePaletteSources, nil))
    let source = sources.windowSessions ?? PagePaletteSource()
    source.sessionActions = host.commands
    sources.windowSessions = source
  }
}

private final class SessionPaletteHost {
  let state: @MainActor () -> SidebarViewState
  let actions: SidebarActions
  let row: @MainActor (String) -> SidebarRowContent?
  private let context: NativeViewContext
  private var renaming: SessionSummary?
  private var renameText = ""
  private var deleting: SessionSummary?
  private var leaving: SessionSummary?
  private var stopping: SessionSummary?
  private var projectPrompt: ProjectPrompt?
  private var projectName = ""

  init(
    state: @escaping @MainActor () -> SidebarViewState, actions: SidebarActions,
    row: @escaping @MainActor (String) -> SidebarRowContent?, context: NativeViewContext
  ) {
    self.state = state
    self.actions = actions
    self.row = row
    self.context = context
  }

  /// The sheet retains these values through dismissal, even if the sidebar gets a new model.
  private func value<Value>(_ field: ReferenceWritableKeyPath<SessionPaletteHost, Value>)
    -> NativeValue<Value>
  {
    NativeValue(get: { self[keyPath: field] }, set: { self[keyPath: field] = $0 })
  }

  private func presentSession() {
    let info = [deleting, stopping].compactMap { $0 }.reduce(into: [String: SessionRowInfo]()) {
      $0[$1.id] = row($1.id)?.info
    }
    SessionDialogs(
      renaming: value(\.renaming), renameText: value(\.renameText),
      confirmingDelete: value(\.deleting),
      confirmingBulkDelete: .constant([]), confirmingLeave: value(\.leaving),
      confirmingStop: value(\.stopping),
      rowInfo: info, actions: actions.sessions, deletedMany: {}
    ).present(in: context)
  }

  private func presentProject() {
    ProjectDialogs(
      prompt: value(\.projectPrompt), name: value(\.projectName),
      confirmingDelete: .constant(nil), actions: actions
    ).present(in: context)
  }

  func commands(_ id: String) -> [PagePaletteAction] {
    guard let row = row(id) else { return [] }
    let state = state()
    guard state.nestedDrafts[id] == nil else { return [] }
    let session = row.session
    let menu = SessionRowMenu(
      session: session, isUnread: row.isUnread, isShared: row.info.isShared,
      pinLimitReached: state.pinnedCount >= state.pinLimit, projects: state.filingProjects,
      actions: actions.sessions,
      rename: { [self] in
        renameText = session.title
        renaming = session
        presentSession()
      },
      confirmDelete: {
        self.deleting = session
        self.presentSession()
      },
      confirmLeave: {
        self.leaving = session
        self.presentSession()
      },
      confirmStop: {
        self.stopping = session
        self.presentSession()
      },
      project: state.filingProjects.first {
        $0.sessionIds.contains(id)
          || (row.info.projectID != nil && row.info.projectID == $0.projectID)
          || (row.info.projectID == nil && row.info.projectLabel == $0.name)
      },
      newProject: actions.createProject.map { _ in
        { [self] in
          projectName = ""
          projectPrompt = .create(moving: session)
          presentProject()
        }
      },
      shareUnavailableReason: actions.sessions.shareUnavailableReason)
    return menu.paletteActions(ownerIsUnknown: row.info.ownerIsUnknown)
  }
}

// MARK: - PaletteResultsList

private enum PaletteListSectionID: Hashable {
  case group(Int, String)
  case status
}

private enum PaletteListRowID: Hashable {
  case entry(String)
  case status
}

/// Cross-platform palette results list backed by ``NativeListView``.
@MainActor
final class PaletteResultsList {
  private let list: NativeListView<PaletteListSectionID, PaletteListRowID>
  private let measureResult = PaletteResultRowView(frame: .zero)
  private let measureStatus = PaletteStatusRowView(frame: .zero)
  private var results: PaletteResultList?
  private var entriesByID: [String: PaletteEntry] = [:]
  private var selectionColor: NativeColor = .clear

  var view: NativeView { list }

  init() {
    list = NativeListView(style: .plain, scrolls: true, rowHeight: .fixed(44))
    list.acceptsFirstResponder = false
    list.floatsGroupRows = true
    list.selectionMode = .none
    list.highlightStyle = .none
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
    list.reuseID = {
      if case .status = $0 { return "palette-status" }
      return "palette-result"
    }
    list.rowHeight = .measured(estimated: 48) { [weak self] row, width in
      self?.measureHeight(for: row, width: width) ?? 48
    }
    list.makeRow = { key in
      key == "palette-status"
        ? PaletteStatusRowView(frame: .zero) : PaletteResultRowView(frame: .zero)
    }
    list.configureRow = { [weak self] view, row, _ in
      self?.configure(view, for: row)
    }
  }

  func update(_ next: PaletteResultList, color: NativeColor) {
    let previous = results
    let colorChanged = selectionColor != color
    selectionColor = color
    results = next
    entriesByID = Dictionary(
      next.sections.flatMap(\.entries).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

    let sectionsChanged = previous?.sections != next.sections
    let statusPresenceChanged = (previous?.status == nil) != (next.status == nil)

    if previous == nil || sectionsChanged || statusPresenceChanged {
      list.apply(sections: buildSections(for: next), forceReload: previous == nil || sectionsChanged)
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

  private func buildSections(for list: PaletteResultList)
    -> [NativeListSection<PaletteListSectionID, PaletteListRowID>]
  {
    var sections = list.sections.enumerated().map { index, section in
      NativeListSection<PaletteListSectionID, PaletteListRowID>(
        id: .group(index, section.title), header: .title(section.title),
        rows: section.entries.map { .entry($0.id) })
    }
    if list.status != nil {
      sections.append(NativeListSection(id: .status, rows: [.status]))
    }
    return sections
  }

  @discardableResult
  private func activateEntry(_ id: String) -> Bool {
    guard let entry = entriesByID[id], entry.isEnabled, let results else { return false }
    results.activate(entry)
    return true
  }

  private func markSelection(_ id: String?, selected: Bool) {
    guard let id, let view = list.visibleRowView(for: .entry(id)) else { return }
    (view as? PaletteResultRowView)?.mark(selected, color: selectionColor)
  }
}
