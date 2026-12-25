import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct MembersPane: SettingsPane {
  let members: [ServerMember]
  var accountsEnabled = true
  var currentUserID: String?
  var now: Date = .now
  let actions: ServerSettingsActions
  var errorMessage: String?

  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView {
    ObservedContent {
      let source = input.value
      var rows: [NativeView] = []
      if let invite = source.actions.invite {
        rows.append(
          ctx.actionButton(
            "Invite Member…", symbol: "person.badge.plus", id: "settings.invite-member"
          ) {
            ctx.presentSheet(
              "Invite a Member", size: CGSize(width: 440, height: 300), showsDone: false
            ) {
              InviteMemberSheet.controls(
                .readOnly {
                  InviteMemberSheet(invite: invite, errorMessage: input.value.errorMessage)
                }, in: $0)
            }
          })
      }
      if source.members.isEmpty { rows.append(ctx.formDetail("No members.")) }
      for member in source.members {
        var trailing: [NativeView] = member.isAdmin ? [ctx.formDetail("Admin")] : []
        if source.hasActions(member) {
          let menu = contentMenu("Member actions", symbol: "ellipsis.circle", in: ctx) {
            input.value.commands(member.id, in: ctx)
          }
          menu.identify("settings.member-actions")
          trailing.append(menu)
        }
        rows.append(
          settingsRow(
            leading: AuthorAvatar(name: member.id).makeView(in: ctx),
            ctx.caption(member.id, detail: member.lastSignedInDetail(now: source.now).nilIfEmpty),
            trailing: trailing))
      }
      return ctx.group(footer: "Roles are set by the server's admin list.", rows)
    }
  }

  private func hasActions(_ member: ServerMember) -> Bool {
    (member.canResetPassword(accountsEnabled: accountsEnabled) && actions.resetPassword != nil)
      || (member.canRemove(accountsEnabled: accountsEnabled, currentUserID: currentUserID)
        && actions.removeMember != nil)
  }

  private func commands(_ id: String, in ctx: NativeViewContext) -> [TabMenuEntry] {
    guard let member = members.first(where: { $0.id == id }) else { return [] }
    var items: [TabMenuEntry] = []
    if member.canResetPassword(accountsEnabled: accountsEnabled), let reset = actions.resetPassword
    {
      items.append(
        .action(
          .init(title: "Reset Password…") {
            Task {
              guard let password = await reset(member) else { return }
              ctx.confirm(
                "New password for \(member.id)",
                message:
                  "\(password)\n\nShown once. Send it to them privately; their sessions were signed out.",
                accept: "Copy", cancel: "Done"
              ) { Pasteboard.copy(password) }
            }
          }))
    }
    if member.canRemove(accountsEnabled: accountsEnabled, currentUserID: currentUserID),
      let remove = actions.removeMember
    {
      items.append(
        .action(
          .init(title: "Remove…", symbol: "trash") {
            ctx.confirm(
              "Remove \(member.id)?", message: "They are signed out and can no longer sign in.",
              accept: "Remove", destructive: true
            ) { remove(member) }
          }))
    }
    return items
  }
}

struct PolicyRemoval {
  let name: String
  let confirm: @MainActor () -> Void
  func present(in ctx: NativeViewContext) {
    ctx.confirm(
      "Remove \(name)?",
      message:
        "This removes the global policy from all sessions. Existing session-level policies with the same handler are unaffected.",
      accept: "Remove", destructive: true, action: confirm)
  }
}

extension ServerSettingRow {
  var policyDetail: String { isReadOnly ? "From the server's config file" : detail }
}

