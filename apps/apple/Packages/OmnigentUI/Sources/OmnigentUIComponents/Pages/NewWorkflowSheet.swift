import Foundation
import Observation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Drafts save without steps and open with the planning chat.
struct NewWorkflowSheet {
  static let nameLimit = 80
  static let descriptionLimit = 2_000

  let create: (@MainActor (NewWorkflowDraft) async -> String?)?
  let nameTaken: (@MainActor (String) -> Bool)?
  let close: @MainActor () -> Void

  @Observable fileprivate final class Form {
    var draft = NewWorkflowDraft()
    var saving = false
    var error: String?
  }

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let form = Form()
    let panel = PageSheet(
      "New workflow", action: "Create draft", identifier: "new-workflow-create",
      in: context, cancel: close, submit: { submit(form) })
    panel.identify("new-workflow-sheet")
    panel.fields.append(
      contentLabel(
        "Create a draft, then shape its plan with an agent beside the workflow.",
        font: context.font(.body), color: .secondaryText))
    let name = ContentField(
      "Name this workflow",
      text: NativeValue(
        get: { form.draft.name }, set: { form.draft.name = String($0.prefix(Self.nameLimit)) }),
      in: context)
    name.field.identify("new-workflow-name")
    name.focusWhenShown()
    panel.fields.append(name)
    panel.fields.append(
      ObservedContent {
        guard taken(form) else { return nil }
        return contentLabel(
          "You already have a workflow with this name.",
          font: context.font(.caption1), color: Theme.warning.resolve(in: context)
        ).named("new-workflow-name-taken")
      })
    panel.fields.append(contentLabel("What should it do?", font: context.font(.headline)))
    let detail = ContentField(
      "Run the test suite a few times, file an issue for each flaky test, and fix the clear ones",
      text: NativeValue(
        get: { form.draft.description },
        set: { form.draft.description = String($0.prefix(Self.descriptionLimit)) }),
      lines: 5...10, in: context)
    detail.identifyEditor("new-workflow-description")
    panel.fields.append(detail)
    panel.fields.append(
      ObservedContent {
        guard let error = form.error else { return nil }
        return contentCaption(
          error, symbol: "exclamationmark.triangle.fill", in: context,
          color: Theme.failure.resolve(in: context)
        ).named("new-workflow-error")
      })
    panel.validate { .init(enabled: canCreate(form), busy: form.saving) }
    return panel
  }

  private func taken(_ form: Form) -> Bool {
    let name = form.draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
    return !name.isEmpty && nameTaken?(name) == true
  }

  private func canCreate(_ form: Form) -> Bool {
    !form.draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !form.draft.description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !taken(form) && !form.saving && create != nil
  }

  private func submit(_ form: Form) {
    guard canCreate(form), let create else { return }
    form.saving = true
    form.error = nil
    let request = form.draft
    Task {
      let failure = await create(request)
      form.saving = false
      if let failure { form.error = failure } else { close() }
    }
  }
}
