import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct MCPPane: SettingsPane {
  let services: [MCPServiceRow]
  let actions: ServerSettingsActions
  var errorMessage: String?
  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView {
    let results = NativeValue<[String: String]>.local([:])
    return ObservedContent {
      var rows = input.value.services.map { row($0, input: input, results: results, in: ctx) }
      if rows.isEmpty { rows.append(ctx.formDetail("No MCP services.")) }
      return ctx.group(
        footer:
          "Services agents can use with your accounts. Connected tools appear in new sessions.",
        rows)
    }
  }
  private static func row(
    _ service: MCPServiceRow, input: NativeValue<Self>, results: NativeValue<[String: String]>,
    in ctx: NativeViewContext
  ) -> NativeView {
    var buttons: [NativeView] = []
    if service.acceptsToken, !service.isConnected {
      buttons.append(
        ContentAction("Connect…", in: ctx) {
          ctx.presentSheet(
            "Connect \(service.name)", size: CGSize(width: 420, height: 240), showsDone: false
          ) { tokenSheet(service, input: input, in: $0) }
        })
    }
    if service.connectsInBrowser {
      buttons.append(
        ContentAction("Connect in Browser", in: ctx) { input.value.actions.openInBrowser?(.mcp) })
    }
    if service.isConnected {
      buttons.append(
        ContentAction("Test", in: ctx) {
          Task { results.value[service.id] = await input.value.actions.testMCP?(service) }
        })
    }
    if service.canDisconnect {
      buttons.append(
        ContentAction("Disconnect", in: ctx) {
          results.value[service.id] = nil
          input.value.actions.disconnectMCP?(service)
        })
    }
    let label = ObservedContent(
      { results.value[service.id] },
      { ctx.caption(service.name, detail: detail(service, testResult: $0)) })
    return ContentPair(label, hStack(10, buttons))
  }
  private static func tokenSheet(
    _ service: MCPServiceRow, input: NativeValue<Self>, in sheet: NativeViewContext
  ) -> NativeView {
    let (token, connecting, failed) = (
      NativeValue.local(""), NativeValue.local(false), NativeValue.local(false)
    )
    let field = ContentField(
      "Personal access token",
      text: NativeValue({ token.value }, { (token.value, failed.value) = ($0, false) }),
      secure: true, in: sheet)
    let error = ObservedContent {
      failed.value
        ? sheet.errorView(input.value.errorMessage ?? "The token was not accepted.").named(
          "mcp-token-error") : nil
    }
    let connect = sheet.submitButton(
      "Connect", primary: true,
      enabled: { !cleanedToken(token.value).isEmpty && !connecting.value },
      action: {
        (connecting.value, failed.value) = (true, false)
        Task { [value = cleanedToken(token.value)] in
          let connected = await input.value.actions.connectMCP?(service, value) == true
          connecting.value = false
          if connected { sheet.dismiss() } else { failed.value = true }
        }
      })
    field.onSubmit = connect.submit
    return vStack(
      12, insets: ContentInsets(16),
      [
        sheet.group("Connect \(service.name)", [field, error]),
        sheet.bar([sheet.spinner(connecting), sheet.cancelButton(), connect]),
      ])
  }
  static func cleanedToken(_ typed: String) -> String { typed.trimmed }
  static func detail(_ service: MCPServiceRow, testResult: String?) -> String {
    if service.isConnected, let testResult { return testResult }
    let status = service.isConnected ? "Connected" : "Not connected"
    let count = service.tools.count
    let tools = count == 0 ? "" : " \u{00B7} \(count) \(count == 1 ? "tool" : "tools")"
    return service.detail.isEmpty ? status + tools : "\(service.detail) \u{00B7} \(status)\(tools)"
  }
}
struct IntegrationsPane: SettingsPane {
  let connections: [ProviderConnectionRow]
  let actions: ServerSettingsActions
  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView {
    ObservedContent {
      var rows = input.value.connections.map { connection -> NativeView in
        let action = ContentAction(
          connection.isConnected ? "Disconnect" : "Connect in Browser", in: ctx
        ) {
          if connection.isConnected {
            input.value.actions.disconnectProvider?(connection)
          } else {
            input.value.actions.openInBrowser?(.integrations)
          }
        }
        return ContentPair(ctx.caption(connection.name, detail: status(connection)), action)
      }
      if rows.isEmpty { rows.append(ctx.formDetail("No integrations.")) }
      return ctx.group(
        footer:
          "Connecting signs in on the server's web page in your browser. Refresh this pane afterwards.",
        rows)
    }
  }
  static func status(_ connection: ProviderConnectionRow) -> String {
    guard connection.isConnected else { return "Not connected" }
    return connection.account.map { "Connected as \($0)" } ?? "Connected"
  }
}
/// Device-local Git preferences under the web's keys; the new-session form reads them.
public enum GitPreferences {
  /// Start new sessions in a fresh random worktree (`true`/`false`).
  public static let alwaysUseWorktreeKey = "omnigent:always-use-worktree"
  /// The base branch pre-filled for a new worktree branch.
  public static let defaultBaseBranchKey = "omnigent:default-base-branch"
  /// Remove a session's worktree when it is archived: `true`, `false`, or unset to ask.
  public static let deleteWorktreesOnArchiveKey = "omnigent:delete-worktrees-on-archive"
}
struct GitSettingsPane: SettingsPane {
  let archiveWorktreeCleanup: Bool
  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView {
    let store = ctx.settingsDefaults
    return settingsForm(in: ctx) { col in
      let fresh = col.toggle(
        "Always use a random worktree",
        detail:
          "Start new sessions in a fresh randomly named git worktree. A project's own setting overrides this.",
        identifier: "settings.git.always-use-worktree",
        isOn: store.setting(GitPreferences.alwaysUseWorktreeKey, default: false))
      let defaultBranch = NativeValue(
        { store.string(forKey: GitPreferences.defaultBaseBranchKey) ?? "" },
        { store.set($0, forKey: GitPreferences.defaultBaseBranchKey) })
      let field = ContentField("e.g. main", text: defaultBranch, in: ctx)
      col.onUpdate { _ in field.bind(defaultBranch) }
      field.field.configureAccessibility(label: "Default base branch")
      let branch = ContentPair(
        ctx.caption(
          "Default base branch",
          detail: "Pre-filled as the base when you name a new worktree branch."),
        SizedContent(field, width: 180))
      let deletion = NativeValue(
        { store.string(forKey: GitPreferences.deleteWorktreesOnArchiveKey) ?? "" },
        { store.set($0, forKey: GitPreferences.deleteWorktreesOnArchiveKey) })
      let option = col.choice(
        "When archiving a worktree session",
        detail: "Deleting removes uncommitted changes. The branch is kept.",
        identifier: "settings.git.archive", selection: deletion, choices: ["", "true", "false"]
      ) {
        $0 == "true" ? "Delete the worktree" : $0 == "false" ? "Keep the worktree" : "Ask each time"
      }
      return [
        ObservedContent(
          { input.value.archiveWorktreeCleanup },
          {
            ctx.group(
              "Worktrees", footer: "Saved on this \(SettingsDevice.name).",
              $0 ? [fresh, branch, option] : [fresh, branch])
          })
      ]
    }
  }
}
private func sharingChoice(
  _ title: String, detail: String?, id: String, value: String, choices: [SettingChoice],
  editable: Bool, in ctx: NativeViewContext, actions: ServerSettingsActions,
  change: @escaping (String) -> SharingChange
) -> NativeView {
  let values = ctx.setting(\.isEnabled, ctx.isEnabled && editable && actions.changeSharing != nil)
  return settingsForm(in: values) {
    [
      $0.pick(
        title, detail: detail, id: id,
        selection: NativeValue({ value }, { actions.changeSharing?(change($0)) }), options: choices)
    ]
  }
}
struct SharingPane: SettingsPane {
  let sharing: SharingViewState?
  let actions: ServerSettingsActions
  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView {
    ObservedContent {
      guard let sharing = input.value.sharing else { return nil }
      let choice = sharingChoice(
        "Who can share", detail: tierDescription(sharing.mode), id: "settings.sharing.mode",
        value: sharing.mode, choices: sharing.modeChoices, editable: sharing.modeEditable, in: ctx,
        actions: input.value.actions, change: SharingChange.mode)
      return vStack(
        16, [ctx.group("Session sharing", [choice]), input.value.publicSharing(sharing, in: ctx)])
    }
  }
  private func publicSharing(_ sharing: SharingViewState, in ctx: NativeViewContext) -> NativeView {
    let sharingOff = sharing.mode == "off"
    let detail: LocalizedStringResource =
      sharingOff
      ? "Turn sharing on to use public access."
      : "Allow sharing a session with anyone who has the link and can sign in. When off, new public grants are rejected; existing ones stay accessible and can be revoked.\(managedNote(sharing.publicSharingEditable))"
    var rows: [NativeView] = [
      ctx.switchRow(
        "Public access", detail: detail, id: "settings.sharing.public-access",
        isOn: NativeValue(
          { sharing.publicSharing && !sharingOff }, { actions.changeSharing?(.publicSharing($0)) }),
        enabled: !sharingOff && sharing.publicSharingEditable && actions.changeSharing != nil)
    ]
    if let level = sharing.publicLevel, !sharing.publicLevelChoices.isEmpty {
      rows.append(
        sharingChoice(
          "Maximum public permission",
          detail:
            "The maximum access a public link can grant. Lowering this to Read also limits existing public Edit grants. Raising it does not upgrade Read grants."
            + managedNote(sharing.publicLevelEditable),
          id: "settings.sharing.public-permission", value: level,
          choices: sharing.publicLevelChoices, editable: sharing.publicLevelEditable, in: ctx,
          actions: actions, change: SharingChange.publicLevel))
    }
    if let visibility = sharing.defaultPublic, !sharing.defaultPublicChoices.isEmpty {
      let blocked =
        sharingOff
        ? "Turn sharing on to change the default visibility."
        : sharing.publicSharing ? nil : "Turn on public access to change the default visibility."
      rows.append(
        sharingChoice(
          "Share new sessions by default",
          detail: blocked
            ?? "New sessions start with public read access for anyone with the link who can sign in. Owners can revoke it in Share. Existing sessions are unchanged."
            + managedNote(sharing.defaultPublicEditable),
          id: "settings.sharing.default", value: visibility, choices: sharing.defaultPublicChoices,
          editable: sharing.defaultPublicEditable && blocked == nil, in: ctx, actions: actions,
          change: SharingChange.defaultPublic))
    }
    return ctx.group("Public sharing", rows)
  }
  static func tierDescription(_ mode: String) -> String? {
    switch mode {
    case "on":
      "Anyone with manage access can share a session at any level (read, edit, or manage) and toggle public / workspace read."
    case "read_only":
      "New shares are capped at read (view) access. Edit and manage grants are rejected."
    case "restricted_read_only":
      "Read-only, and sessions whose working directory is a home directory or the filesystem root cannot be shared at all, not even read."
    case "off": "Sharing is disabled. No new grants can be created and the Share control is hidden."
    default: nil
    }
  }
  private func managedNote(_ editable: Bool) -> String {
    editable ? "" : " Managed by this deployment and can't be changed here."
  }
}
struct AdminGeneralPane: SettingsPane {
  let sharing: SharingViewState?
  var advisor: AdvisorViewState?
  let actions: ServerSettingsActions
  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView {
    let nested = ObservedContent {
      guard let sharing = input.value.sharing, let destinations = sharing.nestedAgentDestinations
      else { return nil }
      return ctx.group(
        "Nested agent destinations",
        [
          sharingChoice(
            "Nested agents start on", detail: description(destinations),
            id: "settings-nested-agent-destinations", value: destinations,
            choices: sharing.nestedAgentDestinationChoices,
            editable: sharing.nestedAgentDestinationsEditable,
            in: ctx, actions: input.value.actions, change: SharingChange.nestedAgentDestinations)
        ])
    }
    let advisor = ObservedContent(
      { input.value.advisor?.showsAdminControls == true },
      {
        $0
          ? AdvisorAdminSections.controls(
            .readOnly {
              AdvisorAdminSections(
                state: input.value.advisor ?? AdvisorViewState(settings: .loading),
                actions: input.value.actions.advisor)
            }, in: ctx) : nil
      })
    return vStack(16, [nested, advisor])
  }
  static func description(_ destinations: String) -> String? {
    switch destinations {
    case "current_host": "New agents must run on the same host as the session they are added from."
    case "current_host_or_new_sandbox":
      "New agents can use the current host or start in a fresh managed sandbox."
    case "any_host":
      "New agents can use the current host, another connected host, or a fresh managed sandbox."
    default: nil
    }
  }
}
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
        .item("Reset Password…") {
          Task {
            guard let password = await reset(member) else { return }
            ctx.confirm(
              "New password for \(member.id)",
              message:
                "\(password)\n\nShown once. Send it to them privately; their sessions were signed out.",
              accept: "Copy", cancel: "Done"
            ) { Pasteboard.copy(password) }
          }
        })
    }
    if member.canRemove(accountsEnabled: accountsEnabled, currentUserID: currentUserID),
      let remove = actions.removeMember
    {
      items.append(
        .item("Remove…", symbol: "trash") {
          ctx.confirm(
            "Remove \(member.id)?", message: "They are signed out and can no longer sign in.",
            accept: "Remove", destructive: true
          ) { remove(member) }
        })
    }
    return items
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
              ctx.confirm(
                "Remove \(row.name)?",
                message:
                  "This removes the global policy from all sessions. Existing session-level policies with the same handler are unaffected.",
                accept: "Remove", destructive: true
              ) {
                if let latest = input.value.policies.first(where: { $0.stableID == row.stableID }),
                  !latest.isReadOnly
                {
                  input.value.actions.deletePolicy?(latest)
                }
              }
            })
        }
        rows.append(settingsRow(toggle, trailing: trailing))
      }
      return ctx.group(footer: "Default policies apply to every new session on this server.", rows)
    }
  }
}
private struct InviteMemberSheet: SettingsPane {
  let invite: @MainActor (Bool) async -> MemberInviteLink?
  let errorMessage: String?
  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView {
    let (link, admin) = (NativeValue<MemberInviteLink?>.local(nil), NativeValue.local(false))
    let (creating, failed) = (NativeValue.local(false), NativeValue.local(false))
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
private struct AddPolicySheet: SettingsPane {
  let templates: [PolicyTemplate]
  let add: @MainActor (PolicyTemplate, String, [String: String]) async -> Bool
  let errorMessage: String?
  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView {
    let draft = PolicyDraft()
    let editor = ObservedContent(
      { draft.selected },
      {
        $0.map { configuration($0, draft: draft, in: ctx) } ?? picker(input, draft: draft, in: ctx)
      })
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
  private static func multiChoice(_ value: NativeValue<String>, _ option: String) -> NativeValue<
    Bool
  > {
    func items(_ text: String) -> [String] {
      text.split(separator: ",").map { $0.trimmedSpaces }.filter { !$0.isEmpty }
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
  var name = ""
  var selected: PolicyTemplate?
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
