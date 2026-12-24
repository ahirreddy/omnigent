import Foundation
import Observation
public import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// How a ``DecisionCardView`` lays out.
public enum DecisionCardStyle: Hashable, Sendable {
  /// The whole card: payload first, then the actions.
  case full
  /// One line ("Run `cargo test`", "Edit 3 files") with inline Approve and Reject (or the
  /// answers) when the payload fits there; "Review" expands it to the full card in place.
  case compact
}

/// One decision card: approvals (with the Codex, Antigravity and Claude permission variants),
/// plan review, single choices, typed forms, and requests the app cannot answer.
///
/// Payload first, then one pink primary action. Approvals offer Approve, Reject, "Tell the agent
/// instead" (when the card can carry a reply) and "More approval options…"; every choice that
/// changes standing permissions asks "Change approval behavior?" first. An answered card
/// collapses to one line.
///
/// Use `.compact` to resolve in place from a list (the Inbox); `.decisionApproveShortcut(_:)`
/// gives one card's Approve the Command-Return shortcut.
public struct DecisionCardView {
  fileprivate let card: DecisionCard
  fileprivate let phase: DecisionPhase
  private let isReadOnly: Bool
  private let style: DecisionCardStyle
  private let context: String?
  fileprivate let respond: ((DecisionResponse) -> Void)?
  private let validate: (([String: ElicitationValue]) -> DecisionFormProblem?)?
  fileprivate let externalDraft: NativeValue<FormDraft>?
  fileprivate let initiallyExpanded: Bool

  /// Creates a card.
  /// - Parameters:
  ///   - card: The card.
  ///   - phase: Where it stands.
  ///   - isReadOnly: The caller cannot respond.
  ///   - style: Full card, or one compact row that expands in place.
  ///   - context: The agent or session, shown on the compact row ("Codex · Auth refresh").
  ///   - respond: Sends a response; `nil` shows the card read-only.
  ///   - validate: The core's form validator; returns the first problem and its field.
  public init(
    card: DecisionCard, phase: DecisionPhase = .pending, isReadOnly: Bool = false,
    style: DecisionCardStyle = .full, context: String? = nil,
    respond: ((DecisionResponse) -> Void)?,
    validate: (([String: ElicitationValue]) -> DecisionFormProblem?)? = nil
  ) {
    self.init(
      card: card, phase: phase, isReadOnly: isReadOnly, style: style, context: context,
      respond: respond, validate: validate, draft: nil)
  }

  init(
    card: DecisionCard, phase: DecisionPhase, isReadOnly: Bool,
    style: DecisionCardStyle = .full, context: String? = nil,
    respond: ((DecisionResponse) -> Void)?,
    validate: (([String: ElicitationValue]) -> DecisionFormProblem?)?,
    draft: NativeValue<FormDraft>?, initiallyExpanded: Bool = false
  ) {
    self.card = card
    self.phase = phase
    self.isReadOnly = isReadOnly
    self.style = style
    self.context = context
    self.respond = respond
    self.validate = validate
    self.initiallyExpanded = initiallyExpanded
    externalDraft = draft
  }

  private var availability: DecisionAvailability { DecisionAvailability(card) }

  private var isAnswered: Bool {
    if case .answered = phase { return true }
    return false
  }

  fileprivate var canRespond: Bool {
    guard respond != nil, !isReadOnly else { return false }
    switch phase {
    case .pending, .failed: return true
    case .resolving, .answered: return false
    }
  }

  /// Creates a retained card with its own expansion and editor state.
  public func makeView(in context: NativeViewContext) -> NativeView {
    DecisionPanel(self, in: context)
  }

