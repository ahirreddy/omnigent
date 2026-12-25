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
  var menuTitle: String { platformValue(mac: shortLabel ?? label, ios: label) }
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
            ?? "Approve this tool for this session", systemImage: "clock",
          shortLabel: pattern.map {
            "Allow commands starting with \(oneLinePrefix($0)) for this session"
          }))
    }
    if permissions.offersPersist(.always) {
      choices.append(
        Self(
          response: .approvePersist(mode: .always),
          label: pattern.map { "Always allow commands starting with \($0)" }
            ?? "Always allow this tool", systemImage: "infinity",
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
      (approveTitle, canReject, canTellAgent, widening) = (
        card.permissions.plan == nil ? "Approve" : "Approve plan", true, card.acceptsFeedback,
        PermissionChoice.choices(for: card)
      )
    case .choice(_, let options): (self.options, canDismiss) = (options, true)
    case .form(let fields): (self.fields, canDismiss) = (fields, true)
    case .externalPage(let url): externalURL = url
    case .unsupported(_, let externalURL): self.externalURL = externalURL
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
    case .decline: (canReject, rejectTitle) = (true, "Retry sending rejection")
    case .cancel, nil: break
    }
  }
  static func feedbackResponse(for card: DecisionCard, text: String) -> DecisionResponse? {
    guard card.acceptsFeedback, case .approval = card.kind else { return nil }
    let trimmed = text.trimmed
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
    (self.lead, self.code, self.secondary, self.answersInline) = (
      lead, code, secondary, answersInline
    )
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
    case .form: self.init(lead: Self.isGeneric(card.title) ? (lede ?? "Questions") : card.title)
    case .externalPage, .unsupported: self.init(lead: lede ?? card.title)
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
    return !isGeneric(card.title)
      ? Self(lead: card.title, secondary: lede, answersInline: short)
      : Self(lead: lede ?? "Approval requested", answersInline: short)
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
    text.components(separatedBy: "\n\n").map { $0.trimmed }.filter { !$0.isEmpty }
  }
  static func plainText(_ markdown: String) -> String {
    ["**", "__", "`"].reduce(markdown) { $0.replacingOccurrences(of: $1, with: "") }
      .replacingOccurrences(of: "\n", with: " ")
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
    platformValue(
      mac: Theme.codeFont, ios: width == .compact ? .monospaced(size: 13) : Theme.codeFont)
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
    let rest = DecisionSummary.paragraphs(card.detail).dropFirst()
    let fallback = rest.isEmpty ? nil : rest.joined(separator: "\n\n")
    guard case .approval = card.kind, let input = card.toolInput ?? fallback else { return false }
    if let diff = ToolInputPreview.diff(in: input) { return diff.lines.count > compactLines }
    return ToolInputPreview.unescaped(input).components(separatedBy: "\n").count > compactLines
      || input.count > 400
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
func decisionRequesterLabel(for card: DecisionCard) -> String {
  let name = card.requesterName?.trimmed
  return name.flatMap { $0.isEmpty ? nil : "Requested by sub-agent \($0)" }
    ?? "Requested by a sub-agent"
}
func decisionRequesterLine(_ card: DecisionCard, in context: NativeViewContext) -> NativeView {
  guard card.isMirrored else { return NativeSlot() }
  let label = decisionRequesterLabel(for: card)
  if let open = context.conversationActions.openChild ?? context.conversationActions.openSession {
    return ContentAction(label, in: context) { open(card.targetSessionId) }
      .named("\(context.decisionIDPrefix)decision-requester-\(card.id)")
  }
  return contentLabel(label, font: context.font(.caption1), color: .secondaryText)
}
/// Opens a browser handoff request by elicitation identifier.
public struct DecisionBrowserAction: Sendable {
  let open: @MainActor @Sendable (String) -> Void
  /// Creates an action opening a request by its elicitation id.
  public init(_ open: @escaping @MainActor @Sendable (String) -> Void) { self.open = open }
}
func decisionBrowserHandoff(
  card: DecisionCard, canRespond: Bool, act: @escaping (DecisionResponse) -> Void,
  in context: NativeViewContext
) -> NativeView {
  let (row, idPrefix) = (FlowLayout(spacing: Theme.Spacing.small), context.decisionIDPrefix)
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
    (self.state, self.respond, self.openSession, self.done) = (state, respond, openSession, done)
  }
  /// Builds the sheet with platform-appropriate action bar placement.
  public func makeView(in ctx: NativeViewContext) -> NativeView {
    let stack = vCol(Theme.Spacing.large, insets: .init(Theme.Spacing.large), [])
    let row = hRow(Theme.Spacing.small, alignment: .fill, [])
    if let openSession {
      row.append(
        ContentAction("Open Session", in: ctx, action: openSession)
          .named("approval-link-open-session"))
    }
    row.appendSpace()
    let close = ContentAction("Done", in: ctx, action: done).named("approval-link-done")
    close.setKeyEquivalent("\u{1b}")
    row.append(close)
    #if os(macOS)
      stack.append(content(in: ctx), share: 1)
      stack.append(row)
    #else
      stack.append(row)
      stack.append(content(in: ctx), share: 1)
    #endif
    return stack.named("approval-link")
  }
  private func content(in ctx: NativeViewContext) -> NativeView {
    switch state {
    case .loading: return LoadingCaptionView(title: "Loading elicitation…")
    case .pending(let card, let phase):
      return NativeScrollPane(
        content: DecisionCardView(card: card, phase: phase, respond: { respond($0) })
          .makeView(in: ctx))
    case .resolved:
      return vCol(
        Theme.Spacing.small,
        [
          contentCaption("Elicitation resolved", symbol: "checkmark.circle", in: ctx),
          contentLabel(
            "This approval request is no longer pending. It may have been resolved, timed out, or cancelled.",
            font: ctx.font(.body)),
        ])
    case .submitted(let approved):
      return contentCaption(
        approved ? "Approved" : "Rejected",
        symbol: approved ? "checkmark.circle.fill" : "xmark.circle.fill", in: ctx,
        color: (approved ? Theme.success : Theme.failure).resolve(in: ctx)
      ).named("approval-link-submitted")
    case .failed(let message):
      return vCol(
        Theme.Spacing.small,
        [
          contentCaption("Error", symbol: "exclamationmark.triangle", in: ctx),
          contentLabel(message, font: ctx.font(.body), selectable: true),
        ])
    }
  }
}
struct DecisionFileRows: NativeControlConfiguration {
  let files: [DecisionFileChange]
  let code: MessageCodeFont
  typealias Coordinator = Void
  typealias Control = DecisionFilesView
  func makeControl(context: Context) -> Control { Control(frame: .zero) }
  func refresh(_ view: Control, context: Context) {
    view.update(files, style: DecisionFileStyle(context.environment, code: code))
  }
  func measure(_ proposal: ControlSizeLimit, control view: Control, context: Context) -> CGSize? {
    view.size(at: proposal.width)
  }
}
struct DecisionFileStyle: Equatable {
  let name: PlatformFont
  let caption: PlatformFont
  let primary: PlatformColor
  let secondary: PlatformColor
  let added: PlatformColor
  let removed: PlatformColor
  let separator: PlatformColor
  let rtl: Bool
  let pixel: CGFloat
  init(_ environment: NativeViewContext, code: MessageCodeFont) {
    let base = environment.font(.caption1)
    let codeFont = code.font(size: 12, weight: code.isHeavier ? .medium : .regular)
    name = platformValue(
      mac: codeFont,
      ios: environment.layoutWidth == .compact
        ? .monospaced(size: environment.font(.footnote).pointSize) : codeFont)
    (separator, caption, primary, secondary, added, removed, rtl, pixel) = (
      .separator, .monospacedDigit(size: base.pointSize),
      NativeColor.primaryText.resolved(in: environment),
      NativeColor.secondaryText.resolved(in: environment),
      ThemeColor.diffAdded.resolve(in: environment),
      ThemeColor.diffRemoved.resolve(in: environment),
      environment.layoutDirection == .rightToLeft, 1 / max(1, environment.displayScale)
    )
  }
  func text(_ value: String, font: PlatformFont, color: PlatformColor, truncation: NSLineBreakMode)
    -> NSAttributedString
  {
    let paragraph = NSMutableParagraphStyle()
    (paragraph.baseWritingDirection, paragraph.alignment, paragraph.lineBreakMode) = (
      rtl ? .rightToLeft : .leftToRight, rtl ? .right : .left, truncation
    )
    return NSAttributedString(
      string: value, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
  }
  func symbol(_ kind: DecisionFileChange.Kind?) -> NativeImage? {
    .symbol(kind.fileSymbol, pointSize: caption.pointSize, tint: secondary)
  }
}
extension Optional where Wrapped == DecisionFileChange.Kind {
  var fileSymbol: String {
    switch self {
    case .create: "doc.badge.plus"
    case .delete: "trash"
    case .modify, .write, nil: "doc.text"
    }
  }
  var fileLabel: String? {
    switch self {
    case .create: "new file"
    case .delete: "deleted"
    case .write: "rewritten"
    case .modify, nil: nil
    }
  }
}
final class DecisionFilesView: NativeLayoutView {
  private var (rows, files): ([DecisionFileRow], [DecisionFileChange]) = ([], [])
  private var style: DecisionFileStyle?
  func update(_ files: [DecisionFileChange], style: DecisionFileStyle) {
    guard files != self.files || style != self.style else { return }
    if !self.files.elementsEqual(files, by: { $0.id == $1.id }) {
      var available = Dictionary(grouping: zip(self.files, rows).reversed(), by: { $0.0.id })
      rows = files.map { file in
        if let previous = available[file.id]?.popLast() { return previous.1 }
        let row = DecisionFileRow(frame: .zero)
        addSubview(row)
        return row
      }
      for unused in available.values { for (_, row) in unused { row.removeFromSuperview() } }
    }
    (self.files, self.style) = (files, style)
    for (index, row) in rows.enumerated() {
      row.update(files[index], style: style, divides: index > 0)
    }
    setAccessibleElements(rows)
    invalidateMeasurement()
  }
  func size(at proposed: CGFloat?) -> CGSize {
    let width =
      proposed.flatMap { $0.isFinite ? max(0, $0) : nil } ?? rows.map(\.idealWidth).max() ?? 0
    return CGSize(width: width, height: rows.reduce(0) { $0 + $1.height(at: width) })
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { size(at: limit.width) }
  override func arrange(in rect: CGRect) {
    var top: CGFloat = 0
    for row in rows {
      let height = row.height(at: rect.width)
      row.place(x: 0, y: top, width: rect.width, height: height)
      top += height
    }
  }
}
final class DecisionFileRow: NativeLayoutView {
  private struct Content {
    let file: DecisionFileChange
    let style: DecisionFileStyle
    let name: NSAttributedString
    let directory: NSAttributedString?
    let suffix: [NSAttributedString]
    let symbol: NativeImage?
    let symbolSize: CGFloat
    let nameHeight: CGFloat
    let idealWidth: CGFloat
    let directoryHeight: CGFloat
    let suffixSizes: [CGSize]
    let label: String
    init(_ file: DecisionFileChange, style: DecisionFileStyle) {
      (self.file, self.style) = (file, style)
      let path = DecisionPath(file.path)
      name = style.text(
        path.name, font: style.name, color: style.primary, truncation: .byTruncatingMiddle)
      directory = path.directory.map {
        style.text($0, font: style.caption, color: style.secondary, truncation: .byTruncatingHead)
      }
      let kind = file.kind.fileLabel
      suffix = [
        (kind, style.secondary), (file.shownAdded.map { "+\($0)" }, style.added),
        (file.shownRemoved.map { "−\($0)" }, style.removed),
      ].compactMap { text, color in
        text.map {
          style.text($0, font: style.caption, color: color, truncation: .byTruncatingTail)
        }
      }
      (symbol, symbolSize, nameHeight, directoryHeight) = (
        style.symbol(file.kind), ceil(style.caption.pointSize), ceil(name.size().height),
        ceil(directory?.size().height ?? 0)
      )
      suffixSizes = suffix.map {
        CGSize(width: ceil($0.size().width), height: ceil($0.size().height))
      }
      let pathWidth = max(ceil(name.size().width), ceil(directory?.size().width ?? 0))
      idealWidth =
        Theme.Spacing.medium * 2 + symbolSize + Theme.Spacing.small + pathWidth
        + suffixSizes.reduce(0) { $0 + Theme.Spacing.small + $1.width }
      label = [
        file.path, kind, file.shownAdded.map { "\($0) lines added" },
        file.shownRemoved.map { "\($0) removed" },
      ].compactMap(\.self).joined(separator: ", ")
    }
  }
  private struct Layout {
    var width: CGFloat
    var height: CGFloat = 0
    var symbol = CGRect.zero
    var name = CGRect.zero
    var directory = CGRect.zero
    var suffix = [CGRect]()
    init(width: CGFloat, content: Content, divides: Bool) {
      self.width = width
      let (inset, gap) = (Theme.Spacing.medium, Theme.Spacing.small)
      let top = gap + (divides ? content.style.pixel : 0)
      let trailing = max(inset, width - inset)
      let leading = min(trailing, inset + content.symbolSize + gap)
      func frame(_ offset: CGFloat, _ top: CGFloat, _ size: CGSize) -> CGRect {
        CGRect(
          origin: CGPoint(x: content.style.rtl ? width - offset - size.width : offset, y: top),
          size: size)
      }
      let required = content.suffixSizes.reduce(0) { $0 + $1.width + gap }
      let below = required > 0 && trailing - leading - required < content.style.name.pointSize * 6
      let pathWidth = max(0, trailing - leading - (below ? 0 : required))
      let symbolWidth = min(content.symbolSize, max(0, trailing - inset))
      symbol = frame(inset, top, CGSize(width: symbolWidth, height: symbolWidth))
      name = frame(leading, top, CGSize(width: pathWidth, height: content.nameHeight))
      var bottom = max(name.maxY, symbol.maxY)
      if content.directory != nil {
        directory = frame(
          leading, name.maxY + Theme.Spacing.tiny,
          CGSize(width: pathWidth, height: content.directoryHeight))
        bottom = max(bottom, directory.maxY)
      }
      var offset = below ? leading : leading + pathWidth + gap
      var lineTop = below ? bottom + Theme.Spacing.tiny : top
      for size in content.suffixSizes {
        if below, offset > leading, offset + size.width > trailing {
          (offset, lineTop) = (leading, bottom + Theme.Spacing.tiny)
        }
        let rect = frame(
          offset, lineTop,
          CGSize(width: min(size.width, max(0, trailing - offset)), height: size.height))
        suffix.append(rect)
        (bottom, offset) = (max(bottom, rect.maxY), offset + size.width + gap)
      }
      height = ceil(bottom + gap)
    }
  }
  private var (content, metrics): (Content?, Layout?) = (nil, nil)
  private var divides = false
  func update(_ file: DecisionFileChange, style: DecisionFileStyle, divides: Bool) {
    let changed = content?.file != file || content?.style != style
    guard changed || self.divides != divides else { return }
    if changed { content = Content(file, style: style) }
    (self.divides, metrics) = (divides, nil)
    setTransparentForRedraw()
    configureAccessibility(label: content?.label, role: .staticText, isElement: true)
    setToolTip(file.path)
    setNeedsRedraw()
  }
  private func layout(at width: CGFloat) -> Layout? {
    guard let content else { return nil }
    if let metrics, metrics.width == width { return metrics }
    let layout = Layout(width: width, content: content, divides: divides)
    metrics = layout
    return layout
  }
  var idealWidth: CGFloat { content?.idealWidth ?? 0 }
  func height(at width: CGFloat) -> CGFloat { layout(at: width)?.height ?? 0 }
  #if os(macOS)
    @objc var drawnText: String {
      guard let content else { return "" }
      return
        ([content.name.string, content.directory?.string].compactMap(\.self)
        + content.suffix.map(\.string)).joined(separator: "\n")
    }
  #endif
  override func draw(_ rect: CGRect) {
    guard let content, let layout = layout(at: bounds.width) else { return }
    if divides, let context = currentGraphicsContext {
      context.setFillColor(content.style.separator.cgColor)
      context.fill(CGRect(x: 0, y: 0, width: bounds.width, height: content.style.pixel))
    }
    content.symbol?.draw(in: layout.symbol)
    content.name.draw(in: layout.name)
    content.directory?.draw(in: layout.directory)
    for (text, frame) in zip(content.suffix, layout.suffix) { text.draw(in: frame) }
  }
}
extension DecisionFileChange {
  var shownAdded: Int? { added.flatMap { $0 == 0 ? nil : $0 } }
  var shownRemoved: Int? { removed.flatMap { $0 == 0 ? nil : $0 } }
}
nonisolated struct DecisionPath: Hashable, Sendable {
  let name: String
  let directory: String?
  init(_ path: String) {
    let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
    guard let slash = trimmed.lastIndex(of: "/") else {
      (name, directory) = (trimmed, nil)
      return
    }
    let parent = String(trimmed[..<slash])
    name = String(trimmed[trimmed.index(after: slash)...])
    directory = parent.isEmpty ? "/" : parent
  }
}
nonisolated enum ToolInputPreview {
  private static let pathKeys = ["path", "file_path", "filePath", "file", "filename"]
  private static let oldKeys = ["old_string", "oldText", "oldString"]
  private static let newKeys = ["new_string", "newText", "newString"]
  private static let contextLines = 2
  static func diff(in preview: String) -> DiffSummary? {
    guard let object = json(in: preview) else { return DiffSummary.parse(preview) }
    let texts = diffTexts(in: object, path: nil)
    return texts.isEmpty ? nil : DiffSummary.parse(texts.joined(separator: "\n"))
  }
  static func unescaped(_ preview: String) -> String {
    var (output, inString, characters) = ("", false, preview.makeIterator())
    while let character = characters.next() {
      guard inString else {
        if character == "\"" { inString = true }
        output.append(character)
        continue
      }
      switch character {
      case "\"":
        inString = false
        output.append(character)
      case "\\":
        guard let escaped = characters.next() else {
          output.append(character)
          break
        }
        output.append(contentsOf: unescape(escaped, rest: &characters))
      default: output.append(character)
      }
    }
    return output
  }
  private static func unescape(_ escaped: Character, rest: inout String.Iterator) -> String {
    switch escaped {
    case "n": return "\n"
    case "t": return "\t"
    case "r": return ""
    case "u":
      let digits = String((0..<4).compactMap { _ in rest.next() })
      guard digits.count == 4, let value = UInt32(digits, radix: 16),
        let scalar = Unicode.Scalar(value)
      else { return "\\u" + digits }
      return String(Character(scalar))
    default: return String(escaped)
    }
  }
  private static func json(in preview: String) -> Any? {
    var body = Substring(preview.trimmed)
    if let open = body.firstIndex(of: "("), body.first != "{", body.first != "[" {
      body = body[body.index(after: open)...]
      if body.last == ")" { body = body.dropLast() }
    }
    guard body.first == "{" || body.first == "[", let data = String(body).data(using: .utf8)
    else { return nil }
    return try? JSONSerialization.jsonObject(with: data)
  }
  private static func diffTexts(in value: Any, path: String?) -> [String] {
    if let array = value as? [Any] { return array.flatMap { diffTexts(in: $0, path: path) } }
    guard let dictionary = value as? [String: Any] else {
      guard let text = value as? String, let diff = DiffSummary.parse(text) else { return [] }
      return [diff.files.isEmpty ? headed(text, path: path) : text]
    }
    let path = string(dictionary, pathKeys) ?? path
    if let old = string(dictionary, oldKeys), let new = string(dictionary, newKeys) {
      guard old != new else { return [] }
      let body = pairLines(old: old, new: new).joined(separator: "\n")
      return [path == nil ? "@@ edit @@\n" + body : headed(body, path: path)]
    }
    return dictionary.keys.sorted().flatMap { k in
      dictionary[k].map { diffTexts(in: $0, path: path) } ?? []
    }
  }
  private static func string(_ dictionary: [String: Any], _ keys: [String]) -> String? {
    keys.lazy.compactMap { dictionary[$0] as? String }.first
  }
  static func pairLines(old: String, new: String) -> [String] {
    let before = old.isEmpty ? [] : old.components(separatedBy: "\n")
    let after = new.isEmpty ? [] : new.components(separatedBy: "\n")
    var (prefix, suffix) = (0, 0)
    while prefix < min(before.count, after.count), before[prefix] == after[prefix] { prefix += 1 }
    while suffix < min(before.count, after.count) - prefix,
      before[before.count - 1 - suffix] == after[after.count - 1 - suffix]
    { suffix += 1 }
    let trailingEnd = min(before.count, before.count - suffix + contextLines)
    return before[max(0, prefix - contextLines)..<prefix].map { " " + $0 }
      + before[prefix..<(before.count - suffix)].map { "-" + $0 }
      + after[prefix..<(after.count - suffix)].map { "+" + $0 }
      + before[(before.count - suffix)..<trailingEnd].map { " " + $0 }
  }
  private static func headed(_ text: String, path: String?) -> String {
    path.map { "--- a/\($0)\n+++ b/\($0)\n" + text } ?? text
  }
}
func decisionPreviewBlock(_ text: String, in ctx: NativeViewContext) -> NativeView {
  let (width, layout) = (ctx.layoutWidth, ctx.decisionCodeLayout)
  let foldedLines = width == .compact ? DecisionPayloadSize.compactLines : 12
  let wraps = layout.wraps(width)
  let code = DecisionCode.font(width)
  let host = NativeSlot()
  if let diff = ToolInputPreview.diff(in: text) {
    let expanded = DiffView(diff: diff, codeFont: code, wrapsLines: wraps)
    if layout.isFullScreen { return expanded.makeView(in: ctx) }
    host.content = DiffView(
      diff: diff, maxLines: foldedLines,
      showAll: { [weak host] in
        guard let host, let panel = host.content as? BoundControl<DiffView> else { return }
        panel.apply(expanded, in: ctx)
        host.invalidateMeasurement()
      }, codeFont: code, wrapsLines: wraps
    ).makeView(in: ctx)
    return host
  }
  let plain = ToolInputPreview.unescaped(text)
  let lines = plain.components(separatedBy: "\n")
  func block(_ text: String) -> NativeView {
    let inner = vCol(
      0, insets: .init(Theme.Spacing.medium), [contentLabel(text, font: code, selectable: true)])
    inner.backdrop = ThemeBackdrop(.card(), in: ctx, radius: Theme.Radius.medium)
    return layout.isFullScreen && !wraps
      ? NativeScrollPane(content: inner, axis: .horizontal) : inner
  }
  if !layout.isFullScreen && lines.count > foldedLines {
    let button = ShowAllButton(hidden: lines.count - foldedLines) { [weak host] in
      host?.content = NativeScrollPane(content: block(plain), maximumHeight: 480)
    }
    host.content = vCol(
      0, [block(lines.prefix(foldedLines).joined(separator: "\n")), button.makeView(in: ctx)])
  } else {
    host.content = block(plain)
  }
  return host
}
enum DecisionCodeLayout: Hashable {
  case automatic
  case fullScreen(wraps: Bool)
  var isFullScreen: Bool { if case .fullScreen = self { true } else { false } }
  func wraps(_ width: LayoutWidth) -> Bool {
    switch self {
    case .automatic: width == .compact
    case .fullScreen(let wraps): wraps
    }
  }
}
extension NativeViewContext {
  var decisionCodeLayout: DecisionCodeLayout {
    get { self[DecisionCodeLayoutOption.self] }
    set { self[DecisionCodeLayoutOption.self] = newValue }
  }
  private enum DecisionCodeLayoutOption: NativeContextKey {
    static let defaultValue = DecisionCodeLayout.automatic
  }
}
struct ShowAllButton {
  let hidden: Int
  let action: @MainActor () -> Void
  static func title(_ hidden: Int) -> String {
    String(localized: "Show all \u{00B7} \(hidden) more \(hidden == 1 ? "line" : "lines")")
  }
  func makeView(in ctx: NativeViewContext) -> NativeView {
    ContentAction(Self.title(hidden), in: ctx, action: action).named("preview-show-all")
  }
}
extension DecisionResponse {
  /// Local receipt phase displayed until the confirmed transcript row arrives.
  public var answeredPhase: DecisionPhase {
    switch self {
    case .form(let values), .formWithNotes(let values, _):
      .answered(summary: summary, values: values)
    default: .answered(summary: summary)
    }
  }
}
func decisionSubmittedReceipt(
  card: DecisionCard, phase: DecisionPhase, in ctx: NativeViewContext
) -> NativeView? {
  guard case .answered(_, let values) = phase, !values.isEmpty,
    case .form(let fields) = card.kind, DecisionQuestionTitle.asksQuestions(card)
  else { return nil }
  let stack = vCol(
    Theme.Spacing.small, insets: .init(Theme.Spacing.medium),
    [decisionFooter(card: card, phase: phase, isReadOnly: true, in: ctx)])
  stack.backdrop = ThemeBackdrop(.card(), in: ctx, radius: Theme.Radius.large)
  if card.isMirrored { stack.append(decisionRequesterLine(card, in: ctx)) }
  for field in fields where !field.isSecret {
    guard let value = values[field.key] else { continue }
    let strings: [String] =
      switch value {
      case .text(let text): [text]
      case .textList(let texts): texts
      case .integer(let number): [String(number)]
      case .number(let number): [String(number)]
      case .bool(let yes): [String(yes)]
      case .null: []
      }
    stack.append(ctx.muted(field.title))
    stack.append(SubmittedAnswerText(values: strings).makeView(in: ctx))
  }
  return stack
}
struct SubmittedAnswerText {
  let values: [String]
  func makeView(in ctx: NativeViewContext) -> NativeView {
    let parts = values.map(AnswerSessionTag.splitSubmitted).joined(separator: [.text(", ")])
    if !parts.contains(where: { if case .session = $0 { true } else { false } }) {
      return contentLabel(
        values.joined(separator: ", "), font: ctx.font(.callout), selectable: true)
    }
    let flow = FlowLayout(spacing: 0)
    for part in parts {
      switch part {
      case .text(let text):
        flow.addSubview(contentLabel(text, font: ctx.font(.callout), selectable: true))
      case .session(let id, let title, let subagent):
        let symbol = subagent ? "arrow.triangle.branch" : "bubble.left"
        if let open = ctx.conversationActions.openSession {
          let button = ContentAction("@\(title)", symbol: symbol, in: ctx) { open(id) }
          button.explain(subagent ? "Open subagent" : "Open session")
          flow.addSubview(button.named("answered-session-\(id)"))
        } else {
          flow.addSubview(contentCaption("@\(title)", symbol: symbol, in: ctx))
        }
      }
    }
    return flow
  }
}
func decisionAnsweredLine(
  card: DecisionCard, phase: DecisionPhase, in ctx: NativeViewContext
) -> NativeView {
  let stack = vCol(
    Theme.Spacing.small,
    insets: .init(horizontal: Theme.Spacing.card, vertical: Theme.Spacing.medium),
    [])
  stack.backdrop = ThemeBackdrop(.card(), in: ctx, radius: Theme.Radius.large)
  let row = hRow(
    Theme.Spacing.small, alignment: .center,
    [DecisionStateGlyph(card: card, phase: phase).makeView(in: ctx)])
  if case .answered(let summary, _) = phase {
    let label = contentLabel(
      "\(summary) · \(DecisionSummary(card).plain)", font: ctx.font(.callout), lines: 1)
    label.lineBreakMode = .byTruncatingMiddle
    row.append(label, share: 1)
  }
  row.append(ctx.muted("Waiting for the server"))
  stack.append(row.named("\(ctx.decisionIDPrefix)decision-status-\(card.id)"))
  if card.isMirrored { stack.append(decisionRequesterLine(card, in: ctx)) }
  return stack
}
