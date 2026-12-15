import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Password and SSO accounts share the identity row and sign-out action.
struct AccountSettingsPane: SettingsPane {
  let account: ServerAccountState?
  let actions: ServerSettingsActions

  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    let identity = ObservedContent {
      input.value.account.map { input.value.identity($0, in: context) }
    }
    let administration = ObservedContent {
      guard let account = input.value.account, account.offersAdminView else { return nil }
      let control = SettingsSwitchRow(
        title: "Admin view",
        detail: "Turn off to use your normal session access.",
        identifier: "settings.account.admin-view",
        isOn: NativeValue(
          get: { account.adminViewOn }, set: { input.value.actions.setAdminView?($0) }))
      var environment = context
      environment.isEnabled = context.isEnabled && input.value.actions.setAdminView != nil
      return settingsGroup("Administration", in: context, rows: [control.makeView(in: environment)])
    }
    let password = ObservedContent(
      reading: { input.value.account?.canChangePassword ?? true },
      render: { allowed in
        guard allowed else { return nil }
        return ChangePasswordPane.controls(
          NativeValue(get: { ChangePasswordPane(actions: input.value.actions) }, set: { _ in }),
          in: context)
      })
    return NativeStack(spacing: 16, views: [identity, administration, password])
  }

  private func identity(_ account: ServerAccountState, in context: NativeViewContext) -> NativeView
  {
    let name = NativeStack(
      spacing: 2,
      views: [
        contentLabel(account.userID, font: context.font(.body), selectable: true)
      ])
    if account.isAdmin { name.append(context.formDetail("Administrator")) }
    let row = NativeStack(.horizontal, spacing: 8, alignment: .center)
    row.append(contentIcon("person.crop.circle"))
    row.append(name, share: 1)
    if let signOut = actions.signOut {
      row.append(
        ContentAction("Sign Out…", in: context) {
          context.confirm(
            "Sign out of this server?",
            message: "Windows on this server return to the sign-in screen.", accept: "Sign Out",
            action: signOut)
        })
    }
    row.identify("settings.account.identity")
    return settingsGroup("Signed in as", in: context, rows: [row])
  }
}

/// Password fields survive failed submissions and refreshes of the surrounding account.
struct ChangePasswordPane: SettingsPane {
  let actions: ServerSettingsActions

  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    let current = NativeValue.local("")
    let next = NativeValue.local("")
    let confirmation = NativeValue.local("")
    let changed = NativeValue.local(false)
    let busy = NativeValue.local(false)
    let status = ObservedContent {
      if changed.value, current.value.isEmpty, next.value.isEmpty, confirmation.value.isEmpty {
        return contentCaption("Password changed", symbol: "checkmark.circle", in: context)
      }
      guard !confirmation.value.isEmpty, confirmation.value != next.value else { return nil }
      return context.formDetail("The new passwords don't match.", color: .systemRed)
    }
    let submit = SettingsSubmit("Change Password", in: context) {
      !current.value.isEmpty && !next.value.isEmpty && next.value == confirmation.value
        && !busy.value
        && input.value.actions.changePassword != nil
    } action: {
      guard let change = input.value.actions.changePassword else { return }
      busy.value = true
      Task { [old = current.value, password = next.value] in
        changed.value = await change(old, password)
        if changed.value { (current.value, next.value, confirmation.value) = ("", "", "") }
        busy.value = false
      }
    }
    return settingsGroup(
      "Change password",
      footer: "Your other sessions and command-line sign-ins are signed out.", in: context,
      rows: [
        ContentField("Current password", text: current, secure: true, in: context),
        ContentField("New password", text: next, secure: true, in: context),
        ContentField("Confirm new password", text: confirmation, secure: true, in: context),
        context.settingsActions([submit], leading: status),
      ])
  }
}
