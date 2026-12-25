import Foundation
public import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

struct PermissionChoice: Hashable {
  let response: DecisionResponse
  let label: String
  let systemImage: String
  var shortLabel: String?

  var menuTitle: String {
    #if os(macOS)
      shortLabel ?? label
    #else
      label
    #endif
  }

  static func choices(for card: DecisionCard) -> [Self] {
    let permissions = card.permissions
    if permissions.plan != nil {
      if !permissions.planModes.isEmpty { return permissions.planModes.compactMap(planChoice) }
      let response: DecisionResponse? =
        permissions.allowAllEdits
        ? .approveAllEdits : (permissions.allowAutoMode ? .approveAutoMode : nil)
      return response.map {
        [
          Self(
            response: $0, label: "Approve and use auto mode for this session", systemImage: "bolt")
        ]
      } ?? []
    }
    return scopeChoices(permissions) + commandChoices(permissions) + suggestionChoices(permissions)
  }

  private static func scopeChoices(_ permissions: PermissionOptions) -> [Self] {
    let directories = permissions.permissionDirectories
    if !directories.isEmpty {
      let scope = directories.count == 1 ? directories[0] : "\(directories.count) directories"
      return [
        Self(
          response: .approveDirectories, label: "Approve and allow \(scope) for this session",
          systemImage: "folder.badge.plus")
      ]
    }
    var choices: [Self] = []
    if permissions.allowAllEdits {
      choices.append(
        Self(
          response: .approveAllEdits, label: "Approve and accept all edits for this session",
          systemImage: "pencil.and.list.clipboard"))
    }
    if permissions.allowAutoMode {
      choices.append(
        Self(
          response: .approveAutoMode, label: "Approve and use auto mode for this session",
          systemImage: "bolt"))
    }
    if let label = permissions.rememberLabel {
      choices.append(
        Self(
          response: .approveRemembering,
          label: "Approve and don\u{2019}t ask again for \(label) this session",
          systemImage: "checkmark.seal"))
    }
    return choices
  }

  static func planChoice(_ mode: PermissionMode) -> Self? {
    switch mode {
    case .auto:
      Self(
        response: .approvePlanMode(mode: mode),
        label: "Approve and use auto mode for this session", systemImage: "bolt")
    case .acceptEdits:
      Self(
        response: .approvePlanMode(mode: mode),
        label: "Approve and accept all edits for this session",
        systemImage: "pencil.and.list.clipboard")
    case .bypassPermissions:
      Self(
        response: .approvePlanMode(mode: mode),
        label: "Approve and bypass permissions for this session",
        systemImage: "exclamationmark.shield")
    case .default, .plan, .dontAsk: nil
    }
  }

  static func suggestionChoices(_ permissions: PermissionOptions) -> [Self] {
    let suggestions = permissions.suggestions
    guard !suggestions.isEmpty else { return [] }
    let labels = suggestions.map(\.label)
    let label =
      labels.count == 1
      ? "Approve and \(labels[0].prefix(1).lowercased())\(labels[0].dropFirst())"
      : "Approve and apply: \(labels.joined(separator: "; "))"
    return [
      Self(
        response: .approveSuggestions, label: label,
        systemImage: suggestions.contains(where: \.persists) ? "infinity" : "checkmark.seal")
    ]
  }

  static func oneLinePrefix(_ prefix: String, limit: Int = 40) -> String {
    let line = prefix.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return line.count > limit ? String(line.prefix(limit - 1)) + "\u{2026}" : line
  }

