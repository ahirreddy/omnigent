import Foundation
import Observation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct RunWorkflowSheet {
  let source: WorkflowRunSource
  let close: @MainActor () -> Void

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    RunWorkflowContent(self, in: context)
  }
}

private final class RunWorkflowContent: NativeSlot {
  @Observable fileprivate final class Form {
    var search = ""
    var text = ""
    var reviewPlanFirst = true
  }

  private let source: WorkflowRunSource
  private let close: @MainActor () -> Void
  private let context: NativeViewContext
  private let form = Form()
  private let observation = NativeObservation()
  private let results = NativeSlot(frame: .zero)
  private var picking = false
  private var picked: WorkflowRowState?

  init(_ sheet: RunWorkflowSheet, in context: NativeViewContext) {
    source = sheet.source
    close = sheet.close
    self.context = context
    super.init(frame: .zero)
    identify("run-workflow-sheet")
    form.text = source.draft()
    attachmentDidChange = { [weak self] attached in
      if attached {
        self?.attachmentDidChange = nil
        self?.source.refresh()
      }
    }
    observation.observe { [weak self] in self?.refreshChoices() }
  }

  private func refreshChoices() {
    let choices = source.choices(form.search)
    let showsPicker = choices.hasAny || choices.hasMore || !form.search.isEmpty
    if showsPicker {
      if !picking { content = picker() }
      results.content = rows(choices)
    } else if picking || content == nil {
      content = details()
    }
    picking = showsPicker
  }

  private func picker() -> NativeView {
    #if os(macOS)
      let action = "New workflow"
    #else
      let action = "New"
    #endif
    let panel = PageSheet(
      "Run a workflow", action: action, identifier: "run-workflow-describe",
      in: context, cancel: close, submit: { [weak self] in self?.choose(nil) })
    let query = ContentField(
      "Search workflows",
      text: NativeValue(
        get: { [form] in form.search }, set: { [form] in form.search = $0 }), in: context)
    query.field.identify("run-workflow-search")
    panel.fields.append(query)
    panel.fields.append(results)
    return panel
  }

  private func rows(_ choices: RunWorkflowChoices) -> NativeView {
    let list = NativeStack(spacing: Theme.Spacing.medium)
    if choices.rows.isEmpty {
      list.append(
        contentLabel("No matching workflows", font: context.font(.body), color: .secondaryText))
    }
    for row in choices.rows {
      let line = NativeStack(.horizontal, spacing: Theme.Spacing.small)
      line.append(contentIcon("flowchart"))
      let first = row.description.split(separator: "\n").first.map(String.init) ?? ""
      let about = row.sharedBy.map { "Shared by \($0) · \(first)" } ?? first
      let name = contentLabel(row.name, font: context.font(.body), lines: 1)
      let description = contentLabel(
        about, font: context.font(.caption1), color: .secondaryText, lines: 1)
      #if os(macOS)
        line.append(name, share: 1)
        line.append(description, share: 1)
      #else
        line.append(NativeStack(spacing: Theme.Spacing.tiny, views: [name, description]), share: 1)
      #endif
      let button = PressableContent(
        line, label: "\(row.name), \(about)", in: context
      ) { [weak self] in
        self?.choose(row)
      }
      button.button.identify("run-workflow-pick-\(row.id)")
      list.append(button)
    }
    if choices.hasMore, let more = source.loadMore {
      let button = ContentAction(
        choices.isLoadingMore ? "Loading…" : "Load more workflows",
        in: context, action: more)
      button.isEnabled = !choices.isLoadingMore && context.isEnabled
      list.append(button)
    }
    return list
  }

  private func choose(_ workflow: WorkflowRowState?) {
    observation.cancel()
    picked = workflow
    if workflow != nil {
      form.text = ""
    } else if !form.search.trimmingCharacters(in: .whitespaces).isEmpty {
      form.text = form.search
    }
    form.reviewPlanFirst = workflow == nil
    results.content = nil
    content = details()
  }

