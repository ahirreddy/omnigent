import Observation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Where a comment goes, for the line beside its button (the web's `PullRequestCommentForm`).
nonisolated enum PullRequestCommentDestination: Hashable, Sendable {
  /// The provider, posted as the host's account; `nil` when the host doesn't name it.
  case provider(account: String?, providerName: String)
  /// A new review conversation on the provider.
  case newThread(account: String?, providerName: String)
  /// A local comment for the agent, which posts as no account.
  case agent

  /// "Comment as ann", "@ann" on a new conversation, or the host's account unnamed.
  var line: String? {
    switch self {
    case .provider(let account?, _): "Comment as \(account)"
    case .newThread(let account?, _): "@\(account)"
    case .provider(nil, let name), .newThread(nil, let name): "Host\u{2019}s \(name) account"
    case .agent: nil
    }
  }
}

/// A comment being written, as the web's form has it: Write and Preview, why it can't post, the
/// account it posts as, then Cancel and the post button.
struct PullRequestCommentField {
  let prompt: String
  let text: String
  let isBusy: Bool
  let problem: String?
  let destination: PullRequestCommentDestination
  let setText: @MainActor (String) -> Void
  let post: (@MainActor () -> Void)?
  let postTitle: String
  var cancel: (@MainActor () -> Void)?
  var stageTitle = "Add to review"
  var stage: (@MainActor () -> Void)?
  var lineLimit = 1...8
  /// The field's accessibility identifier.
  var identifier: String?
  /// Command-Return posts; one field per window may take it.
  var postsOnCommandReturn = false

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let content = RequestCommentEditor(frame: .zero)
    update(content, in: context)
    return content
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? RequestCommentEditor)?.show(self, in: context)
  }
}

private final class RequestCommentEditor: NativeSlot {
  @Observable fileprivate final class Buffer {
    var text = ""
    var preview = 0
  }

  private let buffer = Buffer()
  private var model: PullRequestCommentField?
  private var context = NativeViewContext()
  private let input = NativeSlot(frame: .zero)
  private let warning = NativeSlot(frame: .zero)
  private let controls = NativeSlot(frame: .zero)
  private var editor: PullRequestMarkdownField?

  func show(_ next: PullRequestCommentField, in context: NativeViewContext) {
    self.model = next
    self.context = context
    buffer.text = next.text
    if content == nil {
      let choice = NativeValue(
        get: { [buffer] in buffer.preview },
        set: { [weak self] index in
          self?.buffer.preview = index
          self?.showInput()
        })
      let selector = ContentSegments(
        "Comment view", labels: ["Write", "Preview"], selection: choice, in: context)
      let line = NativeStack(.horizontal, views: [selector])
      line.appendSpace()
      content = NativeStack(
        spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.small),
        views: [line, input, warning, controls])
    }
    showInput()
    updateControls()
  }

  private func showInput() {
    guard let model else { return }
    if buffer.preview == 1 {
      let preview = NativeStack(insets: .init(Theme.Spacing.small))
      preview.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.small)
      if blank {
        preview.append(
          contentLabel("Nothing to preview.", font: context.font(.body), color: .secondaryText))
      } else {
        preview.append(
          NativeScrollPane(
            content: MarkdownView(buffer.text).makeView(in: context), maximumHeight: 220))
      }
      input.content = preview.named("pr-comment-preview")
      return
    }
    let text = NativeValue(
      get: { [buffer] in buffer.text },
      set: { [weak self] value in
        guard let self else { return }
        self.buffer.text = value
        self.model?.setText(value)
        self.updateControls()
      })
    if let editor {
      editor.update(text: text, in: context)
    } else {
      editor = PullRequestMarkdownField(
        model.prompt, text: text, lines: model.lineLimit, in: context)
    }
    editor?.editor.setEditable(context.isEnabled && !model.isBusy)
    editor?.editor.identify(model.identifier)
    input.content = editor
  }

  private var blank: Bool { buffer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  private var canPost: Bool {
    guard let model, !model.isBusy, context.isEnabled else { return false }
    return !blank && model.problem == nil
  }

  private func updateControls() {
    guard let model else { return }
    warning.isHidden = model.problem == nil
    warning.content = model.problem.map {
      contentLabel($0, font: context.font(.caption1), color: Theme.failure.resolve(in: context))
        .named("pr-comment-problem")
    }
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    if let destination = model.destination.line {
      let label = contentLabel(
        destination, font: context.font(.caption1), color: .secondaryText, lines: 1)
      label.lineBreakMode = .byTruncatingMiddle
      label.explain(destination)
      row.append(label, share: 1)
    } else {
      row.appendSpace()
    }
    if let cancel = model.cancel {
      let button = ContentAction("Cancel", in: context, action: cancel)
      button.isEnabled = context.isEnabled && !model.isBusy
      row.append(button)
    }
    if let stage = model.stage {
      let button = ContentAction(model.stageTitle, in: context, action: stage)
      button.isEnabled = canPost
      row.append(button)
    }
    if let post = model.post {
      let button = ContentAction(model.postTitle, in: context, action: post)
      button.isEnabled = canPost
      #if os(macOS)
        button.isBordered = true
        button.bezelStyle = .push
        if model.postsOnCommandReturn {
          button.keyEquivalent = "\r"
          button.keyEquivalentModifierMask = [.command]
        }
      #else
        button.configuration = .filled()
        button.configuration?.title = model.postTitle
      #endif
      row.append(button)
    }
    controls.content = row
  }

  #if os(iOS)
    override var keyCommands: [UIKeyCommand] {
      guard let model, model.postsOnCommandReturn, model.post != nil, canPost else { return [] }
      return [
        UIKeyCommand(
          title: model.postTitle, action: #selector(post), input: "\r", modifierFlags: .command)
      ]
    }

    @objc private func post() {
      if canPost { model?.post?() }
    }
  #endif
}
