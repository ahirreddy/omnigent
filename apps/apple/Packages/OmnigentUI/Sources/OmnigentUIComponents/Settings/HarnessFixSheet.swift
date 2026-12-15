public import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The fix sheet for a harness on a host (the web's `HarnessFixDialog` beyond first setup).
public struct HarnessFixSheetState: Equatable, Sendable {
  /// What the sheet shows.
  public enum Phase: Equatable, Sendable {
    /// Before switching: who is signed in, and whether an account can be named.
    case confirmSwitch(account: String?, asksForEmail: Bool)
    /// In progress.
    case working(String)
    /// Enter `code` at `link` before `expiresAt`.
    case deviceCode(link: URL?, code: String, expiresAt: Date)
    /// Another sign-in is running on the host.
    case waitingForOtherSignIn
    /// Run `command` on the host, then check again.
    case runCommand(command: String, hint: String, stillNotReady: Bool)
    /// More setup is needed; Continue opens the setup sheet.
    case needsSetup(String)
    /// Failed.
    case failed(String)
    /// Done.
    case done(String)
  }

  /// The title.
  public var title: String
  /// The host's name.
  public var hostName: String
  /// What shows.
  public var phase: Phase
  /// A Check Again is in flight.
  public var isChecking: Bool

  /// Creates the state.
  public init(title: String, hostName: String, phase: Phase, isChecking: Bool = false) {
    self.title = title
    self.hostName = hostName
    self.phase = phase
    self.isChecking = isChecking
  }
}

/// What the fix sheet can do.
public struct HarnessFixActions {
  /// Sign out and switch, signing in as the optional email.
  public var confirmSwitch: @MainActor (String?) -> Void
  /// Check the harness again after running a command.
  public var checkAgain: @MainActor () -> Void
  /// Try the failed step again.
  public var retry: @MainActor () -> Void
  /// Continue in the setup sheet.
  public var continueSetup: @MainActor () -> Void
  /// Close; cancels a pending sign-in.
  public var close: @MainActor () -> Void

  /// Creates the actions.
  public init(
    confirmSwitch: @escaping @MainActor (String?) -> Void,
    checkAgain: @escaping @MainActor () -> Void, retry: @escaping @MainActor () -> Void,
    continueSetup: @escaping @MainActor () -> Void, close: @escaping @MainActor () -> Void
  ) {
    self.confirmSwitch = confirmSwitch
    self.checkAgain = checkAgain
    self.retry = retry
    self.continueSetup = continueSetup
    self.close = close
  }
}

/// Switches a harness's account, signs it in with a device code, updates it, or walks through a
/// sign-in command run on the host, with Check Again.
public struct HarnessFixSheet: SettingsContent {
  private let state: HarnessFixSheetState
  private let actions: HarnessFixActions

  /// Creates the sheet.
  public init(state: HarnessFixSheetState, actions: HarnessFixActions) {
    self.state = state
    self.actions = actions
  }

  /// Builds the repair form for a harness that needs attention.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    ContentFormHost(self) { input in
      let email = NativeValue.local("")
      let page = NativeStack(spacing: 14, insets: ContentInsets(16))
      page.identify("harness-fix-sheet")
      page.append(ObservedContent { context.formHeading(input.value.state.title) })
      let body = ObservedContent(
        reading: { input.value.state.phase },
        render: { _ in
          input.value.content(email, in: context)
        })
      page.append(NativeScrollPane(content: body), share: 1)
      page.append(ObservedContent { input.value.toolbar(email, in: context) })
      return page
    }
  }

  /// Applies the latest repair state without clearing the email field.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ContentFormHost<Self>)?.input.value = self
  }

  private func content(_ email: NativeValue<String>, in context: NativeViewContext) -> NativeView {
    let host = state.hostName
    var rows: [NativeView] = []
    switch state.phase {
    case .confirmSwitch(let account, let asksForEmail):
      return confirmation(account, asksForEmail: asksForEmail, email: email, in: context)
    case .working(let message):
      rows.append(LoadingCaptionView(title: message))
      rows.append(context.formDetail("This can take a few minutes."))
    case .deviceCode(let link, let code, let expiresAt):
      return HarnessDeviceCodeSection(link: link, code: code, expiresAt: expiresAt).makeView(
        in: context)
    case .waitingForOtherSignIn:
      rows.append(
        LoadingCaptionView(
          title: "Another sign-in is already in progress on \(host). Waiting for it to finish…"))
    case .runCommand(let command, let hint, let stillNotReady):
      rows.append(context.settingsCaption("Run this in a terminal on \(host), then come back."))
      rows.append(CopyCommandButton(command: command).makeView(in: context))
      rows.append(context.formDetail(hint))
      if stillNotReady {
        let label = context.settingsError("Still not signed in on \(host).")
        label.identify("harness-fix-still-not-ready")
        rows.append(label)
      }
    case .needsSetup(let message):
      rows.append(
        contentCaption(
          message, symbol: "exclamationmark.triangle", in: context, color: .systemOrange))
    case .failed(let message):
      rows.append(
        context.settingsCaption(
          "Nothing changed on \(host). Try again, or run setup in a terminal on that machine."))
      let failure = context.settingsError(message)
      failure.identify("harness-fix-error")
      rows.append(failure)
      rows.append(CopyCommandButton(command: "omni setup").makeView(in: context))
    case .done(let message):
      let label = contentCaption(
        message, symbol: "checkmark.circle.fill", in: context, color: .systemGreen)
      label.identify("harness-fix-done")
      rows.append(label)
    }
    return settingsGroup(in: context, rows: rows)
  }

  private func confirmation(
    _ account: String?, asksForEmail: Bool, email: NativeValue<String>,
    in context: NativeViewContext
  ) -> NativeView {
    let host = state.hostName
    var rows: [NativeView] = []
    rows.append(
      context.settingsCaption("\(host) is signed in as \(account ?? "the current account")."))
    let message =
      "Switching signs this machine out of that account. Every session on \(host) that uses this "
      + "harness will use the new account. Running sessions keep working until their token expires."
    rows.append(
      contentCaption(
        message, symbol: "exclamationmark.triangle", in: context, color: .systemOrange))
    if asksForEmail {
      rows.append(
        context.settingsField(
          "Account to sign in with (optional)",
          placeholder: "name@example.com", text: email, identifier: "harness-fix-email"))
    }
    return settingsGroup(in: context, rows: rows)
  }

  private func toolbar(_ email: NativeValue<String>, in context: NativeViewContext) -> NativeView {
    func close(_ title: String) -> ContentAction {
      let button = ContentAction(title, in: context, action: actions.close)
      #if os(macOS)
        button.keyEquivalent = "\u{1B}"
      #endif
      return button
    }
    switch state.phase {
    case .confirmSwitch:
      let change = ContentAction("Sign Out and Switch", in: context) {
        let address = email.value.trimmingCharacters(in: .whitespaces)
        actions.confirmSwitch(address.isEmpty ? nil : address)
      }
      change.identify("harness-fix-confirm-switch")
      return context.settingsActions([close("Cancel"), change])
    case .runCommand:
      let check = ContentAction(
        state.isChecking ? "Checking…" : "Check Again", in: context,
        action: actions.checkAgain)
      check.isEnabled = context.isEnabled && !state.isChecking
      check.identify("harness-fix-check-again")
      return context.settingsActions([close("Close"), check])
    case .needsSetup:
      let setup = ContentAction("Continue Setup…", in: context, action: actions.continueSetup)
      return context.settingsActions([close("Close"), setup])
    case .failed:
      let retry = ContentAction("Try Again", in: context, action: actions.retry)
      retry.identify("harness-fix-retry")
      return context.settingsActions([close("Close"), retry])
    case .done: return context.settingsActions([close("Done")])
    case .working, .deviceCode, .waitingForOtherSignIn:
      return context.settingsActions([close("Cancel")])
    }
  }
}

