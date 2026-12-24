import Foundation
public import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

// What a decision card offers and how it reads in one line. Shared by the full card, the
// compact row, the dock and the iPhone sheet, so every surface offers the same actions.

/// An approval variant that changes standing permissions. Each one is confirmed first.
struct PermissionChoice: Hashable {
  let response: DecisionResponse
  /// Names the scope and duration exactly ("for this session", "always").
  let label: String
  let systemImage: String
  /// The label with a long command prefix cut to one line, for a Mac menu item; `nil` when it
  /// is the label. The full rule stays its accessibility label and is in the confirmation.
  var shortLabel: String?

  /// The widening choices `card` advertises, in the web's order. A plan review offers the modes
  /// it may switch to; a directory scope replaces the mode and "don't ask again" choices, as on
  /// the web. The request's own suggestions come after the choices they do not duplicate.
  static func choices(for card: DecisionCard) -> [Self] {
    let permissions = card.permissions
    if permissions.plan != nil {
      if !permissions.planModes.isEmpty { return permissions.planModes.compactMap(planChoice) }
      // The server switches a plan approved with `allow_all_edits` to auto mode, so both flags
      // mean the same thing here; offer one.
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
    return scopeChoices(permissions) + commandChoices(permissions)
      + suggestionChoices(permissions)
  }

  /// Session modes, "don't ask again" and the directory scope.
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
}

/// Where one user action goes: straight to the server, or through the "Change approval
/// behavior?" confirmation first.
enum DecisionRoute: Hashable {
  /// Send as is.
  case send(DecisionResponse)
  /// Ask first; the response widens standing permissions.
  case confirm(DecisionResponse)

  init(_ response: DecisionResponse) {
    self = response.changesStandingPermissions ? .confirm(response) : .send(response)
  }
}

/// The actions a card offers, by kind. Whether they are enabled is the card's phase and access.
struct DecisionAvailability: Hashable {
  /// The primary button's title; `nil` when the card is not an approval.
  var approveTitle: String?
  /// Reject (decline) is offered.
  var canReject = false
  /// The reject button's title.
  var rejectTitle = "Reject"
  /// Where a verdict the agent's terminal must confirm stands, when it is on its way.
  var deliveryStatus: String?
  /// "Tell the agent instead" is offered: the reply rides on a decline.
  var canTellAgent = false
  /// "More approval options…", each confirmed first.
  var widening: [PermissionChoice] = []
  /// A choice card's answers.
  var options: [String] = []
  /// A form card's fields; empty for other kinds.
  var fields: [FormField] = []
  /// Cancel (dismiss without answering) is offered.
  var canDismiss = false
  /// The page an unsupported card can hand off to.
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

  /// A verdict with the agent's terminal: while it is sent nothing more can be, and one the
  /// terminal never confirmed may only be sent again as it was (the core refuses any other).
  private mutating func offerRedelivery(_ delivery: NativeDelivery) {
    guard delivery.state == .unconfirmed else {
      deliveryStatus = "This request stays pending until the agent confirms your decision."
      return
    }
    deliveryStatus =
      "The agent hasn\u{2019}t confirmed your decision. The previous attempt may still be pending."
    switch delivery.verdict {
    case .accept:
      approveTitle = "Retry sending approval"
    case .decline:
      canReject = true
      rejectTitle = "Retry sending rejection"
    case .cancel, nil:
      break
    }
  }

  /// The reply to send for "Tell the agent instead", or `nil` when there is nothing to send or
  /// the card cannot carry it.
  static func feedbackResponse(for card: DecisionCard, text: String) -> DecisionResponse? {
    guard card.acceptsFeedback, case .approval = card.kind else { return nil }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : .declineWithFeedback(feedback: trimmed)
  }
}

/// A card in one line: "Run `cargo test -p omnigent-core auth`", "Edit 3 files", the question.
struct DecisionSummary: Hashable {
  /// Plain text before the code part.
  var lead: String
  /// A command or file name, shown monospaced.
  var code: String?
  /// What the full card shows beyond the summary, when short enough for one more line.
  var secondary: String?
  /// The compact row can answer the card: its payload is fully visible there.
  var answersInline: Bool

  /// The whole line as plain text, for VoiceOver and tests.
  var plain: String { [lead, code].compactMap(\.self).joined(separator: " ") }

  func subtitle(context: String?, phase: DecisionPhase) -> String? {
    if case .failed(let message) = phase { return message }
    let parts = [secondary, context].compactMap(\.self).filter { !$0.isEmpty }
    return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
  }

  /// Longest command or detail the compact row shows in full.
  static let inlineLimit = 100
  /// Most and longest choice answers the compact row shows as buttons.
  static let inlineOptions = (count: 3, length: 28)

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
      // A verdict with the agent's terminal is answered, if at all, on the full card.
      if let delivery = card.permissions.nativeDelivery, delivery.state != .ready {
        answersInline = false
      }
    case .choice(_, let options):
      // A question with one short line of context ("Choose one focus.") shows it as the second
      // line, so the row still holds the whole request.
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
    // A named request ("Apply the sample design?") keeps its name; a one-paragraph detail still
    // shows in full as the second line.
    if !isGeneric(card.title) {
      return Self(lead: card.title, secondary: lede, answersInline: short)
    }
    return Self(lead: lede ?? "Approval requested", answersInline: short)
  }