struct PoliciesPane: SettingsPane {
  let policies: [ServerSettingRow]
  var templates: [PolicyTemplate] = []
  let actions: ServerSettingsActions
  var errorMessage: String?

  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView {
    ObservedContent {
      let source = input.value
      var rows: [NativeView] = []
      if let action = source.actions.addPolicy {
        rows.append(
          ctx.actionButton("Add Policy…", symbol: "plus", id: "settings.add-policy") {
            ctx.presentSheet(
              "Add Global Policy", size: CGSize(width: 520, height: 520), showsDone: false
            ) {
              AddPolicySheet.controls(
                .readOnly {
                  AddPolicySheet(
                    templates: input.value.templates, add: action,
                    errorMessage: input.value.errorMessage)
                }, in: $0)
            }
          })
      }
      if source.policies.isEmpty { rows.append(ctx.formDetail("No default policies.")) }
      for row in source.policies {
        let toggle = ctx.switchRow(
          "\(row.name)", detail: "\(row.policyDetail)", id: "settings.policy-\(row.stableID)",
          isOn: NativeValue({ row.isEnabled }, { input.value.actions.setPolicyEnabled?(row, $0) }),
          enabled: !row.isReadOnly && source.actions.setPolicyEnabled != nil)
        var trailing: [NativeView] = []
        if !row.isReadOnly, source.actions.deletePolicy != nil {
          trailing.append(
            ctx.actionButton(
              "Delete \(row.name)", symbol: "trash", iconOnly: true, tint: .systemRed
            ) {
              PolicyRemoval(name: row.name) {
                if let latest = input.value.policies.first(where: { $0.stableID == row.stableID }),
                  !latest.isReadOnly
                {
                  input.value.actions.deletePolicy?(latest)
                }
              }.present(in: ctx)
            })
        }
        rows.append(settingsRow(toggle, trailing: trailing))
      }
      return ctx.group(footer: "Default policies apply to every new session on this server.", rows)
    }
  }
}

struct InviteMemberSheet: SettingsPane {
  let invite: @MainActor (Bool) async -> MemberInviteLink?
  let errorMessage: String?

  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView {
    let (link, admin, creating, failed) = (
      NativeValue<MemberInviteLink?>.local(nil), NativeValue.local(false), NativeValue.local(false),
      NativeValue.local(false)
    )
    return ObservedContent {
      if let invite = link.value {
        let expires =
          invite.expiresDate.map {
            " and expires \($0.formatted(date: .abbreviated, time: .shortened))"
          } ?? ""
        let url = contentLabel(
          invite.url, font: .monospaced(size: ctx.font(.callout).pointSize), selectable: true
        ).named("settings.invite-link")
        return ctx.scrollPage([
          ctx.formHeading("Invite Link"),
          ctx.formDetail("Send this link to the new member. It works once\(expires)."),
          ctx.group([url]),
          ctx.bar([
            ContentAction("Copy Link", in: ctx) { Pasteboard.copy(invite.url) },
            ctx.submitButton("Done", primary: true, action: ctx.dismiss),
          ]),
        ])
      }
      let feedback = ObservedContent {
        failed.value
          ? ctx.errorView(input.value.errorMessage ?? "The invite could not be created.") : nil
      }
      let create = ctx.submitButton(
        "Create Invite", id: "settings.create-invite", primary: true, enabled: { !creating.value },
        action: {
          (creating.value, failed.value) = (true, false)
          Task { [isAdmin = admin.value] in
            link.value = await input.value.invite(isAdmin)
            (failed.value, creating.value) = (link.value == nil, false)
          }
        })
      return ctx.scrollPage([
        ctx.formHeading("Invite a Member"),
        ctx.formDetail("A single-use link is created. Share it with the person you want to add."),
        ContentToggle("Make them an administrator", isOn: admin, in: ctx), feedback,
        ctx.bar([ctx.cancelButton(), create]),
      ])
    }
  }
}

struct AddPolicySheet: SettingsPane {
  let templates: [PolicyTemplate]
  let add: @MainActor (PolicyTemplate, String, [String: String]) async -> Bool
  let errorMessage: String?

  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView {
    let draft = PolicyDraft()
    let editor = ObservedContent(
      { draft.selected },
      {
        $0.map { configuration($0, draft: draft, in: ctx) } ?? picker(input, draft: draft, in: ctx)
      }
    )
    let error = ObservedContent {
      draft.failed
        ? ctx.errorView(input.value.errorMessage ?? "The policy could not be added.") : nil
    }
    let change = ObservedContent(
      { draft.selected != nil },
      { $0 ? ContentAction("Change Policy", in: ctx) { draft.choose(nil) } : nil })
    let add = ctx.submitButton(
      "Add", id: "settings.add-policy-confirm", primary: true,
      enabled: { draft.selected != nil && !draft.isAdding && !draft.trimmedName.isEmpty },
      action: { draft.submit(input.value, in: ctx) })
    return ctx.sheetLayout(
      heading: ctx.formHeading("Add Global Policy"), body: vStack(12, [editor, error]),
      footer: ctx.bar([ctx.cancelButton(), add], leading: change))
  }