  static func commandChoices(_ permissions: PermissionOptions) -> [Self] {
    var choices: [Self] = []
    if let policy = permissions.execPolicyAmendment, !policy.isEmpty {
      let prefix = policy.joined(separator: " ")
      let approve = "Approve and don\u{2019}t ask again for commands starting with "
      choices.append(
        Self(
          response: .approveCommandPolicy(policy: policy), label: approve + prefix,
          systemImage: "terminal", shortLabel: approve + oneLinePrefix(prefix)))
    }
    let pattern = permissions.antigravity?.alwaysAllowPattern
    if permissions.offersPersist(.session) {
      choices.append(
        Self(
          response: .approvePersist(mode: .session),
          label: pattern.map { "Allow commands starting with \($0) for this session" }
            ?? "Approve this tool for this session",
          systemImage: "clock",
          shortLabel: pattern.map {
            "Allow commands starting with \(oneLinePrefix($0)) for this session"
          }))
    }
    if permissions.offersPersist(.always) {
      choices.append(
        Self(
          response: .approvePersist(mode: .always),
          label: pattern.map { "Always allow commands starting with \($0)" }
            ?? "Always allow this tool",
          systemImage: "infinity",
          shortLabel: pattern.map { "Always allow commands starting with \(oneLinePrefix($0))" }))
    }
    return choices
  }
}

enum DecisionRoute: Hashable {
  case send(DecisionResponse)
  case confirm(DecisionResponse)

  init(_ response: DecisionResponse) {
    self = response.changesStandingPermissions ? .confirm(response) : .send(response)
  }
}

struct DecisionAvailability: Hashable {
  var approveTitle: String?
  var canReject = false
  var rejectTitle = "Reject"
  var deliveryStatus: String?
  var canTellAgent = false
  var widening: [PermissionChoice] = []
  var options: [String] = []
  var fields: [FormField] = []
  var canDismiss = false
  var externalURL: String?

  init(_ card: DecisionCard) {
    switch card.kind {
    case .approval:
      if let delivery = card.permissions.nativeDelivery, delivery.state != .ready {
        offerRedelivery(delivery)
        return
      }
      approveTitle = card.permissions.plan == nil ? "Approve" : "Approve plan"
      canReject = true
      canTellAgent = card.acceptsFeedback
      widening = PermissionChoice.choices(for: card)
    case .choice(_, let options):
      self.options = options
      canDismiss = true
    case .form(let fields):
      self.fields = fields
      canDismiss = true
    case .externalPage(let url):
      externalURL = url
    case .unsupported(_, let externalURL):
      self.externalURL = externalURL
    }
  }

  private mutating func offerRedelivery(_ delivery: NativeDelivery) {
    guard delivery.state == .unconfirmed else {
      deliveryStatus = "This request stays pending until the agent confirms your decision."
      return
    }
    deliveryStatus =
      "The agent hasn\u{2019}t confirmed your decision. The previous attempt may still be pending."
    switch delivery.verdict {
    case .accept: approveTitle = "Retry sending approval"
    case .decline:
      canReject = true
      rejectTitle = "Retry sending rejection"
    case .cancel, nil: break
    }
  }

  static func feedbackResponse(for card: DecisionCard, text: String) -> DecisionResponse? {
    guard card.acceptsFeedback, case .approval = card.kind else { return nil }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : .declineWithFeedback(feedback: trimmed)
  }
}

struct DecisionSummary: Hashable {
  var lead: String
  var code: String?
  var secondary: String?
  var answersInline: Bool

  static let inlineLimit = 100
  static let inlineOptions = (count: 3, length: 28)

  var plain: String { [lead, code].compactMap(\.self).joined(separator: " ") }

  func subtitle(context: String?, phase: DecisionPhase) -> String? {
    if case .failed(let message) = phase { return message }
    let parts = [secondary, context].compactMap(\.self).filter { !$0.isEmpty }
    return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
  }

  init(lead: String, code: String? = nil, secondary: String? = nil, answersInline: Bool = false) {
    self.lead = lead
    self.code = code
    self.secondary = secondary
    self.answersInline = answersInline
  }

