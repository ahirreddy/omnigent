import Observation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct PullRequestDetailHeader {
  let state: PullRequestDetailViewState
  let extras: PullRequestPanelExtras
  static let maxTitleLength = 256

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let header = RequestHeading(frame: .zero)
    update(header, in: context)
    return header
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? RequestHeading)?.show(self, in: context)
  }
}

private final class RequestHeading: NativeSlot {
  @Observable fileprivate final class Draft { var title = "" }
  private var model: PullRequestDetailHeader?
  private var context = NativeViewContext()
  private var draft: Draft?
  private let observation = NativeObservation()
  private let repository = contentLabel("", font: Theme.codeFont, color: .secondaryText, lines: 1)
  private let title = NativeSlot(frame: .zero)
  private weak var field: ContentField?
  private weak var saveButton: ContentAction?

  override init(frame: CGRect) {
    super.init(frame: frame)
    repository.lineBreakMode = .byTruncatingMiddle
    content = NativeStack(
      spacing: Theme.Spacing.extraSmall,
      insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small),
      views: [repository, title])
  }

  func show(_ next: PullRequestDetailHeader, in context: NativeViewContext) {
    if model?.state.url != next.state.url || !next.state.canEditDetails
      || next.extras.actions.editDetails == nil
    {
      draft = nil
    }
    self.context = context
    model = next
    repository.setContent(next.state.context)
    repository.explain(next.state.context)
    if let draft {
      validate(draft)
    } else {
      displayTitle()
    }
    invalidateMeasurement()
  }

  private func displayTitle() {
    guard let model else { return }
    let state = model.state
    draft = nil
    observation.cancel()
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    line.append(
      contentLabel(state.title, font: context.font(.headline), lines: 3, selectable: true), share: 1
    )
    line.append(contentLabel(state.numberLabel, font: context.font(.body), color: .secondaryText))
    if state.canEditDetails, model.extras.actions.editDetails != nil {
      let edit = ContentAction(
        "Edit title", symbol: "pencil", iconOnly: true, in: context
      ) { [weak self] in
        self?.edit()
      }
      line.append(edit.named("pr-edit-title"))
    }
    line.append(PullRequestStatusChip(status: state.status).makeView(in: context))
    title.content = line
  }

  private func edit() {
    guard let model else { return }
    let draft = Draft()
    draft.title = model.state.title
    self.draft = draft
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    let editor = ContentField(
      "Pull request title",
      text: NativeValue(
        get: { draft.title },
        set: { draft.title = String($0.prefix(PullRequestDetailHeader.maxTitleLength)) }),
      in: context)
    editor.field.identify("pr-title-field")
    editor.onSubmit = { [weak self] in self?.save() }
    editor.keyPressed = { [weak self] key in
      guard key == .cancel else { return false }
      self?.displayTitle()
      return true
    }
    line.append(editor, share: 1)
    let action = ContentAction("Save", in: context) { [weak self] in self?.save() }
    line.append(action)
    line.append(ContentAction("Cancel", in: context) { [weak self] in self?.displayTitle() })
    field = editor
    saveButton = action
    validate(draft)
    editor.focusWhenShown()
    title.content = line
  }

  private func validate(_ draft: Draft) {
    let busy = model?.extras.isBusy == true
    let enabled = context.isEnabled && !busy
    field?.field.isEnabled = enabled
    let text = busy ? "Saving…" : "Save"
    #if os(macOS)
      saveButton?.title = text
    #else
      saveButton?.configuration?.title = text
    #endif
    saveButton?.describeContent(text)
    observation.bind {
      enabled && !draft.title.trimmingCharacters(in: .whitespaces).isEmpty
    } update: { [weak self] enabled in
      self?.saveButton?.isEnabled = enabled
    }
  }

  private func save() {
    guard let draft, let model, !model.extras.isBusy else { return }
    let next = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !next.isEmpty, next != model.state.title, let edit = model.extras.actions.editDetails
    else {
      displayTitle()
      return
    }
    edit(next, nil) { [weak self] saved in
      if saved, self?.draft === draft { self?.displayTitle() }
    }
  }
}

struct PullRequestStatusChip {
  let status: PullRequestSummary.Status

  func makeView(in context: NativeViewContext) -> NativeView {
    inspectorBadge(
      status.title, symbol: PullRequestStatusIcon.symbol(status),
      tint: PullRequestStatusIcon.color(status), in: context)
  }
}
