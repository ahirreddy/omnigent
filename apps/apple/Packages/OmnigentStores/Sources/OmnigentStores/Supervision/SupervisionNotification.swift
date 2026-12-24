public import Foundation
public import Observation
public import OmnigentCoreFFI

/// What a supervision notification is about. Each kind has its own toggle in Settings.
nonisolated public enum SupervisionKind: String, CaseIterable, Hashable, Sendable {
  /// An agent asks to approve a tool call or change.
  case approval
  /// An agent asks a question (a choice or a form).
  case question
  /// A turn finished.
  case completed
  /// A turn failed.
  case failed
}

/// A notification category: which actions the notification offers.
nonisolated public enum SupervisionCategory: String, CaseIterable, Hashable, Sendable {
  /// Approve and Deny.
  case approval = "omnigent.approval"
  /// Approve, Deny and Reply, where Reply declines with feedback for the agent.
  case approvalWithReply = "omnigent.approval.reply"
  /// Reply, for a choice or a one-field text form.
  case question = "omnigent.question"
  /// No actions; tapping opens the session.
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
  /// - Parameter card: The pending decision.
  /// - Returns: The category.
  public static func of(_ card: DecisionCard) -> Self {
    switch card.kind {
    case .approval:
      return card.acceptsFeedback ? .approvalWithReply : .approval
    case .choice:
      return .question
    case .form(let fields):
      return SupervisionReply.singleTextField(fields) == nil ? .update : .question
    case .externalPage, .unsupported:
      // A page has to be opened and finished first, which a notification cannot do.
      return .update
    }
  }
}

/// A notification action button.
nonisolated public enum SupervisionAction: String, CaseIterable, Hashable, Sendable {
  /// Approve. The system requires device authentication first.
  case approve = "omnigent.approve"
  /// Deny.
  case deny = "omnigent.deny"
  /// Reply with text.
  case reply = "omnigent.reply"
}

