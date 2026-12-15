import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Server-owned choices share an action and opt out of editing independently.
private struct SharingChoice {
  let title: String
  let detail: String?
  let identifier: String
  let value: String
  let choices: [SettingChoice]
  let editable: Bool

  func control(
    in context: NativeViewContext, actions: ServerSettingsActions,
    change: @escaping (String) -> SharingChange
  ) -> NativeView {
    let values = context.setting(
      \.isEnabled, context.isEnabled && editable && actions.changeSharing != nil)
    let form = SettingsColumn(in: values)
    let selection = NativeValue(get: { value }, set: { actions.changeSharing?(change($0)) })
    form.stack.append(
      form.choice(
        title, detail: detail, identifier: identifier, selection: selection,
        choices: choices.map(\.id)
      ) { id in choices.first { $0.id == id }?.title ?? id })
    form.apply(values)
    return form
  }
}

/// Public links and their maximum and default grants depend on the current sharing tier.
struct SharingPane: SettingsPane {
  let sharing: SharingViewState?
  let actions: ServerSettingsActions

  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    ObservedContent {
      guard let sharing = input.value.sharing else { return nil }
      let choice = SharingChoice(
        title:
          "Who can share", detail: tierDescription(sharing.mode),
        identifier: "settings.sharing.mode", value: sharing.mode, choices: sharing.modeChoices,
        editable: sharing.modeEditable
      ).control(
        in: context, actions: input.value.actions,
        change: SharingChange.mode)
      return NativeStack(
        spacing: 16,
        views: [
          settingsGroup("Session sharing", in: context, rows: [choice]),
          input.value.publicSharing(sharing, in: context),
        ])
    }
  }

  private func publicSharing(_ sharing: SharingViewState, in context: NativeViewContext)
    -> NativeView
  {
    let sharingOff = sharing.mode == "off"
    let note = managedNote(sharing.publicSharingEditable)
    let detail: LocalizedStringResource =
      sharingOff
      ? "Turn sharing on to use public access."
      : "Allow sharing a session with anyone who has the link and can sign in. When off, new public grants are rejected; existing ones stay accessible and can be revoked.\(note)"
    let publicRow = SettingsSwitchRow(
      title: "Public access", detail: detail,
      identifier: "settings.sharing.public-access",
      isOn: NativeValue(
        get: { sharing.publicSharing && !sharingOff },
        set: { actions.changeSharing?(.publicSharing($0)) }))
    let active = !sharingOff && sharing.publicSharingEditable && actions.changeSharing != nil
    var rows: [NativeView] = [
      publicRow.makeView(in: context.setting(\.isEnabled, context.isEnabled && active))
    ]
    if let level = sharing.publicLevel, !sharing.publicLevelChoices.isEmpty {
      rows.append(
        SharingChoice(
          title:
            "Maximum public permission",
          detail: "The maximum access a public link can grant. Lowering this to Read also limits "
            + "existing public Edit grants. Raising it does not upgrade Read grants."
            + managedNote(sharing.publicLevelEditable),
          identifier: "settings.sharing.public-permission", value: level,
          choices: sharing.publicLevelChoices, editable: sharing.publicLevelEditable
        ).control(in: context, actions: actions, change: SharingChange.publicLevel))
    }
    if let visibility = sharing.defaultPublic, !sharing.defaultPublicChoices.isEmpty {
      let blocked =
        sharingOff
        ? "Turn sharing on to change the default visibility."
        : sharing.publicSharing ? nil : "Turn on public access to change the default visibility."
      rows.append(
        SharingChoice(
          title:
            "Share new sessions by default",
          detail: blocked
            ?? "New sessions start with public read access for anyone with the link who "
            + "can sign in. Owners can revoke it in Share. Existing sessions are unchanged."
            + managedNote(sharing.defaultPublicEditable), identifier: "settings.sharing.default",
          value: visibility, choices: sharing.defaultPublicChoices,
          editable: sharing.defaultPublicEditable && blocked == nil
        ).control(in: context, actions: actions, change: SharingChange.defaultPublic))
    }
    return settingsGroup("Public sharing", in: context, rows: rows)
  }

  /// The web's explanation of each sharing tier.
  static func tierDescription(_ mode: String) -> String? {
    switch mode {
    case "on":
      "Anyone with manage access can share a session at any level (read, edit, or manage) and "
        + "toggle public / workspace read."
    case "read_only":
      "New shares are capped at read (view) access. Edit and manage grants are rejected."
    case "restricted_read_only":
      "Read-only, and sessions whose working directory is a home directory or the filesystem "
        + "root cannot be shared at all, not even read."
    case "off":
      "Sharing is disabled. No new grants can be created and the Share control is hidden."
    default: nil
    }
  }

  private func managedNote(_ editable: Bool) -> String {
    editable ? "" : " Managed by this deployment and can't be changed here."
  }

}

/// Nested agent destinations and workspace-level Advisor controls.
struct AdminGeneralPane: SettingsPane {
  let sharing: SharingViewState?
  var advisor: AdvisorViewState?
  let actions: ServerSettingsActions

  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    let nested = ObservedContent {
      guard let sharing = input.value.sharing, let destinations = sharing.nestedAgentDestinations
      else {
        return nil
      }
      let choice = SharingChoice(
        title:
          "Nested agents start on", detail: description(destinations),
        identifier: "settings-nested-agent-destinations", value: destinations,
        choices: sharing.nestedAgentDestinationChoices,
        editable: sharing.nestedAgentDestinationsEditable
      ).control(
        in: context, actions: input.value.actions, change: SharingChange.nestedAgentDestinations)
      return settingsGroup("Nested agent destinations", in: context, rows: [choice])
    }
    let advisor = ObservedContent(
      reading: { input.value.advisor?.showsAdminControls == true },
      render: { show in
        guard show else { return nil }
        let source = NativeValue(
          get: {
            AdvisorAdminSections(
              state: input.value.advisor ?? AdvisorViewState(settings: .loading),
              actions: input.value.actions.advisor)
          }, set: { _ in })
        return AdvisorAdminSections.controls(source, in: context)
      })
    return NativeStack(spacing: 16, views: [nested, advisor])
  }

  /// The web's explanation of each destination.
  static func description(_ destinations: String) -> String? {
    switch destinations {
    case "current_host":
      "New agents must run on the same host as the session they are added from."
    case "current_host_or_new_sandbox":
      "New agents can use the current host or start in a fresh managed sandbox."
    case "any_host":
      "New agents can use the current host, another connected host, or a fresh managed sandbox."
    default: nil
    }
  }
}
