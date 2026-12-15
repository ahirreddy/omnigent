import Foundation
public import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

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