/// What a supervision notification carries in `userInfo["omnigent"]`. Identifiers only: never a
/// command, path, message or URL to navigate to. The shape follows the push payload in
/// `docs/phone-supervision.md`, so local and remote notifications decode the same way.
nonisolated public struct SupervisionPayload: Hashable, Sendable {
  /// The `userInfo` key.
  public static let userInfoKey = "omnigent"
  /// The only version this client reads.
  public static let version = 1
  /// Longest identifier accepted.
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
  /// - Parameters:
  ///   - serverURL: The canonical server URL.
  ///   - sessionID: The session carrying the decision.
  ///   - openSessionID: The session to open on tap; `sessionID` when `nil`.
  ///   - decisionID: The decision, when there is one.
  ///   - kind: What happened.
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

  /// The payload as strings, for the Mac's notification center, which hands them back with
  /// the chosen action.
  public var context: [String: String] {
    var context = [
      "server_url": serverURL, "session_id": sessionID, "open_session_id": openSessionID,
      "kind": kind.rawValue,
    ]
    context["decision_id"] = decisionID
    return context
  }

  /// Reads ``context``.
  /// - Parameter context: The strings.
  /// - Throws: ``SupervisionError/malformedPayload(_:)``.
  public init(context: [String: String]) throws(SupervisionError) {
    var payload: [String: Any] = context
    payload["version"] = Self.version
    try self.init(userInfo: [Self.userInfoKey: payload])
  }

  /// Reads a payload written by ``userInfo`` or sent by a server.
  /// - Parameter userInfo: The notification's `userInfo`.
  /// - Throws: ``SupervisionError/malformedPayload(_:)`` naming the first problem.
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
    var openSessionID: String?
    if let value = payload["open_session_id"] {
      openSessionID = try Self.identifier(value, field: "open_session_id")
    }
    var decisionID: String?
    if let value = payload["decision_id"] {
      decisionID = try Self.identifier(value, field: "decision_id")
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

/// What a supervision notification shows. Titles only: the session's title and a fixed line
/// per kind, never the request's text, tool input, command or paths.
nonisolated public struct SupervisionContent: Hashable, Sendable {
  /// Longest title shown.
  static let maximumTitleLength = 80

  /// Request identifier; a newer notification for the same request replaces the older one. A
  /// decision's is the same whether it was read from the sub-agent or its parent.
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
  /// - Parameters:
  ///   - card: The decision, read fresh from the core.
  ///   - serverURL: The canonical server URL.
  ///   - sessionID: The session the card was read from.
  ///   - openSessionID: The session a tap opens (the parent of a sub-agent).
  ///   - sessionTitle: The title of `openSessionID`, when known.
  /// - Returns: The content.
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
  /// - Parameters:
  ///   - kind: ``SupervisionKind/completed`` or ``SupervisionKind/failed``.
  ///   - serverURL: The canonical server URL.
  ///   - sessionID: The session (the parent, for a rolled-up sub-agent).
  ///   - sessionTitle: Its title, when known.
  /// - Returns: The content.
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
  /// - Parameters:
  ///   - error: Why.
  ///   - payload: The notification acted on.
  ///   - sessionTitle: Its session's title, when known.
  /// - Returns: The content.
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
    let trimmed = sessionTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !trimmed.isEmpty else { return "Omnigent" }
    guard trimmed.count > maximumTitleLength else { return trimmed }
    return String(trimmed.prefix(maximumTitleLength - 1)) + "\u{2026}"
  }
}

/// Why a notification action or a supervision notification failed.
nonisolated public enum SupervisionError: Error, Hashable, Sendable {
  /// The notification's payload is not one this client reads.
  case malformedPayload(String)
  /// No signed-in connection to the notification's server.
  case notConnected
  /// The request was answered or withdrawn since the notification was shown.
  case requestGone
  /// The action does not fit the request (for example Approve on a question).
  case actionNotOffered
  /// An empty reply.
  case emptyReply
  /// The reply matches none of the request's options.
  case replyDoesNotMatch
  /// The request needs the app to answer.
  case needsApp
  /// Device authentication failed or was cancelled.
  case authenticationFailed
  /// The core or the server refused; the message is for display.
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
  /// The answer for `text` on `card`: feedback on an approval that takes it, an option of a
  /// choice (by its text, ignoring case, or its 1-based number), or the one field of a text
  /// form.
  /// - Parameters:
  ///   - card: The pending decision.
  ///   - text: What the user typed.
  /// - Returns: The answer.
  /// - Throws: ``SupervisionError`` when the text can't answer the card.
  public static func response(for card: DecisionCard, text: String) throws(SupervisionError)
    -> DecisionResponse
  {
    let reply = text.trimmingCharacters(in: .whitespacesAndNewlines)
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

  /// The form's only field when it takes free, non-secret text.
  static func singleTextField(_ fields: [FormField]) -> FormField? {
    guard fields.count == 1, let field = fields.first, field.kind == .text, !field.isSecret
    else { return nil }
    return field
  }
}

// MARK: - SupervisionActions

/// The core calls supervision needs: the decisions a session waits on now, and answering one.
/// ``ConnectionStore`` is the production source; tests use a fake.
public protocol SupervisionDecisionSource: AnyObject {
  /// The canonical URL of the signed-in server, or `nil` when not signed in.
  var supervisedServerURL: String? { get }
  /// The decisions `sessionID` waits on now, read fresh from the server.
  /// - Parameter sessionID: The session.
  /// - Returns: The pending cards.
  /// - Throws: ``SupervisionError``.
  func pendingDecisions(sessionID: String) async throws(SupervisionError) -> [DecisionCard]
  /// Answers `decisionID` through `sessionID`.
  /// - Parameters:
  ///   - sessionID: The session carrying the card.
  ///   - decisionID: The decision.
  ///   - response: The answer.
  /// - Throws: ``SupervisionError``.
  func resolve(sessionID: String, decisionID: String, response: DecisionResponse)
    async throws(SupervisionError)
}

/// Runs a notification's Approve, Deny or Reply. Before answering, it re-reads the session's
/// pending decisions through the core and acts only when the notified request is still pending
/// and still the kind of request the notification offered actions for. The core checks once more
/// before it writes.
public enum SupervisionActionRouter {
  /// Performs `action` on the request `payload` names.
  /// - Parameters:
  ///   - action: The button.
  ///   - text: The typed reply, for ``SupervisionAction/reply``.
  ///   - payload: The notification's payload.
  ///   - source: The connection to the payload's server.
  /// - Returns: The answer that was sent.
  /// - Throws: ``SupervisionError``; nothing was sent.
  @discardableResult
  public static func perform(
    _ action: SupervisionAction, text: String?, payload: SupervisionPayload,
    source: any SupervisionDecisionSource
  ) async throws(SupervisionError) -> DecisionResponse {
    guard let decisionID = payload.decisionID else { throw .actionNotOffered }
    guard let server = source.supervisedServerURL else { throw .notConnected }
    guard ServerURLMatch.same(server, payload.serverURL) else { throw .notConnected }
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
    case .approve: return .approve
    case .deny: return .decline
    case .reply: return try SupervisionReply.response(for: card, text: text ?? "")
    }
  }
}

/// Compares server URLs the way notifications store them.
nonisolated enum ServerURLMatch {
  static func same(_ lhs: String, _ rhs: String) -> Bool {
    normalized(lhs) == normalized(rhs)
  }

  private static func normalized(_ url: String) -> String {
    var value = url.lowercased()
    while value.hasSuffix("/") { value.removeLast() }
    return value
  }
}

/// Requests already notified, so the live path and the background poll each notify a request
/// once. Bounded; the oldest entries go first.
nonisolated public struct SupervisionLedger: Hashable, Sendable {
  /// Most entries kept.
  public static let capacity = 512
  /// Entries, oldest first.
  public private(set) var entries: [String]

  /// Creates a ledger.
  /// - Parameter entries: Saved entries, oldest first.
  public init(entries: [String] = []) {
    self.entries = Array(entries.suffix(Self.capacity))
  }

  /// Records `content` and reports whether it is new.
  /// - Parameter content: The notification about to be posted.
  /// - Returns: `false` when it was already notified.
  public mutating func admit(_ content: SupervisionContent) -> Bool {
    let key = content.identifier
    guard !entries.contains(key) else { return false }
    entries.append(key)
    if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
    return true
  }

  /// Forgets `content`, for example after a failed post, so a later pass tries again.
  /// - Parameter content: The notification.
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
  /// - Parameter defaults: Where they are kept.
  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    var enabled: [SupervisionKind: Bool] = [:]
    for kind in SupervisionKind.allCases {
      enabled[kind] = defaults.object(forKey: Self.prefix + kind.rawValue) as? Bool ?? true
    }
    self.enabled = enabled
  }

  /// Whether `kind` notifies.
  /// - Parameter kind: The kind.
  /// - Returns: Whether it is on.
  public func isEnabled(_ kind: SupervisionKind) -> Bool {
    enabled[kind] ?? true
  }

  /// Turns `kind` on or off.
  /// - Parameters:
  ///   - kind: The kind.
  ///   - isEnabled: Whether it notifies.
  public func set(_ kind: SupervisionKind, enabled isEnabled: Bool) {
    enabled[kind] = isEnabled
    defaults.set(isEnabled, forKey: Self.prefix + kind.rawValue)
  }
}