  /// Rebinds an existing card without discarding the local draft.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? DecisionPanel)?.apply(self, in: context)
  }

  fileprivate func render(_ panel: DecisionPanel, in values: NativeViewContext) -> NativeView {
    let title = DecisionQuestionTitle.cardTitle(for: card)
    panel.describeContent("\(title). \(DecisionSummary(card).plain)")
    panel.identify("\(values.decisionIDPrefix)decision-\(card.id)")
    if let receipt = SubmittedQuestionReceipt(card: card, phase: phase) {
      return receipt.makeView(in: values)
    }
    let act: @MainActor (DecisionResponse) -> Void = { [weak panel, card] response in
      panel?.act(response, for: card)
    }
    if style == .compact, !panel.isExpanded {
      let row = DecisionSummaryRow(
        card: card, phase: phase, context: context, canRespond: canRespond,
        showsActions: true, act: act, open: { [weak panel] in panel?.setExpanded(true) })
      let stack = NativeStack(
        insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small),
        views: [row.makeView(in: values)])
      stack.backdrop = ThemeBackdrop(.card(), in: values, radius: Theme.Radius.large)
      return stack
    }
    if isAnswered { return AnsweredApprovalLine(card: card, phase: phase).makeView(in: values) }
    let stack = NativeStack(spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.card))
    stack.backdrop = ThemeBackdrop(.card(), in: values, radius: Theme.Radius.large)
    stack.append(header(title, panel: panel, in: values))
    if card.isMirrored { stack.append(DecisionRequesterLine(card: card).makeView(in: values)) }
    stack.append(DecisionPayloadView(card: card).makeView(in: values))
    stack.append(controls(panel.draft, act: act, in: values))
    if isReadOnly || respond == nil || phase != .pending {
      stack.append(
        DecisionFooter(card: card, phase: phase, isReadOnly: isReadOnly || respond == nil)
          .makeView(in: values))
    }
    return stack
  }

  private func header(_ title: String, panel: DecisionPanel, in values: NativeViewContext)
    -> NativeView
  {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    row.append(DecisionStateGlyph(card: card, phase: phase).makeView(in: values))
    let titles = NativeStack(spacing: Theme.Spacing.tiny)
    titles.append(contentLabel(title, font: values.font(.headline)))
    if let subtitle = [context, card.policyName].compactMap(\.self).first(where: { !$0.isEmpty }) {
      titles.append(contentLabel(subtitle, font: values.font(.caption1), color: .secondaryText))
    }
    row.append(titles, share: 1)
    if values.layoutWidth == .compact, style == .full, !values.decisionCodeLayout.isFullScreen,
      DecisionPayloadSize.isLarge(card)
    {
      row.append(
        ContentAction(
          "Review full screen", symbol: "arrow.up.left.and.arrow.down.right",
          iconOnly: true, in: values
        ) { [weak panel] in
          guard let panel else { return }
          values.presentSheet(
            DecisionSummary(card).plain, size: CGSize(width: 640, height: 720),
            fullScreen: true, showsDone: false
          ) { review in
            DecisionReviewScreen(
              card: card, phase: phase, isReadOnly: isReadOnly, context: context,
              respond: respond.map { _ in
                { [weak panel] response in
                  review.dismiss()
                  panel?.send(response, for: card)
                }
              }, validate: validate, draft: panel.draft, close: review.dismiss
            ).makeView(in: review)
          }
        }.named("\(values.decisionIDPrefix)decision-review-full-\(card.id)"))
    }
    if style == .compact {
      row.append(
        ContentAction(
          "Collapse", symbol: "chevron.up", iconOnly: true, in: values
        ) { [weak panel] in
          panel?.setExpanded(false)
        }.named("\(values.decisionIDPrefix)decision-collapse-\(card.id)"))
    }
    return row
  }

  private func controls(
    _ draft: NativeValue<FormDraft>, act: @escaping @MainActor (DecisionResponse) -> Void,
    in values: NativeViewContext
  ) -> NativeView {
    switch card.kind {
    case .approval:
      if card.needsBrowser {
        return BrowserHandoffControls(card: card, canRespond: canRespond, act: act).makeView(
          in: values)
      }
      return ApprovalControls(
        card: card, availability: availability, canRespond: canRespond,
        draft: draft, act: act
      ).makeView(in: values)
    case .choice(_, let options):
      return DecisionOptions(
        options: options, cardID: card.id, expanded: true, enabled: canRespond,
        act: act
      ).makeView(in: values)
    case .form(let fields):
      return formControls(fields, draft: draft, act: act, in: values)
    case .externalPage(let address):
      return pageControls(
        address, message: "Finish this on its page, then choose Done.", responds: true,
        act: act, in: values)
    case .unsupported(let reason, let externalURL):
      return pageControls(externalURL, message: reason, responds: false, act: act, in: values)
    }
  }

  private func formControls(
    _ fields: [FormField], draft: NativeValue<FormDraft>,
    act: @escaping @MainActor (DecisionResponse) -> Void, in values: NativeViewContext
  ) -> NativeView {
    let question = DecisionQuestionTitle.asksQuestions(card)
    let state = FormValidation(
      fields: fields, draft: draft, asQuestions: question, validate: validate)
    let usable = values.setting(\.isEnabled, canRespond && values.isEnabled)
    let stack = NativeStack(spacing: Theme.Spacing.medium)
    stack.append(
      DecisionFormFields(
        fields: fields, draft: draft, cardID: card.id, isQuestion: question,
        validatorProblem: {
          guard let key = state.result.field, let message = state.result.validator else {
            return nil
          }
          return (key: key, message: message)
        }
      ).makeView(in: usable))
    stack.append(
      ObservedContent(
        reading: { state.result },
        render: { result in
          let section = NativeStack(spacing: Theme.Spacing.small)
          let prefix = values.decisionIDPrefix
          if let message = result.validator, result.field == nil {
            section.append(
              contentCaption(message, symbol: "exclamationmark.circle", in: values)
                .named("\(prefix)decision-form-validation-\(card.id)"))
          }
          let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
          let submit = ApproveButton(
            title: "Submit", cardID: card.id, isEnabled: canRespond && result.blocked == nil,
            ownsShortcut: false, identifier: "\(prefix)decision-form-submit-\(card.id)",
            isProminent: true
          ) {
            guard canRespond, state.current().blocked == nil else { return }
            act(draft.value.response(for: fields))
          }.makeView(in: usable)
          submit.explain(canRespond ? result.blocked : nil)
          row.append(submit)
          row.append(
            ContentAction("Cancel", in: usable) { act(.decline) }.named(
              "\(prefix)decision-cancel-\(card.id)"))
          section.append(row)
          return section
        }))
    return stack
  }

  private func pageControls(
    _ address: String?, message: String, responds: Bool,
    act: @escaping @MainActor (DecisionResponse) -> Void, in values: NativeViewContext
  ) -> NativeView {
    let stack = NativeStack(spacing: Theme.Spacing.small)
    let prefix = values.decisionIDPrefix
    let usable = values.setting(\.isEnabled, canRespond && values.isEnabled)
    stack.append(contentCaption(message, symbol: "info.circle", in: values))
    if let address, let url = MarkdownParser.safeURL(address) {
      stack.append(
        ContentAction(
          responds ? "Open page" : "Open approval page",
          symbol: "arrow.up.forward.app", in: responds ? usable : values
        ) { values.openURL(url) }
        .named("\(prefix)decision-open-page-\(card.id)"))
      stack.append(
        contentLabel(url.host() ?? address, font: values.font(.caption1), color: .secondaryText))
    }
    if responds {
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
      row.append(
        ApproveButton(
          title: "Done", cardID: card.id, isEnabled: canRespond, ownsShortcut: false,
          identifier: "\(prefix)decision-page-done-\(card.id)", isProminent: true
        ) { act(.approve) }.makeView(in: usable))
      row.append(
        ContentAction("Decline", in: usable) { act(.decline) }
          .named("\(prefix)decision-page-decline-\(card.id)"))
      stack.append(row)
    }
    return stack
  }
}

