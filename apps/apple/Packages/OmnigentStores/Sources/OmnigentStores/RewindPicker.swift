public import Foundation
public import Observation
public import OmnigentCoreFFI

/// The `/rewind` picker of a Claude session (the web's `RewindPicker`).
@Observable
public final class RewindPicker: Identifiable {
  /// Where reading the prompts stands.
  public enum Phase: Equatable, Sendable {
    case loading
    case loaded
    case failed(String)
  }

  /// Where reading older prompts stands.
  public enum OlderPhase: Equatable, Sendable {
    case idle
    case loading
    case failed(String)
  }

  /// This opening of the picker, so a sheet shows it once.
  public let id = UUID()
  /// The first batch.
  public private(set) var phase = Phase.loading
  /// The prompts read so far, newest first.
  public private(set) var prompts: [RewindPrompt] = []
  /// Where older prompts continue; `nil` once none remain.
  public private(set) var olderCursor: String?
  /// The older batch.
  public private(set) var older = OlderPhase.idle

  let sessionID: String
  private let core: ClientCore

  init(sessionID: String, core: ClientCore) {
    self.sessionID = sessionID
    self.core = core
  }

  /// Reads the newest prompts.
  public func load() async {
    phase = .loading
    phase = (await fetchPage(after: nil)).map(Phase.failed) ?? .loaded
  }

  /// Reads the next older batch, once the first is listed; one at a time.
  public func loadOlder() async {
    guard phase == .loaded, let cursor = olderCursor, older != .loading else { return }
    older = .loading
    if let message = await fetchPage(after: cursor) { older = .failed(message) }
  }

  private func fetchPage(after cursor: String?) async -> String? {
    do {
      let page = try await core.rewindPrompts(sessionId: sessionID, after: cursor)
      prompts = cursor == nil ? page.prompts : prompts + page.prompts
      olderCursor = page.olderCursor
      older = .idle
      return nil
    } catch {
      return coreError(error).message
    }
  }
}

/// What a rewind left for the caller.
public struct RewindOutcome: Equatable, Sendable {
  /// The new session, holding the history before the prompt, with the prompt in its composer.
  public var sessionID: String
  /// What did not come back with the prompt; `nil` when everything did.
  public var warning: String?
}

extension ComposerStore {
  /// Closes the `/rewind` picker without rewinding.
  public func dismissRewindPicker() { rewindPicker = nil }

  /// Continues the conversation from just before `prompt` in a new session.
  public func rewind(to prompt: RewindPrompt) async -> RewindOutcome? {
    rewindPicker = nil
    let rewound: Rewound
    do {
      rewound = try await core.rewindSession(sessionId: sessionID, itemId: prompt.itemId)
    } catch {
      commandNotice = "Rewind failed: \(coreError(error).message)"
      return nil
    }
    do {
      let restored = try await core.restoreRewoundPrompt(rewound: rewound)
      return RewindOutcome(
        sessionID: rewound.sessionId,
        warning: Self.attachmentWarning(
          incomplete: rewound.attachmentsIncomplete,
          missing: restored.unrestored.map(\.filename)))
    } catch {
      if case .Session(.notConnected, _, _, _, _) = coreError(error) { return nil }
      // The new session exists; only its draft is missing.
      return RewindOutcome(
        sessionID: rewound.sessionId,
        warning: "The prompt could not be put back in the composer: \(coreError(error).message)")
    }
  }

  static func attachmentWarning(incomplete: Bool, missing: [String]) -> String? {
    guard incomplete || !missing.isEmpty else { return nil }
    let warning = "Some attachments couldn't be restored. Attach them again before sending."
    return missing.isEmpty ? warning : "\(warning) Missing: \(missing.joined(separator: ", "))."
  }
}