  /// "+12 −3" for a file change, when counts are known. Zero counts are left out: a new file
  /// reads "+11", not "+11 −0".
  static func counts(_ file: DecisionFileChange) -> String? {
    let parts = [file.shownAdded.map { "+\($0)" }, file.shownRemoved.map { "\u{2212}\($0)" }]
      .compactMap(\.self)
    return parts.isEmpty ? nil : parts.joined(separator: " ")
  }

  /// The core's default titles, which say nothing about the request.
  static func isGeneric(_ title: String) -> Bool {
    ["Approval requested", "Response requested", "Review the plan", ""].contains(title)
  }

  /// The detail's paragraphs, blank ones dropped.
  static func paragraphs(_ text: String) -> [String] {
    text.components(separatedBy: "\n\n")
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
  }

  /// Inline Markdown emphasis and code marks removed, for a one-line summary.
  static func plainText(_ markdown: String) -> String {
    var text = markdown
    for mark in ["**", "__", "`"] { text = text.replacingOccurrences(of: mark, with: "") }
    return text.replacingOccurrences(of: "\n", with: " ")
  }
}

extension NativeViewContext {
  /// Prepended to every identifier inside a decision card, so the same card shown in two places
  /// (inline in the transcript and pinned in the dock) has distinct identifiers in each.
  var decisionIDPrefix: String {
    get { self[DecisionIDPrefixOption.self] }
    set { self[DecisionIDPrefixOption.self] = newValue }
  }

  private enum DecisionIDPrefixOption: NativeContextKey {
    static let defaultValue: String = ""
  }
  /// The one card whose Approve answers Command-Return. Set by the dock (or a host showing a
  /// single focused request) so the shortcut never applies to two buttons at once.
  var decisionShortcutCardID: String? {
    get { self[DecisionShortcutCardIDOption.self] }
    set { self[DecisionShortcutCardIDOption.self] = newValue }
  }

  private enum DecisionShortcutCardIDOption: NativeContextKey {
    static let defaultValue: String? = nil
  }
  /// The shortcut card's Approve takes Command-Return here; `false` keeps only its emphasis
  /// (the request is answered on another surface, or the draft owns Command-Return).
  var decisionShortcutIsLive: Bool {
    get { self[DecisionShortcutIsLiveOption.self] }
    set { self[DecisionShortcutIsLiveOption.self] = newValue }
  }

  private enum DecisionShortcutIsLiveOption: NativeContextKey {
    static let defaultValue: Bool = true
  }
  /// The dock opens expanded (the playground uses it to show both states).
  var decisionDockStartsExpanded: Bool {
    get { self[DecisionDockStartsExpandedOption.self] }
    set { self[DecisionDockStartsExpandedOption.self] = newValue }
  }

  private enum DecisionDockStartsExpandedOption: NativeContextKey {
    static let defaultValue: Bool = false
  }
}

extension NativeViewContext {
  /// Lets the Approve button of the card with `cardID` answer Command-Return and show the hint.
  /// - Parameters:
  ///   - cardID: The card, or `nil` for none.
  ///   - isLive: `false` keeps the card's emphasis without the shortcut.
  /// - Returns: The view.
  public func decisionApproveShortcut(_ cardID: String?, isLive: Bool = true) -> NativeViewContext {
    setting(\.decisionShortcutCardID, cardID).setting(\.decisionShortcutIsLive, isLive)
  }
}

/// Code in a decision payload: 13 pt monospaced on a phone, where the body-sized face clips a
/// diff after about 25 characters; the theme's code face elsewhere.
enum DecisionCode {
  static func font(_ width: LayoutWidth) -> NativeFont {
    #if os(iOS)
      if width == .compact { return .monospacedSystemFont(ofSize: 13, weight: .regular) }
    #endif
    return Theme.codeFont
  }
}

/// How much a card carries, for offering the full-screen review on a phone.
enum DecisionPayloadSize {
  /// Lines of tool input or diff the inline card shows before folding.
  static let compactLines = 6

  /// A plan, more than three files, a long or multi-line command, or a tool input longer than
  /// the inline card shows.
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

// The widening choices a request's own permission updates add: the updates it suggests, and
// the modes approving its plan may switch to.

extension PermissionChoice {
  /// Approving the plan into `mode`. The plain approval already keeps asking before edits.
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
    case .default, .plan, .dontAsk:
      nil
    }
  }

  /// The request's suggested updates, applied together, each named.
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
}

/// Codex command policy and Codex or Antigravity persistence, and how a long command prefix reads
/// in a menu.
extension PermissionChoice {
  /// What a menu item shows: one line on the Mac; the whole rule on iPhone and iPad, whose menus
  /// wrap and have no tooltip (as the web's touch layout).
  var menuTitle: String {
    #if os(macOS)
      shortLabel ?? label
    #else
      label
    #endif
  }