/// Keeps confirmation bound to the exact permissions reviewed, even when a row is reused.
private final class DecisionPanel: NativeSlot {
  private var source: DecisionCardView
  private var values: NativeViewContext
  private let local = DecisionDrafts()
  private(set) var isExpanded: Bool
  var draft: NativeValue<FormDraft> { source.externalDraft ?? local.binding(source.card.id) }

  init(_ source: DecisionCardView, in context: NativeViewContext) {
    self.source = source
    isExpanded = source.initiallyExpanded
    values = context
    super.init(frame: .zero)
    apply(source, in: context)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func apply(_ next: DecisionCardView, in context: NativeViewContext) {
    if source.card.id != next.card.id {
      local.drafts.removeAll()
      isExpanded = next.initiallyExpanded
    }
    source = next
    values = context.setting(\.presentationAnchor, self)
    content = next.render(self, in: values)
  }

  func setExpanded(_ value: Bool) {
    isExpanded = value
    content = source.render(self, in: values)
  }

  func act(_ response: DecisionResponse, for card: DecisionCard) {
    guard card == source.card, values.isEnabled, source.canRespond else { return }
    switch DecisionRoute(response) {
    case .send(let response):
      send(response, for: card)
    case .confirm(let response):
      let choice = PermissionChoice.choices(for: card).first { $0.response == response }
      let label = choice?.label ?? response.summary
      values.confirm(
        "Change approval behavior?",
        message:
          "\(label). Future actions in this scope can run without asking. This changes permissions on the server for every device.",
        accept: "Approve and Apply",
        identifier: "\(values.decisionIDPrefix)approval-confirm-\(card.id)"
      ) { [weak self] in
        guard let self, contentIsAttached else { return }
        send(response, for: card)
      }
    }
  }

  func send(_ response: DecisionResponse, for card: DecisionCard) {
    guard source.card == card, source.canRespond, values.isEnabled, let respond = source.respond
    else { return }
    if case .declineWithFeedback = response { draft.value.isComposingFeedback = false }
    respond(response)
  }
}

@Observable private final class FormValidation {
  struct Result: Equatable {
    let blocked: String?
    let validator: String?
    let field: String?
  }