/// Builds the notifications for what needs the user on one server.
public enum SupervisionNotifier {
  /// One notification per request `sessionID` waits on, read fresh through the core, minus
  /// the kinds the user turned off.
  /// - Parameters:
  ///   - sessionID: The session to read (a sub-agent's or its parent's).
  ///   - openSessionID: The session a tap opens; its title is the notification's title.
  ///   - sessionTitle: That title, when known.
  ///   - source: The connection.
  ///   - isEnabled: Whether the user wants a kind (``SupervisionPreferences/isEnabled(_:)``).
  /// - Returns: The contents, in the server's order.
  /// - Throws: ``SupervisionError`` when the read fails.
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
  /// The canonical URL of the server: the signed-in one, or the discovered one while the
  /// phase catches up (the core still refuses calls that need a sign-in).
  public var supervisedServerURL: String? { connectedServer?.baseUrl ?? discovery?.baseUrl }

  /// The decisions `sessionID` waits on now, through the core.
  /// - Parameter sessionID: The session.
  /// - Returns: The pending cards.
  /// - Throws: ``SupervisionError``.
  public func pendingDecisions(sessionID: String) async throws(SupervisionError)
    -> [DecisionCard]
  {
    // The core reports a connection that is not signed in as `notConnected`.
    guard let core else { throw .notConnected }
    do {
      return try await core.pendingDecisions(sessionId: sessionID)
    } catch {
      throw Self.supervisionError(error)
    }
  }

  /// Answers `decisionID` through the core, which re-checks it first.
  /// - Parameters:
  ///   - sessionID: The session carrying the card.
  ///   - decisionID: The decision.
  ///   - response: The answer.
  /// - Throws: ``SupervisionError``.
  public func resolve(sessionID: String, decisionID: String, response: DecisionResponse)
    async throws(SupervisionError)
  {
    // The core reports a connection that is not signed in as `notConnected`.
    guard let core else { throw .notConnected }
    do {
      try await core.resolveDecision(
        sessionId: sessionID, decisionId: decisionID, response: response)
    } catch {
      throw Self.supervisionError(error)
    }
  }

  static func supervisionError(_ error: any Error) -> SupervisionError {
    let error = coreError(error)
    if error.requiresSignIn { return .notConnected }
    if case .Session(.notConnected, _, _, _, _) = error { return .notConnected }
    return .failed(error.message)
  }
}