/// Device sign-in keeps the one-time code visible while the host waits for authorization.
struct HarnessDeviceCodeSection: SettingsContent {
  let link: URL?
  let code: String
  let expiresAt: Date

  func makeView(in context: NativeViewContext) -> NativeView {
    guard let link else {
      return context.settingsError("The host returned an invalid sign-in link.")
    }
    let open = ContentAction("Open Sign-In Page", symbol: "arrow.up.right.square", in: context) {
      context.openURL(link)
    }
    open.identify("harness-fix-open-link")
    let links = NativeStack(
      .horizontal, spacing: 10,
      views: [
        open, CopyValueButton(value: link.absoluteString, title: "Copy Link").makeView(in: context),
      ])
    let first = NativeStack(
      spacing: 8,
      views: [
        context.settingsCaption(
          "1. Open the ChatGPT sign-in page and choose the account for Codex."), links,
      ])
    let font = NativeFont.monospacedSystemFont(
      ofSize: context.font(.title2).pointSize, weight: .semibold)
    let label = contentLabel(code, font: font, selectable: true)
    label.identify("harness-fix-code")
    let copy = CopyValueButton(value: code, title: "Copy Code").makeView(in: context)
    let second = NativeStack(
      spacing: 8,
      views: [
        context.settingsCaption("2. Enter this one-time code when asked:"),
        ContentPair(label, copy),
      ])
    return settingsGroup(
      in: context, rows: [first, second, DeviceSignInTimer(expiresAt: expiresAt)])
  }

  /// `m:ss` until `date`, never negative.
  static func countdown(until date: Date, now: Date) -> String {
    // A server's expiry can be any 64-bit value, which needn't fit an `Int` once it is relative.
    let remaining = date.timeIntervalSince(now).rounded(.up)
    let seconds = remaining > 0 ? Int(min(remaining, TimeInterval(Int32.max))) : 0
    let remainder = seconds % 60
    return "\(seconds / 60):\(remainder < 10 ? "0" : "")\(remainder)"
  }
}

private final class DeviceSignInTimer: NativeSlot {
  private var task: Task<Void, Never>?

  init(expiresAt: Date) {
    let caption = LoadingCaptionView(title: "")
    super.init(frame: .zero)
    content = caption
    attachmentDidChange = { [weak self] attached in
      self?.task?.cancel()
      guard attached else { return }
      self?.task = Task {
        while !Task.isCancelled {
          let remaining = HarnessDeviceCodeSection.countdown(until: expiresAt, now: .now)
          caption.title = "Waiting for you to finish in the browser… Code expires in \(remaining)."
          if remaining == "0:00" { break }
          try? await Task.sleep(for: .seconds(1))
        }
      }
    }
  }

  deinit { task?.cancel() }
}

struct CopyValueButton: SettingsContent {
  let value: String
  let title: String

  func makeView(in context: NativeViewContext) -> NativeView {
    let copied = NativeValue.local(false)
    return ObservedContent(
      reading: { copied.value },
      render: { done in
        let button = ContentAction(
          done ? "Copied" : title, symbol: done ? "checkmark" : "doc.on.doc",
          in: context
        ) {
          Pasteboard.copy(value)
          copied.value = true
        }
        button.describeContent(title)
        return button
      })
  }
}