  private let fields: [FormField]
  private let draft: NativeValue<FormDraft>
  private let asQuestions: Bool
  private let validate: (([String: ElicitationValue]) -> DecisionFormProblem?)?
  private let observation = NativeObservation()
  private(set) var result = Result(blocked: nil, validator: nil, field: nil)

  init(
    fields: [FormField], draft: NativeValue<FormDraft>, asQuestions: Bool,
    validate: (([String: ElicitationValue]) -> DecisionFormProblem?)?
  ) {
    self.fields = fields
    self.draft = draft
    self.asQuestions = asQuestions
    self.validate = validate
    observation.bind { [weak self] in
      self?.current()
    } update: { [weak self] next in
      if let next { self?.result = next }
    }
  }

  func current() -> Result {
    let answer = draft.value
    let problem =
      answer.localProblem(for: fields) == nil ? validate?(answer.values(for: fields)) : nil
    let blocked = answer.submitBlockedReason(
      for: fields, asQuestions: asQuestions, validatorProblem: problem?.message)
    return Result(
      blocked: blocked, validator: problem?.message, field: problem?.field(in: fields)?.key)
  }
}

/// What will actually happen, first: the command with its directory, the files with their line
/// counts, the plan, Antigravity's action, or the request's own text.
struct DecisionPayloadView {
  let card: DecisionCard

  private var permissions: PermissionOptions { card.permissions }
  private var paragraphs: [String] { DecisionSummary.paragraphs(card.detail) }

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(spacing: Theme.Spacing.medium)
    if let plan = permissions.plan {
      let panel = NativeStack(
        insets: .init(Theme.Spacing.medium), views: [MarkdownView(plan).makeView(in: context)])
      let scroll = NativeScrollPane(content: panel, maximumHeight: 320)
      scroll.describeContent("Proposed plan")
      stack.append(scroll)
    } else {
      if let lede { stack.append(InlineMarkdownText(lede).makeView(in: context)) }
      if let command = permissions.command {
        stack.append(CommandPayload(command: command).makeView(in: context))
      }
      if !permissions.files.isEmpty {
        stack.append(FileChangeList(files: permissions.files).makeView(in: context))
      }
      if let approval = permissions.antigravity {
        stack.append(AntigravityPayload(permission: approval).makeView(in: context))
      }
      if let preview { stack.append(PreviewBlock(text: preview).makeView(in: context)) }
    }
    if !permissions.permissionDirectories.isEmpty {
      let column = NativeStack(spacing: Theme.Spacing.tiny)
      column.append(
        contentLabel(
          "Directories offered for this session", font: context.font(.caption1),
          color: .secondaryText))
      for directory in permissions.permissionDirectories {
        column.append(
          contentLabel(directory, font: DecisionCode.font(context.layoutWidth), selectable: true))
      }
      stack.append(column)
    }
    return stack
  }

  private var lede: String? {
    if case .approval = card.kind, let message = card.message { return message }
    guard let first = paragraphs.first else { return nil }
    if let command = permissions.command { return first == command.command ? nil : first }
    if let action = permissions.antigravity?.actionDescription {
      return first == action ? nil : first
    }
    switch card.kind {
    case .approval: return first
    case .form:
      // A question titled by its own message ("Codex needs input", a workflow's task) says it once.
      let titled =
        DecisionSummary.isGeneric(card.title)
        && card.detail == DecisionQuestionTitle.title(for: card)
      return titled ? nil : card.detail
    case .choice, .externalPage, .unsupported: return card.detail
    }
  }

