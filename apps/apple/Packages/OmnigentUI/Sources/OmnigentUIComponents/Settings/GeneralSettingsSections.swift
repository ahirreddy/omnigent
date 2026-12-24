import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI
public import OmnigentPlatform
import OmnigentWorkspaceUI
import UniformTypeIdentifiers

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Settings > General > Composer: the send shortcut and Always steer, read by every composer
/// through ``ComposerPreferences``.
public struct ComposerSettingsSection: SettingsContent {

  /// Creates the section.
  public init() {}

  /// The section.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    SwitchGroupsView([.composer], in: context)
  }
}

/// Settings > General > Sessions: automatic session titles. The connection applies it to the
/// requests that start a session's turns (`SessionPreferences` in OmnigentStores, same key).
public struct SessionSettingsSection: SettingsContent {
  /// The web's key; on unless turned off.
  public static let backgroundTitlesKey = "omnigent:background-session-titles"

  /// Creates the section.
  public init() {}

  /// The section.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    SwitchGroupsView([.sessions], in: context)
  }
}

/// Settings > General > Projects: whether a project opens its board of sessions (the web's
/// Kanban board views), where the server offers boards.
public struct ProjectBoardSettingsSection: SettingsContent {

  /// Creates the section.
  public init() {}

  /// The section.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    SwitchGroupsView([.projects], in: context)
  }
}

// MARK: - GeneralPreferenceRows

struct SettingsSwitchGroup {
  let title: LocalizedStringResource
  let rows: [SettingsSwitchRow]

  enum Kind: CaseIterable {
    case composer, projects, sessions, links

    func group(_ store: UserDefaults) -> SettingsSwitchGroup {
      switch self {
      case .composer:
        return composer(store)
      case .projects:
        let opensBoard = store.setting(InterfacePreferences.projectBoardKey, default: true)
        return SettingsSwitchGroup(
          title: "Projects",
          rows: [
            SettingsSwitchRow(
              title: "Kanban board views",
              detail:
                "Monitor a project's agents in one view and respond the moment one needs you.",
              identifier: "settings.project-kanban-board", isOn: opensBoard)
          ])
      case .sessions:
        let backgroundTitles = store.setting(
          SessionSettingsSection.backgroundTitlesKey, default: true)
        return SettingsSwitchGroup(
          title: "Sessions",
          rows: [
            SettingsSwitchRow(
              title: "Automatically name new sessions",
              detail:
                "Generate a concise title in the background after the first message. Turn this off to keep the default session name.",
              identifier: "settings.background-session-titles", isOn: backgroundTitles)
          ])
      case .links:
        let openLinksInApp = store.setting(InterfacePreferences.openLinksInAppKey, default: false)
        let openSubagentsInPanel = store.setting(
          InterfacePreferences.openSubagentsInPanelKey, default: false)
        return SettingsSwitchGroup(
          title: "Links and Sub-agents",
          rows: [
            SettingsSwitchRow(
              title: "Open links in the in-app browser",
              detail: "Open web links from chat and terminals inside Omnigent.",
              identifier: "settings.open-links-in-app", isOn: openLinksInApp),
            SettingsSwitchRow(
              title: "Open sub-agents in a new window",
              detail:
                "On: a sub-agent opens in a window of its own, beside this one. Off: it opens in a tab beside its session's chat. On iPhone, sub-agents always open in a tab.",
              identifier: "settings.open-subagents-in-panel", isOn: openSubagentsInPanel),
          ])
      }
    }

    private func composer(_ store: UserDefaults) -> SettingsSwitchGroup {
      let submitWithCommandReturn = store.setting(
        ComposerPreferences.submitWithCommandReturnKey, default: false)
      let alwaysSteer = store.setting(ComposerPreferences.alwaysSteerKey, default: true)
      return SettingsSwitchGroup(
        title: "Composer",
        rows: [
          SettingsSwitchRow(
            title: "Send with Command-Return",
            detail: submitWithCommandReturn.value
              ? "Return inserts a new line; Command-Return sends."
              : "Return sends; Shift-Return or Option-Return inserts a new line.",
            identifier: "settings.submit-with-command-return", isOn: submitWithCommandReturn),
          SettingsSwitchRow(
            title: "Always steer",
            detail:
              "Send follow-ups straight into the running turn instead of queuing them. The agent folds each one into its current work where the harness supports it.",
            identifier: "settings.always-steer", isOn: alwaysSteer),
        ])

    }
  }
}

