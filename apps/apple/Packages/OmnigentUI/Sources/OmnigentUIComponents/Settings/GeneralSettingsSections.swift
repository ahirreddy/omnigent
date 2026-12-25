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

/// Settings > General > Composer preferences.
public struct ComposerSettingsSection: SettingsContent {
  /// Creates the section.
  public init() {}
  /// Builds the composer settings controls.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    SwitchGroupsView([.composer], in: context)
  }
}
/// Settings > General > Sessions preferences.
public struct SessionSettingsSection: SettingsContent {
  /// Storage key for automatic background session titles.
  public static let backgroundTitlesKey = "omnigent:background-session-titles"
  /// Creates the section.
  public init() {}
  /// Builds the session settings controls.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    SwitchGroupsView([.sessions], in: context)
  }
}
/// Settings > General > Projects preferences.
public struct ProjectBoardSettingsSection: SettingsContent {
  /// Creates the section.
  public init() {}
  /// Builds the project board settings controls.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    SwitchGroupsView([.projects], in: context)
  }
}
/// Settings > General > Links and Sub-agents preferences.
public struct LinksAndSessionsSettingsSection: SettingsContent {
  /// Creates the section.
  public init() {}
  /// Builds the links and sub-agents switches.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    SwitchGroupsView([.links], in: context)
  }
}
#if os(macOS)
  /// General preferences shared with the phone and tablet forms.
  public struct MacGeneralPreferenceSections: SettingsContent {
    /// Creates the general preferences section.
    public init() {}
    /// Builds the general settings switches in `context`.
    public func makeView(in context: NativeViewContext = .init()) -> NativeView {
      SwitchGroupsView(SettingsSwitchGroup.Kind.allCases, in: context)
    }
    /// Reusable, width-aware settings content for the Mac window.
    public var content: NativeSettingsContent {
      NativeSettingsContent(
        reuseID: "settings.general.preferences",
        makeView: { SwitchGroupsView(SettingsSwitchGroup.Kind.allCases, in: .init()) },
        update: { $0.apply($1) }, height: { $0.contentSizeThatFits(width: $1).height })
    }
  }
#endif

struct SettingsSwitchGroup {
  let title: LocalizedStringResource
  let rows: [SettingsSwitchRow]
  enum Kind: CaseIterable {
    case composer
    case projects
    case sessions
    case links
    func group(_ store: UserDefaults) -> SettingsSwitchGroup {
      func row(
        _ title: LocalizedStringResource, _ detail: LocalizedStringResource, _ id: String,
        _ key: String, _ fallback: Bool = false
      ) -> SettingsSwitchRow {
        SettingsSwitchRow(
          title: title, detail: detail, identifier: "settings." + id,
          isOn: store.setting(key, default: fallback))
      }
      switch self {
      case .composer:
        let submit = store.setting(ComposerPreferences.submitWithCommandReturnKey, default: false)
        return SettingsSwitchGroup(
          title: "Composer",
          rows: [
            SettingsSwitchRow(
              title: "Send with Command-Return",
              detail: submit.value
                ? "Return inserts a new line; Command-Return sends."
                : "Return sends; Shift-Return or Option-Return inserts a new line.",
              identifier: "settings.submit-with-command-return", isOn: submit),
            row(
              "Always steer",
              "Send follow-ups straight into the running turn instead of queuing them. The agent folds each one into its current work where the harness supports it.",
              "always-steer", ComposerPreferences.alwaysSteerKey, true),
          ])
      case .projects:
        return SettingsSwitchGroup(
          title: "Projects",
          rows: [
            row(
              "Kanban board views",
              "Monitor a project's agents in one view and respond the moment one needs you.",
              "project-kanban-board", InterfacePreferences.projectBoardKey, true)
          ])
      case .sessions:
        return SettingsSwitchGroup(
          title: "Sessions",
          rows: [
            row(
              "Automatically name new sessions",
              "Generate a concise title in the background after the first message. Turn this off to keep the default session name.",
              "background-session-titles", SessionSettingsSection.backgroundTitlesKey, true)
          ])
      case .links:
        return SettingsSwitchGroup(
          title: "Links and Sub-agents",
          rows: [
            row(
              "Open links in the in-app browser",
              "Open web links from chat and terminals inside Omnigent.", "open-links-in-app",
              InterfacePreferences.openLinksInAppKey, true),
            row(
              "Open sub-agents in a new window",
              "On: a sub-agent opens in a window of its own, beside this one. Off: it opens in a tab beside its session's chat. On iPhone, sub-agents always open in a tab.",
              "open-subagents-in-panel", InterfacePreferences.openSubagentsInPanelKey),
          ])
      }
    }
  }
}

