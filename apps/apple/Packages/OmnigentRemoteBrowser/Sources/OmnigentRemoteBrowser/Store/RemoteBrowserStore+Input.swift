import Foundation
import OmnigentBrowser
public import OmnigentCoreFFI

extension RemoteBrowserStore {
  // MARK: Edit

  /// Copies the page's selection to the local pasteboard (the text arrives asynchronously).
  public func copy() { edit(.copy) }

  /// Cuts the page's selection to the local pasteboard.
  public func cut() { edit(.cut) }

  /// Pastes the local pasteboard's text into the page.
  public func paste() {
    guard let text = pasteboard.read(), !text.isEmpty else {
      show("The pasteboard has no text to paste.")
      return
    }
    if isChrome {
      send(ImeInput(op: .commit, text: text, selection: nil, replacement: nil))
    } else {
      edit(.paste, text: text)
    }
  }

  /// Selects everything in the focused field or the page.
  public func selectAll() { edit(.selectAll) }

  /// Sends an edit command when this client holds control.
  /// - Parameters:
  ///   - command: The command.
  ///   - text: The text, for paste.
  public func edit(_ command: RemoteEditOp, text: String? = nil) {
    guard canSendInput, let driver else { return }
    report { try driver.edit(op: command, text: text) }
  }

  /// The fixture driver, when the store plays one (tests).
  var fixtureDriver: FixtureRemoteBrowserDriver? { driver as? FixtureRemoteBrowserDriver }

  /// Whether the edit commands are available: in control of a host that has them.
  public var canEdit: Bool { canSendInput && capabilities.edit }

  // MARK: Input

  /// Sends a pointer event when this client holds control.
  /// - Parameter input: The event.
  public func send(_ input: MouseInput) {
    guard canSendInput, let driver else { return }
    report { try driver.mouse(input: input) }
  }

  /// Sends a key event when this client holds control.
  /// - Parameter input: The event.
  public func send(_ input: KeyInput) {
    guard canSendInput, let driver else { return }
    report { try driver.key(input: input) }
  }

  /// Sends an input-method operation when this client holds control.
  /// - Parameter input: The operation.
  public func send(_ input: ImeInput) {
    guard canSendInput, let driver else { return }
    if isChrome {
      // The runner accepts committed text only. Native IMEs can finish without insertText.
      switch input.op {
      case .setComposition:
        composition = input.text
        return
      case .finish:
        guard let text = composition else { return }
        composition = nil
        send(ImeInput(op: .commit, text: text, selection: nil, replacement: nil))
        return
      case .cancel:
        composition = nil
        return
      case .commit:
        composition = nil
      }
    }
    report { try driver.ime(input: input) }
  }

  /// Sends a touch point when this client holds control.
  /// - Parameter input: The touch.
  public func send(_ input: TouchInput) {
    guard canSendInput, let driver else { return }
    report { try driver.touch(input: input) }
  }

  /// Loads what was typed in the address field: a URL, or a search.
  /// - Parameter text: The field's text.
  /// - Returns: Whether anything was loaded (empty text loads nothing).
  @discardableResult
  public func submitAddress(_ text: String) -> Bool {
    if isChrome && !canSendInput { return false }
    guard let input = BrowserOmnibox.interpret(text, searchEngine: searchEngine), let driver
    else { return false }
    report { try driver.nav(op: .navigate, url: input.url.absoluteString) }
    return true
  }

  /// Back, forward, reload or stop.
  /// - Parameter command: The command.
  public func navigate(_ command: NavOp) {
    guard let driver else { return }
    report { try driver.nav(op: command, url: nil) }
  }

  /// Takes control from the agent.
  public func takeControl() {
    driver?.takeControl()
  }

  /// Hands control back to the agent.
  public func releaseControl() {
    driver?.releaseControl()
  }
}
