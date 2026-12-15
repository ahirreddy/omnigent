#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A pairing code for Settings › Phone.
public struct PairingQRCodeView: AuthContent {
  private let code: PairingCode

  /// Creates the view.
  /// - Parameter code: The code to show.
  public init(code: PairingCode) { self.code = code }

  /// The server pairing code.
  public func render(in view: AuthView) { add(to: view, limit: nil) }

  func add(to view: AuthView, limit: CGFloat?) {
    QRCodeTile(
      text: code.text, label: "Pairing code for \(ServerIdentity.hostLabel(code.serverURL))"
    )
    .add(to: view, limit: limit)
  }
}

/// Asks before connecting to a scanned server: the host, prominently, and the full URL. A
/// pairing code is never trusted on its own.
public struct PairingConfirmationView: AuthContent {
  private let confirmation: PairingConfirmation
  private let connect: @MainActor () -> Void
  private let cancel: @MainActor () -> Void

  /// Creates the view.
  /// - Parameters:
  ///   - confirmation: The validated code.
  ///   - connect: Connects; the server then asks the user to sign in.
  ///   - cancel: Leaves without connecting.
  public init(
    confirmation: PairingConfirmation, connect: @escaping @MainActor () -> Void,
    cancel: @escaping @MainActor () -> Void
  ) {
    self.confirmation = confirmation
    self.connect = connect
    self.cancel = cancel
  }

  /// The confirmation.
  public func render(in view: AuthView) {
    view.heading(
      "Connect to this server?", icon: "qrcode.viewfinder",
      subtitle: "Only connect to servers you trust. You'll sign in next.")
    view.label("host", confirmation.host, style: .title3, weight: .semibold).identify(
      "pairing.host")
    view.selectable(
      "pairing.url", ServerText.escaped(confirmation.serverURL, limit: 200),
      font: view.authFont(.caption1))
    if confirmation.isLoopback {
      view.label(
        "loopback",
        "This address points to the device it is opened on, so it may not reach your computer.",
        secondary: true
      ).identify("pairing.loopback-warning")
    }
    view.confirmPairing(cancel: cancel, connect: connect)
  }
}

extension AuthView {
  func confirmPairing(cancel: @escaping () -> Void, connect: @escaping () -> Void) {
    buttons([
      AuthButton(title: "Cancel", kind: .cancel, identifier: "pairing.cancel", action: cancel),
      AuthButton(title: "Connect", kind: .primary, identifier: "pairing.connect", action: connect),
    ])
  }
}

#if os(iOS)
  /// Scans a pairing code from the Mac's Settings › Phone with the camera, then confirms the
  /// server before connecting. A direct pairing code can also be pasted.
  public struct PairingScannerSheet: AuthContent {
    private let validator: ServerURLValidator
    private let connect: @MainActor (String) -> Void
    var camera: ((@escaping @MainActor (String) -> Void) -> UIView)?

    private final class Scan {
      var relay: ScannedPhoneRelay?
      var confirmation: PairingConfirmation?
      var problem: String?
      var pasted = ""
      var cameraCode: ((String) -> Void)?

      func checkDirect(_ text: String, with validator: ServerURLValidator) {
        do {
          confirmation = try PairingCode(parsing: text).confirmation(validator: validator)
          problem = nil
        } catch {
          problem = error.message
        }
      }
    }

    /// Creates the sheet.
    /// - Parameters:
    ///   - validator: The core's URL check.
    ///   - connect: Connects to the confirmed, normalized server URL.
    public init(validator: ServerURLValidator, connect: @escaping @MainActor (String) -> Void) {
      self.validator = validator
      self.connect = connect
    }

    /// Displays a scanner or a confirmation before connecting.
    public func render(in view: AuthView) {
      let state = view.state(Scan())
      let dismiss = view.options.dismiss
      view.presentation = .sheet
      let close = AuthButton(title: "Cancel", kind: .link, identifier: "pairing.close") {
        dismiss?()
      }
      view.buttons([close], key: "close")
      view.label("scanner-title", "Scan Pairing Code", style: .headline, gap: 4)
      let reset: @MainActor () -> Void = { [weak view] in
        state.problem = nil
        state.relay = nil
        state.confirmation = nil
        view?.refresh()
      }
      if let relay = state.relay {
        PhoneRelayConfirmationView(relay: relay, cancel: reset) { [weak view] in
          do {
            try relay.connect()
            dismiss?()
          } catch {
            state.problem = "The pairing could not be saved. Scan the Mac’s code again."
            view?.refresh()
          }
        }.render(in: view)
      } else if let direct = state.confirmation {
        PairingConfirmationView(
          confirmation: direct,
          connect: {
            connect(direct.serverURL)
            dismiss?()
          }, cancel: reset
        ).render(in: view)
      } else {
        view.cancelKey = close.action
        scanner(in: view, state: state)
        pasteField(in: view, state: state)
      }
      if let error = state.problem {
        let label = view.label("problem", error)
        label.textColor = .systemRed
        label.identify("pairing.error")
      }
      view.identify("pairing.scanner")
    }

    private func scanner(in view: AuthView, state: Scan) {
      state.cameraCode = { [weak view, weak state] text in
        guard let state, let view, state.relay == nil, state.confirmation == nil else { return }
        do {
          if let scanned = try view.options.phonePairingActions?.readCameraCode(text) {
            state.relay = scanned
            state.problem = nil
          } else {
            state.checkDirect(text, with: validator)
          }
        } catch let rejection as ServerURLRejection where rejection == .unsupportedForMacSharing {
          state.problem = ServerURLRejection.unsupportedForMacSharing.message
        } catch {
          state.problem = error.localizedDescription
        }
        view.refresh()
      }
      if let camera {
        _ = view.row(
          "injected-camera",
          make: {
            camera { [weak state] in state?.cameraCode?($0) }
          }, height: { _, _ in 160 })
      } else {
        view.label(
          "directions",
          "On your Mac, open Omnigent Settings \u{203A} Phone and point the camera at the code.",
          secondary: true)
        let scanner = view.row(
          "camera", make: { PairingCameraView(frame: .zero) }, height: { _, _ in 320 })
        scanner.onCode = state.cameraCode
        scanner.layer.cornerRadius = 16
        scanner.clipsToBounds = true
        scanner.identify("pairing.camera")
      }
    }

    private func pasteField(in view: AuthView, state: Scan) {
      let field = view.field(
        "pairing.paste-field", title: "Pairing code", content: .URL,
        prompt: "omnigent:pair?…")
      if field.text != state.pasted { field.text = state.pasted }
      let use: () -> Void = { [weak view] in
        state.checkDirect(state.pasted, with: validator)
        view?.refresh()
      }
      field.changed = { [weak view, weak field] in
        state.pasted = field?.value ?? ""
        view?.refresh()
      }
      field.submit = use
      view.action(
        AuthButton(
          title: "Use Code", kind: .link,
          enabled: !state.pasted.trimmingCharacters(in: .whitespaces).isEmpty,
          identifier: "pairing.use-code", action: use))
    }
  }

#endif
