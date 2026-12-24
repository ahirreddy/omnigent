import CoreGraphics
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

// MARK: - Defaults JSON

enum DefaultsJSON {
  static func load<Value: Decodable>(
    forKey key: String, from defaults: UserDefaults, fallback: @autoclosure () -> Value
  ) -> Value {
    guard let data = defaults.data(forKey: key) else { return fallback() }
    do {
      return try JSONDecoder().decode(Value.self, from: data)
    } catch {
      defaults.removeObject(forKey: key)
      return fallback()
    }
  }

  static func save<Value>(
    _ value: Value, forKey key: String, to defaults: UserDefaults, label: String,
    encode: (Value) throws -> Data
  ) {
    do {
      defaults.set(try encode(value), forKey: key)
    } catch {
      Logger(subsystem: "ai.omnigent.app", category: "sidebar").error(
        "Could not encode \(label, privacy: .public): \(String(describing: error), privacy: .public)"
      )
    }
  }
}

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
    let name = name.trimmedText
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
    view.name = view.name.trimmedText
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
    let (model, store) = (sidebarModel, sidebarModel.savedViews)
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

  var groupSortAccount: String? { connection.connectedServer?.accountId }

  func withGroupSortActions(_ actions: SidebarActions) -> SidebarActions {
    var actions = actions
    actions.setGroupSort = { setGroupSort($0, $1) }
    actions.reorderGroup = { reorderGroup($0, $1) }
    return actions
  }

  func setGroupSort(_ group: SessionGroup, _ sort: SessionGroupSort) {
    let shown = SidebarNavigationOrder.groupIDs(group, in: sidebarState)
    sidebarModel.groupSorts.update(groupSortAccount) { $0.choose(sort, for: group, shown: shown) }
  }

  func reorderGroup(_ group: SessionGroup, _ ids: [String]) {
    sidebarModel.groupSorts.update(groupSortAccount) { $0.reorder(group, shown: ids) }
    guard group == .pinned else { return }
    let list = connection.sessionList
    runWithRetry(
      "Could Not Reorder the Pinned Sessions", operation: { await list.setPinOrder(ids) },
      retry: { reorderGroup(group, ids) })
  }

  var groupSortPruning: GroupSortPruning {
    let list = connection.sessionList
    return GroupSortPruning(store: sidebarModel.groupSorts, account: groupSortAccount) {
      (sidebarState, !list.searchText.isEmpty)
    }
  }

  var disclosureAccount: String? { connection.sessionListAccountID ?? connection.shownServerURL }

  var collapsedFamilies: Set<String> {
    get { sidebarModel.families[disclosureAccount] }
    nonmutating set { sidebarModel.families[disclosureAccount] = newValue }
  }
}

struct SidebarSavedViewPrompt: PageContent {
  let model: SidebarModel
  let account: String

  func makeView(in context: NativeViewContext) -> NativeView {
    let form = NamePromptForm(
      placeholder: "View name", text: model.binding(\.savedViewName),
      fieldID: "sidebar-saved-view-name", saveID: "sidebar-saved-view-confirm",
      cancel: { model.namingViewFor = nil }, save: save, in: context)
    update(form, in: context)
    return form
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    guard let form = view as? NamePromptForm else { return }
    let problem = model.savedViews.problem(model.savedViewName, in: account)
    form.save.isEnabled = context.isEnabled && problem == nil
    form.message.content =
      model.savedViewName.isEmpty
      ? nil : problem.map { contentLabel($0, font: context.font(.caption1), color: .secondaryText) }
  }

  fileprivate func save() {
    guard model.namingViewFor == account else { return }
    let settings = SidebarSavedView(
      name: model.savedViewName, display: model.display, filters: model.savedViews.filters(account))
    if model.savedViews.save(settings, in: account) { model.namingViewFor = nil }
  }
}

final class NamePromptForm: NativeSlot {
  let message = NativeSlot(frame: .zero)
  let save: ContentAction