// MARK: - MacGeneralPreferenceSections

#if os(macOS)
  /// General preferences shared with the phone and tablet forms.
  public struct MacGeneralPreferenceSections: SettingsContent {
    /// Uses the shared general preference groups.
    public init() {}

    /// Builds the general settings switches in the supplied context.
    public func makeView(in context: NativeViewContext = .init()) -> NativeView {
      SwitchGroupsView(SettingsSwitchGroup.Kind.allCases, in: context)
    }

    /// Provides a reusable, width-aware settings pane for the Mac window.
    public var content: NativeSettingsContent {
      NativeSettingsContent(
        reuseID: "settings.general.preferences",
        makeView: { SwitchGroupsView(SettingsSwitchGroup.Kind.allCases, in: .init()) },
        update: { view, environment in view.apply(environment) },
        height: { view, width in view.contentSizeThatFits(width: width).height })
    }
  }
#endif

/// Keeps each switch mounted when the shared defaults or search highlight change.
final class SwitchGroupsView: NativeSlot {
  private let kinds: [SettingsSwitchGroup.Kind]
  private let monitor = SettingsDefaultsMonitor()
  private var context: NativeViewContext
  private var controls: [SettingsSwitchView] = []

  init(_ kinds: [SettingsSwitchGroup.Kind], in context: NativeViewContext) {
    self.kinds = kinds
    self.context = context
    super.init(frame: .zero)
    let column = NativeStack(spacing: Theme.Spacing.extraLarge)
    for kind in kinds {
      let group = kind.group(context.settingsDefaults)
      let views = group.rows.map { $0.makeView(in: context) }
      controls += views
      var title = group.title
      title.locale = context.locale
      column.append(settingsGroup(String(localized: title), in: context, rows: views))
    }
    content = column
    apply(context)
  }

  func apply(_ context: NativeViewContext) {
    self.context = context
    monitor.watch(context.settingsDefaults) { [weak self] in self?.refresh() }
    refresh()
  }

  private func refresh() {
    let rows = kinds.flatMap { $0.group(context.settingsDefaults).rows }
    for (row, control) in zip(rows, controls) { control.apply(row, in: context) }
    invalidateMeasurement()
  }
}

// MARK: - InterfaceSettingsSections

/// Settings › General › Links and Sub-agents: in-app links and sub-agents in a new window.
public struct LinksAndSessionsSettingsSection: SettingsContent {

  /// Creates the section.
  public init() {}

  /// The section.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    SwitchGroupsView([.links], in: context)
  }
}

/// Settings › Appearance extras, as the web's: the new-session picker, the session list's
/// harness icons, the right panel's defaults and code typography.
public struct InterfaceAppearanceSections: SettingsContent {
  /// Uses the preferences supplied by the presenting window.
  public init() {}