final class SwitchGroupsView: NativeSlot {
  private let kinds: [SettingsSwitchGroup.Kind]
  private let monitor = SettingsDefaultsMonitor()
  private var ctx: NativeViewContext
  private var controls: [SettingsSwitchView] = []
  init(_ kinds: [SettingsSwitchGroup.Kind], in ctx: NativeViewContext) {
    (self.kinds, self.ctx) = (kinds, ctx)
    super.init(frame: .zero)
    content = vStack(
      Theme.Spacing.extraLarge,
      kinds.map { kind in
        let group = kind.group(ctx.settingsDefaults)
        let views = group.rows.map { $0.makeView(in: ctx) }
        controls += views
        var title = group.title
        title.locale = ctx.locale
        return ctx.group(String(localized: title), views)
      })
    apply(ctx)
  }
  func apply(_ ctx: NativeViewContext) {
    self.ctx = ctx
    monitor.watch(ctx.settingsDefaults) { [weak self] in self?.refresh() }
    refresh()
  }
  private func refresh() {
    for (row, ctrl) in zip(kinds.flatMap { $0.group(ctx.settingsDefaults).rows }, controls) {
      ctrl.apply(row, in: ctx)
    }
    invalidateMeasurement()
  }
}

/// Settings > Appearance sections for chat defaults, session list, workspace, and code typography.
public struct InterfaceAppearanceSections: SettingsContent {
  /// Creates the interface appearance sections.
  public init() {}
  /// Builds appearance preference controls for the current window.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let (store, isMac) = (context.settingsDefaults, platformValue(mac: true, ios: false))
    return settingsForm(in: context) { col in
      @MainActor func flag(
        _ title: LocalizedStringResource, _ detail: LocalizedStringResource = "", _ id: String,
        _ key: String, _ fallback: Bool = false
      ) -> NativeView {
        col.toggle(
          title, detail: detail, identifier: "settings." + id,
          isOn: store.setting(key, default: fallback))
      }
      @MainActor func pick<Option: RawRepresentable & CaseIterable & Equatable & Sendable>(
        _ title: String, _ detail: String? = nil, _ id: String, _ key: String,
        default fallback: Option, titleOf: (Option) -> String
      ) -> NativeView where Option.RawValue == String {
        col.choice(
          title, detail: detail, identifier: "settings." + id,
          selection: store.setting(key, default: fallback), choices: Array(Option.allCases),
          title: titleOf)
      }
      let hide = flag(
        "Hide unconfigured harnesses",
        "The new-session picker shows only harnesses set up on the selected host, instead of badging the others.",
        "hide-unconfigured-harnesses", InterfacePreferences.hideUnconfiguredHarnessesKey)
      let transcript = pick(
        "Default transcript view",
        "Whether terminal-backed chats open in Chat or Terminal. A terminal you open in a window stays open as its tab.",
        "default-transcript-view", TranscriptViewDefault.key, default: TranscriptViewDefault.chat,
        titleOf: \.title)
      let (visibility, chat) = (NativeSlot(frame: .zero), NativeSlot(frame: .zero))
      var showsVis = false
      col.onUpdate { ctx in
        let src = ctx.pickerVisibilitySource
        visibility.isHidden = src == nil
        if let src {
          if let ctrls = visibility.content as? PickerVisibilityControls {
            ctrls.update(src, in: ctx)
          } else {
            visibility.content = PickerVisibilityControls(source: src, in: ctx)
          }
        } else {
          visibility.content = nil
        }
        guard chat.content == nil || showsVis != (src != nil) else { return }
        showsVis = src != nil
        chat.content = ctx.group(
          "Chat defaults", showsVis ? [hide, visibility, transcript] : [hide, transcript])
      }
      let sessionRows =
        [
          pick(
            "Harness icons",
            "The mark at the start of each session and on a new session's agent. Color while active shows a session's brand colors while it runs or its sandbox is up.",
            "harness-icon", InterfacePreferences.harnessIconKey, default: HarnessIconStyle.default,
            titleOf: \.title)
        ]
        + (isMac
          ? [
            flag(
              "Show Pin and Archive buttons on session rows",
              "Turn this off to keep Pin and Archive in the session row’s More menu and right-click menu only, so they are harder to click by mistake.",
              "session-row-quick-actions", InterfacePreferences.sessionRowQuickActionsKey, true)
          ] : [])
      let workspaceRows =
        [
          pick(
            "Workspace panel", nil, "workspace-panel", InterfacePreferences.workspacePanelKey,
            default: WorkspacePanelDefault.collapsed, titleOf: \.title)
        ]
        + (isMac
          ? [
            flag(
              "Widen the window when opening the workspace panel", "", "widen-workspace-window",
              InterfacePreferences.widenWindowForInspectorKey)
          ] : []) + [
          pick(
            "Default tab", nil, "workspace-tab", InterfacePreferences.defaultWorkspaceTabKey,
            default: DefaultWorkspaceTab.files, titleOf: \.title)
        ]
      let code = NativeValue.constant(CodeTypography.shared)
      let family = ContentField("System monospaced", text: code.family, in: context)
      family.field.configureAccessibility(
        id: "settings.code-font-family", label: "Code font family")
      let sample = contentLabel("let answer = 42", font: Theme.codeFont, color: .secondaryText)
      col.onUpdate {
        family.setEditable($0.isEnabled)
        sample.font = CodeTypography.shared.nativeFont(size: 12)
      }
      return [
        chat, context.group("Session list", sessionRows),
        context.group(
          "Tabs",
          [
            flag(
              "Use tiling manager",
              "Arrange tabs in rows and columns. Turn off to use two side-by-side groups of tabs.",
              "tab-tiling", InterfacePreferences.tabTilingKey)
          ]),
        context.group(
          "Workspace",
          footer:
            "Whether chats open with the right panel shown, and its first tab. Showing or hiding the panel updates this.",
          workspaceRows),
        context.group(
          "Code typography",
          [
            col.pointSize(
              "Code font size", identifier: "settings.code-font-size", value: code.size,
              range: CodeTypography.sizes),
            ContentPair(context.caption("Code font family"), SizedContent(family, width: 220)),
            col.toggle(
              "Heavier code font", identifier: "settings.code-font-weight", isOn: code.isHeavier),
            sample,
          ]),
      ]
    }
  }
  /// Refreshes the mounted settings column for the latest window context.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? SettingsColumn)?.apply(context)
  }
}

