import OmnigentWorkspaceUI
public import SwiftUI

/// Settings › General › Links and Sub-agents: in-app links and sub-agents in a new window.
public struct LinksAndSessionsSettingsSection: View {
  @AppStorage(InterfacePreferences.openLinksInAppKey) private var openLinksInApp = false
  @AppStorage(InterfacePreferences.openSubagentsInPanelKey) private var openSubagentsInPanel =
    false

  /// Creates the section.
  public init() {}

  /// The section.
  public var body: some View {
    Section("Links and Sub-agents") {
      Toggle(isOn: $openLinksInApp) {
        Text("Open links in the in-app browser")
        Text("Open web links from chat and terminals inside Omnigent.")
      }
      .accessibilityIdentifier("settings.open-links-in-app")
      .settingsSearchAnchor("settings.open-links-in-app")
      Toggle(isOn: $openSubagentsInPanel) {
        Text("Open sub-agents in a new window")
        Text(
          "On: a sub-agent opens in a window of its own, beside this one. Off: it opens in a "
            + "tab beside its session's chat. On iPhone, sub-agents always open in a tab.")
      }
      .accessibilityIdentifier("settings.open-subagents-in-panel")
      .settingsSearchAnchor("settings.open-subagents-in-panel")
    }
  }
}

/// Settings › Appearance extras, as the web's: the new-session picker, the session list's
/// harness icons, the right panel's defaults and code typography.
public struct InterfaceAppearanceSections: View {
  @AppStorage(InterfacePreferences.hideUnconfiguredHarnessesKey) private var hideUnconfigured =
    false
  @AppStorage(InterfacePreferences.tabTilingKey) private var tabTiling = false
  @AppStorage(InterfacePreferences.workspacePanelKey) private var workspacePanel =
    WorkspacePanelDefault.collapsed
  @AppStorage(InterfacePreferences.defaultWorkspaceTabKey) private var workspaceTab =
    DefaultWorkspaceTab.files
  @AppStorage(TranscriptViewDefault.key) private var transcriptView = TranscriptViewDefault.chat
  @AppStorage(InterfacePreferences.harnessIconKey) private var harnessIcon = HarnessIconStyle
    .default
  @AppStorage(InterfacePreferences.sessionRowQuickActionsKey) private var rowQuickActions = true
  #if os(macOS)
    @AppStorage(InterfacePreferences.widenWindowForInspectorKey) private var widenWindow = false
  #endif
  @Environment(\.pickerVisibilitySource) private var pickerSource
  @Bindable private var code = CodeTypography.shared

  /// Creates the sections.
  public init() {}

  /// The sections.
  public var body: some View {
    Section("Chat defaults") {
      Toggle(isOn: $hideUnconfigured) {
        Text("Hide unconfigured harnesses")
        Text(
          "The new-session picker shows only harnesses set up on the selected host, instead of "
            + "badging the others.")
      }
      .accessibilityIdentifier("settings.hide-unconfigured-harnesses")
      .settingsSearchAnchor("settings.hide-unconfigured-harnesses")
      if let pickerSource {
        PickerVisibilitySetting(source: pickerSource)
      }
      Picker(selection: $transcriptView) {
        ForEach(TranscriptViewDefault.allCases) { Text($0.title).tag($0) }
      } label: {
        Text("Default transcript view")
        Text(
          "Whether terminal-backed chats open in Chat or Terminal. A terminal you open in a "
            + "window stays open as its tab.")
      }
      .accessibilityIdentifier("settings.default-transcript-view")
      .settingsSearchAnchor("settings.default-transcript-view")
    }
    Section("Session list") {
      Picker(selection: $harnessIcon) {
        ForEach(HarnessIconStyle.allCases, id: \.self) { Text($0.title).tag($0) }
      } label: {
        Text("Harness icons")
        Text(
          "The mark at the start of each session and on a new session's agent. Color while "
            + "active shows a session's brand colors while it runs or its sandbox is up.")
      }
      .accessibilityIdentifier("settings.harness-icon")
      .settingsSearchAnchor("settings.harness-icon")
      #if os(macOS)
        Toggle(isOn: $rowQuickActions) {
          Text("Show Pin and Archive buttons on session rows")
          Text(
            "Turn this off to keep Pin and Archive in the session row\u{2019}s More menu and "
              + "right-click menu only, so they are harder to click by mistake.")
        }
        .accessibilityIdentifier("settings.session-row-quick-actions")
        .settingsSearchAnchor("settings.session-row-quick-actions")
      #endif
    }
    Section("Tabs") {
      Toggle(isOn: $tabTiling) {
        Text("Use tiling manager")
        Text("Arrange tabs in rows and columns. Turn off to use two side-by-side groups of tabs.")
      }
      .accessibilityIdentifier("settings.tab-tiling")
      .settingsSearchAnchor("settings.tab-tiling")
    }
    Section {
      Picker("Workspace panel", selection: $workspacePanel) {
        ForEach(WorkspacePanelDefault.allCases) { Text($0.title).tag($0) }
      }
      .accessibilityIdentifier("settings.workspace-panel")
      .settingsSearchAnchor("settings.workspace-panel")
      #if os(macOS)
        Toggle("Widen the window when opening the workspace panel", isOn: $widenWindow)
          .accessibilityIdentifier("settings.widen-workspace-window")
          .settingsSearchAnchor("settings.widen-workspace-window")
      #endif
      Picker("Default tab", selection: $workspaceTab) {
        ForEach(DefaultWorkspaceTab.allCases) { Text($0.title).tag($0) }
      }
      .accessibilityIdentifier("settings.workspace-tab")
      .settingsSearchAnchor("settings.workspace-tab")
    } header: {
      Text("Workspace")
    } footer: {
      Text(
        "Whether chats open with the right panel shown, and its first tab. Showing or hiding "
          + "the panel updates this.")
    }
    Section("Code typography") {
      LabeledContent("Code font size") {
        Stepper(value: $code.size, in: CodeTypography.sizes, step: 1) {
          Text("\(Int(code.size)) pt").monospacedDigit()
        }
      }
      .accessibilityIdentifier("settings.code-font-size")
      .settingsSearchAnchor("settings.code-font-size")
      TextField("Code font family", text: $code.family, prompt: Text("System monospaced"))
        .accessibilityIdentifier("settings.code-font-family")
        .settingsSearchAnchor("settings.code-font-family")
      Toggle("Heavier code font", isOn: $code.isHeavier)
        .accessibilityIdentifier("settings.code-font-weight")
        .settingsSearchAnchor("settings.code-font-weight")
      Text("let answer = 42").font(CodeTypography.shared.font(size: 12))
        .foregroundStyle(.secondary)
    }
  }
}