  /// A command prefix kept to one short line: whitespace runs (a heredoc's newlines included)
  /// become one space, and past `limit` characters it ends in an ellipsis.
  static func oneLinePrefix(_ prefix: String, limit: Int = 40) -> String {
    let line = prefix.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return line.count > limit ? String(line.prefix(limit - 1)) + "\u{2026}" : line
  }

  /// Codex command policy and Codex or Antigravity persistence.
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

/// The web's title for a question card: a workflow question names its task; otherwise the
/// asking harness. An MCP server's form keeps the plain title, since the server asks, not the
/// agent.
enum DecisionQuestionTitle {
  /// Harness prefixes of a question's policy or phase, and the web's title for each.
  private static let harnessTitles: [(prefix: String, title: String)] = [
    ("agy_", "Antigravity needs your input"), ("codex_", "Codex needs input"),
    ("cursor_", "Cursor has questions"), ("pi_", "Pi needs your input"),
    ("devin_", "Devin needs your input"), ("opencode_", "OpenCode has questions"),
    ("claude_", "Claude has questions"),
  ]

  /// The web's title for any card: its kind's, or the question's.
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

  /// Whether `card`'s form holds an agent's or a workflow's questions rather than an MCP
  /// server's fields.
  static func asksQuestions(_ card: DecisionCard) -> Bool {
    let phase = card.phase ?? ""
    let names = [card.policyName ?? "", phase]
    if names.contains(where: { $0.hasSuffix("_mcp_elicitation") }) { return false }
    if phase == "workflow_request_input" { return true }
    return harnessTitles.contains { entry in names.contains { $0.hasPrefix(entry.prefix) } }
  }

  /// The title for `card`, a question or form.
  static func title(for card: DecisionCard) -> String {
    let phase = card.phase ?? ""
    if phase == "workflow_request_input", let message = card.message { return message }
    if phase.hasSuffix("_mcp_elicitation") { return "Questions" }
    let names = [card.policyName ?? "", phase]
    return harnessTitles.first { entry in names.contains { $0.hasPrefix(entry.prefix) } }?
      .title ?? "Questions"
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

/// The current conversation can open a typed handoff request in its own tab.
public struct DecisionBrowserAction: Sendable {
  let open: @MainActor @Sendable (String) -> Void

  /// Opens a request by its elicitation id.
  public init(_ open: @escaping @MainActor @Sendable (String) -> Void) { self.open = open }
}

extension NativeViewContext {
  /// Opens the pending request's existing browser tab in the current app.
  public var openDecisionBrowser: DecisionBrowserAction? {
    get { self[OpenDecisionBrowserOption.self] }
    set { self[OpenDecisionBrowserOption.self] = newValue }
  }

  private enum OpenDecisionBrowserOption: NativeContextKey {
    static let defaultValue: DecisionBrowserAction? = nil
  }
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

/// Where an approval link's request stands, as the web's `/approve/<session>/<request>` page.
nonisolated public enum ApprovalLinkState: Hashable, Sendable {
  /// Being read.
  case loading
  /// Waiting for an answer, with where the answer stands.
  case pending(DecisionCard, DecisionPhase)
  /// No longer waiting: answered, timed out, cancelled, or unknown.
  case resolved
  /// Answered here: approved, or rejected.
  case submitted(approved: Bool)
  /// The request could not be read, with why.
  case failed(String)
}

/// One approval request opened from a link, answered on its own: the web's approve page drawn
/// as a sheet around the chat's own approval card.
public struct ApprovalLinkView {
  let state: ApprovalLinkState
  let respond: @MainActor (DecisionResponse) -> Void
  let openSession: (@MainActor () -> Void)?
  let done: @MainActor () -> Void

  /// Creates the view.
  /// - Parameters:
  ///   - state: Where the request stands.
  ///   - respond: Answers the request.
  ///   - openSession: Opens the request's session, where it shows in the chat.
  ///   - done: Closes the sheet.
  public init(
    state: ApprovalLinkState, respond: @escaping @MainActor (DecisionResponse) -> Void,
    openSession: (@MainActor () -> Void)?, done: @escaping @MainActor () -> Void
  ) {
    self.state = state
    self.respond = respond
    self.openSession = openSession
    self.done = done
  }

  /// The sheet: buttons along the bottom on the Mac, in the navigation bar on iPhone and iPad.
  public func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(spacing: Theme.Spacing.large, insets: .init(Theme.Spacing.large))
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    if let openSession {
      row.append(
        ContentAction("Open Session", in: context, action: openSession).named(
          "approval-link-open-session"))
    }
    row.appendSpace()
    let close = ContentAction("Done", in: context, action: done).named("approval-link-done")
    row.append(close)
    #if os(macOS)
      close.keyEquivalent = "\u{1B}"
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
      let decision = DecisionCardView(card: card, phase: phase, respond: { respond($0) })
      return NativeScrollPane(content: decision.makeView(in: context))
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
      )
      .named("approval-link-submitted")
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
