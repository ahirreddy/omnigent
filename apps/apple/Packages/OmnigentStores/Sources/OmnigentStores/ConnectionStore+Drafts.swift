public import Foundation
import OmnigentCoreFFI

/// Device preferences the core applies to its requests, under the web's local-storage keys.
public enum SessionPreferences {
  /// "Automatically name new sessions" (on by default): the server titles a new session in the
  /// background after its first message.
  public static let backgroundTitlesKey = "omnigent:background-session-titles"

  /// The stored value of ``backgroundTitlesKey``.
  /// - Parameter defaults: Where the Settings window writes it.
  /// - Returns: Whether automatic titles are on.
  public static func backgroundTitles(in defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: backgroundTitlesKey) as? Bool ?? true
  }
}

/// Drafts kept across launches, and the device preferences the core needs.
extension ConnectionStore {
  /// Keeps the original receipt handler when the user closes a tab during a send.
  func preservePendingComposer(_ sessionID: String) {
    if let composer = conversations[sessionID]?.composer, composer.needsSendReceipt {
      pendingComposers[sessionID] = composer
      composer.sendFinished = { [weak self, weak composer] in
        guard let self, let composer, !composer.needsSendReceipt,
          pendingComposers[sessionID] === composer
        else { return }
        pendingComposers.removeValue(forKey: sessionID)
      }
    }
  }

  /// Marks the sessions with a saved draft in the sidebar, for this account.
  func markSavedDrafts() {
    guard let archive = draftArchive, let account = connectedServer?.accountId else { return }
    if let failure = archive.lastError {
      record(scope: .connection, .InvalidState(message: failure))
    }
    for sessionID in archive.sessions(account: account) {
      sessionList.setDraft(sessionID, true)
    }
  }

  /// Restores `store`'s saved draft into an empty composer and keeps its later changes.
  func keepDraft(of store: ConversationStore) {
    let sessionID = store.sessionID
    store.composer.draftStored = { [weak self] draft in
      guard let self, let archive = draftArchive, let account = connectedServer?.accountId
      else { return }
      archive.record(draft, account: account, session: sessionID) { [weak self] message in
        self?.record(scope: .session(sessionId: sessionID), .InvalidState(message: message))
      }
    }
    guard let core, let account = connectedServer?.accountId,
      let saved = draftArchive?.draft(account: account, session: sessionID)
    else { return }
    do {
      // Other text the core already holds is newer than the file; the saved draft flattened
      // (a session reopened in this launch) gets its quote blocks back.
      let current = try core.composerText(sessionId: sessionID)
      if current.isEmpty || current == saved.message {
        store.composer.restore(saved)
      }
    } catch {
      record(scope: .session(sessionId: sessionID), coreError(error))
    }
  }

  /// Applies the automatic-titles preference to `core` now and whenever it changes.
  static func watchBackgroundTitles(_ core: ClientCore) -> Task<Void, Never> {
    watchBackgroundTitles(in: .standard) { [weak core] enabled in
      core?.setBackgroundSessionTitles(enabled: enabled)
    }
  }

  /// Hands `apply` the automatic-titles preference in `defaults` now and whenever it changes.
  /// - Parameters:
  ///   - defaults: Where the preference is stored.
  ///   - apply: Receives each new value.
  /// - Returns: The task watching for changes.
  static func watchBackgroundTitles(
    in defaults: UserDefaults, apply: @escaping @MainActor (Bool) -> Void
  ) -> Task<Void, Never> {
    var applied = SessionPreferences.backgroundTitles(in: defaults)
    apply(applied)
    return Task {
      for await _ in NotificationCenter.default.notifications(
        named: UserDefaults.didChangeNotification)
      {
        let enabled = SessionPreferences.backgroundTitles(in: defaults)
        guard enabled != applied else { continue }
        applied = enabled
        apply(enabled)
      }
    }
  }
}
