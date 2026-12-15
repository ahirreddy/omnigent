import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct ReplaceDraftPrompt {
  let isAsking: Bool
  let replace: (@MainActor () -> Void)?
  let keep: (@MainActor () -> Void)?

  @discardableResult
  func present(in context: NativeViewContext) -> Bool {
    guard isAsking, let replace else { return false }
    return context.confirm(
      "Replace your draft?",
      message:
        "The composer already has an unsent message. Editing this message replaces that text "
        + "and its attachments.", accept: "Replace draft", identifier: "replace-draft-confirm",
      cancel: "Keep draft", onCancel: { keep?() }, action: replace)
  }
}
