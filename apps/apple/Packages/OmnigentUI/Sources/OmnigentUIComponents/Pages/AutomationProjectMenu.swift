import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// No project, a saved project, or a name to create when saving.
struct AutomationProjectMenu {
  @NativeValue var draft: AutomationDraftState
  let projects: [AutomationOption]

  var title: String {
    if !draft.projectID.isEmpty {
      return projects.first { $0.id == draft.projectID }?.name ?? "Project unavailable"
    }
    return draft.projectName ?? "No project"
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    ObservedContent(
      reading: { title },
      render: { name in
        contentMenu(name, symbol: "chevron.up.chevron.down", iconOnly: false, in: context) {
          entries(in: context)
        }.named("automation-project")
      })
  }

  private func entries(in context: NativeViewContext) -> [TabMenuEntry] {
    var items = [
      choice("No project", selected: draft.projectID.isEmpty && draft.projectName == nil) {
        draft.projectID = ""
        draft.projectName = nil
      }
    ]
    if !projects.isEmpty { items.append(.divider) }
    for project in projects {
      let selected =
        draft.projectID.isEmpty ? project.name == draft.projectName : project.id == draft.projectID
      items.append(
        choice(project.name, selected: selected) {
          draft.projectID = project.id
          draft.projectName = nil
        })
    }
    if let name = draft.projectName, !projects.contains(where: { $0.name == name }) {
      items.append(choice(name, selected: draft.projectID.isEmpty) { draft.projectID = "" })
    }
    items.append(.divider)
    items.append(
      .action(
        .init(title: "New Project…") {
          context.presentSheet(
            "New Project", size: CGSize(width: 400, height: 220), showsDone: false
          ) { sheet in
            nameForm(in: sheet)
          }
        }))
    return items
  }

  private func choice(_ title: String, selected: Bool, action: @escaping @MainActor () -> Void)
    -> TabMenuEntry
  {
    .action(.init(title: title, symbol: selected ? "checkmark" : nil, run: action))
  }

  private func nameForm(in context: NativeViewContext) -> NativeView {
    let text = NativeValue.local("")
    let submit: @MainActor () -> Void = {
      let name = text.value.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty else { return }
      draft.projectID = ""
      draft.projectName = name
      context.dismiss()
    }
    let form = PageSheet(
      "New Project", action: "Create", identifier: "automation-project-create",
      in: context, cancel: context.dismiss, submit: submit)
    let field = ContentField("Name", text: text, in: context)
    field.onSubmit = submit
    field.focusWhenShown()
    form.fields.append(field)
    form.fields.append(context.formDetail("The project is made when you save the automation."))
    form.validate {
      .init(enabled: !text.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    return form
  }
}
