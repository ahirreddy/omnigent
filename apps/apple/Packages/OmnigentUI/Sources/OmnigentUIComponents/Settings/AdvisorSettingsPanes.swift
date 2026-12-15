import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The workspace setting also governs the caller's ability to opt in.
struct AdvisorSettingsPane: SettingsPane {
  let state: AdvisorViewState?
  let actions: AdvisorActions

  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    ObservedContent { input.value.switchSection(for: .user, in: context) }
  }

  func switchSection(for scope: AdvisorSwitch, in context: NativeViewContext) -> NativeView {
    var rows: [NativeView] = []
    let admin = scope == .workspace
    switch state?.settings ?? .loading {
    case .loading: rows.append(LoadingCaptionView(title: "Loading…"))
    case .failed:
      rows.append(
        advisorFailure("Couldn’t load Omni Advisor settings.", retry: actions.retry, in: context))
    case .ready(let switches):
      let explanation: LocalizedStringResource
      if admin {
        explanation =
          "Let Omni Advisor post follow-ups, related information, and reminders to each user’s Inbox. Users can turn it off for themselves."
      } else if switches.workspaceEnabled {
        explanation =
          "Omni Advisor reads your recent sessions on a schedule and posts follow-ups, related information, and reminders to your Inbox."
      } else {
        explanation = "An admin turned Omni Advisor off for this workspace."
      }
      var values = context
      values.isEnabled =
        context.isEnabled && (admin || switches.workspaceEnabled)
        && state?.isSavingSwitch != true && actions.setEnabled != nil
      let row = SettingsSwitchRow(
        title: "Omni Advisor", detail: explanation,
        identifier: admin ? "settings.advisor-workspace-switch" : "settings.advisor-switch",
        isOn: NativeValue(
          get: { admin ? switches.workspaceEnabled : switches.userOn },
          set: { actions.setEnabled?(scope, $0) }))
      rows.append(row.makeView(in: values))
    }
    if let error = state?.switchError { rows.append(context.settingsError(error)) }
    return settingsGroup(admin ? "Omni Advisor" : nil, in: context, rows: rows)
  }
}

private func advisorFailure(
  _ error: String, retry: (@MainActor () -> Void)?,
  in context: NativeViewContext
) -> NativeView {
  let message = context.settingsError(error)
  guard let retry else { return message }
  return ContentPair(message, ContentAction("Retry", in: context, action: retry))
}

/// Workspace switch, shared instructions, and immediate runs for selected users.
struct AdvisorAdminSections: SettingsPane {
  let state: AdvisorViewState
  let actions: AdvisorActions

  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    let workspace = ObservedContent {
      AdvisorSettingsPane(state: input.value.state, actions: input.value.actions)
        .switchSection(for: .workspace, in: context)
    }
    return NativeStack(
      spacing: 16,
      views: [
        workspace, promptSection(input, in: context), runSection(input, in: context),
      ])
  }

  private static func promptSection(_ input: NativeValue<Self>, in context: NativeViewContext)
    -> NativeView
  {
    let draft = NativeValue<String?>.local(nil)
    let editor = ObservedContent(
      reading: { input.value.state.prompt ?? .loading },
      render: { status in
        switch status {
        case .loading: return LoadingCaptionView(title: "Loading…")
        case .failed(let message):
          return advisorFailure(message, retry: input.value.actions.retryPrompt, in: context)
        case .ready(let prompt, let overridden):
          return promptEditor(
            prompt, overridden: overridden, draft: draft, input: input, in: context)
        }
      })
    let error = ObservedContent { input.value.state.promptError.map(context.settingsError) }
    return settingsGroup(
      "Prompt",
      footer:
        "Replaces Omni Advisor’s built-in instructions for every user, starting with the next run. "
        + "Restoring the default follows the built-in prompt again as releases update it.",
      in: context, rows: [NativeStack(spacing: 8, views: [editor, error])])
  }

  private static func promptEditor(
    _ prompt: String, overridden: Bool, draft: NativeValue<String?>,
    input: NativeValue<Self>, in context: NativeViewContext
  ) -> NativeView {
    let form = SettingsColumn(in: context)
    let field = ContentField(
      "Prompt",
      text: NativeValue(
        get: { draft.value ?? prompt }, set: { draft.value = $0 }), lines: 11...24, in: context)
    field.identify("settings.advisor-prompt")
    field.describeContent("Prompt")
    field.setFont(.monospacedSystemFont(ofSize: context.font(.callout).pointSize, weight: .regular))
    form.onUpdate { context in
      field.setEditable(context.isEnabled && !input.value.state.isSavingPrompt)
    }
    func save(_ value: String?) {
      guard let perform = input.value.actions.savePrompt else { return }
      Task { if let saved = await perform(value) { draft.value = saved } }
    }
    let restore = SettingsSubmit(
      "Restore Default", identifier: "settings.advisor-prompt-restore", in: context
    ) {
      !input.value.state.isSavingPrompt && overridden && input.value.actions.savePrompt != nil
    } action: {
      save(nil)
    }
    let submit = SettingsSubmit(
      "Save Prompt", identifier: "settings.advisor-prompt-save", in: context
    ) {
      guard let text = draft.value, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else {
        return false
      }
      return !input.value.state.isSavingPrompt && text != prompt
        && input.value.actions.savePrompt != nil
    } action: {
      save(draft.value)
    }
    let caption = context.formDetail(
      overridden ? "Using a custom prompt" : "Using the built-in prompt")
    form.stack.append(field)
    #if os(macOS)
      form.stack.append(context.settingsActions([restore, submit], leading: caption))
    #else
      for control in [caption, submit, restore] { form.stack.append(control) }
    #endif
    form.apply(context)
    return form
  }

  private static func runSection(_ input: NativeValue<Self>, in context: NativeViewContext)
    -> NativeView
  {
    let users = NativeValue.local("")
    let field = ContentField("alice@example.com, bob@example.com or *", text: users, in: context)
    field.field.describeContent("Users to run for")
    field.field.identify("settings.advisor-run-users")
    #if os(iOS)
      field.field.autocapitalizationType = .none
      field.field.autocorrectionType = .no
      field.field.keyboardType = .emailAddress
    #endif
    let run = SettingsSubmit("Run Now", identifier: "settings.advisor-run", in: context) {
      !input.value.state.isRunning && !isBlank(users.value) && input.value.actions.run != nil
    } action: {
      input.value.actions.run?(users.value)
    }
    let summary = ObservedContent {
      guard let message = input.value.state.runSummary else { return nil }
      let label = context.formDetail(message)
      label.identify("settings.advisor-run-summary")
      return label
    }
    let error = ObservedContent { input.value.state.runError.map(context.settingsError) }
    return settingsGroup(
      "Run now",
      footer:
        "Start runs right away for these users, separated by commas or spaces, or * for everyone who has "
        + "Omni Advisor on. Users who have not started a session since it was enabled have no run to start yet.",
      in: context,
      rows: [NativeStack(spacing: 8, views: [ContentPair(field, run), summary, error])])
  }

  static func isBlank(_ users: String) -> Bool {
    users.split(whereSeparator: { $0 == "," || $0.isWhitespace }).isEmpty
  }
}