struct PickerVisibilitySetting: SettingsContent {
  let source: PickerVisibilitySource
  func makeView(in ctx: NativeViewContext) -> NativeView {
    PickerVisibilityControls(source: source, in: ctx)
  }
}

final class PickerVisibilityControls: NativeSlot {
  private let summary: ContentLabel
  private let edit: ContentAction
  private let reset: ContentAction
  private let retry: ContentAction
  private let actions: NativeStack
  private let monitor = SettingsDefaultsMonitor()
  private var ctx: NativeViewContext
  private var source: PickerVisibilitySource?
  private var entries: [PickerVisibilityEntry] = []
  private var isLoaded = false
  private var failure: String?
  private var task: Task<Void, Never>?

  init(source: PickerVisibilitySource, in ctx: NativeViewContext) {
    self.ctx = ctx
    summary = contentLabel("", font: ctx.font(.caption1)).named(
      "settings.picker-visibility-summary")
    (edit, reset, retry) = (
      ContentAction("Edit…", in: ctx) {}, ContentAction("Show All", in: ctx) {},
      ContentAction("Retry", in: ctx) {}.named("settings.picker-visibility-retry")
    )
    actions = hStack(8, [retry, edit, reset])
    super.init(frame: .zero)
    edit.configureAccessibility(
      id: "settings.picker-visibility-edit", label: "Edit which agents the pickers show")
    reset.configureAccessibility(
      id: "settings.picker-visibility-reset", label: "Show all agents in the pickers")
    edit.invoke = { [weak self] in
      guard let self else { return }
      self.ctx.setting(\.presentationAnchor, self)
        .presentSheet("Show in Agent Pickers", size: CGSize(width: 440, height: 520)) {
          PickerVisibilityEditor(entries: self.entries, in: $0)
        }
    }
    reset.invoke = { [weak self] in
      self?.ctx.settingsDefaults.removeObject(forKey: PickerVisibility.key)
      self?.refresh()
    }
    retry.invoke = { [weak self] in self?.read() }
    let label = ctx.caption(
      "Show in agent pickers",
      detail:
        "Choose which of this server's harnesses and agents appear when you start a chat or set a "
        + "project default. Existing sessions are unaffected, and the entry you have selected "
        + "always stays visible.")
    content = ContentPair(vStack(3, [label, summary]), actions)
    update(source, in: ctx)
  }
  deinit { task?.cancel() }