  /// The rest of a plain approval's detail (for example the gated tool's input), monospaced.
  private var preview: String? {
    guard case .approval = card.kind, permissions.command == nil, permissions.antigravity == nil
    else { return nil }
    if card.message != nil || card.toolInput != nil { return card.toolInput }
    let rest = paragraphs.dropFirst()
    return rest.isEmpty ? nil : rest.joined(separator: "\n\n")
  }
}

/// Inline Markdown (bold tool names, code spans) on one text run.
struct InlineMarkdownText {
  let markdown: String

  init(_ markdown: String) { self.markdown = markdown }

  func makeView(in context: NativeViewContext) -> NativeView {
    MarkdownBlockView(block: .paragraph(Self.attributed(markdown))).makeView(in: context)
  }

  static func attributed(
    _ markdown: String,
    parse: (String) throws -> AttributedString = {
      try AttributedString(
        markdown: $0, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
    }
  ) -> AttributedString {
    do {
      return try parse(markdown)
    } catch {
      // Text that is not valid Markdown is shown exactly as the agent wrote it.
      return AttributedString(markdown)
    }
  }
}

/// `$ command`, monospaced and selectable, with the working directory and reason below.
struct CommandPayload {
  let command: CommandApproval

  func makeView(in context: NativeViewContext) -> NativeView {
    let code = DecisionCode.font(context.layoutWidth)
    let stack = NativeStack(spacing: Theme.Spacing.small)
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets:
        .init(
          top: Theme.Spacing.extraSmall, leading: Theme.Spacing.medium,
          bottom: Theme.Spacing.extraSmall))
    row.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
    row.append(contentLabel("$ \(command.command)", font: code, selectable: true), share: 1)
    row.append(contentCopy(command.command, label: "Copy command", in: context))
    row.describeContent("Command: \(command.command)")
    stack.append(row)
    if let cwd = command.cwd {
      let folder = NativeStack(.horizontal, spacing: Theme.Spacing.small)
      folder.append(contentIcon("folder", size: 14))
      folder.append(
        contentLabel(cwd, font: code, color: .secondaryText, selectable: true), share: 1)
      folder.describeContent("In \(cwd)")
      stack.append(folder)
    }
    if let reason = command.reason {
      stack.append(
        contentLabel(reason, font: context.font(.caption1), color: .secondaryText, selectable: true)
      )
    }
    return stack
  }
}

struct FileChangeList {
  let files: [DecisionFileChange]

  static func symbol(_ kind: DecisionFileChange.Kind?) -> String {
    switch kind {
    case .create: "doc.badge.plus"
    case .delete: "trash"
    case .modify, .write, nil: "doc.text"
    }
  }

  static func kindLabel(_ kind: DecisionFileChange.Kind?) -> String? {
    switch kind {
    case .create: "new file"
    case .delete: "deleted"
    case .write: "rewritten"
    case .modify, nil: nil
    }
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(views: [
      DecisionFileRows(files: files, code: MessageCodeFont()).makeView(in: context)
    ])
    stack.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
    return stack
  }
}

struct AntigravityPayload {
  let permission: AntigravityPermission

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(spacing: Theme.Spacing.small)
    if let action = permission.actionDescription {
      stack.append(contentLabel(action, font: context.font(.callout), selectable: true))
    }
    if let pattern = permission.alwaysAllowPattern {
      stack.append(
        contentLabel("Always-allow pattern", font: context.font(.caption1), color: .secondaryText))
      stack.append(
        contentLabel(pattern, font: DecisionCode.font(context.layoutWidth), selectable: true))
    }
    return stack
  }
}

struct ApprovalControls {
  let card: DecisionCard
  let availability: DecisionAvailability
  let canRespond: Bool
  @NativeValue var draft: FormDraft
  let act: @MainActor (DecisionResponse) -> Void

  private var isPlan: Bool { card.permissions.plan != nil }

  private func id(_ approval: String, plan: String, in context: NativeViewContext) -> String {
    "\(context.decisionIDPrefix)\(isPlan ? "decision-plan-\(plan)" : "approval-\(approval)")-\(card.id)"
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(spacing: Theme.Spacing.medium)
    if let status = availability.deliveryStatus {
      stack.append(
        contentLabel(status, font: context.font(.callout), color: .secondaryText)
          .named("\(context.decisionIDPrefix)approval-delivery-\(card.id)"))
    }
    stack.append(
      ObservedContent(
        reading: { draft.isComposingFeedback },
        render: { composing in
          let section = NativeStack(spacing: Theme.Spacing.medium)
          section.append(buttons(composing: composing, in: context))
          if composing { section.append(feedbackComposer(in: context)) }
          return section
        }))
    return stack
  }

