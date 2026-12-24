public import Foundation
public import Observation
public import OmnigentCoreFFI

/// What a supervision notification is about. Each kind has its own toggle in Settings.
nonisolated public enum SupervisionKind: String, CaseIterable, Hashable, Sendable {
  case approval
  case question
  case completed
  case failed
}

/// A notification category: which actions the notification offers.
nonisolated public enum SupervisionCategory: String, CaseIterable, Hashable, Sendable {
  case approval = "omnigent.approval"
  case approvalWithReply = "omnigent.approval.reply"
  case question = "omnigent.question"
  case update = "omnigent.update"

  /// The actions, in the order they show.
  public var actions: [SupervisionAction] {
    switch self {
    case .approval: [.approve, .deny]
    case .approvalWithReply: [.approve, .deny, .reply]
    case .question: [.reply]
    case .update: []
    }
  }

  /// The category for `card`: what the notification can answer without opening the app.
  public static func of(_ card: DecisionCard) -> Self {
    switch card.kind {
    case .approval: card.acceptsFeedback ? .approvalWithReply : .approval
    case .choice: .question
    case .form(let fields): SupervisionReply.singleTextField(fields) == nil ? .update : .question
    case .externalPage, .unsupported: .update
    }
  }
}

/// A notification action button.
nonisolated public enum SupervisionAction: String, CaseIterable, Hashable, Sendable {
  case approve = "omnigent.approve"
  case deny = "omnigent.deny"
  case reply = "omnigent.reply"
}