  init(_ card: DecisionCard) {
    let paragraphs = Self.paragraphs(card.detail)
    let lede = paragraphs.first.map(Self.plainText)
    if card.permissions.plan != nil {
      self.init(lead: "Review the plan")
      return
    }
    switch card.kind {
    case .approval:
      self = Self.approval(card, paragraphs: paragraphs, lede: lede)
      if let delivery = card.permissions.nativeDelivery, delivery.state != .ready {
        answersInline = false
      }
    case .choice(_, let options):
      let context = paragraphs.count == 2 ? paragraphs[1] : nil
      let shown = context.map { !$0.contains("\n") && $0.count <= Self.inlineLimit } ?? true
      let fits =
        paragraphs.count <= 2 && shown && options.count <= Self.inlineOptions.count
        && options.allSatisfy { $0.count <= Self.inlineOptions.length }
      self.init(
        lead: lede ?? "Choose an option", secondary: shown ? context.map(Self.plainText) : nil,
        answersInline: fits)
    case .form:
      self.init(lead: Self.isGeneric(card.title) ? (lede ?? "Questions") : card.title)
    case .externalPage, .unsupported:
      self.init(lead: lede ?? card.title)
    }
  }

  private static func approval(_ card: DecisionCard, paragraphs: [String], lede: String?) -> Self {
    let permissions = card.permissions
    if let command = permissions.command {
      let line = command.command
      return Self(
        lead: "Run", code: line, secondary: command.cwd.map { "in \($0)" },
        answersInline: !line.contains("\n") && line.count <= inlineLimit)
    }
    let files = permissions.files
    if files.count == 1, let file = files.first {
      return Self(
        lead: "Edit", code: DecisionPath(file.path).name, secondary: counts(file),
        answersInline: true)
    }
    if files.count > 1 { return Self(lead: "Edit \(files.count) files") }
    if let action = permissions.antigravity?.actionDescription {
      return Self(lead: action, answersInline: action.count <= inlineLimit)
    }
    let short = paragraphs.count <= 1 && (lede?.count ?? 0) <= inlineLimit
    if !isGeneric(card.title) {
      return Self(lead: card.title, secondary: lede, answersInline: short)
    }
    return Self(lead: lede ?? "Approval requested", answersInline: short)
  }

  static func counts(_ file: DecisionFileChange) -> String? {
    let parts = [file.shownAdded.map { "+\($0)" }, file.shownRemoved.map { "\u{2212}\($0)" }]
      .compactMap(\.self)
    return parts.isEmpty ? nil : parts.joined(separator: " ")
  }

  static func isGeneric(_ title: String) -> Bool {
    ["Approval requested", "Response requested", "Review the plan", ""].contains(title)
  }

  static func paragraphs(_ text: String) -> [String] {
    text.components(separatedBy: "\n\n")
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
  }

  static func plainText(_ markdown: String) -> String {
    var text = markdown
    for mark in ["**", "__", "`"] { text = text.replacingOccurrences(of: mark, with: "") }
    return text.replacingOccurrences(of: "\n", with: " ")
  }
}

extension NativeViewContext {
  var decisionIDPrefix: String {
    get { self[DecisionIDPrefixOption.self] }
    set { self[DecisionIDPrefixOption.self] = newValue }
  }
  private enum DecisionIDPrefixOption: NativeContextKey { static let defaultValue = "" }

  var decisionShortcutCardID: String? {
    get { self[DecisionShortcutCardIDOption.self] }
    set { self[DecisionShortcutCardIDOption.self] = newValue }
  }
  private enum DecisionShortcutCardIDOption: NativeContextKey {
    static let defaultValue: String? = nil
  }

  var decisionShortcutIsLive: Bool {
    get { self[DecisionShortcutIsLiveOption.self] }
    set { self[DecisionShortcutIsLiveOption.self] = newValue }
  }
  private enum DecisionShortcutIsLiveOption: NativeContextKey { static let defaultValue = true }

  var decisionDockStartsExpanded: Bool {
    get { self[DecisionDockStartsExpandedOption.self] }
    set { self[DecisionDockStartsExpandedOption.self] = newValue }
  }
  private enum DecisionDockStartsExpandedOption: NativeContextKey {
    static let defaultValue = false
  }

  /// Assigns the Command-Return approve shortcut and highlight to `cardID`.
  public func decisionApproveShortcut(_ cardID: String?, isLive: Bool = true) -> NativeViewContext {
    setting(\.decisionShortcutCardID, cardID).setting(\.decisionShortcutIsLive, isLive)
  }

