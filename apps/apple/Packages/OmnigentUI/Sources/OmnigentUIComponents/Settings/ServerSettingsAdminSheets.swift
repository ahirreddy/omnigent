import Foundation
import Observation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
    guard let expiresAt = link.expiresAt else {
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
