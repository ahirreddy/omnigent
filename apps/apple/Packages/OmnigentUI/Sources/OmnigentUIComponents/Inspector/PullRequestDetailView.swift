import Observation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct PullRequestDetailView: PRMountable {
  let content: PullRequestDetailContent
  let extras: PullRequestPanelExtras
  let listCount: Int
  let open: (@MainActor (URL) -> Void)?
  func makeHost(in context: NativeViewContext) -> RequestDetailContent { RequestDetailContent() }

  static func inlineCode(_ text: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(
      interpretedSyntax: .inlineOnlyPreservingWhitespace)
    return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
  }
}

enum PullRequestDetailTab: String, CaseIterable, Identifiable {
  case summary
  case comments
  case changes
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

final class RequestDetailContent: NativeLayoutView, PRViewHost {
  private let tools = NativeSlot()
  private let link = RequestLinkEntry()
  private let status = NativeSlot()
  private let error = NativeSlot()
  private let detail = NativeSlot()
  private var context = NativeViewContext()

  override init(frame: CGRect) {
    super.init(frame: frame)
    let column = NativeStack(views: [tools, contentDivider(), link, status, error])
    column.append(detail, share: 1)
    addSubview(column)
  }

  func show(_ source: PullRequestDetailView, in context: NativeViewContext) {
    self.context = context
    let (extras, actions) = (source.extras, source.extras.actions)
    tools.content = toolbar(source)
    link.configure(extras: extras, in: context)
    if let acknowledge = extras.acknowledgeWrite {
      status.content = prWriteNotice(
        checkAgain: actions.refresh, acknowledge: acknowledge, in: context)
    } else if extras.showsLastLoadedDetail {
      status.content = prErrorBar(
        "Can’t reach this session’s machine right now. Showing what was loaded before.",
        dismiss: nil, in: context)
    } else {
      status.content = nil
    }
    error.content =
      extras.acknowledgeWrite == nil
      ? extras.error.map { prErrorBar($0, dismiss: actions.dismissError, in: context) } : nil
    updateDetail(source)
  }

  private func toolbar(_ source: PullRequestDetailView) -> NativeView {
    let row = prRow(
      insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small))
    let (extras, actions) = (source.extras, source.extras.actions)
    if let back = actions.showList, source.listCount > 1 {
      row.append(
        prAction(
          "All pull requests (\(source.listCount))", symbol: "chevron.backward", id: "pr-back",
          in: context, action: back), share: 1)
    } else {
      row.appendSpace()
    }
    if let lifecycle = extras.lifecycle { row.append(lifecycle) }
    if let review = extras.pendingReview { row.append(review) }
    if let refresh = actions.refresh {
      row.append(prIconAction("Refresh", symbol: "arrow.clockwise", in: context, action: refresh))
    }
    if actions.link != nil {
      row.append(
        prIconAction(
          "Link a PR", symbol: "plus", help: "Link a pull request to this session", id: "pr-link",
          in: context
        ) { [weak self] in self?.link.toggle() })
    }
    if let page = source.content.link {
      if let url = URL(string: page.url) {
        row.append(
          prIconAction("Open on \(page.providerName)", symbol: "safari", in: context) {
            source.open?(url)
          })
      }
      if let unlink = actions.unlink {
        row.append(
          prIconAction(
            "Unlink PR", symbol: "minus.circle",
            help: "Unlink this pull request from the session",
            enabled: !extras.isBusy && context.isEnabled, in: context
          ) { unlink(page.url) })
      }
    }
    return row
  }