  private func buttons(composing: Bool, in context: NativeViewContext) -> NativeView {
    let row = ApprovalActionLayout(spacing: Theme.Spacing.small)
    let shortcut = context.decisionShortcutCardID
    if let title = availability.approveTitle {
      row.addSubview(
        ApproveButton(
          title: title, cardID: card.id, isEnabled: canRespond,
          ownsShortcut: context.decisionShortcutIsLive && shortcut == card.id && !composing,
          identifier: id("approve", plan: "approve", in: context),
          isProminent: shortcut == nil || shortcut == card.id
        ) { act(.approve) }.makeView(in: context))
    }
    if availability.canReject {
      row.addSubview(
        secondaryAction(
          availability.rejectTitle,
          identifier: id("decline", plan: "decline", in: context), borderless: false, in: context
        ) {
          act(.decline)
        })
    }
    if availability.canTellAgent, !composing {
      row.addSubview(
        secondaryAction(
          String(localized: "Tell the agent instead"),
          identifier: id("tell-agent", plan: "tell-agent", in: context), borderless: true,
          hint: "Rejects this request and sends your reply to the agent", in: context
        ) {
          draft.isComposingFeedback = true
        })
    }
    if !availability.widening.isEmpty {
      row.hasMenu = true
      let prefix = context.decisionIDPrefix
      let more = contentMenu(
        "More approval options…", symbol: "chevron.down", iconOnly: false, in: context
      ) {
        availability.widening.enumerated().map { index, choice in
          .action(
            .init(
              title: choice.menuTitle, symbol: choice.systemImage,
              identifier: "\(prefix)approval-permission-\(card.id)-\(index)", help: choice.label,
              enabled: canRespond
            ) { if canRespond { act(choice.response) } })
        }
      }
      more.isEnabled = canRespond && context.isEnabled
      more.explain("Approves and changes approval behavior. Asks for confirmation first.")
      row.addSubview(more.named("\(prefix)approval-more-\(card.id)"))
    }
    return row
  }

  private func secondaryAction(
    _ title: String, identifier: String, borderless: Bool, hint: String? = nil,
    in context: NativeViewContext, action: @escaping @MainActor () -> Void
  ) -> NativeView {
    #if os(macOS)
      return MacDecisionActionButton(
        title: title, enabled: canRespond, shortcut: false,
        identifier: identifier, large: true, prominent: false, borderless: borderless, hint: hint,
        action: action
      ).makeView(in: context)
    #else
      let button = ContentAction(title, in: context, action: action)
      var style: UIButton.Configuration = borderless ? .plain() : .bordered()
      style.title = title
      style.buttonSize = .large
      button.configuration = style
      button.isEnabled = canRespond && context.isEnabled
      button.explain(hint)
      return button.named(identifier)
    #endif
  }

  private func feedbackComposer(in context: NativeViewContext) -> NativeView {
    let send: @MainActor () -> Void = {
      guard canRespond, draft.isComposingFeedback,
        let response = DecisionAvailability.feedbackResponse(for: card, text: draft.feedback)
      else { return }
      act(response)
    }
    let stack = NativeStack(spacing: Theme.Spacing.small)
    let editor = ContentField(
      isPlan ? "What should change about the plan?" : "What should the agent do instead?",
      text: $draft.feedback, lines: 1...5, in: context.setting(\.isEnabled, canRespond)
    )
    .navigatingWithTab()
    editor.onSubmit = send
    editor.attachmentDidChange = { [weak editor] attached in
      guard attached, canRespond else { return }
      editor?.attachmentDidChange = nil
      Task { @MainActor [weak editor] in editor?.focus() }
    }
    stack.append(editor.named(id("feedback", plan: "feedback", in: context)))
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    row.append(
      ObservedContent(
        reading: {
          canRespond
            && DecisionAvailability.feedbackResponse(for: card, text: draft.feedback) != nil
        },
        render: { enabled in
          let button = ContentAction("Reject and send", in: context, action: send)
          button.isEnabled = enabled && context.isEnabled
          button.explain("Rejects this request and sends your reply to the agent")
          return button.named(id("feedback-send", plan: "reject", in: context))
        }))
    row.append(
      ContentAction("Cancel", in: context) {
        draft.isComposingFeedback = false
      }.named(id("feedback-cancel", plan: "feedback-cancel", in: context)))
    stack.append(row)
    return stack
  }
}

