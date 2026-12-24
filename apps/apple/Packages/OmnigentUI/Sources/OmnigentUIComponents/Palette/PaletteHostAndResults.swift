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
      #if os(macOS)
        guard let view, unsafe view.window != nil else { return false }
        return !view.isHiddenOrHasHiddenAncestor
      #else
        guard view?.window != nil else { return false }
        var ancestor = view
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

// MARK: - MacPaletteResults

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
  private var results: PaletteResultList?
  private var entriesByID: [String: PaletteEntry] = [:]
  private var selectionColor: NativeColor = .clear

  var view: NativeView { list }

  init() {
    #if os(macOS)
      list = NativeListView(style: .plain, scrolls: true, rowHeight: .automatic(estimated: 44))
      list.setContentHuggingPriority(.defaultLow, for: .vertical)
      list.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
      list.setContentHuggingPriority(.defaultLow, for: .horizontal)
      list.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    #else
      list = NativeListView(style: .plain, scrolls: true, rowHeight: .automatic(estimated: 56))
      list.setContentHuggingPriority(.defaultLow, for: .vertical)
      list.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    #endif
    list.acceptsFirstResponder = false
    list.floatsGroupRows = true
    list.selectionMode = .none
    list.highlightStyle = .none
    list.reuseID = {
      if case .status = $0 { return "palette-status" }
      return "palette-result"
    }
    configurePlatform()
  }

  private func configurePlatform() {
    #if os(macOS)
      list.tableView.setAccessibilityIdentifier("palette-results")
      list.makeRow = { key in
        key == "palette-status" ? MacPaletteStatusCell() : MacPaletteResultCell()
      }
      list.configureRow = { [weak self] view, row, _ in
        guard let self else { return }
        switch row {
        case .entry(let id):
          guard let cell = view as? MacPaletteResultCell, let entry = entriesByID[id] else { return }
          configureMacCell(cell, entry)
        case .status:
          guard let cell = view as? MacPaletteStatusCell, let status = results?.status else {
            return
          }
          cell.show(status)
        }
      }
    #else
      list.tableView.backgroundColor = .clear
      list.tableView.accessibilityIdentifier = "palette-results"
      list.tableView.selectionFollowsFocus = false
      list.activationPolicy = .singleClick
      list.canSelect = { [weak self] row in
        guard case .entry(let id) = row else { return false }
        return self?.entriesByID[id]?.isEnabled == true
      }
      list.onActivate = { [weak self] row, _ in
        if case .entry(let id) = row { _ = self?.activateEntry(id) }
      }
      list.makeUIKitCell = { _, key in
        if key == "palette-status" {
          return MobilePaletteStatusCell(style: .default, reuseIdentifier: key)
        }
        return MobilePaletteCell(style: .default, reuseIdentifier: key)
      }
      list.configureUIKitCell = { [weak self] cell, row, _ in
        guard let self else { return }
        cell.selectionStyle = .none
        switch row {
        case .entry(let id):
          guard let cell = cell as? MobilePaletteCell, let entry = entriesByID[id], let results
          else { return }
          cell.show(entry, highlighted: results.highlighted(entry)) { [weak self] in
            self?.activateEntry(id) ?? false
          }
          cell.mark(results.selection == entry.id, color: selectionColor)
        case .status:
          guard let cell = cell as? MobilePaletteStatusCell, let status = results?.status else {
            return
          }
          cell.show(status)
        }
      }
    #endif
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
    #if os(macOS)
      (view as? MacPaletteResultCell)?.mark(selected, color: selectionColor)
    #else
      (view as? MobilePaletteCell)?.mark(selected, color: selectionColor)
    #endif
  }

  #if os(macOS)
    private func configureMacCell(_ cell: MacPaletteResultCell, _ entry: PaletteEntry) {
      guard let results else { return }
      cell.show(entry, highlighted: results.highlighted(entry))
      cell.mark(entry.id == results.selection, color: selectionColor)
      cell.activate = { [weak self] id in _ = self?.activateEntry(id) }
    }
  #endif
}

#if os(macOS)
  @MainActor
  final class MacPaletteTable {
    private let list = PaletteResultsList()
    var scroll: NSView { list.view }

    func update(_ next: PaletteResultList, environment: NativeViewContext) {
      list.update(next, color: ThemeColor.selection.resolve(in: environment))
    }
  }
#else
  final class MobilePaletteController: UIViewController {
    let list = PaletteResultsList()

    init(style: UITableView.Style = .plain) {
      super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
      view = list.view
    }

    func update(_ next: PaletteResultList, color: UIColor) {
      loadViewIfNeeded()
      list.update(next, color: color)
    }
  }
#endif
