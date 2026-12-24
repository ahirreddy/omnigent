import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Accounts, with password reset and removal on password-account servers.
struct MembersPane: SettingsPane {
  let members: [ServerMember]
  var accountsEnabled = true
  var currentUserID: String?
  var now: Date = .now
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
        let detail = member.lastSignedInDetail(now: source.now)
        row.append(AuthorAvatar(name: member.id).makeView(in: context))
        row.append(
          context.settingsCaption(
            member.id, detail: detail.isEmpty ? nil : detail), share: 1)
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
    (member.canResetPassword(accountsEnabled: accountsEnabled) && actions.resetPassword != nil)
      || (member.canRemove(accountsEnabled: accountsEnabled, currentUserID: currentUserID)
        && actions.removeMember != nil)
  }

  private func commands(_ id: String, in context: NativeViewContext) -> [TabMenuEntry] {
    guard let member = members.first(where: { $0.id == id }) else { return [] }
    var commands: [TabMenuEntry] = []
    if member.canResetPassword(accountsEnabled: accountsEnabled), let reset = actions.resetPassword {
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
    if member.canRemove(accountsEnabled: accountsEnabled, currentUserID: currentUserID),
      let remove = actions.removeMember
    {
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
            guard let current = input.value.policies.first(where: { $0.stableID == row.stableID }),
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

// MARK: - ServerSettingsAdminSheets

/// An invite is a single-use register link shown only in this sheet.
struct InviteMemberSheet: SettingsPane {
  let invite: @MainActor (Bool) async -> MemberInviteLink?
  let errorMessage: String?

  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    let link = NativeValue<MemberInviteLink?>.local(nil)
    let admin = NativeValue.local(false)
    let creating = NativeValue.local(false)
    let failed = NativeValue.local(false)
    return ObservedContent {
      let column = NativeStack(spacing: 16, insets: ContentInsets(16))
      if let invite = link.value {
        column.append(context.formHeading("Invite Link"))
        column.append(context.formDetail(expiry(invite)))
        let font = NativeFont.monospacedSystemFont(
          ofSize: context.font(.callout).pointSize, weight: .regular)
        let url = contentLabel(invite.url, font: font, selectable: true)
        url.identify("settings.invite-link")
        column.append(settingsGroup(in: context, rows: [url]))
        let copy = ContentAction("Copy Link", in: context) { Pasteboard.copy(invite.url) }
        let done = SettingsSubmit(
          "Done", primary: true, in: context, enabled: { true },
          action: {
            context.dismiss()
          })
        column.append(context.settingsActions([copy, done]))
      } else {
        column.append(context.formHeading("Invite a Member"))
        column.append(
          context.formDetail(
            "A single-use link is created. Share it with the person you want to add."))
        column.append(ContentToggle("Make them an administrator", isOn: admin, in: context))
        let feedback = ObservedContent {
          guard failed.value else { return nil }
          return context.settingsError(
            input.value.errorMessage ?? "The invite could not be created.")
        }
        column.append(feedback)
        let create = SettingsSubmit(
          "Create Invite", identifier: "settings.create-invite",
          primary: true, in: context, enabled: { !creating.value },
          action: {
            creating.value = true
            failed.value = false
            Task { [isAdmin = admin.value] in
              link.value = await input.value.invite(isAdmin)
              failed.value = link.value == nil
              creating.value = false
            }
          })
        column.append(context.settingsActions([context.settingsCancel(), create]))
      }
      return NativeScrollPane(content: column)
    }
  }

  private static func expiry(_ link: MemberInviteLink) -> String {
    guard let expiresAt = link.expiresDate else {
      return "Send this link to the new member. It works once."
    }
    let date = expiresAt.formatted(date: .abbreviated, time: .shortened)
    return "Send this link to the new member. It works once and expires \(date)."
  }
}

/// A registry template and the values submitted for its global policy.
struct AddPolicySheet: SettingsPane {
  let templates: [PolicyTemplate]
  let add: @MainActor (PolicyTemplate, String, [String: String]) async -> Bool
  let errorMessage: String?

  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    let draft = PolicyDraft()
    let column = NativeStack(spacing: 12, insets: ContentInsets(16))
    column.append(context.formHeading("Add Global Policy"))
    let editor = ObservedContent(
      reading: { draft.selected },
      render: { template in
        guard let template else { return picker(input, draft: draft, in: context) }
        return configuration(template, draft: draft, in: context)
      })
    let error = ObservedContent {
      guard draft.failed else { return nil }
      return context.settingsError(input.value.errorMessage ?? "The policy could not be added.")
    }
    let form = NativeStack(spacing: 12, views: [editor, error])
    column.append(NativeScrollPane(content: form), share: 1)
    let change = ObservedContent(
      reading: { draft.selected != nil },
      render: { selected in
        guard selected else { return nil }
        return ContentAction("Change Policy", in: context) { draft.choose(nil) }
      })
    let add = SettingsSubmit(
      "Add", identifier: "settings.add-policy-confirm", primary: true, in: context
    ) {
      draft.selected != nil && !draft.isAdding && !draft.trimmedName.isEmpty
    } action: {
      draft.submit(input.value, in: context)
    }
    column.append(context.settingsActions([context.settingsCancel(), add], leading: change))
    return column
  }

  private static func picker(
    _ input: NativeValue<Self>, draft: PolicyDraft,
    in context: NativeViewContext
  ) -> NativeView {
    let search = ContentField(
      "Filter policies", text: NativeValue.constant(draft).filter, in: context)
    let matches = ObservedContent {
      let templates = input.value.templates
      let listed = templates.filter { $0.matches(draft.filter) }
      if listed.isEmpty {
        return context.formDetail(
          templates.isEmpty ? "Loading policies…" : "No policies match your filter.")
      }
      let rows = listed.map { template in
        let row = context.settingsCaption(
          template.name, detail: template.detail.isEmpty ? nil : template.detail)
        return PressableContent(row, label: template.name, in: context) { draft.choose(template) }
      }
      return settingsGroup(in: context, rows: rows)
    }
    return NativeStack(
      spacing: 10,
      views: [
        search, matches,
        context.formDetail("Global policies apply to every new session on this server."),
      ])
  }

  private static func configuration(
    _ template: PolicyTemplate, draft: PolicyDraft,
    in context: NativeViewContext
  ) -> NativeView {
    let form = SettingsColumn(in: context)
    let policy = ContentPair(
      context.settingsCaption("Policy"), context.settingsCaption(template.name))
    var rows: [NativeView] = [policy]
    if !template.detail.isEmpty { rows.append(context.formDetail(template.detail)) }
    rows.append(ContentField("Name", text: NativeValue.constant(draft).name, in: context))
    form.stack.append(settingsGroup(in: context, rows: rows))
    if !template.params.isEmpty {
      let fields = template.params.map { field($0, draft: draft, form: form, in: context) }
      form.stack.append(settingsGroup("Parameters", in: context, rows: fields))
    }
    form.apply(context)
    return form
  }

  private static func field(
    _ param: PolicyTemplate.Param, draft: PolicyDraft, form: SettingsColumn,
    in context: NativeViewContext
  ) -> NativeView {
    let value = NativeValue(
      get: { draft.values[param.id] ?? "" }, set: { draft.values[param.id] = $0 })
    let rows = NativeStack(spacing: 3)
    let identifier = "settings.policy.\(param.id)"
    switch param.kind {
    case .boolean:
      let toggle = NativeValue(get: { value.value == "true" }, set: { value.value = "\($0)" })
      rows.append(form.toggle("\(param.id)", identifier: identifier, isOn: toggle))
    case .choice:
      rows.append(
        form.choice(
          param.id, identifier: identifier, selection: value,
          choices: [""] + param.options
        ) { $0.isEmpty ? "Default" : $0 })
    case .multiChoice:
      rows.append(context.settingsCaption(param.id))
      for option in param.options {
        rows.append(
          form.toggle(
            "\(option)", identifier: identifier + "." + option,
            isOn: multiChoice(value, option)))
      }
    case .list, .object, .text, .integer, .number:
      let prompt =
        param.kind == .list ? "Comma-separated" : param.kind == .object ? "JSON object" : param.id
      let field = ContentField(prompt, text: value, in: context)
      field.field.identify(identifier)
      field.field.describeContent(param.id)
      rows.append(ContentPair(context.settingsCaption(param.id), field))
    }
    if let detail = param.detail { rows.append(context.formDetail(detail)) }
    return rows
  }

  private static func multiChoice(_ value: NativeValue<String>, _ option: String) -> NativeValue<
    Bool
  > {
    NativeValue(
      get: { Self.items(value.wrappedValue).contains(option) },
      set: { isOn in
        var items = Self.items(value.wrappedValue).filter { $0 != option }
        if isOn { items.append(option) }
        value.wrappedValue = items.joined(separator: ", ")
      })
  }

  private static func items(_ text: String) -> [String] {
    text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
  }

}

@Observable private final class PolicyDraft {
  var filter = ""
  var selected: PolicyTemplate?
  var name = ""
  var values: [String: String] = [:]
  var isAdding = false
  var failed = false

  var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

  func choose(_ template: PolicyTemplate?) {
    selected = template
    name = template?.suggestedName ?? ""
    values = Dictionary(
      (template?.params ?? []).map { ($0.id, $0.defaultValue) },
      uniquingKeysWith: { first, _ in first })
    failed = false
  }

  func submit(_ input: AddPolicySheet, in context: NativeViewContext) {
    guard let selected else { return }
    isAdding = true
    failed = false
    Task { [trimmedName, values] in
      let added = await input.add(selected, trimmedName, values)
      isAdding = false
      if added { context.dismiss() } else { failed = true }
    }
  }
}

// MARK: - MacPolicyTable

#if os(macOS)

  struct MacPolicyTable: NativeControlConfiguration {
    let rows: [ServerSettingRow]
    let setEnabled: (@MainActor (ServerSettingRow, Bool) -> Void)?
    let remove: (@MainActor (ServerSettingRow) -> Void)?
    let requestRemoval: @MainActor (PolicyRemoval) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }
    typealias Control = NativeListView<Int, String>
    func makeControl(context: Context) -> NativeListView<Int, String> { context.coordinator.list }
    func refresh(_ list: NativeListView<Int, String>, context: Context) {
      context.coordinator.update(
        self, enabled: context.environment.isEnabled,
        rightToLeft: context.environment.layoutDirection == .rightToLeft)
    }

    @MainActor
    final class Coordinator {
      let list = NativeListView<Int, String>(
        style: .plain, scrolls: true, rowHeight: .fixed(44))
      private var model: MacPolicyTable?
      private var rowsByID: [String: ServerSettingRow] = [:]
      private var enabled = true
      private var rightToLeft = false

      init() {
        list.selectionMode = .none
        list.highlightStyle = .none
        list.preserveScrollAnchor = true
        list.allowsInnerControlFocus = true
        list.tableView.setAccessibilityLabel("Default policies")
        list.reuseID = { _ in "policy-row" }
        list.makeRow = { _ in MacPolicyCell() }
        list.rowHeight = .measured(estimated: 44) { [weak self] id, width in
          guard let self, let model, let policy = rowsByID[id] else { return 44 }
          return MacPolicyCell.height(
            policy, width: width, showsDelete: !policy.isReadOnly && model.remove != nil)
        }
        list.configureRow = { [weak self] view, id, _ in
          guard let self, let cell = view as? MacPolicyCell, let policy = rowsByID[id] else {
            return
          }
          bind(cell, policy: policy)
        }
      }

      func update(_ next: MacPolicyTable, enabled: Bool, rightToLeft: Bool) {
        let controlsChanged = self.enabled != enabled || self.rightToLeft != rightToLeft
        self.enabled = enabled
        self.rightToLeft = rightToLeft
        let previous = model
        model = next
        let deletionChanged = (previous?.remove == nil) != (next.remove == nil)
        let rowsChanged = previous?.rows != next.rows
        guard
          rowsChanged || deletionChanged || controlsChanged
            || (previous?.setEnabled == nil) != (next.setEnabled == nil)
        else { return }
        rowsByID = Dictionary(
          next.rows.map { ($0.stableID, $0) }, uniquingKeysWith: { first, _ in first })
        list.isEnabled = enabled
        let before = previous?.rows.map(\.stableID) ?? []
        let after = next.rows.map(\.stableID)
        if before != after {
          list.apply(rows: after)
          if deletionChanged { list.invalidateRowHeights() }
        } else {
          if deletionChanged {
            list.invalidateRowHeights()
          } else if let previous, rowsChanged {
            let resized = Set(
              zip(previous.rows, next.rows).compactMap { old, new -> String? in
                let changed =
                  old.name != new.name || old.policyDetail != new.policyDetail
                  || (next.remove != nil && old.isReadOnly != new.isReadOnly)
                return changed ? new.stableID : nil
              })
            if !resized.isEmpty { list.invalidateRowHeights(resized) }
          }
          list.reconfigureVisible()
        }
      }

      private func bind(_ cell: MacPolicyCell, policy: ServerSettingRow) {
        guard let model else { return }
        let key = policy.stableID
        cell.apply(
          policy, allowsToggle: enabled && model.setEnabled != nil,
          showsDelete: model.remove != nil && !policy.isReadOnly, enabled: enabled,
          rightToLeft: rightToLeft)
        cell.setEnabled = { [weak self] value in
          guard let self, let current = editable(key) else { return }
          self.model?.setEnabled?(current, value)
        }
        cell.remove = { [weak self] in
          guard let self, let current = editable(key) else { return }
          self.model?.requestRemoval(
            PolicyRemoval(name: current.name) { [weak self] in
              guard let self, let latest = editable(key) else { return }
              self.model?.remove?(latest)
            })
        }
      }

      private func editable(_ stableID: String) -> ServerSettingRow? {
        guard enabled, let row = rowsByID[stableID], !row.isReadOnly else { return nil }
        return row
      }
    }
  }