struct ApproveButton {
  enum Size { case small, regular, large }
  let title: String
  let cardID: String
  let isEnabled: Bool
  let ownsShortcut: Bool
  let identifier: String
  var controlSize: Size = .large
  let isProminent: Bool
  let action: @MainActor () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    #if os(macOS)
      return MacDecisionActionButton(
        title: title, enabled: isEnabled, shortcut: ownsShortcut, identifier: identifier,
        large: controlSize == .large, prominent: isProminent, action: action
      ).makeView(in: context)
    #else
      let button = ContentAction(title, in: context, action: action)
      var configuration: UIButton.Configuration = isProminent ? .filled() : .bordered()
      configuration.title = title
      configuration.buttonSize =
        controlSize == .large ? .large : (controlSize == .regular ? .medium : .small)
      configuration.baseBackgroundColor = isProminent ? Theme.accent.resolve(in: context) : nil
      button.configuration = configuration
      button.isEnabled = isEnabled && context.isEnabled
      button.explain(ownsShortcut ? "\(title) (Command-Return)" : title)
      return button.named(identifier)
    #endif
  }
}

struct DecisionFooter {
  let card: DecisionCard
  let phase: DecisionPhase
  let isReadOnly: Bool

  func makeView(in context: NativeViewContext) -> NativeView {
    let prefix = context.decisionIDPrefix
    switch phase {
    case .pending:
      guard isReadOnly else { return NativeSlot(frame: .zero) }
      return contentCaption(
        "Read-only access cannot respond to this request.", symbol: "eye", in: context
      ).named("\(prefix)decision-read-only-\(card.id)")
    case .resolving: return LoadingCaptionView(title: "Sending your response")
    case .answered(let summary, _):
      return contentCaption(
        "\(summary). Waiting for the server to confirm.", symbol: "checkmark.circle.fill",
        in: context
      ).named("\(prefix)decision-status-\(card.id)")
    case .failed(let message):
      return contentCaption(
        message, symbol: "exclamationmark.triangle.fill", in: context,
        color: Theme.failure.resolve(in: context), selectable: true
      ).named("\(prefix)decision-error-\(card.id)")
    }
  }
}

struct DecisionStateGlyph {
  let card: DecisionCard
  let phase: DecisionPhase

  func makeView(in context: NativeViewContext) -> NativeView {
    contentIcon(symbol, size: 18, color: tint.resolve(in: context))
  }

  var symbol: String {
    switch phase {
    case .answered: return "checkmark.circle.fill"
    case .failed: return "exclamationmark.triangle.fill"
    case .pending, .resolving: break
    }
    if card.permissions.plan != nil { return "list.bullet.clipboard" }
    if card.permissions.command != nil { return "terminal" }
    if !card.permissions.files.isEmpty { return "pencil" }
    switch card.kind {
    case .approval: return "hand.raised.fill"
    case .choice, .form: return "questionmark.bubble.fill"
    case .externalPage, .unsupported: return "safari"
    }
  }

  var tint: ThemeColor {
    switch phase {
    case .answered: Theme.success
    case .failed: Theme.failure
    case .pending, .resolving: .approval
    }
  }
}

/// Align overflow actions to the trailing edge when the buttons fit on a single line.
final class ApprovalActionLayout: FlowLayout {
  var hasMenu = false

  override func arrange(in rect: CGRect) {
    let buttons = subviews.filter { !$0.isHidden }
    let sizes = buttons.map { $0.contentSizeThatFits() }
    let ideal = sizes.reduce(0) { $0 + $1.width } + CGFloat(max(0, sizes.count - 1)) * spacing
    guard ideal <= rect.width else {
      super.arrange(in: rect)
      return
    }
    var leading: CGFloat = 0
    for (index, button) in buttons.enumerated() {
      let size = sizes[index]
      if hasMenu && index == buttons.count - 1 { leading = rect.width - size.width }
      let originX = isLayoutRightToLeft ? rect.maxX - leading - size.width : rect.minX + leading
      button.place(
        in: CGRect(
          x: originX, y: rect.midY - size.height / 2, width: size.width, height: size.height))
      leading += size.width + spacing
    }
  }
}
