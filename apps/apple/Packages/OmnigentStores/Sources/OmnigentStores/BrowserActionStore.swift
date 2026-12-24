public import Foundation
public import Observation
public import OmnigentCoreFFI

/// Runs one agent browser action.
public protocol BrowserActionPerforming: AnyObject {
  func perform(_ request: BrowserActionRequest) async throws -> Data
}

extension BrowserActionRequest {
  /// The raw event object `{"type": "browser.action_request", "action_id", "action", "args"}`.
  public func eventJSON() throws -> Data {
    let args = try JSONSerialization.jsonObject(with: Data(argsJson.utf8))
    let event: [String: Any] = [
      "type": "browser.action_request", "action_id": actionId, "action": action, "args": args,
    ]
    return try JSONSerialization.data(withJSONObject: event, options: [.sortedKeys])
  }
}

private struct FailureResult: Encodable {
  var ok = false
  let error: String
}

/// Where one agent browser action stands.
public enum BrowserActionPhase: Equatable, Sendable {
  case unhandled
  case claiming
  case notClaimed
  case performing
  case posting
  case delivered(BrowserActionDelivery)
  case failed(CoreError)
}

/// One agent browser action and its progress.
public struct BrowserActionRecord: Identifiable, Equatable, Sendable {
  /// The action.
  public let request: BrowserActionRequest
  /// Where it stands.
  public internal(set) var phase: BrowserActionPhase
  /// The performer's failure, when it produced no result and `{ok: false}` was posted instead.
  public internal(set) var performerError: String?

  /// The server's action id.
  public var id: String { request.actionId }
}

/// Executes the server's `browser.action_request` events.
@Observable
public final class BrowserActionStore {
  /// Recent actions, oldest first (at most 50).
  public private(set) var actions: [BrowserActionRecord] = []
  /// The last failure, until ``dismissError()``.
  public private(set) var lastError: CoreError?
  /// Runs claimed actions.
  @ObservationIgnored public var performer: (any BrowserActionPerforming)?
  /// Answers the agent DevTools proxy's directory requests (`devtools.<op>`) about this browser.
  @ObservationIgnored public var devToolsPerformer: (any BrowserActionPerforming)?

  /// The action prefix of a DevTools directory request.
  public static let devToolsActionPrefix = "devtools."

  /// Reads the desktop's switch before an action, including one queued before a preference change.
  @ObservationIgnored public var advancedToolsEnabled: (@MainActor () -> Bool)?

  private let core: ClientCore

  init(core: ClientCore) { self.core = core }

  /// Clears ``lastError`` after the user has seen it.
  public func dismissError() { lastError = nil }

  /// Handles one request: claim, perform, post. Returns when it is finished.
  public func handle(_ request: BrowserActionRequest) async {
    let isDevTools = request.action.hasPrefix(Self.devToolsActionPrefix)
    guard let performer = isDevTools ? devToolsPerformer : self.performer else {
      if !isDevTools { record(request, .unhandled) }
      return
    }
    if !isDevTools { record(request, .claiming) }
    do {
      guard
        case .claimed(let token) = try await core.claimBrowserAction(
          sessionId: request.sessionId, actionId: request.actionId)
      else {
        update(request.actionId) { $0.phase = .notClaimed }
        return
      }
      update(request.actionId) { $0.phase = .performing }
      let resultJSON = try await performedJSON(of: request, performer: performer).get()
      update(request.actionId) { $0.phase = .posting }
      let delivery = try await core.postBrowserActionResult(
        sessionId: request.sessionId, actionId: request.actionId, claimToken: token,
        resultJson: resultJSON)
      update(request.actionId) { $0.phase = .delivered(delivery) }
    } catch {
      fail(request.actionId, coreError(error))
    }
  }

  private func performedJSON(
    of request: BrowserActionRequest, performer: any BrowserActionPerforming
  ) async -> Result<String, CoreError> {
    let result: Data
    do {
      if !request.action.hasPrefix(Self.devToolsActionPrefix), let advancedToolsEnabled,
        let refusal = try await core.browserRelayRefusal(
          sessionId: request.sessionId,
          action: request.action, argsJson: request.argsJson,
          advancedEnabled: advancedToolsEnabled())
      {
        return Self.failureJSON(FailureResult(error: refusal))
      }
      result = try await performer.perform(request)
    } catch {
      let message = "The browser could not run \(request.action): \(error)"
      update(request.actionId) { $0.performerError = message }
      return Self.failureJSON(FailureResult(error: message))
    }
    guard let resultJSON = String(bytes: result, encoding: .utf8) else {
      return .failure(.Decode(message: "The browser action result is not UTF-8 JSON."))
    }
    return .success(resultJSON)
  }

  static func failureJSON(_ failure: some Encodable) -> Result<String, CoreError> {
    do {
      // JSONEncoder always writes UTF-8.
      // swiftlint:disable:next optional_data_string_conversion
      return .success(String(decoding: try JSONEncoder().encode(failure), as: UTF8.self))
    } catch {
      return .failure(
        .InvalidState(message: "Could not encode the browser action failure: \(error)"))
    }
  }

  private func record(_ request: BrowserActionRequest, _ phase: BrowserActionPhase) {
    actions.append(BrowserActionRecord(request: request, phase: phase))
    if actions.count > 50 { actions.removeFirst(actions.count - 50) }
  }

  private func update(_ actionID: String, _ change: (inout BrowserActionRecord) -> Void) {
    guard let index = actions.lastIndex(where: { $0.id == actionID }) else { return }
    change(&actions[index])
  }

  private func fail(_ actionID: String, _ error: CoreError) {
    update(actionID) { $0.phase = .failed(error) }
    lastError = error
  }
}
