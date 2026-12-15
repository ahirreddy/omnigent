import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Accounts, with password reset and removal on password-account servers.
struct MembersPane: SettingsPane {
  let members: [ServerMember]
  let actions: ServerSettingsActions
  var errorMessage: String?

  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    ObservedContent {
      let source = input.value
      var rows: [NativeView] = []
      if let invite = source.actions.invite {
        let button = ContentAction("Invite Member…", symbol: "person.badge.plus", in: context) {
          context.presentSheet(
            "Invite a Member", size: CGSize(width: 440, height: 300), showsDone: false
          ) {
            InviteMemberSheet.controls(
              NativeValue(
                get: {
                  InviteMemberSheet(invite: invite, errorMessage: input.value.errorMessage)
                }, set: { _ in }), in: $0)
          }
        }
        button.identify("settings.invite-member")
        rows.append(button)
      }
      if source.members.isEmpty { rows.append(context.formDetail("No members.")) }
      for member in source.members {
        let row = NativeStack(.horizontal, spacing: 8, alignment: .center)
        row.append(AuthorAvatar(name: member.id).makeView(in: context))
        row.append(
          context.settingsCaption(
            member.id,
            detail: member.detail.isEmpty ? nil : member.detail), share: 1)
        if member.isAdmin { row.append(context.formDetail("Admin")) }
        if source.hasActions(member) {
          let menu = contentMenu("Member actions", symbol: "ellipsis.circle", in: context) {
            input.value.commands(member.id, in: context)
          }
          menu.identify("settings.member-actions")
          row.append(menu)
        }
        rows.append(row)
      }
      return settingsGroup(
        footer: "Roles are set by the server's admin list.", in: context, rows: rows)
    }
  }

  private func hasActions(_ member: ServerMember) -> Bool {
    (member.canResetPassword && actions.resetPassword != nil)
      || (member.canRemove && actions.removeMember != nil)
  }

  private func commands(_ id: String, in context: NativeViewContext) -> [TabMenuEntry] {
    guard let member = members.first(where: { $0.id == id }) else { return [] }
    var commands: [TabMenuEntry] = []
    if member.canResetPassword, let reset = actions.resetPassword {
      commands.append(
        .action(
          .init(title: "Reset Password…") {
            Task {
              guard let password = await reset(member) else { return }
              context.confirm(
                "New password for \(member.id)",
                message:
                  "\(password)\n\nShown once. Send it to them privately; their sessions were signed out.",
                accept: "Copy", cancel: "Done"
              ) { Pasteboard.copy(password) }
            }
          }))
    }
    if member.canRemove, let remove = actions.removeMember {
      commands.append(
        .action(
          .init(title: "Remove…", symbol: "trash") {
            context.confirm(
              "Remove \(member.id)?", message: "They are signed out and can no longer sign in.",
              accept: "Remove", destructive: true
            ) { remove(member) }
          }))
    }
    return commands
  }
}

/// A confirmation keeps its label while the table checks the latest permissions on approval.
struct PolicyRemoval {
  let name: String
  let confirm: @MainActor () -> Void

  func present(in context: NativeViewContext) {
    context.confirm(
      "Remove \(name)?",
      message:
        "This removes the global policy from all sessions. Existing session-level policies with the same handler are unaffected.",
      accept: "Remove", destructive: true, action: confirm)
  }
}

/// Policies shared by every new session.
struct PoliciesPane: SettingsPane {
  let policies: [ServerSettingRow]
  var templates: [PolicyTemplate] = []
  let actions: ServerSettingsActions
  var errorMessage: String?

  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    let add = ObservedContent {
      guard let action = input.value.actions.addPolicy else { return nil }
      let button = ContentAction("Add Policy…", symbol: "plus", in: context) {
        context.presentSheet(
          "Add Global Policy", size: CGSize(width: 520, height: 520), showsDone: false
        ) {
          AddPolicySheet.controls(
            NativeValue(
              get: {
                AddPolicySheet(
                  templates: input.value.templates, add: action,
                  errorMessage: input.value.errorMessage)
              }, set: { _ in }), in: $0)
        }
      }
      button.identify("settings.add-policy")
      return button
    }
    let footer = "Default policies apply to every new session on this server."
    #if os(macOS)
      let form = SettingsColumn(in: context)
      let table = BoundControl(input.value.table(in: context), in: context)
      let empty = context.formDetail("No default policies.")
      let slot = NativeSlot(frame: .zero)
      form.stack.append(add)
      form.stack.append(slot, share: 1)
      form.stack.append(contentDivider(), fixed: 1)
      form.stack.append(context.formDetail(footer))
      form.onUpdate { context in
        table.apply(input.value.table(in: context), in: context)
        slot.content = input.value.policies.isEmpty ? empty : table
      }
      form.apply(context)
      return form
    #else
      return ObservedContent {
        var rows: [NativeView] = [add]
        if input.value.policies.isEmpty { rows.append(context.formDetail("No default policies.")) }
        for row in input.value.policies { rows.append(policy(row, input: input, in: context)) }
        return settingsGroup(footer: footer, in: context, rows: rows)
      }
    #endif
  }

  #if os(macOS)
    private func table(in context: NativeViewContext) -> MacPolicyTable {
      MacPolicyTable(
        rows: policies, setEnabled: actions.setPolicyEnabled, remove: actions.deletePolicy,
        requestRemoval: { $0.present(in: context) })
    }
  #else
    private static func policy(
      _ row: ServerSettingRow, input: NativeValue<Self>,
      in context: NativeViewContext
    ) -> NativeView {
      let toggle = ContentToggle(
        row.name,
        isOn: NativeValue(
          get: { row.isEnabled },
          set: { input.value.actions.setPolicyEnabled?(row, $0) }), in: context)
      toggle.setEnabled(
        context.isEnabled && !row.isReadOnly && input.value.actions.setPolicyEnabled != nil)
      let line = NativeStack(.horizontal, spacing: 8, alignment: .center)
      line.append(
        NativeStack(spacing: 4, views: [toggle, context.formDetail(row.policyDetail)]), share: 1)
      if !row.isReadOnly, input.value.actions.deletePolicy != nil {
        let remove = ContentAction(
          "Delete \(row.name)", symbol: "trash", iconOnly: true, in: context
        ) {
          PolicyRemoval(name: row.name) {
            guard let current = input.value.policies.first(where: { $0.id == row.id }),
              !current.isReadOnly
            else {
              return
            }
            input.value.actions.deletePolicy?(current)
          }.present(in: context)
        }
        remove.tintColor = .systemRed
        line.append(remove)
      }
      return line
    }
  #endif
}

extension ServerSettingRow {
  var policyDetail: String { isReadOnly ? "From the server's config file" : detail }
}