  /// Builds controls for the picker, session list, right panel and code appearance.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let column = SettingsColumn(in: context)
    let store = context.settingsDefaults
    let hide = column.toggle(
      "Hide unconfigured harnesses",
      detail: """
        The new-session picker shows only harnesses set up on the selected host, instead of badging the others.
        """, identifier: "settings.hide-unconfigured-harnesses",
      isOn: store.setting(InterfacePreferences.hideUnconfiguredHarnessesKey, default: false))
    let visibility = NativeSlot(frame: .zero)
    column.onUpdate { context in
      guard let source = context.pickerVisibilitySource else {
        visibility.content = nil
        visibility.isHidden = true
        return
      }
      visibility.isHidden = false
      if let controls = visibility.content as? PickerVisibilityControls {
        controls.update(source, in: context)
      } else {
        visibility.content = PickerVisibilityControls(source: source, in: context)
      }
    }
    let transcript = column.choice(
      "Default transcript view",
      detail: """
        Whether terminal-backed chats open in Chat or Terminal. A terminal you open in a window stays open as its tab.
        """, identifier: "settings.default-transcript-view",
      selection: store.setting(TranscriptViewDefault.key, default: TranscriptViewDefault.chat),
      choices: TranscriptViewDefault.allCases, title: \.title)
    let chat = NativeSlot(frame: .zero)
    var showsVisibility = false
    column.onUpdate { context in
      let visible = context.pickerVisibilitySource != nil
      guard chat.content == nil || showsVisibility != visible else { return }
      showsVisibility = visible
      chat.content = settingsGroup(
        "Chat defaults", in: context,
        rows: visible ? [hide, visibility, transcript] : [hide, transcript])
    }
    column.stack.append(chat)
    addSessionOptions(to: column, in: context)
    addWorkspace(to: column, in: context)
    addCode(to: column, in: context)
    column.apply(context)
    return column
  }

  /// Applies the current window preferences to the mounted settings column.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? SettingsColumn)?.apply(context)
  }

  private func addSessionOptions(to column: SettingsColumn, in context: NativeViewContext) {
    let store = context.settingsDefaults
    let icon = column.choice(
      "Harness icons",
      detail: """
        The mark at the start of each session and on a new session's agent. Color while active shows \
        a session's brand colors while it runs or its sandbox is up.
        """, identifier: "settings.harness-icon",
      selection: store.setting(
        InterfacePreferences.harnessIconKey, default: HarnessIconStyle.default),
      choices: HarnessIconStyle.allCases, title: \.title)
    var rows = [icon]
    #if os(macOS)
      rows.append(
        column.toggle(
          "Show Pin and Archive buttons on session rows",
          detail: """
            Turn this off to keep Pin and Archive in the session row’s More menu and right-click menu \
            only, so they are harder to click by mistake.
            """, identifier: "settings.session-row-quick-actions",
          isOn: store.setting(InterfacePreferences.sessionRowQuickActionsKey, default: true)))
    #endif
    column.stack.append(settingsGroup("Session list", in: context, rows: rows))
    let tile = column.toggle(
      "Use tiling manager",
      detail: """
        Arrange tabs in rows and columns. Turn off to use two side-by-side groups of tabs.
        """, identifier: "settings.tab-tiling",
      isOn: store.setting(InterfacePreferences.tabTilingKey, default: false))
    column.stack.append(settingsGroup("Tabs", in: context, rows: [tile]))
  }

  private func addWorkspace(to column: SettingsColumn, in context: NativeViewContext) {
    let store = context.settingsDefaults
    let panel = column.choice(
      "Workspace panel", identifier: "settings.workspace-panel",
      selection: store.setting(
        InterfacePreferences.workspacePanelKey, default: WorkspacePanelDefault.collapsed),
      choices: WorkspacePanelDefault.allCases, title: \.title)
    var rows = [panel]
    #if os(macOS)
      rows.append(
        column.toggle(
          "Widen the window when opening the workspace panel",
          identifier: "settings.widen-workspace-window",
          isOn: store.setting(InterfacePreferences.widenWindowForInspectorKey, default: false)))
    #endif
    rows.append(
      column.choice(
        "Default tab", identifier: "settings.workspace-tab",
        selection: store.setting(
          InterfacePreferences.defaultWorkspaceTabKey, default: DefaultWorkspaceTab.files),
        choices: DefaultWorkspaceTab.allCases, title: \.title))
    column.stack.append(
      settingsGroup(
        "Workspace",
        footer: """
          Whether chats open with the right panel shown, and its first tab. Showing or hiding the panel updates this.
          """, in: context, rows: rows))
  }

  private func addCode(to column: SettingsColumn, in context: NativeViewContext) {
    let code = NativeValue.constant(CodeTypography.shared)
    let size = column.pointSize(
      "Code font size", identifier: "settings.code-font-size",
      value: code.size, range: CodeTypography.sizes)
    let family = ContentField("System monospaced", text: code.family, in: context)
    family.field.identify("settings.code-font-family")
    family.field.describeContent("Code font family")
    let familyRow = ContentPair(
      context.settingsCaption("Code font family"),
      SizedContent(family, width: 220))
    let weight = column.toggle(
      "Heavier code font", identifier: "settings.code-font-weight",
      isOn: code.isHeavier)
    let sample = contentLabel("let answer = 42", font: Theme.codeFont, color: .secondaryText)
    column.onUpdate { context in
      family.setEditable(context.isEnabled)
      sample.font = CodeTypography.shared.nativeFont(size: 12)
    }
    column.stack.append(
      settingsGroup(
        "Code typography", in: context,
        rows: [size, familyRow, weight, sample]))
  }
}