  /// Opens the pending request's browser tab in the current app.
  public var openDecisionBrowser: DecisionBrowserAction? {
    get { self[OpenDecisionBrowserOption.self] }
    set { self[OpenDecisionBrowserOption.self] = newValue }
  }
  private enum OpenDecisionBrowserOption: NativeContextKey {
    static let defaultValue: DecisionBrowserAction? = nil
  }
}

enum DecisionCode {
  static func font(_ width: LayoutWidth) -> NativeFont {
    #if os(iOS)
      if width == .compact { return .monospaced(size: 13) }
    #endif
    return Theme.codeFont
  }
}

enum DecisionPayloadSize {
  static let compactLines = 6

  static func isLarge(_ card: DecisionCard) -> Bool {
    let permissions = card.permissions
    if permissions.plan != nil || permissions.files.count > 3 { return true }
    if let command = permissions.command?.command {
      return command.contains("\n") || command.count > 120
    }
    guard case .approval = card.kind, let input = card.toolInput ?? previewText(card) else {
      return false
    }
    if let diff = ToolInputPreview.diff(in: input) { return diff.lines.count > compactLines }
    return ToolInputPreview.unescaped(input).components(separatedBy: "\n").count > compactLines
      || input.count > 400
  }

  private static func previewText(_ card: DecisionCard) -> String? {
    let rest = DecisionSummary.paragraphs(card.detail).dropFirst()
    return rest.isEmpty ? nil : rest.joined(separator: "\n\n")
  }
}

enum DecisionQuestionTitle {
  private static let harnessTitles: [(prefix: String, title: String)] = [
    ("agy_", "Antigravity needs your input"), ("codex_", "Codex needs input"),
    ("cursor_", "Cursor has questions"), ("pi_", "Pi needs your input"),
    ("devin_", "Devin needs your input"), ("opencode_", "OpenCode has questions"),
    ("claude_", "Claude has questions"),
  ]

  static func cardTitle(for card: DecisionCard) -> String {
    if card.permissions.plan != nil { return "Plan review" }
    if card.permissions.command != nil { return "Command approval" }
    switch card.kind {
    case .approval: return DecisionSummary.isGeneric(card.title) ? "Approval required" : card.title
    case .choice: return "Choose an option"
    case .form: return DecisionSummary.isGeneric(card.title) ? title(for: card) : card.title
    case .externalPage, .unsupported: return card.title
    }
  }

  static func asksQuestions(_ card: DecisionCard) -> Bool {
    let phase = card.phase ?? ""
    let names = [card.policyName ?? "", phase]
    if names.contains(where: { $0.hasSuffix("_mcp_elicitation") }) { return false }
    if phase == "workflow_request_input" { return true }
    return harnessTitles.contains { entry in names.contains { $0.hasPrefix(entry.prefix) } }
  }

  static func title(for card: DecisionCard) -> String {
    let phase = card.phase ?? ""
    if phase == "workflow_request_input", let message = card.message { return message }
    if phase.hasSuffix("_mcp_elicitation") { return "Questions" }
    let names = [card.policyName ?? "", phase]
    return harnessTitles.first { entry in names.contains { $0.hasPrefix(entry.prefix) } }?.title
      ?? "Questions"
  }
}

struct DecisionRequesterLine {
  let card: DecisionCard

  func makeView(in context: NativeViewContext) -> NativeView {
    guard card.isMirrored else { return NativeSlot(frame: .zero) }
    let label = Self.label(for: card)
    if let open = context.conversationActions.openChild ?? context.conversationActions.openSession {
      return ContentAction(label, in: context) { open(card.targetSessionId) }.named(
        "\(context.decisionIDPrefix)decision-requester-\(card.id)")
    }
    return contentLabel(label, font: context.font(.caption1), color: .secondaryText)
  }

  static func label(for card: DecisionCard) -> String {
    let name = card.requesterName?.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.flatMap { $0.isEmpty ? nil : "Requested by sub-agent \($0)" }
      ?? "Requested by a sub-agent"
  }
}

/// Opens a browser handoff request by elicitation identifier.
public struct DecisionBrowserAction: Sendable {
  let open: @MainActor @Sendable (String) -> Void

