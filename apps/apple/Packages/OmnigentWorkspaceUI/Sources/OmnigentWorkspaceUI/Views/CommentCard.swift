import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Edits, expansion and pending operations survive scrolling a card off screen.
final class CommentState {
  var expanded = false
  var draft: String?
  var busy = false
}

final class CommentCard: WorkspaceSurface {
  let state: CommentState
  var select: (() -> Void)?
  var report: ((String?) -> Void)?
  private var comment: FileCommentLine?
  private var review: FileReviewContext?
  private let anchor = WorkspaceLabel(style: .code, secondary: true, lines: 1)
  private let body = CommentBody(frame: .zero)
  private let author = CommentAuthor(frame: .zero)
  private let commands = WorkspaceControlRow(frame: .zero)
  private let link = WorkspaceButton(
    "Copy Link", symbol: "link", id: "workspace.comment.copyLink",
    iconOnly: true)
  private let edit = WorkspaceButton("Edit", id: "workspace.comment.edit")
  private let resolve = WorkspaceButton("Resolve")
  private let delete = WorkspaceButton("Delete", id: "workspace.comment.delete")
  private lazy var draft = CommentDraft("Comment", id: "workspace.comment.editText", lines: 2)
  private let save = WorkspaceButton("Save", id: "workspace.comment.save")
  private let cancel = WorkspaceButton("Cancel", id: "workspace.comment.cancel")

