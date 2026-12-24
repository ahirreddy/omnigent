import Observation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The PR the user opened from the Pull Requests tab, as the web's PR panel lays it out: back to
/// the list, the repository and branches, the title with its status, then Summary, Comments and
/// Changes. With the host offline, the PR as the server stored it.
struct PullRequestDetailView {
  let content: PullRequestDetailContent
  let extras: PullRequestPanelExtras
  let listCount: Int
  let open: (@MainActor (URL) -> Void)?

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = RequestDetailContent(frame: .zero)
    update(view, in: context)
    return view
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? RequestDetailContent)?.show(self, in: context)
  }
}

extension PullRequestDetailView {
  /// The host's copy with its `backticked` commands set in the monospaced font, as the web's
  /// `codeSpans`; plain text when it isn't valid Markdown.
  static func inlineCode(_ text: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(
      interpretedSyntax: .inlineOnlyPreservingWhitespace)
    return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
  }
}

/// The open PR's tabs.
enum PullRequestDetailTab: String, CaseIterable, Identifiable {
  case summary, comments, changes

  var id: String { rawValue }

  func title(_ state: PullRequestDetailViewState) -> String {
    switch self {
    case .summary: "Summary"
    case .comments:
      state.comments.isEmpty
        ? "Comments" : "Comments \(state.comments.count)\(state.commentsPartial ? "+" : "")"
    case .changes: state.fileCount.map { "Changes \($0)" } ?? "Changes"
    }
  }
}

private final class RequestDetailContent: NativeLayoutView {
  private let tools = NativeSlot(frame: .zero)
  private let link = RequestLinkEntry(frame: .zero)
  private let status = NativeSlot(frame: .zero)
  private let error = NativeSlot(frame: .zero)
  private let detail = NativeSlot(frame: .zero)
  private var linking = false
  private var source: PullRequestDetailView?
  private var context = NativeViewContext()

  override init(frame: CGRect) {
    super.init(frame: frame)
    let column = NativeStack(views: [tools, contentDivider(), link, status, error])
    column.append(detail, share: 1)
    addSubview(column)
  }

  func show(_ source: PullRequestDetailView, in context: NativeViewContext) {
    self.source = source
    self.context = context
    let extras = source.extras
    let actions = extras.actions
    tools.content = toolbar(source)
    setLinking(linking)
    if let acknowledge = extras.acknowledgeWrite {
      status.content = PullRequestWriteNotice(checkAgain: actions.refresh, acknowledge: acknowledge)
        .makeView(in: context)
    } else if extras.showsLastLoadedDetail {
      status.content = PullRequestErrorBar(
        message: "Can’t reach this session’s machine right now. Showing what was loaded before.",
        dismiss: nil
      ).makeView(in: context)
    } else {
      status.content = nil
    }
    error.content =
      extras.acknowledgeWrite == nil
      ? extras.error.map {
        PullRequestErrorBar(message: $0, dismiss: actions.dismissError).makeView(in: context)
      } : nil
    updateDetail(source)
  }

  private func setLinking(_ next: Bool) {
    guard let source else { return }
    linking = next
    link.show(linking: next, extras: source.extras, in: context) { [weak self] in
      self?.setLinking(false)
    }
  }