  init(
    placeholder: String, text: NativeValue<String>, fieldID: String, saveID: String? = nil,
    buttonSpacing: CGFloat = 8, cancel: @escaping @MainActor () -> Void,
    save performSave: @escaping @MainActor () -> Void, in context: NativeViewContext
  ) {
    save = ContentAction("Save", in: context, action: performSave)
    super.init(frame: .zero)
    let field = ContentField(placeholder, text: text, in: context)
    field.onSubmit = performSave
    field.field.identify(fieldID)
    if let saveID { save.identify(saveID) }
    let body = NativeStack(spacing: 12, insets: .init(16), views: [field, message])
    body.appendSpace()
    body.append(
      NativeStack.dialogButtonBar(
        cancel: ContentAction("Cancel", in: context, action: cancel), save: save,
        spacing: buttonSpacing))
    content = body
    attachmentDidChange = { [weak field] attached in
      if attached { Task { @MainActor [weak field] in field?.focus() } }
    }
  }
}

// MARK: - Display & Group Sort Defaults

enum SidebarDisplayDefaults {
  static let key = "omnigent:sidebar-view"

  static func load(_ defaults: UserDefaults = .standard) -> SessionDisplayOptions {
    DefaultsJSON.load(forKey: key, from: defaults, fallback: SessionDisplayOptions())
  }

  static func save(
    _ options: SessionDisplayOptions, _ defaults: UserDefaults = .standard,
    encode: (SessionDisplayOptions) throws -> Data = { try JSONEncoder().encode($0) }
  ) {
    DefaultsJSON.save(
      options, forKey: key, to: defaults, label: "the sidebar display options", encode: encode)
  }
}

extension SessionDisplayOptions {
  func with(show: SessionShowScope) -> Self {
    var copy = self
    copy.show = show
    return copy
  }
}

enum SidebarGroupSortDefaults {
  static func key(account: String) -> String { "omnigent:sidebar-group-sorts:\(account)" }

  static func load(account: String, _ defaults: UserDefaults = .standard) -> SessionGroupSorts {
    DefaultsJSON.load(
      forKey: key(account: account), from: defaults, fallback: SessionGroupSorts())
  }

  static func save(
    _ sorts: SessionGroupSorts, account: String, _ defaults: UserDefaults = .standard,
    encode: (SessionGroupSorts) throws -> Data = { try JSONEncoder().encode($0) }
  ) {
    let key = key(account: account)
    guard sorts != SessionGroupSorts() else {
      defaults.removeObject(forKey: key)
      return
    }
    DefaultsJSON.save(
      sorts, forKey: key, to: defaults, label: "the sidebar group sorts", encode: encode)
  }
}

@Observable
final class SidebarGroupSortStore {
  private var revision = 0
  @ObservationIgnored private var loaded: [String: SessionGroupSorts] = [:]
  @ObservationIgnored private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  func sorts(for account: String?) -> SessionGroupSorts {
    _ = revision
    guard let account else { return SessionGroupSorts() }
    if let sorts = loaded[account] { return sorts }
    let sorts = SidebarGroupSortDefaults.load(account: account, defaults)
    loaded[account] = sorts
    return sorts
  }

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

struct GroupSortPruning {
  let store: SidebarGroupSortStore
  let account: String?
  let shown: () -> (state: SidebarViewState, isSearching: Bool)

  func observe(_ changes: NativeObservation) {
    changes.bind {
      let shown = shown()
      var sorts = store.sorts(for: account)
      sorts.prune(to: shown.state, isSearching: shown.isSearching)
      return sorts
    } update: { pruned in
      store.update(account) { $0 = pruned }
    }
  }
}

// MARK: - Undo

struct SidebarUndo: Identifiable {
  enum Change {
    case pin(String, Bool)
    case archive([String], Bool)

    func failureTitle(refused: Int) -> String {
      let sessions = refused == 1 ? "the Session" : "\(refused) Sessions"
      return switch self {
      case .pin(_, true): "Could Not Pin the Session"
      case .pin(_, false): "Could Not Unpin the Session"
      case .archive(_, true): "Could Not Archive \(sessions)"
      case .archive(_, false): "Could Not Unarchive \(sessions)"
      }
    }

    func limited(to sessionIDs: [String]) -> Self {
      switch self {
      case .pin: self
      case .archive(_, let archived): .archive(sessionIDs, archived)
      }
    }
  }

  static let worktreeGrace: TimeInterval = 5

  let id = UUID().uuidString
  let change: Change
  var removesWorktrees = false
  var createdAt: Date = .now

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

// MARK: - Session Shortcuts & Family Disclosures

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
