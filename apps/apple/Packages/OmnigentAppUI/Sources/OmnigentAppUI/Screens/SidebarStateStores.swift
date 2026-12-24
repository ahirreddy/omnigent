import Foundation
import OSLog
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// MARK: - Saved Views

@Observable
final class SidebarSavedViewStore {
  static let shared = SidebarSavedViewStore()
  let defaults: UserDefaults
  private var revision = 0
  @ObservationIgnored private var loaded: [String: [SidebarSavedView]] = [:]
  @ObservationIgnored private var choices: [String: SidebarSessionFilters] = [:]

  init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  func views(_ account: String) -> [SidebarSavedView] {
    _ = revision
    if let saved = loaded[account] { return saved }
    let saved = (try? records(account).compactMap(decode)) ?? []
    loaded[account] = saved
    return saved
  }

  func filters(_ account: String) -> SidebarSessionFilters {
    _ = revision
    if let current = choices[account] { return current }
    let current =
      defaults.data(forKey: filterKey(account)).flatMap {
        try? JSONDecoder().decode(SidebarSessionFilters.self, from: $0)
      } ?? SidebarSessionFilters()
    choices[account] = current
    return current
  }

  func choose(_ filters: SidebarSessionFilters, in account: String) {
    guard self.filters(account) != filters, let data = try? JSONEncoder().encode(filters) else {
      return
    }
    defaults.set(data, forKey: filterKey(account))
    choices[account] = filters
    revision += 1
  }

  func problem(_ name: String, in account: String) -> String? {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return "Enter a name for this view." }
    guard name.count <= 40 else { return "Use a name with 40 characters or fewer." }
    guard let records = try? records(account) else {
      return "The saved views on this device couldn’t be read."
    }
    guard records.count < 20 else { return "This account already has 20 saved views." }
    return views(account).contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
      ? "A view with that name already exists." : nil
  }

  @discardableResult
  func save(_ view: SidebarSavedView, in account: String, at index: Int? = nil) -> Bool {
    guard problem(view.name, in: account) == nil, var records = try? records(account) else {
      return false
    }
    var view = view
    view.name = view.name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let data = try? JSONEncoder().encode(view) else { return false }
    records.insert(data, at: min(index ?? records.count, records.count))
    write(records, in: account)
    return true
  }

  func delete(_ id: String, in account: String) -> Int? {
    guard var records = try? records(account),
      let index = records.firstIndex(where: { decode($0)?.id == id })
    else { return nil }
    records.remove(at: index)
    write(records, in: account)
    return index
  }

  private func decode(_ data: Data) -> SidebarSavedView? {
    try? JSONDecoder().decode(SidebarSavedView.self, from: data)
  }

  private func key(_ account: String) -> String { "OmnigentSidebarSavedViews.\(account)" }
  private func filterKey(_ account: String) -> String { "OmnigentSidebarFilters.\(account)" }

  private func records(_ account: String) throws -> [Data] {
    guard let raw = defaults.object(forKey: key(account)) else { return [] }
    guard let rows = raw as? [Data] else { throw CocoaError(.coderReadCorrupt) }
    return rows
  }

  private func write(_ records: [Data], in account: String) {
    defaults.set(records, forKey: key(account))
    loaded[account] = records.compactMap(decode)
    revision += 1
  }
}

struct DeletedSidebarView {
  let account: String
  let view: SidebarSavedView
  let index: Int
}

extension ConnectedServerView {
  var savedViewUndo: UndoBanner? {
    guard let removed = sidebarModel.deletedView, removed.account == savedViewAccount else {
      return nil
    }
    return UndoBanner(id: removed.view.id, kind: .deletedView(removed.view.name))
  }

  var savedViewAccount: String? {
    connection.pages?.offered?.sidebarSavedViews == true
      ? connection.connectedServer?.accountId : nil
  }

  var savedFilters: SidebarSessionFilters {
    savedViewAccount.map(sidebarModel.savedViews.filters) ?? SidebarSessionFilters()
  }