  private static func picker(
    _ input: NativeValue<Self>, draft: PolicyDraft, in ctx: NativeViewContext
  ) -> NativeView {
    let search = ContentField("Filter policies", text: NativeValue.constant(draft).filter, in: ctx)
    let matches = ObservedContent {
      let templates = input.value.templates
      let listed = templates.filter { $0.matches(draft.filter) }
      guard !listed.isEmpty else {
        return ctx.formDetail(
          templates.isEmpty ? "Loading policies…" : "No policies match your filter.")
      }
      return ctx.group(
        listed.map { template in
          PressableContent(
            ctx.caption(template.name, detail: template.detail.nilIfEmpty), label: template.name,
            in: ctx
          ) { draft.choose(template) }
        })
    }
    return vStack(
      10,
      [
        search, matches,
        ctx.formDetail("Global policies apply to every new session on this server."),
      ])
  }

  private static func configuration(
    _ template: PolicyTemplate, draft: PolicyDraft, in ctx: NativeViewContext
  ) -> NativeView {
    settingsForm(in: ctx) { col in
      var rows: [NativeView] = [ContentPair(ctx.caption("Policy"), ctx.caption(template.name))]
      if !template.detail.isEmpty { rows.append(ctx.formDetail(template.detail)) }
      rows.append(ContentField("Name", text: NativeValue.constant(draft).name, in: ctx))
      var groups: [NativeView] = [ctx.group(rows)]
      if !template.params.isEmpty {
        groups.append(
          ctx.group(
            "Parameters", template.params.map { field($0, draft: draft, col: col, in: ctx) }))
      }
      return groups
    }
  }

  private static func field(
    _ param: PolicyTemplate.Param, draft: PolicyDraft, col: SettingsColumn,
    in ctx: NativeViewContext
  ) -> NativeView {
    let value = NativeValue({ draft.values[param.id] ?? "" }, { draft.values[param.id] = $0 })
    let (rows, identifier) = (NativeStack(spacing: 3), "settings.policy.\(param.id)")
    switch param.kind {
    case .boolean:
      rows.append(
        col.toggle(
          "\(param.id)", identifier: identifier,
          isOn: NativeValue({ value.value == "true" }, { value.value = "\($0)" })))
    case .choice:
      rows.append(
        col.choice(
          param.id, identifier: identifier, selection: value, choices: [""] + param.options
        ) { $0.isEmpty ? "Default" : $0 })
    case .multiChoice:
      rows.append(ctx.caption(param.id))
      for option in param.options {
        rows.append(
          col.toggle(
            "\(option)", identifier: identifier + "." + option, isOn: multiChoice(value, option)))
      }
    case .list, .object, .text, .integer, .number:
      let prompt =
        param.kind == .list ? "Comma-separated" : param.kind == .object ? "JSON object" : param.id
      let field = ContentField(prompt, text: value, in: ctx)
      field.field.configureAccessibility(id: identifier, label: param.id)
      rows.append(ContentPair(ctx.caption(param.id), field))
    }
    if let detail = param.detail { rows.append(ctx.formDetail(detail)) }
    return rows
  }

  private static func multiChoice(_ value: NativeValue<String>, _ option: String)
    -> NativeValue<Bool>
  {
    func items(_ text: String) -> [String] {
      text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
    }
    return NativeValue(
      { items(value.wrappedValue).contains(option) },
      { isOn in
        var current = items(value.wrappedValue).filter { $0 != option }
        if isOn { current.append(option) }
        value.wrappedValue = current.joined(separator: ", ")
      })
  }
}

@Observable private final class PolicyDraft {
  var filter = ""
  var selected: PolicyTemplate?
  var name = ""
  var values: [String: String] = [:]
  var isAdding = false
  var failed = false
  var trimmedName: String { name.trimmed }

  func choose(_ template: PolicyTemplate?) {
    (selected, name, failed) = (template, template?.suggestedName ?? "", false)
    values = Dictionary(
      (template?.params ?? []).map { ($0.id, $0.defaultValue) },
      uniquingKeysWith: { first, _ in first })
  }

  func submit(_ input: AddPolicySheet, in ctx: NativeViewContext) {
    guard let selected else { return }
    (isAdding, failed) = (true, false)
    Task { [trimmedName, values] in
      let added = await input.add(selected, trimmedName, values)
      isAdding = false
      if added { ctx.dismiss() } else { failed = true }
    }
  }
}
