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
