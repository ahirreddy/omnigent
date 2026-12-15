import Foundation
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Both a session’s title bar and its transcript can export and report errors.
final class ConversationDialogs {
  private let exports = NativeObservation()
  private let alerts = NativeObservation()
  private var presenting = false

  func update(
    _ chat: ConversationContainer, kept: SessionChromeState? = nil,
    in context: NativeViewContext
  ) {
    let failures = kept?.failures ?? chat.failureList
    let sessionID = chat.conversation.sessionID
    exports.start {
      kept.map { $0.export } ?? chat.export
    } deliver: { document in
      guard let document else { return }
      if let kept { kept.export = nil } else { chat.export = nil }
      document.save("\(sessionID).jsonl", in: context) { result in
        TranscriptExport.finished(result) { failures.messages.append($0) }
      }
    }
    alerts.bind {
      failures.messages
    } update: { [weak self] _ in
      self?.present(failures, in: context)
    }
  }

  private func present(_ failures: ConversationFailures, in context: NativeViewContext) {
    guard !presenting, !failures.messages.isEmpty else { return }
    let shown = failures.messages
    presenting = context.acknowledge(
      "Something Went Wrong", message: shown.joined(separator: "\n")
    ) { [weak self] in
      self?.presenting = false
      if failures.messages.starts(with: shown) { failures.messages.removeFirst(shown.count) }
    }
  }

  func stop() {
    alerts.cancel()
    exports.cancel()
  }
}
