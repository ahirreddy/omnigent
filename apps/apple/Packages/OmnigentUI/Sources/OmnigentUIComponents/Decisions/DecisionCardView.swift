import Foundation
import Observation
public import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Presentation layout for ``DecisionCardView``.
public enum DecisionCardStyle: Hashable, Sendable {
  /// Full card showing payload followed by actions.
  case full
  /// Single-line compact summary with inline actions or a Review trigger.
  case compact
}
/// Interactive decision card for approvals, plan reviews, choices, typed forms, and handoffs.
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
  /// Creates a decision card for full or compact inline presentation.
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
    (self.card, self.phase, self.isReadOnly, self.style, self.context) = (
      card, phase, isReadOnly, style, context
    )
    (self.respond, self.validate, self.initiallyExpanded, externalDraft) = (
      respond, validate, initiallyExpanded, draft
    )
  }
  private var isAnswered: Bool { if case .answered = phase { true } else { false } }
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
  fileprivate func render(_ panel: DecisionPanel, in ctx: NativeViewContext) -> NativeView {
    let title = DecisionQuestionTitle.cardTitle(for: card)
    panel.describeContent("\(title). \(DecisionSummary(card).plain)")
    panel.identify("\(ctx.decisionIDPrefix)decision-\(card.id)")
    if let receipt = decisionSubmittedReceipt(card: card, phase: phase, in: ctx) { return receipt }
    let act: @MainActor (DecisionResponse) -> Void = { [weak panel, card] in
      panel?.act($0, for: card)
    }
    if style == .compact, !panel.isExpanded {
      let row = DecisionSummaryRow(
        card: card, phase: phase, context: context, canRespond: canRespond, showsActions: true,
        act: act, open: { [weak panel] in panel?.setExpanded(true) })
      let stack = vCol(
        0, insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small),
        [row.makeView(in: ctx)])
      stack.backdrop = ThemeBackdrop(.card(), in: ctx, radius: Theme.Radius.large)
      return stack
    }
    if isAnswered { return decisionAnsweredLine(card: card, phase: phase, in: ctx) }
    var rows: [NativeView] = [header(title, panel: panel, in: ctx)]
    if card.isMirrored { rows.append(decisionRequesterLine(card, in: ctx)) }
    rows += [payloadView(in: ctx), controls(panel.draft, act: act, in: ctx)]
    if isReadOnly || respond == nil || phase != .pending {
      rows.append(
        decisionFooter(
          card: card, phase: phase, isReadOnly: isReadOnly || respond == nil, in: ctx))
    }
    let stack = vCol(Theme.Spacing.medium, insets: .init(Theme.Spacing.card), rows)
    stack.backdrop = ThemeBackdrop(.card(), in: ctx, radius: Theme.Radius.large)
    return stack
  }
  private func header(_ title: String, panel: DecisionPanel, in ctx: NativeViewContext)
    -> NativeView
  {
    let row = hRow(Theme.Spacing.small, alignment: .fill, [])
    row.append(DecisionStateGlyph(card: card, phase: phase).makeView(in: ctx))
    let titles = vCol(Theme.Spacing.tiny, [contentLabel(title, font: ctx.font(.headline))])
    if let subtitle = [context, card.policyName].compactMap(\.self).first(where: { !$0.isEmpty }) {
      titles.append(ctx.muted(subtitle))
    }
    row.append(titles, share: 1)
    if ctx.layoutWidth == .compact, style == .full, !ctx.decisionCodeLayout.isFullScreen,
      DecisionPayloadSize.isLarge(card)
    {
      row.append(
        ContentAction(
          "Review full screen", symbol: "arrow.up.left.and.arrow.down.right", iconOnly: true,
          in: ctx
        ) { [weak panel] in
          guard let panel else { return }
          ctx.presentSheet(
            DecisionSummary(card).plain, size: CGSize(width: 640, height: 720), fullScreen: true,
            showsDone: false
          ) { review in
            let reviewRespond: ((DecisionResponse) -> Void)? =
              respond != nil
              ? { [weak panel] response in
                review.dismiss()
                panel?.send(response, for: card)
              } : nil
            return decisionReviewScreen(
              card: card, phase: phase, isReadOnly: isReadOnly, context: context,
              respond: reviewRespond, validate: validate, draft: panel.draft,
              close: review.dismiss, in: review)
          }
        }.named("\(ctx.decisionIDPrefix)decision-review-full-\(card.id)"))
    }
    if style == .compact {
      row.append(
        ContentAction("Collapse", symbol: "chevron.up", iconOnly: true, in: ctx) { [weak panel] in
          panel?.setExpanded(false)
        }.named("\(ctx.decisionIDPrefix)decision-collapse-\(card.id)"))
    }
    return row
  }
  private func payloadView(in ctx: NativeViewContext) -> NativeView {
    let (permissions, paragraphs) = (card.permissions, DecisionSummary.paragraphs(card.detail))
    let stack = vCol(Theme.Spacing.medium, [])
    if let plan = permissions.plan {
      let panel = vCol(
        0, insets: .init(Theme.Spacing.medium), [MarkdownView(plan).makeView(in: ctx)])
      let scroll = NativeScrollPane(content: panel, maximumHeight: 320)
      scroll.describeContent("Proposed plan")
      stack.append(scroll)
    } else {
      if let lede = payloadLede(permissions: permissions, paragraphs: paragraphs) {
        let attributed =
          (try? AttributedString(
            markdown: lede, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
          ?? AttributedString(lede)
        stack.append(MarkdownBlockView(block: .paragraph(attributed)).makeView(in: ctx))
      }
      if let command = permissions.command { stack.append(commandPayload(command, in: ctx)) }
      if !permissions.files.isEmpty {
        let files = vCol(
          0,
          [DecisionFileRows(files: permissions.files, code: MessageCodeFont()).makeView(in: ctx)])
        files.backdrop = ThemeBackdrop(.card(), in: ctx, radius: Theme.Radius.medium)
        stack.append(files)
      }
      if let approval = permissions.antigravity {
        let box = vCol(Theme.Spacing.small, [])
        if let action = approval.actionDescription {
          box.append(contentLabel(action, font: ctx.font(.callout), selectable: true))
        }
        if let pattern = approval.alwaysAllowPattern {
          box.append(ctx.muted("Always-allow pattern"))
          box.append(
            contentLabel(pattern, font: DecisionCode.font(ctx.layoutWidth), selectable: true))
        }
        stack.append(box)
      }
      if case .approval = card.kind, permissions.command == nil, permissions.antigravity == nil {
        let rest = paragraphs.dropFirst()
        let preview =
          (card.message != nil || card.toolInput != nil)
          ? card.toolInput : (rest.isEmpty ? nil : rest.joined(separator: "\n\n"))
        if let preview { stack.append(decisionPreviewBlock(preview, in: ctx)) }
      }
    }
    if !permissions.permissionDirectories.isEmpty {
      let code = DecisionCode.font(ctx.layoutWidth)
      stack.append(
        vCol(
          Theme.Spacing.tiny,
          [ctx.muted("Directories offered for this session")]
            + permissions.permissionDirectories.map {
              contentLabel($0, font: code, selectable: true)
            }
        ))
    }
    return stack
  }
  private func payloadLede(permissions: PermissionOptions, paragraphs: [String]) -> String? {
    if case .approval = card.kind, let message = card.message { return message }
    guard let first = paragraphs.first else { return nil }
    if let command = permissions.command { return first == command.command ? nil : first }
    if let action = permissions.antigravity?.actionDescription {
      return first == action ? nil : first
    }
    switch card.kind {
    case .approval: return first
    case .form:
      let titled =
        DecisionSummary.isGeneric(card.title)
        && card.detail == DecisionQuestionTitle.title(for: card)
      return titled ? nil : card.detail
    case .choice, .externalPage, .unsupported: return card.detail
    }
  }
  private func commandPayload(_ command: CommandApproval, in ctx: NativeViewContext) -> NativeView {
    let (code, stack) = (DecisionCode.font(ctx.layoutWidth), vCol(Theme.Spacing.small, []))
    let row = hRow(
      Theme.Spacing.small,
      insets: .init(
        top: Theme.Spacing.extraSmall, leading: Theme.Spacing.medium,
        bottom: Theme.Spacing.extraSmall), alignment: .fill, [])
    row.backdrop = ThemeBackdrop(.card(), in: ctx, radius: Theme.Radius.medium)
    row.append(contentLabel("$ \(command.command)", font: code, selectable: true), share: 1)
    row.append(contentCopy(command.command, label: "Copy command", in: ctx))
    row.describeContent("Command: \(command.command)")
    stack.append(row)
    if let cwd = command.cwd {
      let folder = hRow(Theme.Spacing.small, alignment: .fill, [contentIcon("folder", size: 14)])
      folder.append(
        contentLabel(cwd, font: code, color: .secondaryText, selectable: true), share: 1)
      folder.describeContent("In \(cwd)")
      stack.append(folder)
    }
    if let reason = command.reason {
      stack.append(
        contentLabel(reason, font: ctx.font(.caption1), color: .secondaryText, selectable: true))
    }
    return stack
  }
  private func controls(
    _ draft: NativeValue<FormDraft>, act: @escaping @MainActor (DecisionResponse) -> Void,
    in ctx: NativeViewContext
  ) -> NativeView {
    switch card.kind {
    case .approval:
      return card.needsBrowser
        ? decisionBrowserHandoff(card: card, canRespond: canRespond, act: act, in: ctx)
        : approvalControls(draft: draft, act: act, in: ctx)
    case .choice(_, let options):
      return DecisionOptions(
        options: options, cardID: card.id, expanded: true, enabled: canRespond, act: act
      ).makeView(in: ctx)
    case .form(let fields): return formControls(fields, draft: draft, act: act, in: ctx)
    case .externalPage(let address):
      return pageControls(
        address, message: "Finish this on its page, then choose Done.", responds: true, act: act,
        in: ctx)
    case .unsupported(let reason, let externalURL):
      return pageControls(externalURL, message: reason, responds: false, act: act, in: ctx)
    }
  }
  private func approvalControls(
    draft: NativeValue<FormDraft>, act: @escaping @MainActor (DecisionResponse) -> Void,
    in ctx: NativeViewContext
  ) -> NativeView {
    let (availability, isPlan) = (DecisionAvailability(card), card.permissions.plan != nil)
    func id(_ approval: String, plan: String) -> String {
      "\(ctx.decisionIDPrefix)\(isPlan ? "decision-plan-\(plan)" : "approval-\(approval)")-\(card.id)"
    }
    func secondary(
      _ title: String, identifier: String, borderless: Bool, hint: String? = nil,
      action: @escaping @MainActor () -> Void
    ) -> NativeView {
      DecisionActionButton(
        title: title, enabled: canRespond, shortcut: false, identifier: identifier, size: .large,
        prominent: false, borderless: borderless, hint: hint, action: action
      ).makeView(in: ctx)
    }
    let stack = vCol(Theme.Spacing.medium, [])
    if let status = availability.deliveryStatus {
      stack.append(
        ctx.muted(status, style: .callout)
          .named("\(ctx.decisionIDPrefix)approval-delivery-\(card.id)"))
    }
    stack.append(
      ObservedContent(
        { draft.value.isComposingFeedback },
        { composing in
          let row = ApprovalActionLayout(spacing: Theme.Spacing.small)
          let shortcut = ctx.decisionShortcutCardID
          if let title = availability.approveTitle {
            row.addSubview(
              DecisionActionButton(
                title: title, enabled: canRespond,
                shortcut: ctx.decisionShortcutIsLive && shortcut == card.id && !composing,
                identifier: id("approve", plan: "approve"), size: .large,
                prominent: shortcut == nil || shortcut == card.id
              ) { act(.approve) }.makeView(in: ctx))
          }
          if availability.canReject {
            row.addSubview(
              secondary(
                availability.rejectTitle, identifier: id("decline", plan: "decline"),
                borderless: false
              ) { act(.decline) })
          }
          if availability.canTellAgent, !composing {
            row.addSubview(
              secondary(
                String(localized: "Tell the agent instead"),
                identifier: id("tell-agent", plan: "tell-agent"), borderless: true,
                hint: "Rejects this request and sends your reply to the agent"
              ) { draft.value.isComposingFeedback = true })
          }
          if !availability.widening.isEmpty {
            row.hasMenu = true
            let prefix = ctx.decisionIDPrefix
            let more = contentMenu(
              "More approval options…", symbol: "chevron.down", iconOnly: false, in: ctx
            ) {
              availability.widening.enumerated().map { index, choice in
                .action(
                  .init(
                    title: choice.menuTitle, symbol: choice.systemImage,
                    identifier: "\(prefix)approval-permission-\(card.id)-\(index)",
                    help: choice.label, enabled: canRespond
                  ) { if canRespond { act(choice.response) } })
              }
            }
            more.isEnabled = canRespond && ctx.isEnabled
            more.explain("Approves and changes approval behavior. Asks for confirmation first.")
            row.addSubview(more.named("\(prefix)approval-more-\(card.id)"))
          }
          let section = vCol(Theme.Spacing.medium, [row])
          if composing {
            let send: @MainActor () -> Void = {
              guard canRespond, draft.value.isComposingFeedback,
                let response = DecisionAvailability.feedbackResponse(
                  for: card, text: draft.value.feedback)
              else { return }
              act(response)
            }
            let editor = ContentField(
              isPlan ? "What should change about the plan?" : "What should the agent do instead?",
              text: draft.feedback, lines: 1...5, in: ctx.setting(\.isEnabled, canRespond)
            ).navigatingWithTab()
            editor.onSubmit = send
            editor.attachmentDidChange = { [weak editor] attached in
              guard attached, canRespond else { return }
              editor?.attachmentDidChange = nil
              Task { @MainActor [weak editor] in editor?.focus() }
            }
            let buttons = hRow(
              Theme.Spacing.small, alignment: .fill,
              [
                ObservedContent(
                  {
                    canRespond
                      && DecisionAvailability.feedbackResponse(
                        for: card, text: draft.value.feedback)
                        != nil
                  },
                  { enabled in
                    let button = ContentAction("Reject and send", in: ctx, action: send)
                    button.isEnabled = enabled && ctx.isEnabled
                    button.explain("Rejects this request and sends your reply to the agent")
                    return button.named(id("feedback-send", plan: "reject"))
                  }),
                ContentAction("Cancel", in: ctx) { draft.value.isComposingFeedback = false }
                  .named(id("feedback-cancel", plan: "feedback-cancel")),
              ])
            section.append(
              vCol(Theme.Spacing.small, [editor.named(id("feedback", plan: "feedback")), buttons]))
          }
          return section
        }))
    return stack
  }
  private func formControls(
    _ fields: [FormField], draft: NativeValue<FormDraft>,
    act: @escaping @MainActor (DecisionResponse) -> Void, in ctx: NativeViewContext
  ) -> NativeView {
    let question = DecisionQuestionTitle.asksQuestions(card)
    let state = FormValidation(
      fields: fields, draft: draft, asQuestions: question, validate: validate)
    let usable = ctx.setting(\.isEnabled, canRespond && ctx.isEnabled)
    return vCol(
      Theme.Spacing.medium,
      [
        DecisionFormFields(
          fields: fields, draft: draft, cardID: card.id, isQuestion: question,
          validatorProblem: {
            state.result.field.flatMap { k in state.result.validator.map { (k, $0) } }
          }
        ).makeView(in: usable),
        ObservedContent(
          { state.result },
          { result in
            var rows: [NativeView] = []
            let prefix = ctx.decisionIDPrefix
            if let message = result.validator, result.field == nil {
              rows.append(
                contentCaption(message, symbol: "exclamationmark.circle", in: ctx)
                  .named("\(prefix)decision-form-validation-\(card.id)"))
            }
            let submit = DecisionActionButton(
              title: "Submit", enabled: canRespond && result.blocked == nil, shortcut: false,
              identifier: "\(prefix)decision-form-submit-\(card.id)", size: .large, prominent: true
            ) {
              guard canRespond, state.current().blocked == nil else { return }
              act(draft.value.response(for: fields))
            }.makeView(in: usable)
            submit.explain(canRespond ? result.blocked : nil)
            rows.append(
              hRow(
                Theme.Spacing.small, alignment: .fill,
                [
                  submit,
                  ContentAction("Cancel", in: usable) { act(.decline) }
                    .named("\(prefix)decision-cancel-\(card.id)"),
                ]))
            return vCol(Theme.Spacing.small, rows)
          }),
      ])
  }
  private func pageControls(
    _ address: String?, message: String, responds: Bool,
    act: @escaping @MainActor (DecisionResponse) -> Void, in ctx: NativeViewContext
  ) -> NativeView {
    let stack = vCol(Theme.Spacing.small, [contentCaption(message, symbol: "info.circle", in: ctx)])
    let prefix = ctx.decisionIDPrefix
    let usable = ctx.setting(\.isEnabled, canRespond && ctx.isEnabled)
    if let address, let url = MarkdownParser.safeURL(address) {
      stack.append(
        ContentAction(
          responds ? "Open page" : "Open approval page", symbol: "arrow.up.forward.app",
          in: responds ? usable : ctx
        ) { ctx.openURL(url) }.named("\(prefix)decision-open-page-\(card.id)"))
      stack.append(ctx.muted(url.host() ?? address))
    }
    if responds {
      stack.append(
        hRow(
          Theme.Spacing.small, alignment: .fill,
          [
            DecisionActionButton(
              title: "Done", enabled: canRespond, shortcut: false,
              identifier: "\(prefix)decision-page-done-\(card.id)", size: .large, prominent: true
            ) { act(.approve) }.makeView(in: usable),
            ContentAction("Decline", in: usable) { act(.decline) }
              .named("\(prefix)decision-page-decline-\(card.id)"),
          ]))
    }
    return stack
  }
}
private final class DecisionPanel: NativeSlot {
  private var source: DecisionCardView
  private var values: NativeViewContext
  private let local = DecisionDrafts()
  private(set) var isExpanded: Bool
  var draft: NativeValue<FormDraft> { source.externalDraft ?? local.binding(source.card.id) }
  init(_ source: DecisionCardView, in context: NativeViewContext) {
    (self.source, isExpanded, values) = (source, source.initiallyExpanded, context)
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
    (source, values) = (next, context.setting(\.presentationAnchor, self))
    content = next.render(self, in: values)
  }
  func setExpanded(_ value: Bool) {
    isExpanded = value
    content = source.render(self, in: values)
  }
  func act(_ response: DecisionResponse, for card: DecisionCard) {
    guard card == source.card, values.isEnabled, source.canRespond else { return }
    switch DecisionRoute(response) {
    case .send(let response): send(response, for: card)
    case .confirm(let response):
      let label =
        PermissionChoice.choices(for: card).first { $0.response == response }?.label
        ?? response.summary
      values.confirm(
        "Change approval behavior?",
        message:
          "\(label). Future actions in this scope can run without asking. This changes permissions on the server for every device.",
        accept: "Approve and Apply",
        identifier: "\(values.decisionIDPrefix)approval-confirm-\(card.id)"
      ) { [weak self] in
        guard let self, isAttachedToWindow else { return }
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
    (self.fields, self.draft, self.asQuestions, self.validate) = (
      fields, draft, asQuestions, validate
    )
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
    return Result(
      blocked: answer.submitBlockedReason(
        for: fields, asQuestions: asQuestions, validatorProblem: problem?.message),
      validator: problem?.message, field: problem?.field(in: fields)?.key)
  }
}
func decisionFooter(
  card: DecisionCard, phase: DecisionPhase, isReadOnly: Bool, in context: NativeViewContext
) -> NativeView {
  let prefix = context.decisionIDPrefix
  switch phase {
  case .pending:
    guard isReadOnly else { return NativeSlot() }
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
private final class ApprovalActionLayout: FlowLayout {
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
      button.place(
        x: isLayoutRightToLeft ? rect.maxX - leading - size.width : rect.minX + leading,
        y: rect.midY - size.height / 2, width: size.width, height: size.height)
      leading += size.width + spacing
    }
  }
}