  func applySidebarFilters(to state: inout SidebarViewState) {
    guard let account = savedViewAccount else { return }
    let store = sidebarModel.savedViews
    state.savedViews = store.views(account)
    state.savedFilters = store.filters(account)
    guard state.savedFilters != SidebarSessionFilters() else { return }
    state.list.sessions = state.savedFilters.matching(state, keeping: session.tabs.currentSessionID)
  }

  var savedViewActions: SidebarSavedViewActions? {
    guard let account = savedViewAccount else { return nil }
    let model = sidebarModel
    let store = model.savedViews
    return SidebarSavedViewActions(
      choose: { if savedViewAccount == account { store.choose($0, in: account) } },
      save: {
        guard savedViewAccount == account else { return }
        model.savedViewName = ""
        model.namingViewFor = account
      },
      apply: { id in
        guard savedViewAccount == account,
          let view = store.views(account).first(where: { $0.id == id })
        else { return }
        store.choose(view.filters, in: account)
        setDisplay(view.display)
      },
      delete: { id in
        guard savedViewAccount == account,
          let view = store.views(account).first(where: { $0.id == id }),
          let index = store.delete(id, in: account)
        else { return }
        model.undo = nil
        model.deletedView = DeletedSidebarView(account: account, view: view, index: index)
      })
  }
}

struct SidebarSavedViewPrompt: PageContent {
  let model: SidebarModel
  let account: String

  func makeView(in context: NativeViewContext) -> NativeView {
    let form = SavedNameForm(self, in: context)
    update(form, in: context)
    return form
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    guard let form = view as? SavedNameForm else { return }
    let problem = model.savedViews.problem(model.savedViewName, in: account)
    form.save.isEnabled = context.isEnabled && problem == nil
    form.message.content =
      model.savedViewName.isEmpty
      ? nil
      : problem.map {
        contentLabel($0, font: context.font(.caption1), color: .secondaryText)
      }
  }

  fileprivate func save() {
    guard model.namingViewFor == account else { return }
    let settings = SidebarSavedView(
      name: model.savedViewName, display: model.display, filters: model.savedViews.filters(account))
    if model.savedViews.save(settings, in: account) { model.namingViewFor = nil }
  }
}

private final class SavedNameForm: NativeSlot {
  let message = NativeSlot()
  let save: ContentAction

