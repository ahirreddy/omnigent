import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct CommentComposer: WorkspaceScreen {
  let span: FileTextSpan
  let add: (String, FileTextSpan) async throws(WorkspaceFailure) -> Void

  func makeView() -> NativeView {
    let view = CommentSheet(frame: .zero)
    update(view)
    return view
  }

  func update(_ view: NativeView, context: NativeViewContext?) {
    guard let sheet = view as? CommentSheet else { return }
    sheet.bind(context) { [weak sheet] in sheet?.show(self) }
  }

  func present(in context: NativeViewContext, dismissed: @escaping @MainActor () -> Void = {}) {
    context.presentSheet("Comment", size: CGSize(width: 420, height: 290), onDismiss: dismissed) {
      makeView(in: $0)
    }
  }
}

private final class CommentSheet: WorkspaceSurface {
  private let header = WorkspaceLabel(style: .heading)
  private let quote = WorkspaceLabel(style: .code, secondary: true, lines: 4)
  private let text = CommentDraft("Add a comment…", id: "workspace.review.commentText", lines: 3)
  private let failure = WorkspaceLabel(style: .caption)
  private let cancel = WorkspaceButton("Cancel", id: "workspace.review.commentCancel")
  private let add = WorkspaceButton("Add Comment", id: "workspace.review.commentSend")
  private let actions = WorkspaceControlRow(frame: .zero)
  private var composer: CommentComposer?
  private var sending = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    actions.trailing = true
    actions.show([cancel, add])
    failure.textColor = .systemRed
    #if os(macOS)
      add.keyEquivalent = "\r"
      add.keyEquivalentModifierMask = []
      cancel.keyEquivalent = "\u{1B}"
      cancel.keyEquivalentModifierMask = []
    #endif
    text.changed = { [weak self] in self?.validate() }
    text.send = { [weak self] in self?.send() }
    text.cancel = { [weak self] in self?.context.dismiss() }
    cancel.invoke = text.cancel
    add.invoke = text.send
    for view in [header, quote, text, failure, actions] as [NativeView] { addSubview(view) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ input: CommentComposer) {
    if composer?.span != input.span {
      text.value = ""
      failure.value = ""
    }
    composer = input
    header.value = "Comment on \(input.span.linesTitle)"
    quote.value = input.span.text
    actions.use(context)
    text.use(context)
    validate()
  }

  private func validate() {
    add.isEnabled = context.isEnabled && !sending && !text.trimmed.isEmpty
  }

  override func attached(_ visible: Bool) {
    if visible {
      DispatchQueue.main.async { [weak self] in self?.text.focus() }
    }
  }

  private func send() {
    guard let composer, !sending, !text.trimmed.isEmpty, context.isEnabled else { return }
    sending = true
    failure.value = ""
    validate()
    requestLayout()
    let draft = text.value
    Task { [weak self] in
      do throws(WorkspaceFailure) {
        try await composer.add(draft, composer.span)
        self?.context.dismiss()
      } catch {
        self?.failure.value = error.message
      }
      self?.sending = false
      self?.validate()
      self?.requestLayout()
    }
  }

  override func placeContents() {
    let width = max(1, bounds.width - 32)
    let title = header.height(for: width)
    let buttons = actions.height(for: width)
    let error = failure.value.isEmpty ? 0 : failure.height(for: width) + 8
    let bottom = bounds.height - buttons - 16
    let available = max(0, bottom - title - 48 - error)
    let input = min(available, text.preferredSize(in: .init(width: width)).height)
    let summary = min(quote.height(for: width), available - input)
    header.place(x: 16, y: 16, width: width, height: title)
    quote.place(x: 16, y: title + 26, width: width, height: summary)
    text.place(x: 16, y: title + 36 + summary, width: width, height: input)
    failure.place(x: 16, y: bottom - error, width: width, height: error)
    actions.place(x: 16, y: bottom, width: width, height: buttons)
  }
}