  init(state: CommentState) {
    self.state = state
    super.init(frame: .zero)
    #if os(macOS)
      wantsLayer = true
      layer?.cornerRadius = 8
      layer?.borderWidth = 1
      delete.hasDestructiveAction = true
      save.keyEquivalent = "\r"
      save.keyEquivalentModifierMask = .command
      cancel.keyEquivalent = "\u{1B}"
      cancel.keyEquivalentModifierMask = []
      link.toolTip = "Copy link to this comment"
      for button in [edit, resolve, delete] {
        button.isBordered = false
        button.controlSize = .small
      }
      setAccessibilityRole(.group)
      let tap = NSClickGestureRecognizer(target: self, action: #selector(tapped(_:)))
      tap.delegate = self
    #else
      layer.cornerRadius = 8
      layer.borderWidth = 1
      delete.tintColor = .systemRed
      let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
      tap.cancelsTouchesInView = false
    #endif
    addGestureRecognizer(tap)
    addSubview(commands)
    body.toggle = { [weak self] in self?.toggle() }
    edit.invoke = { [weak self] in self?.beginEditing() }
    save.invoke = { [weak self] in self?.saveDraft() }
    cancel.invoke = { [weak self] in
      self?.state.draft = nil
      self?.refreshBody()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  #if os(macOS)
    @objc private func tapped(_ gesture: NSClickGestureRecognizer) {
      activate(gesture.location(in: self))
    }

    override func accessibilityPerformPress() -> Bool {
      guard state.draft == nil, let select else { return false }
      select()
      return true
    }
  #else
    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
      activate(gesture.location(in: self))
    }
  #endif

  private func selectsCard(_ point: CGPoint) -> Bool {
    state.draft == nil && !commands.frame.contains(point)
      && !body.moreButtonHit(convert(point, to: body))
  }

  private func activate(_ point: CGPoint) {
    if selectsCard(point) { select?() }
  }

  func show(
    _ comment: FileCommentLine, review: FileReviewContext, selected: Bool,
    context: NativeViewContext
  ) {
    use(context)
    self.comment = comment
    self.review = review
    if !review.canComment || !comment.canModify || review.update == nil || !comment.isOpen {
      state.draft = nil
    }
    identify("workspace.comment.\(comment.id)", label: comment.body)
    anchor.value = comment.anchor?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    display(anchor, when: comment.anchor != nil)
    #if os(macOS)
      let color = selected ? NSColor.controlAccentColor : NSColor.secondaryLabelColor
      layer?.backgroundColor = color.withAlphaComponent(selected ? 0.10 : 0.06).cgColor
      layer?.borderColor = color.withAlphaComponent(selected ? 1 : 0.2).cgColor
    #else
      let color: UIColor = selected ? tintColor : .secondaryLabel
      backgroundColor = color.withAlphaComponent(selected ? 0.10 : 0.06)
      layer.borderColor = color.withAlphaComponent(selected ? 1 : 0.2).cgColor
      accessibilityCustomActions = [
        UIAccessibilityCustomAction(name: "Show comment") { [weak self] _ in
          self?.select?()
          return true
        }
      ]
    #endif
    refreshBody()
  }

  private func toggle() {
    state.expanded.toggle()
    refreshBody()
  }

  private func beginEditing() {
    state.draft = comment?.body
    refreshBody()
    draft.focus()
  }

  private func refreshBody() {
    guard let comment, let review else { return }
    let editing = state.draft != nil
    display(author, when: !editing)
    display(body, when: !editing)
    commands.use(context)
    commands.trailing = !editing
    if let text = state.draft {
      display(draft, when: true)
      draft.value = text
      draft.send = save.invoke
      draft.cancel = cancel.invoke
      draft.changed = { [weak self] in
        guard let self else { return }
        state.draft = draft.value
        validate()
      }
      validate()
      commands.show([save, cancel])
    } else {
      for child in subviews where child is CommentDraft { child.removeFromSuperview() }
      body.show(comment.body, expanded: state.expanded, context: context)
      author.show(comment, context: context)
      updateActions(comment, review: review)
    }
    invalidateMeasurement()
  }

  private func updateActions(_ comment: FileCommentLine, review: FileReviewContext) {
    var buttons: [WorkspaceButton] = []
    if let url = review.commentLink?(comment.id) {
      link.invoke = { WorkspacePlatform.copy(url.absoluteString) }
      buttons.append(link)
    }
    if let update = review.update, review.canComment {
      if comment.isOpen, comment.canModify { buttons.append(edit) }
      resolve.rename(comment.isOpen ? "Resolve" : "Reopen")
      resolve.identify(comment.isOpen ? "workspace.comment.resolve" : "workspace.comment.reopen")
      #if os(macOS)
        resolve.toolTip =
          comment.isOpen ? "Mark as addressed without sending it" : "Move back to Open"
      #endif
      resolve.invoke = { [weak self] in
        self?.run { () async throws(WorkspaceFailure) in
          try await update(comment, nil, !comment.isOpen)
        }
      }
      buttons.append(resolve)
    }
    if let remove = review.delete, review.canComment, comment.canModify {
      delete.invoke = { [weak self] in
        self?.run { () async throws(WorkspaceFailure) in try await remove(comment) }
      }
      buttons.append(delete)
    }
    for button in buttons { button.isEnabled = !state.busy && context.isEnabled }
    commands.show(buttons)
  }

  private func validate() {
    save.isEnabled = !draft.trimmed.isEmpty && !state.busy && context.isEnabled
  }

  private func saveDraft() {
    let text = draft.trimmed
    guard !text.isEmpty, let comment, let update = review?.update else { return }
    run { [state] () async throws(WorkspaceFailure) in
      try await update(comment, text, nil)
      state.draft = nil
    }
  }

  private func run(_ operation: @escaping () async throws(WorkspaceFailure) -> Void) {
    guard !state.busy, context.isEnabled else { return }
    state.busy = true
    report?(nil)
    Task { [state, report] in
      var failure: String?
      do throws(WorkspaceFailure) {
        try await operation()
      } catch {
        failure = error.message
      }
      state.busy = false
      report?(failure)
    }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    measure(limit.width ?? bounds.width, place: false)
  }

  override func placeContents() { _ = measure(bounds.width, place: true) }

  private func measure(_ width: CGFloat, place: Bool) -> CGSize {
    let inner = max(1, width - 20)
    var top: CGFloat = 10
    if comment?.anchor != nil {
      let height = anchor.height(for: inner)
      if place { anchor.place(x: 10, y: top, width: inner, height: height) }
      top += height + 8
    }
    let main: WorkspaceSurface = state.draft == nil ? body : draft
    let height = main.preferredSize(in: .init(width: inner)).height
    if place { main.place(x: 10, y: top, width: inner, height: height) }
    top += height + 8
    let commandWidth = min(inner, commands.preferredWidth)
    let commandHeight = commands.height(for: commandWidth)
    let footer = author.preferredSize(in: .init(width: inner)).height
    let editing = state.draft != nil
    let stacked = !editing && inner < commandWidth + 100
    if place && !editing {
      position(
        author, leading: 10, top: top, width: stacked ? inner : inner - commandWidth - 4,
        height: footer)
    }
    top +=
      editing ? commandHeight : stacked ? footer + commandHeight + 4 : max(commandHeight, footer)
    if place {
      position(
        commands, leading: editing ? 10 : 10 + inner - commandWidth,
        top: top - commandHeight, width: commandWidth, height: commandHeight)
    }
    return CGSize(width: width, height: top + 10)
  }
}

#if os(macOS)
  extension CommentCard: NSGestureRecognizerDelegate {
    func gestureRecognizer(
      _ gestureRecognizer: NSGestureRecognizer,
      shouldAttemptToRecognizeWith event: NSEvent
    ) -> Bool {
      selectsCard(convert(event.locationInWindow, from: nil))
    }
  }
#endif