  init(_ prompt: SidebarSavedViewPrompt, in context: NativeViewContext) {
    save = ContentAction("Save", in: context, action: prompt.save)
    super.init(frame: .zero)
    let body = NativeStack(spacing: 12, insets: .init(16))
    let field = ContentField("View name", text: prompt.model.binding(\.savedViewName), in: context)
    field.onSubmit = prompt.save
    field.field.identify("sidebar-saved-view-name")
    body.append(field)
    body.append(message)
    body.appendSpace()
    let controls = NativeStack(.horizontal, spacing: 12, alignment: .center)
    controls.appendSpace()
    let cancel = ContentAction("Cancel", in: context) { prompt.model.namingViewFor = nil }
    save.identify("sidebar-saved-view-confirm")
    #if os(macOS)
      for action in [cancel, save] {
        action.isBordered = true
        action.bezelStyle = .push
      }
      cancel.keyEquivalent = "\u{1b}"
      save.keyEquivalent = "\r"
    #endif
    controls.append(cancel)
    controls.append(save)
    body.append(controls)
    content = body
    attachmentDidChange = { [weak field] attached in
      if attached { Task { @MainActor [weak field] in field?.focus() } }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}

/// The sidebar's display options, kept across launches under the web's key.
enum SidebarDisplayDefaults {
  static let key = "omnigent:sidebar-view"

  /// The saved options, or the defaults.
  static func load(_ defaults: UserDefaults = .standard) -> SessionDisplayOptions {
    guard let data = defaults.data(forKey: key) else { return SessionDisplayOptions() }
    do {
      return try JSONDecoder().decode(SessionDisplayOptions.self, from: data)
    } catch {
      // Options saved by an older build that no longer decode fall back to the defaults.
      defaults.removeObject(forKey: key)
      return SessionDisplayOptions()
    }
  }

  /// Saves `options`.
  static func save(
    _ options: SessionDisplayOptions, _ defaults: UserDefaults = .standard,
    encode: (SessionDisplayOptions) throws -> Data = { try JSONEncoder().encode($0) }
  ) {
    do {
      defaults.set(try encode(options), forKey: key)
    } catch {
      // The last saved options stay; the choice lasts until the window closes.
      Logger(subsystem: "ai.omnigent.app", category: "sidebar").error(
        "Could not encode the sidebar display options: \(String(describing: error), privacy: .public)"
      )
    }
  }
}

extension SessionDisplayOptions {
  /// A copy showing `show`.
  func with(show: SessionShowScope) -> Self {
    var copy = self
    copy.show = show
    return copy
  }
}

// MARK: - Group Sorts

/// How Pinned and each project sort their sessions, kept across launches for each server and
/// user beside the sidebar's display options. Pinned's custom order is the server's pin order.
enum SidebarGroupSortDefaults {
  /// Where an account's sorts are kept.
  static func key(account: String) -> String { "omnigent:sidebar-group-sorts:\(account)" }

  /// The saved sorts of `account`, or none.
  static func load(account: String, _ defaults: UserDefaults = .standard) -> SessionGroupSorts {
    guard let data = defaults.data(forKey: key(account: account)) else {
      return SessionGroupSorts()
    }
    do {
      return try JSONDecoder().decode(SessionGroupSorts.self, from: data)
    } catch {
      // Sorts saved by another build that no longer decode fall back to each group's default.
      defaults.removeObject(forKey: key(account: account))
      return SessionGroupSorts()
    }
  }

  /// Saves `sorts` for `account`; with nothing chosen the key is removed.
  static func save(
    _ sorts: SessionGroupSorts, account: String, _ defaults: UserDefaults = .standard,
    encode: (SessionGroupSorts) throws -> Data = { try JSONEncoder().encode($0) }
  ) {
    guard sorts != SessionGroupSorts() else {
      defaults.removeObject(forKey: key(account: account))
      return
    }
    do {
      defaults.set(try encode(sorts), forKey: key(account: account))
    } catch {
      // The last saved sorts stay; the choice lasts until the window closes.
      Logger(subsystem: "ai.omnigent.app", category: "sidebar").error(
        "Could not encode the sidebar group sorts: \(String(describing: error), privacy: .public)"
      )
    }
  }
}

/// Each account's group sorts: read from the defaults once, and saved with every change.
@Observable
final class SidebarGroupSortStore {
  /// Counts the changes, so a view that read the sorts draws again.
  private var revision = 0
  @ObservationIgnored private var loaded: [String: SessionGroupSorts] = [:]
  @ObservationIgnored private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  /// The sorts of `account`; each group's default until a server is connected.
  func sorts(for account: String?) -> SessionGroupSorts {
    _ = revision
    guard let account else { return SessionGroupSorts() }
    if let sorts = loaded[account] { return sorts }
    let sorts = SidebarGroupSortDefaults.load(account: account, defaults)
    loaded[account] = sorts
    return sorts
  }

  /// Changes the sorts of `account` and saves them; nothing until a server is connected.
  func update(_ account: String?, _ change: (inout SessionGroupSorts) -> Void) {
    guard let account else { return }
    var sorts = sorts(for: account)
    change(&sorts)
    guard sorts != loaded[account] else { return }
    loaded[account] = sorts
    SidebarGroupSortDefaults.save(sorts, account: account, defaults)
    revision += 1
  }
}

extension ConnectedServerView {
  /// The account whose group sorts the sidebar shows; `nil` until a server is connected.
  var groupSortAccount: String? { connection.connectedServer?.accountId }

  func withGroupSortActions(_ actions: SidebarActions) -> SidebarActions {
    var actions = actions
    actions.setGroupSort = { group, sort in setGroupSort(group, sort) }
    actions.reorderGroup = { group, ids in reorderGroup(group, ids) }
    return actions
  }

  /// Chooses how a group sorts its sessions.
  func setGroupSort(_ group: SessionGroup, _ sort: SessionGroupSort) {
    let shown = SidebarNavigationOrder.groupIDs(group, in: sidebarState)
    sidebarModel.groupSorts.update(groupSortAccount) { $0.choose(sort, for: group, shown: shown) }
  }

  /// Saves a group's sessions in a new order, which it then shows as Custom. A project's order
  /// stays on this device; Pinned's is the server's pin order, and a refusal shows in the list's
  /// alert, which offers it again.
  func reorderGroup(_ group: SessionGroup, _ ids: [String]) {
    sidebarModel.groupSorts.update(groupSortAccount) { $0.reorder(group, shown: ids) }
    guard group == .pinned else { return }
    let list = connection.sessionList
    Task {
      if await !list.setPinOrder(ids) {
        list.offerRetry("Could Not Reorder the Pinned Sessions") { reorderGroup(group, ids) }
      }
    }
  }

  /// Forgets the sorts of deleted projects and the places of sessions that left a project.
  var groupSortPruning: GroupSortPruning {
    let list = connection.sessionList
    return GroupSortPruning(store: sidebarModel.groupSorts, account: groupSortAccount) {
      (sidebarState, !list.searchText.isEmpty)
    }
  }
}

/// A separate observation keeps list changes out of the window's layout.
struct GroupSortPruning {
  let store: SidebarGroupSortStore
  let account: String?
  /// The sidebar's state, and whether a search hides sessions.
  let shown: () -> (state: SidebarViewState, isSearching: Bool)

  func observe(_ changes: NativeObservation) {
    changes.bind {
      pruned
    } update: { pruned in
      store.update(account) { $0 = pruned }
    }
  }

  private var pruned: SessionGroupSorts {
    let shown = shown()
    var sorts = store.sorts(for: account)
    sorts.prune(to: shown.state, isSearching: shown.isSearching)
    return sorts
  }
}

// MARK: - Undo

/// A sidebar change the user can undo from the undo bar.
struct SidebarUndo: Identifiable {
  enum Change {
    case pin(String, Bool)
    case archive([String], Bool)
  }

  /// How long the server waits before tearing down an archived session (its
  /// `_ARCHIVE_STOP_UNDO_GRACE_S` is 8 s), with margin for the unarchive request, as the web's
  /// Undo pill keeps.
  static let worktreeGrace: TimeInterval = 5

  let id: String
  let change: Change
  /// The archive also removes worktrees once the grace passes.
  var removesWorktrees: Bool
  var createdAt: Date

  init(change: Change, removesWorktrees: Bool = false, createdAt: Date = .now) {
    id = UUID().uuidString
    self.change = change
    self.removesWorktrees = removesWorktrees
    self.createdAt = createdAt
  }

  var banner: UndoBanner? {
    switch change {
    case .pin(_, let pinned): UndoBanner(id: id, kind: pinned ? .pinned : .unpinned)
    case .archive(let ids, true):
      UndoBanner(
        id: id, kind: .archived(count: ids.count),
        note: removesWorktrees
          ? "Worktrees are removed in a few seconds; Undo after that restores only the session."
          : nil)
    case .archive(_, false): nil
    }
  }

  /// What to tell the user when Undo comes after the server removed the worktrees: the
  /// session is back, its branch is kept, its worktree is not.
  func lostWorktreeWarning(now: Date) -> String? {
    guard removesWorktrees, now.timeIntervalSince(createdAt) >= Self.worktreeGrace else {
      return nil
    }
    return "Restored, but its worktree was already removed. The branch is kept: start a new "
      + "session in that branch's worktree to keep working on it."
  }

  var inverse: Change {
    switch change {
    case .pin(let id, let pinned): .pin(id, !pinned)
    case .archive(let ids, let archived): .archive(ids, !archived)
    }
  }
}

extension SidebarUndo.Change {
  /// The alert's title when the server refused the change for `refused` of its sessions.
  func failureTitle(refused: Int) -> String {
    let sessions = refused == 1 ? "the Session" : "\(refused) Sessions"
    return switch self {
    case .pin(_, true): "Could Not Pin the Session"
    case .pin(_, false): "Could Not Unpin the Session"
    case .archive(_, true): "Could Not Archive \(sessions)"
    case .archive(_, false): "Could Not Unarchive \(sessions)"
    }
  }

  /// The same change for only `sessionIDs`: what is left to retry after a partial refusal.
  func limited(to sessionIDs: [String]) -> Self {
    switch self {
    case .pin: self
    case .archive(_, let archived): .archive(sessionIDs, archived)
    }
  }
}

// MARK: - Session Shortcuts

/// Control-Command-1 through 9 and 0 open the first ten sessions in sidebar order.
struct SidebarSessionShortcuts {
  static let keys = (0..<10).map { AppShortcuts.sidebarSession($0) }
  let open: @MainActor (Int) -> Void

  func perform(_ shortcut: AppShortcut) -> Bool {
    guard let index = Self.keys.firstIndex(of: shortcut) else { return false }
    open(index)
    return true
  }
}

#if os(macOS)
  /// These shortcuts belong to the window even when its current page isn't a chat.
  final class SidebarSessionKeyView: NSView {
    var numbered: SidebarSessionShortcuts?
    var step: ((Int) -> Bool)?
    var resign: (() -> Void)?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      let notifications = NotificationCenter.default
      notifications.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
      if let window = unsafe window {
        notifications.addObserver(
          self, selector: #selector(cancelSwitch),
          name: NSWindow.didResignKeyNotification, object: window)
      } else {
        cancelSwitch()
      }
    }

    @objc private func cancelSwitch() { resign?() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
      let input = event.charactersIgnoringModifiers
      if flags == .control, input == "[" || input == "]", step?(input == "]" ? 1 : -1) == true {
        return true
      }
      if flags == [.command, .control], let key = input?.first, input?.count == 1,
        numbered?.perform(AppShortcut(ShortcutKey(key), modifiers: flags)) == true
      {
        return true
      }
      return super.performKeyEquivalent(with: event)
    }
  }
#endif

// MARK: - Family Disclosures

/// Each account's collapsed family keys, including the section or folder they were closed in.
@MainActor
@Observable
final class SidebarFamilyDisclosures {
  static let shared = SidebarFamilyDisclosures()
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private var loaded: [String: Set<String>] = [:]
  private var revision = 0

  init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  subscript(account: String?) -> Set<String> {
    get {
      _ = revision
      guard let account else { return [] }
      if let saved = loaded[account] { return saved }
      let saved = Set(
        (defaults.stringArray(forKey: key(account)) ?? []).map(SidebarFamilyScope.restoredKey))
      loaded[account] = saved
      return saved
    }
    set {
      guard let account, self[account] != newValue else { return }
      loaded[account] = newValue
      defaults.set(newValue.sorted(), forKey: key(account))
      revision += 1
    }
  }

  private func key(_ account: String) -> String { "omnigent:sidebar-collapsed-families:\(account)" }
}

extension ConnectedServerView {
  /// Older saved lists may only know the server. Keep those choices separate from verified accounts.
  var disclosureAccount: String? { connection.sessionListAccountID ?? connection.shownServerURL }

  var collapsedFamilies: Set<String> {
    get { sidebarModel.families[disclosureAccount] }
    nonmutating set { sidebarModel.families[disclosureAccount] = newValue }
  }
}