// MARK: - PickerVisibilitySetting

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

// MARK: - SettingsDataSection

/// Exchange appearance settings with other devices using the same JSON file as the web.
public struct SettingsDataSection: SettingsContent {
  private let flow: SettingsDataFlow

  /// Connects import and export actions to the active theme preferences.
  public init(theme: ThemePreferences) {
    self.init(flow: SettingsDataFlow(theme: theme))
  }

  init(flow: SettingsDataFlow) { self.flow = flow }

  /// Builds the controls for exchanging settings files.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    SettingsDataControls(flow, in: context)
  }

  /// What reading a settings file did, in the words the section shows.
  enum ImportResult: Equatable {
    case imported(String)
    case failed(String)
  }

  /// Applies a settings file to the store.
  static func importSettings(
    from url: URL, to defaults: UserDefaults = .standard
  ) -> ImportResult {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    do {
      let settings = try SettingsPortability.settings(in: Data(contentsOf: url))
      let count = SettingsPortability.apply(settings, to: defaults)
      return .imported("Imported \(count) setting\(count == 1 ? "" : "s").")
    } catch let error as SettingsPortability.ImportError {
      return .failed(error.description)
    } catch {
      return .failed("Could not read the file: \(error.localizedDescription)")
    }
  }

}

/// What the section's panels start and finish: their results arrive here, so what each one does
/// doesn't depend on a panel being on screen.
@MainActor
@Observable
final class SettingsDataFlow {
  /// The file the save panel is writing; the panel shows while one is set.
  private(set) var exporting: SettingsFile?
  /// The open panel shows.
  var isImporting = false
  /// What the last action did.
  private(set) var status: String?
  /// Why the last action failed.
  private(set) var failure: String?

  @ObservationIgnored private let theme: ThemePreferences
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let makeExport: () throws -> Data

  /// Creates the flow.
  /// - Parameters:
  ///   - theme: The live appearance, reloaded after an import or reset.
  ///   - defaults: The store settings move through.
  ///   - makeExport: Writes the settings file; the store's export unless a caller replaces it.
  init(
    theme: ThemePreferences, defaults: UserDefaults = .standard,
    makeExport: (() throws -> Data)? = nil
  ) {
    self.theme = theme
    self.defaults = defaults
    self.makeExport = makeExport ?? { try SettingsPortability.export(defaults) }
  }

  /// The save panel shows; its closing forgets the file.
  var isExporting: Bool {
    get { exporting != nil }
    set { if !newValue { exporting = nil } }
  }

  func beginExport() {
    do {
      exporting = SettingsFile(data: try makeExport())
    } catch {
      show(failure: "Could not export: \(error.localizedDescription)")
    }
  }

  func finishExport(_ result: Result<URL, any Error>) {
    switch result {
    case .success: show(status: "Settings exported.")
    case .failure(let error): show(failure: "Could not export: \(error.localizedDescription)")
    }
  }

  func finishImport(_ result: Result<URL, any Error>) {
    switch result {
    case .success(let url): importFile(url)
    case .failure(let error): show(failure: "Could not open: \(error.localizedDescription)")
    }
  }

  func resetAppearance() {
    SettingsPortability.resetAppearance(defaults)
    reloadLivePreferences()
    show(status: "Appearance reset.")
  }

  private func importFile(_ url: URL) {
    switch SettingsDataSection.importSettings(from: url, to: defaults) {
    case .imported(let message):
      reloadLivePreferences()
      show(status: message)
    case .failed(let message):
      show(failure: message)
    }
  }

  /// Refreshes preferences that are held in memory.
  private func reloadLivePreferences() {
    theme.reload(from: defaults)
    CodeTypography.shared.reload()
  }

