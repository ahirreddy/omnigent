import CoreGraphics
import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
struct RunWorkflowSheet {
  let source: WorkflowRunSource
  let close: @MainActor () -> Void
  func makeView(in ctx: NativeViewContext = .init()) -> NativeView { RunWorkflowContent(self, in: ctx) }
}
private final class RunWorkflowContent: NativeSlot {
  private let source: WorkflowRunSource
  private let close: @MainActor () -> Void
  private let ctx: NativeViewContext
  private let (search, text, reviewPlanFirst) = (NativeValue.local(""), NativeValue.local(""), NativeValue.local(true))
  private let (observation, results) = (NativeObservation(), NativeSlot())
  private var (picking, picked): (Bool, WorkflowRowState?) = (false, nil)
  init(_ sheet: RunWorkflowSheet, in ctx: NativeViewContext) {
    (source, close, self.ctx) = (sheet.source, sheet.close, ctx)
    super.init(frame: .zero)
    identify("run-workflow-sheet")
    text.value = source.draft()
    attachmentDidChange = { [weak self] attached in
      guard attached else { return }
      self?.attachmentDidChange = nil
      self?.source.refresh()
    }
    observation.observe { [weak self] in self?.refreshChoices() }
  }
  private func refreshChoices() {
    let choices = source.choices(search.value)
    let showsPicker = choices.hasAny || choices.hasMore || !search.value.isEmpty
    if showsPicker {
      if !picking {
        let panel = PageSheet("Run a workflow", action: platformValue(mac: "New workflow", ios: "New"), identifier: "run-workflow-describe", in: ctx, cancel: close, submit: { [weak self] in self?.choose(nil) })
        panel.fields.set([ctx.textField("Search workflows", text: search, id: "run-workflow-search"), results])
        content = panel
      }
      results.content = rows(choices)
    } else if picking || content == nil {
      content = details()
    }
    picking = showsPicker
  }
  private func rows(_ choices: RunWorkflowChoices) -> NativeView {
    let items: [NativeView?] = choices.rows.isEmpty ? [ctx.muted("No matching workflows", style: .body)] : choices.rows.map { row in
      let first = row.description.split(separator: "\n").first.map(String.init) ?? ""
      let about = row.sharedBy.map { "Shared by \($0) · \(first)" } ?? first
      let (name, desc, line) = (ctx.text(row.name, lines: 1), ctx.muted(about, style: .caption1, lines: 1), hRow([contentIcon("flowchart")]))
      if platformValue(mac: true, ios: false) {
        line.append(name, share: 1)
        line.append(desc, share: 1)
      } else {
        line.append(vCol(Theme.Spacing.tiny, [name, desc]), share: 1)
      }
      return ctx.pressable(line, label: "\(row.name), \(about)", id: "run-workflow-pick-\(row.id)") { [weak self] in self?.choose(row) }
    }
    let more = choices.hasMore ? source.loadMore.map { ctx.loadMoreButton("Load more workflows", loading: choices.isLoadingMore, action: $0) } : nil
    return vCol(Theme.Spacing.medium, items + [more])
  }
  private func choose(_ workflow: WorkflowRowState?) {
    observation.cancel()
    picked = workflow
    if workflow != nil { text.value = "" } else if !search.value.trimmedSpaces.isEmpty { text.value = search.value }
    (reviewPlanFirst.value, results.content, content) = (workflow == nil, nil, details())
  }
  private func details() -> NativeView {
    let panel = PageSheet(picked.map { "Run \($0.name)" } ?? "Run a workflow", action: "Run workflow", identifier: "run-workflow-run", in: ctx, cancel: close, submit: { [weak self] in self?.submit() })
    let about = ctx.muted(picked?.description ?? "The agent turns your description into a plan and works through it step by step. Follow along in the Tasks tab.", style: .body, lines: picked == nil ? 0 : 3)
    about.explain(picked?.description)
    panel.fields.set([
      about.named("run-workflow-about"), ctx.text(picked == nil ? "Description" : "Details", style: .headline),
      ctx.textField(picked == nil ? "Add retries to the uploader, with tests" : "Anything specific to this run", text: text, id: "run-workflow-text", lines: 5...10, focus: true),
      ContentToggle("Review the plan before work starts", isOn: reviewPlanFirst, identifier: "run-workflow-review", in: ctx),
      ctx.formDetail("The agent shows you its plan and waits for your approval."),
      ObservedContent { [source, ctx] in source.blockedReason().map { ctx.formDetail($0) } },
    ])
    panel.validate { [weak self] in
      guard let self else { return .init(enabled: false) }
      let blocked = source.blockedReason()
      return .init(enabled: (picked != nil || !text.value.trimmed.isEmpty) && blocked == nil, reason: blocked)
    }
    return panel
  }
  private func submit() {
    let trimmed = text.value.trimmed
    guard source.blockedReason() == nil, picked != nil || !trimmed.isEmpty else { return }
    source.run(RunWorkflowRequest(description: trimmed, reviewPlanFirst: reviewPlanFirst.value, savedWorkflowID: picked?.id))
    close()
  }
}
struct SaveWorkflowSheet {
  private static let nameLimit = 80
  let source: WorkflowSaveSource
  let close: @MainActor () -> Void
  func makeView(in ctx: NativeViewContext = .init()) -> NativeView {
    let name = NativeValue.local(String(source.initialName.prefix(Self.nameLimit)))
    let panel = PageSheet("Save as workflow", action: "Save workflow", identifier: "save-workflow-save", in: ctx, cancel: close) {
      guard !name.value.trimmed.isEmpty, source.blockedReason() == nil else { return }
      source.save(name.value.trimmed)
      close()
    }
    panel.fields.set([
      ctx.muted("The agent saves this plan as a workflow you can run again from Run a workflow. It leaves out the details that change from run to run.", style: .body),
      ctx.textField("Triage flaky tests", text: name.prefixing(Self.nameLimit), id: "save-workflow-name", focus: true),
      ObservedContent { source.blockedReason().map { ctx.formDetail($0) } },
    ])
    panel.validate {
      let blocked = source.blockedReason()
      return .init(enabled: !name.value.trimmed.isEmpty && blocked == nil, reason: blocked)
    }
    return panel.named("save-workflow-sheet")
  }
}