  private func toolbar(_ source: PullRequestDetailView) -> NativeView {
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small))
    let extras = source.extras
    let actions = extras.actions
    if let back = actions.showList, source.listCount > 1 {
      let button = ContentAction(
        "All pull requests (\(source.listCount))", symbol: "chevron.backward",
        in: context, action: back)
      row.append(button.named("pr-back"), share: 1)
    } else {
      row.appendSpace()
    }
    if let lifecycle = extras.lifecycle { row.append(lifecycle) }
    if let review = extras.pendingReview { row.append(review) }
    if let refresh = actions.refresh {
      row.append(
        ContentAction(
          "Refresh", symbol: "arrow.clockwise", iconOnly: true, in: context, action: refresh))
    }
    if actions.link != nil {
      let add = ContentAction(
        "Link a PR", symbol: "plus", iconOnly: true, in: context
      ) { [weak self] in
        guard let self else { return }
        self.setLinking(!self.linking)
      }
      add.explain("Link a pull request to this session")
      row.append(add.named("pr-link"))
    }
    if let page = source.content.link {
      if let url = URL(string: page.url) {
        row.append(
          ContentAction(
            "Open on \(page.providerName)", symbol: "safari", iconOnly: true,
            in: context
          ) { source.open?(url) })
      }
      if let unlink = actions.unlink {
        let button = ContentAction(
          "Unlink PR", symbol: "minus.circle", iconOnly: true,
          in: context
        ) { unlink(page.url) }
        button.isEnabled = !extras.isBusy && context.isEnabled
        button.explain("Unlink this pull request from the session")
        row.append(button)
      }
    }
    return row
  }

  private func updateDetail(_ source: PullRequestDetailView) {
    let extras = source.extras
    let actions = extras.actions
    switch source.content {
    case .loading:
      detail.content = inspectorCentered(LoadingCaptionView(title: "Loading pull request…"))
    case .hostRecovery(let title, let message, let retry):
      let action =
        retry ? actions.refresh.map { ContentAction("Check again", in: context, action: $0) } : nil
      detail.content = requestNotice(
        title, symbol: retry ? "network.slash" : "arrow.triangle.2.circlepath",
        message: message, action: action ?? inspectorSpinner(), in: context)
    case .failed(let message):
      let action = actions.refresh.map { ContentAction("Try Again", in: context, action: $0) }
      detail.content = requestNotice(
        "Couldn't Load the Pull Request", symbol: "exclamationmark.triangle",
        message: message, action: action, in: context)
    case .unavailable(let title, let message, let symbol, let selectedAccount):
      let stack = NativeStack(spacing: Theme.Spacing.small, alignment: .center)
      stack.append(contentIcon(symbol, size: 34))
      stack.append(contentLabel(title, font: context.font(.headline)))
      stack.append(inlineCode(message))
      if !extras.accountChoices.isEmpty, let choose = actions.setAccount {
        stack.append(
          PullRequestAccountPicker(
            title: "Account", accounts: extras.accountChoices, selected: selectedAccount,
            isBusy: extras.isBusy, choose: choose
          ).makeView(in: context))
      }
      detail.content = inspectorCentered(stack)
    case .stored(let state):
      detail.content = stored(state, in: source)
    case .ready(let state):
      let page = detail.content as? ReadyRequest ?? ReadyRequest(frame: .zero)
      page.show(state, extras: extras, open: source.open, in: context)
      detail.content = page
    }
  }

  private func inlineCode(_ message: String) -> NativeView {
    let text = PullRequestDetailView.inlineCode(message)
    let rendered = NSMutableAttributedString()
    for run in text.runs {
      let font =
        run.inlinePresentationIntent?.contains(.code) == true ? Theme.codeFont : context.font(.body)
      rendered.append(
        NSAttributedString(
          string: String(text[run.range].characters),
          attributes: [.font: font, .foregroundColor: NativeColor.secondaryText]))
    }
    let label = contentLabel("", font: context.font(.body), selectable: true)
    #if os(macOS)
      label.attributedStringValue = rendered
    #else
      label.attributedText = rendered
    #endif
    return label
  }

  private func stored(_ state: PullRequestStoredViewState, in source: PullRequestDetailView)
    -> NativeView
  {
    let stack = NativeStack(spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
    stack.append(
      contentLabel(state.repository, font: Theme.codeFont, color: .secondaryText, lines: 1))
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    let text = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    text.append(contentLabel(state.title, font: context.font(.headline), lines: 3), share: 1)
    text.append(contentLabel(state.numberLabel, font: context.font(.body), color: .secondaryText))
    let button = PressableContent(text, label: "\(state.title), \(state.numberLabel)", in: context)
    {
      if let url = URL(string: state.url) { source.open?(url) }
    }
    button.button.explain("Open on \(state.providerName)")
    line.append(button, share: 1)
    line.append(PullRequestStatusChip(status: state.status).makeView(in: context))
    stack.append(line)
    stack.append(contentDivider())
    stack.append(
      contentCaption(state.hint, symbol: "server.rack", in: context).named("pr-stored-hint"))
    return stack
  }
}

// MARK: - PullRequestDetailHeader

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