  private func show(status: String? = nil, failure: String? = nil) {
    self.status = status
    self.failure = failure
  }
}

/// A settings file for the save panel.
struct SettingsFile {
  static var readableContentTypes: [UTType] { [.json] }
  let data: Data

  init(data: Data) {
    self.data = data
  }

  init(file: FileWrapper) throws {
    guard file.isRegularFile, let data = file.regularFileContents else {
      throw CocoaError(.fileReadCorruptFile)
    }
    self.data = data
  }

  func fileWrapper() -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
}

private final class SettingsDataControls: NativeSlot {
  private let flow: SettingsDataFlow
  #if os(iOS)
    private var file: MessageTextExportFile?
  #endif

  init(_ flow: SettingsDataFlow, in context: NativeViewContext) {
    self.flow = flow
    super.init(frame: .zero)
    let message = ObservedContent {
      if let failure = flow.failure {
        return contentCaption(
          failure, symbol: "exclamationmark.triangle", in: context,
          color: .systemRed)
      }
      return flow.status.map { context.formDetail($0) }
    }
    let save = ContentAction("Export…", in: context) { [weak self] in self?.save() }
    let open = ContentAction("Import…", in: context) { [weak self] in self?.open() }
    let reset = ContentAction("Reset to Defaults…", in: context) { [weak self] in
      guard let self else { return }
      var values = context
      values.presentationAnchor = self
      _ = values.confirm(
        "Reset appearance?",
        message: "This will reset every appearance choice back to its default.", accept: "Reset",
        destructive: true, action: flow.resetAppearance)
    }
    save.identify("settings.data.export")
    open.identify("settings.data.import")
    reset.identify("settings.data.reset")
    #if os(macOS)
      let controls = NativeStack(.horizontal, spacing: 10, views: [save, open, reset])
      let rows = [ContentPair(message, controls)]
    #else
      let rows: [NativeView] = [message, save, open, reset]
    #endif
    content = settingsGroup(
      "Settings data",
      footer: "Settings files move between this app and Omnigent on the web.",
      in: context, rows: rows)
  }

  #if os(macOS)
    private func save() {
      guard let window = unsafe window else { return }
      flow.beginExport()
      guard let file = flow.exporting else { return }
      let panel = NSSavePanel()
      panel.allowedContentTypes = [.json]
      panel.nameFieldStringValue = SettingsPortability.fileName
      panel.beginSheetModal(for: window) { [flow] response in
        flow.isExporting = false
        guard response == .OK, let url = panel.url else { return }
        do {
          try file.data.write(to: url, options: .atomic)
          flow.finishExport(.success(url))
        } catch {
          flow.finishExport(.failure(error))
        }
      }
    }

    private func open() {
      guard let window = unsafe window else { return }
      flow.isImporting = true
      let panel = NSOpenPanel()
      panel.allowedContentTypes = SettingsFile.readableContentTypes
      panel.beginSheetModal(for: window) { [flow] response in
        flow.isImporting = false
        if response == .OK, let url = panel.url { flow.finishImport(.success(url)) }
      }
    }
  #else
    private func save() {
      flow.beginExport()
      guard let export = flow.exporting else { return }
      do {
        let output = try MessageTextExportFile(
          data: export.data, filename: SettingsPortability.fileName)
        file = output
        let picker = UIDocumentPickerViewController(forExporting: [output.url], asCopy: true)
        picker.delegate = self
        presentFromFront(picker)
      } catch {
        flow.isExporting = false
        flow.finishExport(.failure(error))
      }
    }

    private func open() {
      flow.isImporting = true
      let picker = UIDocumentPickerViewController(
        forOpeningContentTypes: SettingsFile.readableContentTypes)
      picker.delegate = self
      presentFromFront(picker)
    }
  #endif
}

#if os(iOS)
  extension SettingsDataControls: UIDocumentPickerDelegate {
    func documentPicker(
      _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
    ) {
      defer { documentPickerWasCancelled(controller) }
      guard let url = urls.first else { return }
      if flow.isImporting {
        flow.finishImport(.success(url))
      } else {
        flow.finishExport(.success(url))
      }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
      flow.isImporting = false
      flow.isExporting = false
      file = nil
    }
  }
#endif