  /// Creates an action opening a request by its elicitation id.
  public init(_ open: @escaping @MainActor @Sendable (String) -> Void) { self.open = open }
}

struct BrowserHandoffControls {
  let card: DecisionCard
  let canRespond: Bool
  let act: (DecisionResponse) -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let row = FlowLayout(spacing: Theme.Spacing.small)
    let idPrefix = context.decisionIDPrefix
    if let open = context.openDecisionBrowser {
      row.addSubview(
        ContentAction("Open Browser", in: context) { open.open(card.id) }
          .named("\(idPrefix)handoff-open-\(card.id)"))
    }
    let enabled = context.setting(\.isEnabled, context.isEnabled && canRespond)
    row.addSubview(
      ContentAction("Done", in: enabled) { act(.approve) }
        .named("\(idPrefix)approval-approve-\(card.id)"))
    row.addSubview(
      ContentAction("I Can’t", in: enabled) { act(.decline) }
        .named("\(idPrefix)approval-decline-\(card.id)"))
    return row
  }
}

/// Lifecycle state for a standalone approval link sheet.
nonisolated public enum ApprovalLinkState: Hashable, Sendable {
  /// Fetching the elicitation.
  case loading
  /// Awaiting a decision response.
  case pending(DecisionCard, DecisionPhase)
  /// Already answered, timed out, cancelled, or unknown.
  case resolved
  /// Submitted locally with the chosen verdict.
  case submitted(approved: Bool)
  /// Failed to load with an error message.
  case failed(String)
}

/// Sheet presenting a single approval request opened from an approval link.
public struct ApprovalLinkView {
  let state: ApprovalLinkState
  let respond: @MainActor (DecisionResponse) -> Void
  let openSession: (@MainActor () -> Void)?
  let done: @MainActor () -> Void

  /// Creates a sheet view for an approval link request.
  public init(
    state: ApprovalLinkState, respond: @escaping @MainActor (DecisionResponse) -> Void,
    openSession: (@MainActor () -> Void)?, done: @escaping @MainActor () -> Void
  ) {
    self.state = state
    self.respond = respond
    self.openSession = openSession
    self.done = done
  }

  /// Builds the sheet with platform-appropriate action bar placement.
  public func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(spacing: Theme.Spacing.large, insets: .init(Theme.Spacing.large))
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    if let openSession {
      row.append(
        ContentAction("Open Session", in: context, action: openSession)
          .named("approval-link-open-session"))
    }
    row.appendSpace()
    let close = ContentAction("Done", in: context, action: done).named("approval-link-done")
    close.setKeyEquivalent("\u{1b}")
    row.append(close)
    #if os(macOS)
      stack.append(content(in: context), share: 1)
      stack.append(row)
    #else
      stack.append(row)
      stack.append(content(in: context), share: 1)
    #endif
    return stack.named("approval-link")
  }

  private func content(in context: NativeViewContext) -> NativeView {
    switch state {
    case .loading: return LoadingCaptionView(title: "Loading elicitation…")
    case .pending(let card, let phase):
      return NativeScrollPane(
        content: DecisionCardView(card: card, phase: phase, respond: { respond($0) }).makeView(
          in: context))
    case .resolved:
      return NativeStack(
        spacing: Theme.Spacing.small,
        views: [
          contentCaption("Elicitation resolved", symbol: "checkmark.circle", in: context),
          contentLabel(
            "This approval request is no longer pending. It may have been resolved, timed out, or cancelled.",
            font: context.font(.body)),
        ])
    case .submitted(let approved):
      return contentCaption(
        approved ? "Approved" : "Rejected",
        symbol: approved ? "checkmark.circle.fill" : "xmark.circle.fill", in: context,
        color: (approved ? Theme.success : Theme.failure).resolve(in: context)
      ).named("approval-link-submitted")
    case .failed(let message):
      return NativeStack(
        spacing: Theme.Spacing.small,
        views: [
          contentCaption("Error", symbol: "exclamationmark.triangle", in: context),
          contentLabel(message, font: context.font(.body), selectable: true),
        ])
    }
  }
}