  func update(_ source: PickerVisibilitySource, in ctx: NativeViewContext) {
    self.ctx = ctx
    monitor.watch(ctx.settingsDefaults) { [weak self] in self?.refresh() }
    let changed = source != self.source
    self.source = source
    if changed { read() } else { refresh() }
  }
  private func read() {
    task?.cancel()
    guard let source else { return }
    (entries, failure, isLoaded) = ([], nil, false)
    refresh()
    task = Task { [weak self] in
      let result = await source.load()
      guard !Task.isCancelled, let self else { return }
      switch result {
      case .loaded(let loaded): (entries, isLoaded) = (loaded, true)
      case .failed(let message): failure = message
      }
      refresh()
    }
  }
  private func refresh() {
    let hidden = PickerVisibility.hidden(in: ctx.settingsDefaults)
    summary.setContent(
      isLoaded
        ? (entries.isEmpty
          ? "No agents available on this server yet."
          : PickerVisibility.summary(entries, hidden: hidden))
        : (failure.map { "Couldn't load this server's harnesses and agents: \($0)" }
          ?? "Loading agents…"))
    (retry.isHidden, edit.isEnabled, reset.isEnabled) = (
      failure == nil, ctx.isEnabled && !entries.isEmpty,
      ctx.isEnabled && entries.contains { hidden.contains($0.name) }
    )
    actions.invalidateMeasurement()
  }
}

private final class PickerVisibilityEditor: NativeSlot {
  private let entries: [PickerVisibilityEntry]
  private let ctx: NativeViewContext
  private let results = NativeStack(spacing: 14, insets: ContentInsets(8))
  private let filter = NativeValue.local("")
  private let monitor = SettingsDefaultsMonitor()
  private let selection: NativeValue<Set<String>>

  init(entries: [PickerVisibilityEntry], in ctx: NativeViewContext) {
    (self.entries, self.ctx) = (entries, ctx)
    let store = ctx.settingsDefaults
    selection = .local(PickerVisibility.hidden(in: store))
    super.init(frame: .zero)
    let search = SearchField(
      "Filter harnesses and agents",
      text: NativeValue(
        { [filter] in filter.value },
        { [weak self] in
          self?.filter.value = $0
          self?.reload()
        }))
    let column = NativeStack(spacing: 10, insets: ContentInsets(12))
    column.append(search.makeView(in: ctx))
    column.append(NativeScrollPane(content: results), share: 1)
    content = column
    monitor.watch(store) { [selection] in
      let cur = PickerVisibility.hidden(in: store)
      if cur != selection.value { selection.value = cur }
    }
    reload()
  }

  private func reload() {
    let query = filter.value
    results.reset()
    for group in PickerVisibilityEntry.Group.allCases {
      let matches = entries.filter {
        $0.group == group
          && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)
            || $0.name.localizedCaseInsensitiveContains(query))
      }
      guard !matches.isEmpty else { continue }
      results.append(
        ctx.group(
          group.rawValue,
          matches.map { entry in
            let (store, selection) = (ctx.settingsDefaults, selection)
            let shown = NativeValue(
              { !selection.value.contains(entry.name) },
              { visible in
                var hidden = PickerVisibility.hidden(in: store)
                if visible { hidden.remove(entry.name) } else { hidden.insert(entry.name) }
                selection.value = hidden
                store.set(PickerVisibility.stored(hidden), forKey: PickerVisibility.key)
              })
            return ContentToggle(
              entry.title, isOn: shown,
              identifier: "settings.picker-visibility-toggle-\(entry.name)", in: ctx)
          }))
    }
  }
}

/// Import, export, and reset controls for web-compatible settings JSON files.
public struct SettingsDataSection: SettingsContent {
  private let flow: SettingsDataFlow
  /// Connects import and export actions to `theme`.
  public init(theme: ThemePreferences) { self.init(flow: SettingsDataFlow(theme: theme)) }
  init(flow: SettingsDataFlow) { self.flow = flow }
  /// Builds the settings data export/import/reset group.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    SettingsDataControls(flow, in: context)
  }
  enum ImportResult: Equatable {
    case imported(String)
    case failed(String)
  }
  static func importSettings(from url: URL, to defaults: UserDefaults = .standard) -> ImportResult {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    do {
      let count = SettingsPortability.apply(
        try SettingsPortability.settings(in: Data(contentsOf: url)), to: defaults)
      return .imported("Imported \(count) setting\(count == 1 ? "" : "s").")
    } catch let error as SettingsPortability.ImportError {
      return .failed(error.description)
    } catch {
      return .failed("Could not read the file: \(error.localizedDescription)")
    }
  }
}

@MainActor @Observable final class SettingsDataFlow {
  private(set) var exporting: SettingsFile?
  var isImporting = false
  private(set) var status: String?
  private(set) var failure: String?
  @ObservationIgnored private let theme: ThemePreferences
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let makeExport: () throws -> Data