#endif

// MARK: - MacPolicyCell

#if os(macOS)

  final class MacPolicyCell: NSTableCellView {
    private static let margin: CGFloat = 12
    private static let gap: CGFloat = 8
    private static let switchWidth: CGFloat = 42
    private static let deleteWidth: CGFloat = 24
    private let name = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let toggle = NSSwitch()
    private let trash = NSButton()
    private var isOn = false
    var setEnabled: ((Bool) -> Void)?
    var remove: (() -> Void)?

    override init(frame: NSRect) {
      super.init(frame: frame)
      name.font = .systemFont(ofSize: NSFont.systemFontSize)
      detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
      detail.textColor = .secondaryLabelColor
      toggle.target = self
      toggle.action = #selector(toggleValue)
      trash.isBordered = false
      trash.imagePosition = .imageOnly
      trash.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
      trash.target = self
      trash.action = #selector(requestDelete)
      for view in [name, detail, toggle, trash] { addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    private static func textWidth(_ width: CGFloat, showsDelete: Bool) -> CGFloat {
      max(1, width - 2 * margin - switchWidth - gap - (showsDelete ? deleteWidth + gap : 0))
    }

    private static func labelHeight(_ text: String, width: CGFloat, fontSize: CGFloat) -> CGFloat {
      guard !text.isEmpty else { return 0 }
      let measure = NSSize(width: max(1, width - 4), height: .greatestFiniteMagnitude)
      return ceil(
        text.boundingRect(
          with: measure, options: [.usesLineFragmentOrigin, .usesFontLeading],
          attributes: [.font: NSFont.systemFont(ofSize: fontSize)]
        ).height)
    }

    static func height(_ row: ServerSettingRow, width: CGFloat, showsDelete: Bool) -> CGFloat {
      let width = textWidth(width, showsDelete: showsDelete)
      let name = labelHeight(row.name, width: width, fontSize: NSFont.systemFontSize)
      let detail = labelHeight(row.policyDetail, width: width, fontSize: NSFont.smallSystemFontSize)
      return max(44, name + detail + 12)
    }

    func apply(
      _ row: ServerSettingRow, allowsToggle: Bool, showsDelete: Bool, enabled: Bool,
      rightToLeft: Bool
    ) {
      let direction: NSUserInterfaceLayoutDirection = rightToLeft ? .rightToLeft : .leftToRight
      let hidesDelete = !showsDelete
      if name.stringValue != row.name || detail.stringValue != row.policyDetail
        || trash.isHidden != hidesDelete || userInterfaceLayoutDirection != direction
      {
        name.stringValue = row.name
        detail.stringValue = row.policyDetail
        userInterfaceLayoutDirection = direction
        name.alignment = rightToLeft ? .right : .left
        detail.alignment = name.alignment
        toggle.userInterfaceLayoutDirection = direction
        trash.isHidden = hidesDelete
        toggle.setAccessibilityLabel(row.name)
        toggle.setAccessibilityHelp(row.policyDetail)
        trash.setAccessibilityLabel("Delete \(row.name)")
        needsLayout = true
      }
      isOn = row.isEnabled
      let state: NSControl.StateValue = isOn ? .on : .off
      if toggle.state != state { toggle.state = state }
      let editable = allowsToggle && !row.isReadOnly
      if toggle.isEnabled != editable { toggle.isEnabled = editable }
      if trash.isEnabled != enabled { trash.isEnabled = enabled }
    }

    override func layout() {
      super.layout()
      let width = Self.textWidth(bounds.width, showsDelete: !trash.isHidden)
      let nameHeight = Self.labelHeight(
        name.stringValue, width: width, fontSize: NSFont.systemFontSize)
      let detailHeight = Self.labelHeight(
        detail.stringValue, width: width, fontSize: NSFont.smallSystemFontSize)
      let bottom = floor((bounds.height - nameHeight - detailHeight) / 2)
      func frame(_ leading: CGFloat, _ bottom: CGFloat, _ width: CGFloat, _ height: CGFloat)
        -> CGRect
      {
        let left =
          userInterfaceLayoutDirection == .rightToLeft ? bounds.width - leading - width : leading
        return CGRect(x: left, y: bottom, width: width, height: height)
      }
      name.frame = frame(Self.margin, bottom + detailHeight, width, nameHeight)
      detail.frame = frame(Self.margin, bottom, width, detailHeight)
      let control = Self.margin + width + Self.gap
      toggle.frame = frame(control, floor(bounds.midY - 12), Self.switchWidth, 24)
      trash.frame = frame(
        control + Self.switchWidth + Self.gap, floor(bounds.midY - 12), Self.deleteWidth, 24)
    }

    @objc private func toggleValue() {
      let requested = toggle.state == .on
      toggle.state = isOn ? .on : .off
      setEnabled?(requested)
    }
    @objc private func requestDelete() { remove?() }
  }
#endif