  private func details() -> NativeView {
    let title = picked.map { "Run \($0.name)" } ?? "Run a workflow"
    let panel = PageSheet(
      title, action: "Run workflow", identifier: "run-workflow-run", in: context,
      cancel: close, submit: { [weak self] in self?.submit() })
    let about = contentLabel(
      picked?.description
        ?? "The agent turns your description into a plan and works through it step by step. Follow along in the Tasks tab.",
      font: context.font(.body), color: .secondaryText, lines: picked == nil ? 0 : 3)
    about.explain(picked?.description)
    panel.fields.append(about.named("run-workflow-about"))
    panel.fields.append(
      contentLabel(picked == nil ? "Description" : "Details", font: context.font(.headline)))
    let prompt =
      picked == nil ? "Add retries to the uploader, with tests" : "Anything specific to this run"
    let editor = ContentField(
      prompt,
      text: NativeValue(
        get: { [form] in form.text }, set: { [form] in form.text = $0 }), lines: 5...10, in: context
    )
    editor.identifyEditor("run-workflow-text")
    panel.fields.append(editor)
    editor.focusWhenShown()
    panel.fields.append(
      ContentToggle(
        "Review the plan before work starts",
        isOn: NativeValue(
          get: { [form] in form.reviewPlanFirst }, set: { [form] in form.reviewPlanFirst = $0 }),
        identifier: "run-workflow-review", in: context))
    panel.fields.append(
      contentLabel(
        "The agent shows you its plan and waits for your approval.",
        font: context.font(.caption1), color: .secondaryText))
    panel.fields.append(
      ObservedContent { [source, context] in
        source.blockedReason().map {
          contentLabel($0, font: context.font(.caption1), color: .secondaryText)
        }
      })
    panel.validate { [weak self] in
      guard let self else { return .init(enabled: false) }
      let blocked = self.source.blockedReason()
      return .init(
        enabled: (self.picked != nil || !self.trimmed.isEmpty) && blocked == nil, reason: blocked)
    }
    return panel
  }

  private var trimmed: String { form.text.trimmingCharacters(in: .whitespacesAndNewlines) }

  private func submit() {
    guard source.blockedReason() == nil, picked != nil || !trimmed.isEmpty else { return }
    source.run(
      RunWorkflowRequest(
        description: trimmed, reviewPlanFirst: form.reviewPlanFirst, savedWorkflowID: picked?.id))
    close()
  }
}

/// Save the session's plan under a name prefilled from the plan.
struct SaveWorkflowSheet {
  let source: WorkflowSaveSource
  let close: @MainActor () -> Void

  @Observable fileprivate final class Name {
    var value = ""
    var trimmed: String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
  }

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let name = Name()
    name.value = String(source.initialName.prefix(NewWorkflowSheet.nameLimit))
    let panel = PageSheet(
      "Save as workflow", action: "Save workflow", identifier: "save-workflow-save",
      in: context, cancel: close
    ) {
      guard !name.trimmed.isEmpty, source.blockedReason() == nil else { return }
      source.save(name.trimmed)
      close()
    }
    panel.identify("save-workflow-sheet")
    panel.fields.append(
      contentLabel(
        "The agent saves this plan as a workflow you can run again from Run a workflow. It leaves out the details that change from run to run.",
        font: context.font(.body), color: .secondaryText))
    let field = ContentField(
      "Triage flaky tests",
      text: NativeValue(
        get: { name.value },
        set: { name.value = String($0.prefix(NewWorkflowSheet.nameLimit)) }), in: context)
    field.field.identify("save-workflow-name")
    field.focusWhenShown()
    panel.fields.append(field)
    panel.fields.append(
      ObservedContent {
        source.blockedReason().map {
          contentLabel($0, font: context.font(.caption1), color: .secondaryText)
        }
      })
    panel.validate {
      let blocked = source.blockedReason()
      return .init(enabled: !name.trimmed.isEmpty && blocked == nil, reason: blocked)
    }
    return panel
  }
}