  init(
    theme: ThemePreferences, defaults: UserDefaults = .standard,
    makeExport: (() throws -> Data)? = nil
  ) {
    (self.theme, self.defaults) = (theme, defaults)
    self.makeExport = makeExport ?? { try SettingsPortability.export(defaults) }
  }
  var isExporting: Bool {
    get { exporting != nil }
    set { if !newValue { exporting = nil } }
  }
  func beginExport() {
    do { exporting = SettingsFile(data: try makeExport()) } catch {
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
    case .success(let url):
      switch SettingsDataSection.importSettings(from: url, to: defaults) {
      case .imported(let message):
        reloadLivePreferences()
        show(status: message)
      case .failed(let message): show(failure: message)
      }
    case .failure(let error): show(failure: "Could not open: \(error.localizedDescription)")
    }
  }
  func resetAppearance() {
    SettingsPortability.resetAppearance(defaults)
    reloadLivePreferences()
    show(status: "Appearance reset.")
  }
  private func reloadLivePreferences() {
    theme.reload(from: defaults)
    CodeTypography.shared.reload()
  }
  private func show(status: String? = nil, failure: String? = nil) {
    (self.status, self.failure) = (status, failure)
  }
}

struct SettingsFile {
  static let readableContentTypes: [UTType] = [.json]
  let data: Data
}

private final class SettingsDataControls: NativeSlot {
  private let flow: SettingsDataFlow
  init(_ flow: SettingsDataFlow, in ctx: NativeViewContext) {
    self.flow = flow
    super.init(frame: .zero)
    let message = ObservedContent {
      if let failure = flow.failure {
        return contentCaption(
          failure, symbol: "exclamationmark.triangle", in: ctx, color: .systemRed)
      }
      return flow.status.map { ctx.formDetail($0) }
    }
    let buttons = [
      ctx.actionButton("Export…", id: "settings.data.export") { [weak self] in self?.save() },
      ctx.actionButton("Import…", id: "settings.data.import") { [weak self] in self?.open() },
      ctx.actionButton("Reset to Defaults…", id: "settings.data.reset") { [weak self] in
        guard let self else { return }
        _ = ctx.setting(\.presentationAnchor, self).confirm(
          "Reset appearance?",
          message: "This will reset every appearance choice back to its default.", accept: "Reset",
          destructive: true, action: flow.resetAppearance)
      },
    ]
    content = ctx.group(
      "Settings data", footer: "Settings files move between this app and Omnigent on the web.",
      platformValue(mac: [ContentPair(message, hStack(10, buttons))], ios: [message] + buttons))
  }

  #if os(macOS)
    private func save() {
      guard let window = unsafe window else { return }
      flow.beginExport()
      guard let file = flow.exporting else { return }
      let panel = NSSavePanel()
      (panel.allowedContentTypes, panel.nameFieldStringValue) = (
        [.json], SettingsPortability.fileName
      )
      panel.beginSheetModal(for: window) { [flow] response in
        flow.isExporting = false
        guard response == .OK, let url = panel.url else { return }
        do {
          try file.data.write(to: url, options: .atomic)
          flow.finishExport(.success(url))
        } catch { flow.finishExport(.failure(error)) }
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
    private var file: MessageTextExportFile?
    private lazy var pickerDelegate = DocumentPickerBridge(owner: self)
    private func presentPicker(_ picker: UIDocumentPickerViewController) {
      picker.delegate = pickerDelegate
      presentFromFront(picker)
    }
    private func save() {
      flow.beginExport()
      guard let export = flow.exporting else { return }
      do {
        let output = try MessageTextExportFile(
          data: export.data, filename: SettingsPortability.fileName)
        file = output
        presentPicker(UIDocumentPickerViewController(forExporting: [output.url], asCopy: true))
      } catch {
        flow.isExporting = false
        flow.finishExport(.failure(error))
      }
    }
    private func open() {
      flow.isImporting = true
      presentPicker(
        UIDocumentPickerViewController(forOpeningContentTypes: SettingsFile.readableContentTypes))
    }
    private final class DocumentPickerBridge: NSObject, UIDocumentPickerDelegate {
      weak var owner: SettingsDataControls?
      init(owner: SettingsDataControls) { self.owner = owner }
      func documentPicker(
        _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
      ) {
        defer { documentPickerWasCancelled(controller) }
        guard let owner, let url = urls.first else { return }
        if owner.flow.isImporting {
          owner.flow.finishImport(.success(url))
        } else {
          owner.flow.finishExport(.success(url))
        }
      }
      func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        guard let owner else { return }
        (owner.flow.isImporting, owner.flow.isExporting, owner.file) = (false, false, nil)
      }
    }
  #endif
}
