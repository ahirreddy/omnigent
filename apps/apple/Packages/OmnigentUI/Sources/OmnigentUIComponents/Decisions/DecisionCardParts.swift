import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