  private func updateDetail(_ source: PullRequestDetailView) {
    let (extras, actions) = (source.extras, source.extras.actions)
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
      let stack = NativeStack(
        spacing: Theme.Spacing.small, alignment: .center,
        views: [
          contentIcon(symbol, size: 34),
          prLabel(title, style: .headline, color: .primaryText, in: context),
          inlineCode(message),
        ])
      if !extras.accountChoices.isEmpty, let choose = actions.setAccount {
        stack.append(
          prAccountPicker(
            title: "Account", accounts: extras.accountChoices, selected: selectedAccount,
            isBusy: extras.isBusy, in: context, choose: choose))
      }
      detail.content = inspectorCentered(stack)
    case .stored(let state):
      detail.content = stored(state, in: source)
    case .ready(let state):
      detail.reuse { ReadyRequest() }.show(state, extras: extras, open: source.open, in: context)
    }
  }

  private func inlineCode(_ message: String) -> NativeView {
    let text = PullRequestDetailView.inlineCode(message)
    let rendered = NSMutableAttributedString()
    for run in text.runs {
      let font =
        run.inlinePresentationIntent?.contains(.code) == true ? Theme.codeFont : context.font(.body)
      rendered.append(
        prText(String(text[run.range].characters), font: font, color: .secondaryText))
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
    let text = prRow()
    text.append(
      prLabel(state.title, style: .headline, color: .primaryText, lines: 3, in: context), share: 1)
    text.append(prLabel(state.numberLabel, style: .body, in: context))
    let button = PressableContent(text, label: "\(state.title), \(state.numberLabel)", in: context)
    { if let url = URL(string: state.url) { source.open?(url) } }
    button.button.explain("Open on \(state.providerName)")
    let line = prRow()
    line.append(button, share: 1)
    line.append(prStatusChip(state.status, in: context))
    return NativeStack(
      spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium),
      views: [
        contentLabel(state.repository, font: Theme.codeFont, color: .secondaryText, lines: 1),
        line, contentDivider(),
        contentCaption(state.hint, symbol: "server.rack", in: context).named("pr-stored-hint"),
      ])
  }
}

struct PullRequestDetailHeader: PRMountable {
  let state: PullRequestDetailViewState
  let extras: PullRequestPanelExtras
  static let maxTitleLength = 256
  func makeHost(in context: NativeViewContext) -> RequestHeading { RequestHeading() }
}

final class RequestHeading: NativeSlot, PRViewHost {
  @Observable fileprivate final class Draft {
    var title = ""
  }
  private var model: PullRequestDetailHeader?
  private var context = NativeViewContext()
  private var draft: Draft?
  private let observation = NativeObservation()
  private let repository = contentLabel("", font: Theme.codeFont, color: .secondaryText, lines: 1)
  private let title = NativeSlot()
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
    (self.context, model) = (context, next)
    repository.setContent(next.state.context)
    repository.explain(next.state.context)
    if let draft { validate(draft) } else { displayTitle() }
    invalidateMeasurement()
  }

  private func displayTitle() {
    guard let model else { return }
    let state = model.state
    draft = nil
    observation.cancel()
    let line = prRow()
    line.append(
      prLabel(
        state.title, style: .headline, color: .primaryText, lines: 3, selectable: true, in: context),
      share: 1)
    line.append(prLabel(state.numberLabel, style: .body, in: context))
    if state.canEditDetails, model.extras.actions.editDetails != nil {
      line.append(
        prIconAction("Edit title", symbol: "pencil", id: "pr-edit-title", in: context) {
          [weak self] in self?.edit()
        })
    }
    line.append(prStatusChip(state.status, in: context))
    title.content = line
  }

  private func edit() {
    guard let model else { return }
    let draft = Draft()
    draft.title = model.state.title
    self.draft = draft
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
    let action = ContentAction("Save", in: context) { [weak self] in self?.save() }
    (field, saveButton) = (editor, action)
    let line = prRow()
    line.append(editor, share: 1)
    line.append(action)
    line.append(ContentAction("Cancel", in: context) { [weak self] in self?.displayTitle() })
    validate(draft)
    editor.focusWhenShown()
    title.content = line
  }

  private func validate(_ draft: Draft) {
    let busy = model?.extras.isBusy == true
    let enabled = context.isEnabled && !busy
    field?.field.isEnabled = enabled
    let text = busy ? "Saving…" : "Save"
    saveButton?.setPresentation(title: text)
    saveButton?.describeContent(text)
    observation.bind {
      enabled && !draft.title.trimmingCharacters(in: .whitespaces).isEmpty
    } update: { [weak self] isEnabled in
      self?.saveButton?.isEnabled = isEnabled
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
