import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// What asking the session's host for its live sign-in found.
nonisolated public enum SignInOutcome: Hashable, Sendable {
  /// The sign-in page opened; `code` is the one-time code it asks for, when there is one.
  case opened(code: String?)
  /// The terminal no longer waits on a sign-in.
  case notPending
  /// The host could not be reached.
  case failed(String)
}

/// A pending sign-in's actions on its error card (the web's `error-remediation-actions`): open
/// the link the terminal shows now, fetched at click time because a saved one goes stale, then
/// copy its one-time code.
struct ErrorSignInActions {
  let rowID: String
  let openSignIn: @MainActor () async -> SignInOutcome
  static let pendingCodes: Set<String> = ["databricks_sign_in_pending"]

  func makeView(in context: NativeViewContext) -> NativeView {
    SignInPanel(model: self, context: context)
  }

  static func display(_ outcome: SignInOutcome, previousCode: String?) -> (String?, String?) {
    switch outcome {
    case .opened(let code):
      (code, nil)
    case .notPending:
      // A code fetched earlier belongs to a prompt that is gone.
      (nil, "No sign-in is pending in the terminal any more. Try sending your message again.")
    case .failed(let message):
      (previousCode, "Could not reach the host for a fresh link: \(message)")
    }
  }
}

/// The error card's sign-in link and fork, for the CLI transcript's error line, which shows
/// Retry on its own.
private final class SignInPanel: NativeSlot {
  private let model: ErrorSignInActions
  private let context: NativeViewContext
  private var request: Task<Void, Never>?
  private var code: String?
  private var note: String?

  init(model: ErrorSignInActions, context: NativeViewContext) {
    self.model = model
    self.context = context
    super.init(frame: .zero)
    refresh()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  isolated deinit { request?.cancel() }

  private func refresh() {
    let box = NativeStack(.vertical, spacing: Theme.Spacing.small)
    let line = FlowLayout(spacing: Theme.Spacing.small)
    let button = ContentAction(
      request == nil ? "Open Sign-In Link" : "Fetching Link…", symbol: "arrow.up.forward.square",
      in: context
    ) { [weak self] in
      self?.fetch()
    }
    button.isEnabled = request == nil && context.isEnabled
    line.addSubview(button.named("error-sign-in-\(model.rowID)"))
    if let code {
      line.addSubview(
        contentCopy(code, label: "Copy Code \(code)", showsLabel: true, in: context).named(
          "error-sign-in-code-\(model.rowID)"))
    }
    box.append(line)
    if let note {
      box.append(
        contentLabel(note, font: context.font(.callout), color: .secondaryText).named(
          "error-sign-in-note-\(model.rowID)"))
    }
    content = box
  }

  private func fetch() {
    guard request == nil else { return }
    note = nil
    request = Task { [weak self, model] in
      let outcome = await model.openSignIn()
      guard let self, !Task.isCancelled else { return }
      self.request = nil
      (self.code, self.note) = ErrorSignInActions.display(outcome, previousCode: self.code)
      self.refresh()
    }
    refresh()
  }
}

struct ErrorRecoveryLinks {
  let row: Row
  let activity: Activity

  func makeView(in context: NativeViewContext) -> NativeView {
    let actions = context.conversationActions
    let code = activity.detail("code")
    let stack = FlowLayout(spacing: Theme.Spacing.small)
    if let open = actions.openSignIn, ErrorSignInActions.pendingCodes.contains(code ?? "") {
      stack.addSubview(ErrorSignInActions(rowID: row.id, openSignIn: open).makeView(in: context))
    }
    if let label = ErrorRowView.forkLabel(code: code), let fork = actions.forkToRecover {
      let elsewhere = ErrorRowView.isWorkspaceMissing(activity)
      stack.addSubview(
        ContentAction(label, symbol: elsewhere ? "folder" : "arrow.triangle.branch", in: context) {
          fork(elsewhere)
        }.named("error-fork-\(row.id)"))
    }
    return stack
  }
}