/// What a supervision notification carries in `userInfo["omnigent"]`.
nonisolated public struct SupervisionPayload: Hashable, Sendable {
  /// The `userInfo` key.
  public static let userInfoKey = "omnigent"
  /// The only version this client reads.
  public static let version = 1
  static let maximumIdentifierLength = 256

  /// The canonical server URL the request belongs to.
  public var serverURL: String
  /// The session the decision is resolved through (it carries the card).
  public var sessionID: String
  /// The session a tap opens: the parent, for a sub-agent's request.
  public var openSessionID: String
  /// The pending decision, for an actionable notification.
  public var decisionID: String?
  /// What happened.
  public var kind: SupervisionKind

  /// Creates a payload.
  public init(
    serverURL: String, sessionID: String, openSessionID: String? = nil, decisionID: String?,
    kind: SupervisionKind
  ) {
    self.serverURL = serverURL
    self.sessionID = sessionID
    self.openSessionID = openSessionID ?? sessionID
    self.decisionID = decisionID
    self.kind = kind
  }

  /// The `userInfo` dictionary.
  public var userInfo: [String: any Sendable] {
    var payload: [String: any Sendable] = [
      "version": Self.version, "server_url": serverURL, "session_id": sessionID,
      "open_session_id": openSessionID, "kind": kind.rawValue,
    ]
    if let decisionID { payload["decision_id"] = decisionID }
    return [Self.userInfoKey: payload]
  }

  /// The payload as strings, for the Mac's notification center.
  public var context: [String: String] {
    var context = [
      "server_url": serverURL, "session_id": sessionID, "open_session_id": openSessionID,
      "kind": kind.rawValue,
    ]
    context["decision_id"] = decisionID
    return context
  }

  /// Reads ``context``.
  public init(context: [String: String]) throws(SupervisionError) {
    var payload: [String: Any] = context
    payload["version"] = Self.version
    try self.init(userInfo: [Self.userInfoKey: payload])
  }

  /// Reads a payload written by ``userInfo`` or sent by a server.
  public init(userInfo: [AnyHashable: Any]) throws(SupervisionError) {
    guard let payload = userInfo[Self.userInfoKey] as? [String: Any] else {
      throw .malformedPayload("no omnigent payload")
    }
    guard payload["version"] as? Int == Self.version else {
      throw .malformedPayload("unsupported version")
    }
    guard let serverURL = payload["server_url"] as? String, URL(string: serverURL) != nil else {
      throw .malformedPayload("no server_url")
    }
    guard let rawKind = payload["kind"] as? String, let kind = SupervisionKind(rawValue: rawKind)
    else { throw .malformedPayload("unknown kind") }
    let sessionID = try Self.identifier(payload["session_id"], field: "session_id")
    let openSessionID: String? =
      if let raw = payload["open_session_id"] {
        try Self.identifier(raw, field: "open_session_id")
      } else {
        nil
      }
    let decisionID: String? =
      if let raw = payload["decision_id"] {
        try Self.identifier(raw, field: "decision_id")
      } else {
        nil
      }
    self.init(
      serverURL: serverURL, sessionID: sessionID, openSessionID: openSessionID,
      decisionID: decisionID, kind: kind)
  }

  private static func identifier(_ value: Any?, field: String) throws(SupervisionError) -> String {
    guard let value = value as? String, !value.isEmpty, value.count <= maximumIdentifierLength,
      value.unicodeScalars.allSatisfy(isIdentifierScalar)
    else { throw .malformedPayload("invalid \(field)") }
    return value
  }

  private static func isIdentifierScalar(_ scalar: Unicode.Scalar) -> Bool {
    scalar.isASCII
      && (CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_")
  }
}

/// What a supervision notification shows.
nonisolated public struct SupervisionContent: Hashable, Sendable {
  static let maximumTitleLength = 80

  /// Request identifier; a newer notification for the same request replaces the older one.
  public var identifier: String
  /// Groups a session's notifications (a sub-agent's go with its parent).
  public var threadIdentifier: String
  /// The session title.
  public var title: String
  /// A fixed line for the kind.
  public var body: String
  /// The actions offered.
  public var category: SupervisionCategory
  /// Routing identifiers.
  public var payload: SupervisionPayload

  /// The notification for one pending decision.
  public static func decision(
    _ card: DecisionCard, serverURL: String, sessionID: String, openSessionID: String,
    sessionTitle: String?
  ) -> Self {
    let category = SupervisionCategory.of(card)
    let kind: SupervisionKind = if case .approval = card.kind { .approval } else { .question }
    let body =
      switch category {
      case .approval, .approvalWithReply: "Waiting for your approval"
      case .question: "Has a question for you"
      case .update: "Needs your input in Omnigent"
      }
    return Self(
      identifier: "\(serverURL)/d/\(card.id)",
      threadIdentifier: thread(serverURL: serverURL, sessionID: openSessionID),
      title: title(sessionTitle), body: body, category: category,
      payload: SupervisionPayload(
        serverURL: serverURL, sessionID: sessionID, openSessionID: openSessionID,
        decisionID: card.id, kind: kind))
  }

  /// The notification for a turn that finished or failed.
  public static func turnEnded(
    _ kind: SupervisionKind, serverURL: String, sessionID: String, sessionTitle: String?
  ) -> Self {
    Self(
      identifier: "\(serverURL)/c/\(sessionID)/turn",
      threadIdentifier: thread(serverURL: serverURL, sessionID: sessionID),
      title: title(sessionTitle),
      body: kind == .failed ? "Stopped with an error" : "Finished and ready for you",
      category: .update,
      payload: SupervisionPayload(
        serverURL: serverURL, sessionID: sessionID, decisionID: nil, kind: kind))
  }

  /// Tells the user an action from a notification did not happen.
  public static func failure(
    _ error: SupervisionError, payload: SupervisionPayload, sessionTitle: String?
  ) -> Self {
    Self(
      identifier: "\(payload.serverURL)/c/\(payload.sessionID)/failure",
      threadIdentifier: thread(serverURL: payload.serverURL, sessionID: payload.openSessionID),
      title: title(sessionTitle), body: error.message, category: .update,
      payload: SupervisionPayload(
        serverURL: payload.serverURL, sessionID: payload.sessionID,
        openSessionID: payload.openSessionID, decisionID: nil, kind: payload.kind))
  }

  static func thread(serverURL: String, sessionID: String) -> String {
    "\(serverURL)/c/\(sessionID)"
  }

  static func title(_ sessionTitle: String?) -> String {
    let trimmed = sessionTitle?.trimmed ?? ""
    guard !trimmed.isEmpty else { return "Omnigent" }
    guard trimmed.count > maximumTitleLength else { return trimmed }
    return String(trimmed.prefix(maximumTitleLength - 1)) + "\u{2026}"
  }
}

/// Why a notification action or a supervision notification failed.
nonisolated public enum SupervisionError: Error, Hashable, Sendable {
  case malformedPayload(String)
  case notConnected
  case requestGone
  case actionNotOffered
  case emptyReply
  case replyDoesNotMatch
  case needsApp
  case authenticationFailed
  case failed(String)

  /// For display in a follow-up notification. Never includes the request's text.
  public var message: String {
    switch self {
    case .malformedPayload: "This notification can't be answered. Open Omnigent instead."
    case .notConnected: "Not signed in to this server. Open Omnigent to answer."
    case .requestGone: "This request was already answered."
    case .actionNotOffered, .needsApp: "Open Omnigent to answer this request."
    case .emptyReply: "The reply was empty. Open Omnigent to answer."
    case .replyDoesNotMatch: "The reply didn't match an option. Open Omnigent to answer."
    case .authenticationFailed: "Not approved: authentication failed."
    case .failed(let message): "Couldn't answer: \(message)"
    }
  }
}

/// Turns a text reply into a decision answer.
nonisolated public enum SupervisionReply {
  /// The answer for `text` on `card`.
  public static func response(for card: DecisionCard, text: String) throws(SupervisionError)
    -> DecisionResponse
  {
    let reply = text.trimmed
    guard !reply.isEmpty else { throw .emptyReply }
    switch card.kind {
    case .approval:
      guard card.acceptsFeedback else { throw .actionNotOffered }
      return .declineWithFeedback(feedback: reply)
    case .choice(_, let options):
      if let option = options.first(where: {
        $0.compare(reply, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
      }) {
        return .answer(value: option)
      }
      if let number = Int(reply), options.indices.contains(number - 1) {
        return .answer(value: options[number - 1])
      }
      throw .replyDoesNotMatch
    case .form(let fields):
      guard let field = singleTextField(fields) else { throw .needsApp }
      return .form(values: [field.key: .text(value: reply)])
    case .externalPage, .unsupported:
      throw .needsApp
    }
  }

  static func singleTextField(_ fields: [FormField]) -> FormField? {
    guard fields.count == 1, let field = fields.first, field.kind == .text, !field.isSecret
    else { return nil }
    return field
  }
}

// MARK: - SupervisionActions

/// The core calls supervision needs: the decisions a session waits on now, and answering one.
public protocol SupervisionDecisionSource: AnyObject {
  var supervisedServerURL: String? { get }
  func pendingDecisions(sessionID: String) async throws(SupervisionError) -> [DecisionCard]
  func resolve(sessionID: String, decisionID: String, response: DecisionResponse)
    async throws(SupervisionError)
}

/// Runs a notification's Approve, Deny or Reply.
public enum SupervisionActionRouter {
  /// Performs `action` on the request `payload` names.
  @discardableResult
  public static func perform(
    _ action: SupervisionAction, text: String?, payload: SupervisionPayload,
    source: any SupervisionDecisionSource
  ) async throws(SupervisionError) -> DecisionResponse {
    guard let decisionID = payload.decisionID else { throw .actionNotOffered }
    guard let server = source.supervisedServerURL, ServerURLMatch.same(server, payload.serverURL)
    else { throw .notConnected }
    let cards = try await source.pendingDecisions(sessionID: payload.sessionID)
    guard let card = cards.first(where: { $0.id == decisionID && !$0.answered }) else {
      throw .requestGone
    }
    guard SupervisionCategory.of(card).actions.contains(action) else { throw .actionNotOffered }
    let response = try response(for: action, card: card, text: text)
    try await source.resolve(
      sessionID: payload.sessionID, decisionID: decisionID, response: response)
    return response
  }

  static func response(for action: SupervisionAction, card: DecisionCard, text: String?)
    throws(SupervisionError) -> DecisionResponse
  {
    switch action {
    case .approve: .approve
    case .deny: .decline
    case .reply: try SupervisionReply.response(for: card, text: text ?? "")
    }
  }
}

nonisolated enum ServerURLMatch {
  static func same(_ lhs: String, _ rhs: String) -> Bool { normalized(lhs) == normalized(rhs) }

  private static func normalized(_ url: String) -> String {
    var value = url.lowercased()
    while value.hasSuffix("/") { value.removeLast() }
    return value
  }
}

/// Requests already notified, so the live path and the background poll each notify a request once.
nonisolated public struct SupervisionLedger: Hashable, Sendable {
  /// Most entries kept.
  public static let capacity = 512
  /// Entries, oldest first.
  public private(set) var entries: [String]

  /// Creates a ledger.
  public init(entries: [String] = []) { self.entries = Array(entries.suffix(Self.capacity)) }

  /// Records `content` and reports whether it is new.
  public mutating func admit(_ content: SupervisionContent) -> Bool {
    let key = content.identifier
    guard !entries.contains(key) else { return false }
    entries.append(key)
    if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
    return true
  }

  /// Forgets `content`, for example after a failed post, so a later pass tries again.
  public mutating func forget(_ content: SupervisionContent) {
    entries.removeAll { $0 == content.identifier }
  }
}

/// Which supervision notifications the user wants (Settings › Notifications on iPhone and iPad).
@Observable
public final class SupervisionPreferences {
  static let prefix = "omnigent.supervision.notify."

  @ObservationIgnored private let defaults: UserDefaults
  private var enabled: [SupervisionKind: Bool]

  /// Reads the preferences. Every kind is on by default.
  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    var enabled: [SupervisionKind: Bool] = [:]
    for kind in SupervisionKind.allCases {
      enabled[kind] = defaults.object(forKey: Self.prefix + kind.rawValue) as? Bool ?? true
    }
    self.enabled = enabled
  }

  /// Whether `kind` notifies.
  public func isEnabled(_ kind: SupervisionKind) -> Bool { enabled[kind] ?? true }

  /// Turns `kind` on or off.
  public func set(_ kind: SupervisionKind, enabled isEnabled: Bool) {
    enabled[kind] = isEnabled
    defaults.set(isEnabled, forKey: Self.prefix + kind.rawValue)
  }
}

/// Builds the notifications for what needs the user on one server.
public enum SupervisionNotifier {
  /// One notification per request `sessionID` waits on, read fresh through the core.
  public static func decisions(
    in sessionID: String, openSessionID: String, sessionTitle: String?,
    source: any SupervisionDecisionSource, isEnabled: (SupervisionKind) -> Bool
  ) async throws(SupervisionError) -> [SupervisionContent] {
    guard let server = source.supervisedServerURL else { throw .notConnected }
    let cards = try await source.pendingDecisions(sessionID: sessionID)
    return cards.filter { !$0.answered }.map {
      SupervisionContent.decision(
        $0, serverURL: server, sessionID: sessionID, openSessionID: openSessionID,
        sessionTitle: sessionTitle)
    }
    .filter { isEnabled($0.payload.kind) }
  }
}

extension ConnectionStore: SupervisionDecisionSource {
  /// The canonical URL of the server.
  public var supervisedServerURL: String? { connectedServer?.baseUrl ?? discovery?.baseUrl }

  /// The decisions `sessionID` waits on now, through the core.
  public func pendingDecisions(sessionID: String) async throws(SupervisionError)
    -> [DecisionCard]
  {
    try await supervisionCall { try await $0.pendingDecisions(sessionId: sessionID) }
  }

  /// Answers `decisionID` through the core, which re-checks it first.
  public func resolve(sessionID: String, decisionID: String, response: DecisionResponse)
    async throws(SupervisionError)
  {
    try await supervisionCall {
      try await $0.resolveDecision(sessionId: sessionID, decisionId: decisionID, response: response)
    }
  }

  private func supervisionCall<Value>(
    _ body: (ClientCore) async throws -> Value
  ) async throws(SupervisionError) -> Value {
    guard let core else { throw .notConnected }
    do { return try await body(core) } catch { throw Self.supervisionError(error) }
  }

  static func supervisionError(_ error: any Error) -> SupervisionError {
    let error = coreError(error)
    if error.requiresSignIn { return .notConnected }
    if case .Session(.notConnected, _, _, _, _) = error { return .notConnected }
    return .failed(error.message)
  }
}
