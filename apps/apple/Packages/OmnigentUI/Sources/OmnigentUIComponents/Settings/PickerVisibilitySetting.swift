import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The picker list belongs to the selected server. The exclusions are device preferences.
struct PickerVisibilitySetting: SettingsContent {
  let source: PickerVisibilitySource

  func makeView(in context: NativeViewContext) -> NativeView {
    PickerVisibilityControls(source: source, in: context)
  }
}

final class PickerVisibilityControls: NativeSlot {
  private let summary: ContentLabel
  private let edit: ContentAction
  private let reset: ContentAction
  private let retry: ContentAction
  private let actions: NativeStack
  private let monitor = SettingsDefaultsMonitor()
  private var context: NativeViewContext
  private var source: PickerVisibilitySource?
  private var entries: [PickerVisibilityEntry] = []
  private var isLoaded = false
  private var failure: String?
  private var task: Task<Void, Never>?

  init(source: PickerVisibilitySource, in context: NativeViewContext) {
    self.context = context
    summary = contentLabel("", font: context.font(.caption1))
    edit = ContentAction("Edit…", in: context) {}
    reset = ContentAction("Show All", in: context) {}
    retry = ContentAction("Retry", in: context) {}
    actions = NativeStack(.horizontal, spacing: 8, views: [retry, edit, reset])
    super.init(frame: .zero)
    summary.identify("settings.picker-visibility-summary")
    retry.identify("settings.picker-visibility-retry")
    edit.identify("settings.picker-visibility-edit")
    edit.describeContent("Edit which agents the pickers show")
    reset.identify("settings.picker-visibility-reset")
    reset.describeContent("Show all agents in the pickers")
    edit.invoke = { [weak self] in self?.showEditor() }
    reset.invoke = { [weak self] in
      self?.context.settingsDefaults.removeObject(forKey: PickerVisibility.key)
      self?.refresh()
    }
    retry.invoke = { [weak self] in self?.read() }
    let label = context.settingsCaption(
      "Show in agent pickers",
      detail: """
        Choose which of this server's harnesses and agents appear when you start a chat or set \
        a project default. Existing sessions are unaffected, and the entry you have selected \
        always stays visible.
        """)
    content = ContentPair(NativeStack(spacing: 3, views: [label, summary]), actions)
    update(source, in: context)
  }

  deinit { task?.cancel() }

  func update(_ source: PickerVisibilitySource, in context: NativeViewContext) {
    self.context = context
    monitor.watch(context.settingsDefaults) { [weak self] in self?.refresh() }
    let changed = source != self.source
    self.source = source
    if changed { read() } else { refresh() }
  }

  private func read() {
    task?.cancel()
    guard let source else { return }
    entries = []
    failure = nil
    isLoaded = false
    refresh()
    task = Task { [weak self] in
      let result = await source.load()
      guard !Task.isCancelled, let self else { return }
      switch result {
      case .loaded(let loaded):
        entries = loaded
        isLoaded = true
      case .failed(let message):
        failure = message
      }
      refresh()
    }
  }

  private func refresh() {
    let hidden = PickerVisibility.hidden(in: context.settingsDefaults)
    let message: String
    if isLoaded {
      message =
        entries.isEmpty
        ? "No agents available on this server yet."
        : PickerVisibility.summary(entries, hidden: hidden)
    } else {
      message =
        failure.map { "Couldn't load this server's harnesses and agents: \($0)" }
        ?? "Loading agents…"
    }
    summary.setContent(message)
    retry.isHidden = failure == nil
    edit.isEnabled = context.isEnabled && !entries.isEmpty
    reset.isEnabled = context.isEnabled && entries.contains { hidden.contains($0.name) }
    actions.invalidateMeasurement()
  }

  private func showEditor() {
    var values = context
    values.presentationAnchor = self
    values.presentSheet("Show in Agent Pickers", size: CGSize(width: 440, height: 520)) { sheet in
      PickerVisibilityEditor(entries: entries, in: sheet)
    }
  }
}

private final class PickerVisibilityEditor: NativeLayoutView {
  private let entries: [PickerVisibilityEntry]
  private let context: NativeViewContext
  private let results = NativeStack(spacing: 14, insets: ContentInsets(8))
  private let filter: NativeValue<String> = .local("")
  private let monitor = SettingsDefaultsMonitor()
  private let selection: NativeValue<Set<String>>

  init(entries: [PickerVisibilityEntry], in context: NativeViewContext) {
    self.entries = entries
    self.context = context
    let store = context.settingsDefaults
    selection = .local(PickerVisibility.hidden(in: store))
    super.init(frame: .zero)
    let search = SearchField(
      "Filter harnesses and agents",
      text: NativeValue(
        get: { [filter] in filter.value },
        set: { [weak self] in
          self?.filter.value = $0
          self?.reload()
        }))
    let column = NativeStack(spacing: 10, insets: ContentInsets(12))
    column.append(search.makeView(in: context))
    column.append(NativeScrollPane(content: results), share: 1)
    addSubview(column)
    monitor.watch(store) { [selection] in
      let current = PickerVisibility.hidden(in: store)
      if current != selection.value { selection.value = current }
    }
    reload()
  }

  private func reload() {
    let query = filter.value
    results.reset()
    for group in PickerVisibilityEntry.Group.allCases {
      let matches = entries.filter { entry in
        entry.group == group
          && (query.isEmpty || entry.title.localizedCaseInsensitiveContains(query)
            || entry.name.localizedCaseInsensitiveContains(query))
      }
      guard !matches.isEmpty else { continue }
      let rows = matches.map { entry in
        ContentToggle(
          entry.title, isOn: shown(entry),
          identifier: "settings.picker-visibility-toggle-\(entry.name)", in: context)
      }
      results.append(settingsGroup(group.rawValue, in: context, rows: rows))
    }
  }

  private func shown(_ entry: PickerVisibilityEntry) -> NativeValue<Bool> {
    let store = context.settingsDefaults
    let selection = selection
    return NativeValue(
      get: { !selection.value.contains(entry.name) },
      set: { visible in
        var hidden = PickerVisibility.hidden(in: store)
        if visible { hidden.remove(entry.name) } else { hidden.insert(entry.name) }
        selection.value = hidden
        store.set(PickerVisibility.stored(hidden), forKey: PickerVisibility.key)
      })
  }
}
