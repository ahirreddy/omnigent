import CoreImage
import CoreImage.CIFilterBuiltins
import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A scannable QR image for server pairing and mobile links.
public struct QRCodeTile: AuthContent {
  private let label: String
  private let image: CGImage?

  /// Creates a white QR tile.
  /// - Parameters:
  ///   - text: The payload to encode.
  ///   - label: The purpose announced by VoiceOver.
  public init(text: String, label: String) {
    self.label = label
    image = Self.render(text)
  }

  /// The QR code on a white tile, so it scans in dark mode too.
  public func render(in view: AuthView) { add(to: view) }

  fileprivate func add(to view: AuthView, limit: CGFloat? = nil) {
    let tile = view.row(
      "qr", make: { QRImage(frame: .zero) },
      height: { _, width in
        min(limit ?? width, width)
      })
    tile.show(image, label: label)
    tile.identify("pairing.qr-code")
  }

  /// The QR image for `text`, at one pixel per module; `nil` when Core Image can't encode it.
  /// - Parameter text: The text.
  /// - Returns: The image.
  static func render(_ text: String) -> CGImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(text.utf8)
    filter.correctionLevel = "M"
    guard let output = filter.outputImage else { return nil }
    return CIContext().createCGImage(output, from: output.extent)
  }
}

/// The code's modules stay crisp at any display scale, with a white border in every appearance.
private final class QRImage: NativeLayoutView {
  private let tile = NativeLayoutView(frame: .zero)
  private let code = CALayer()
  private let failure = NativeLabel("The code could not be drawn.")

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(tile)
    failure.textColor = .darkGray
    failure.align(.center)
    #if os(macOS)
      tile.wantsLayer = true
      tile.layer?.backgroundColor = NSColor.white.cgColor
      tile.layer?.cornerRadius = 12
      tile.layer?.addSublayer(code)
      setAccessibilityElement(true)
      setAccessibilityRole(.image)
    #else
      tile.backgroundColor = .white
      tile.layer.cornerRadius = 12
      tile.layer.addSublayer(code)
      isAccessibilityElement = true
      accessibilityTraits = .image
    #endif
    code.magnificationFilter = .nearest
    code.minificationFilter = .nearest
    tile.addSubview(failure)
  }

  func show(_ image: CGImage?, label: String) {
    code.contents = image
    failure.isHidden = image != nil
    let description = image == nil ? "The code could not be drawn." : label
    #if os(macOS)
      setAccessibilityLabel(description)
    #else
      accessibilityLabel = description
    #endif
  }

  override func arrange(in rect: CGRect) {
    let size = min(rect.width, rect.height)
    tile.place(x: (rect.width - size) / 2, y: 0, width: size, height: size)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    code.frame = tile.bounds.insetBy(dx: 12, dy: 12)
    CATransaction.commit()
    failure.place(in: code.frame)
  }
}

/// A pairing code for Settings › Phone.
public struct PairingQRCodeView: AuthContent {
  private let code: PairingCode

  /// Creates the view.
  /// - Parameter code: The code to show.
  public init(code: PairingCode) { self.code = code }

  /// The server pairing code.
  public func render(in view: AuthView) { add(to: view, limit: nil) }

  fileprivate func add(to view: AuthView, limit: CGFloat?) {
    QRCodeTile(
      text: code.text, label: "Pairing code for \(ServerIdentity.hostLabel(code.serverURL))"
    )
    .add(to: view, limit: limit)
  }
}

/// Server selection and phone pairing codes in Mac Settings.
public struct PairingSettingsView: AuthContent {
  private let sharingServer: String?
  private let isStarting: Bool
  private let sharing: ((String?) -> AuthPlatformView)?
  private let servers: [String]

  private final class Selection {
    var showDirectCode = false
    var selected: String?
  }

  /// Creates the pane with the most relevant servers first.
  public init(servers: [String]) {
    self.servers = servers
    sharingServer = nil
    isStarting = false
    sharing = nil
  }

  /// Creates the pane with app-owned Mac sharing controls for the selected server.
  public init(
    servers: [String], sharingServer: String?, isStarting: Bool,
    sharing: @escaping (String?) -> AuthPlatformView
  ) {
    self.servers = servers
    self.sharingServer = sharingServer
    self.isStarting = isStarting
    self.sharing = sharing
  }

  private var choices: [String] {
    guard let sharingServer, !servers.contains(sharingServer) else { return servers }
    return [sharingServer] + servers
  }

  /// Keeps the picked URL while it is available, locking the picker during sharing.
  public func render(in view: AuthView) {
    view.identify("pairing.settings")
    let state = view.state(Selection())
    let urls = choices
    if let sharingServer { state.selected = sharingServer }
    if state.selected.map({ !urls.contains($0) }) != false { state.selected = urls.first }
    if let selected = state.selected, let index = urls.firstIndex(of: selected) {
      view.label("pair-title", "Pair your iPhone", style: .headline)
      view.label("pair-server", "Server")
      view.picker(
        "pairing.server-picker", label: "Server", choices: urls.map(ServerIdentity.hostLabel),
        selected: index, enabled: !isStarting && sharingServer == nil
      ) { [weak view] index in
        state.selected = urls[index]
        view?.refresh()
      }
      if !isStarting && sharingServer == nil {
        if sharing != nil {
          view.action(
            AuthButton(
              title: "Connect directly with a separate sign-in", kind: .link,
              icon: state.showDirectCode ? "chevron.down" : "chevron.forward",
              identifier: "pairing.direct"
            ) { [weak view] in
              state.showDirectCode.toggle()
              view?.refresh()
            })
        }
        if sharing == nil || state.showDirectCode { showCode(for: selected, in: view) }
        if sharing == nil {
          view.label(
            "pair-footer", "Scan the direct code with your iPhone to sign in to this server.",
            style: .caption1, secondary: true)
        }
      }
    } else {
      view.label(
        "no-server", "Connect to a server first. Its pairing code shows here.",
        secondary: true
      ).identify("pairing.no-servers")
    }
    if let sharing {
      let controls = sharing(sharingServer ?? state.selected)
      view.embed(controls, key: "pairing.sharing")
    }
  }

  private func showCode(for url: String, in view: AuthView) {
    PairingQRCodeView(code: PairingCode(serverURL: url)).add(to: view, limit: 200)
    view.label("address", "Address")
    view.selectable("pairing.address", url, font: view.authFont(.body))
    if PairingCode.isLoopback(url) {
      view.label(
        "loopback",
        """
        This server is only reachable from this Mac. To use it from your phone, connect to it \
        through an address your phone can reach, such as a tunnel or your network name.
        """, secondary: true
      ).identify("pairing.loopback-warning")
    }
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

private extension AuthView {
  func embed(_ content: AuthPlatformView, key: String) {
    let slot = row(
      key, make: { NativeSlot(frame: .zero) },
      height: { _, width in
        if let inner = content as? AuthView { return inner.sizeThatFits(width: width).height }
        if let measuring = content as? any NativeMeasuring {
          return measuring.preferredSize(in: .init(width: width)).height
        }
        #if os(macOS)
          return max(content.fittingSize.height, content.intrinsicContentSize.height, 0)
        #else
          let size = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
          return content.systemLayoutSizeFitting(
            size, withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
          ).height
        #endif
      })
    slot.content = content
  }

  func confirmPairing(
    cancel: @escaping @MainActor () -> Void, connect: @escaping @MainActor () -> Void
  ) {
    buttons([
      AuthButton(title: "Cancel", kind: .cancel, identifier: "pairing.cancel", action: cancel),
      AuthButton(title: "Connect", kind: .primary, identifier: "pairing.connect", action: connect),
    ])
  }
}

#if os(iOS)
  /// A camera-read Mac relay, held in memory until the user confirms or dismisses it.
  public struct ScannedPhoneRelay: Sendable {
    let host: String
    let serverURL: String
    let origin: String
    let install: @MainActor @Sendable () throws -> Void

    /// Creates the confirmation from a validated camera payload.
    public init(
      host: String, origin: String, serverURL: String,
      install: @escaping @MainActor @Sendable () throws -> Void
    ) {
      self.origin = origin
      self.host = host
      self.serverURL = serverURL
      self.install = install
    }

    func connect() throws { try install() }
  }

  /// A paired upstream and whether its Mac code must be scanned again.
  public struct PairedPhoneServer: Equatable, Identifiable, Sendable {
    /// Canonical upstream origin identifying this route.
    public let id: String
    /// Whether this origin needs a new Mac pairing code.
    public let needsScan: Bool

    /// Creates a row for the upstream origin.
    public init(origin: String, needsScan: Bool) {
      self.id = origin
      self.needsScan = needsScan
    }
  }

  /// Routes the server picker and Settings through the app's phone pairing store.
  public struct PhonePairingActions: Sendable {
    let readCameraCode: @MainActor @Sendable (String) throws -> ScannedPhoneRelay?
    let servers: [PairedPhoneServer]
    let disconnect: @MainActor @Sendable (String) -> Void
    let forget: @MainActor @Sendable (String) -> Void

    /// Creates actions using the current list of paired server origins.
    public init(
      servers: [PairedPhoneServer],
      readCameraCode: @escaping @MainActor @Sendable (String) throws -> ScannedPhoneRelay?,
      disconnect: @escaping @MainActor @Sendable (String) -> Void,
      forget: @escaping @MainActor @Sendable (String) -> Void
    ) {
      self.servers = servers
      self.readCameraCode = readCameraCode
      self.disconnect = disconnect
      self.forget = forget
    }
  }

  private struct PhoneRelayConfirmationView: AuthContent {
    let relay: ScannedPhoneRelay
    let cancel: @MainActor () -> Void
    let connect: @MainActor () -> Void

    func render(in view: AuthView) {
      view.heading(
        "Connect through this Mac?", icon: "laptopcomputer",
        subtitle: "Open the workspace using the account signed in on this Mac.")
      view.label("mac", "Mac", secondary: true)
      view.label("host", relay.host, style: .headline, gap: 4)
      view.label("server", "Server", secondary: true)
      view.label("origin", relay.origin, style: .headline, gap: 4)
      view.confirmPairing(cancel: cancel, connect: connect)
    }
  }

  /// Saved Mac relay routes, including ones that need a new camera scan.
  public struct PairedMacsSection: AuthContent {
    /// Creates the controls for this phone.
    public init() {}

    /// The paired origins and their actions.
    public func render(in view: AuthView) {
      guard let actions = view.options.phonePairingActions, !actions.servers.isEmpty else { return }
      view.label("paired", "Paired Mac connections", style: .headline)
      for server in actions.servers {
        let key = "paired.\(server.id)"
        view.label(key, server.id, style: .headline)
        if server.needsScan {
          view.label("\(key).scan", "Scan the Mac’s code to reconnect.", style: .caption1, gap: 6)
        } else {
          view.action(
            AuthButton(
              title: "Disconnect", kind: .link, label: "Disconnect \(server.id)",
              identifier: "\(key).disconnect"
            ) { actions.disconnect(server.id) }, gap: 6)
        }
        view.action(
          AuthButton(
            title: "Forget Pairing", kind: .destructive,
            label: "Forget pairing for \(server.id)",
            identifier: "\(key).forget"
          ) { actions.forget(server.id) }, gap: 6)
      }
    }
  }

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
      let field = view.textField(
        "pairing.paste-field", title: "Pairing code", content: .URL,
        prompt: "omnigent:pair?…")
      if field.value != state.pasted { field.value = state.pasted }
      let use: @MainActor () -> Void = { [weak view] in
        state.checkDirect(state.pasted, with: validator)
        view?.refresh()
      }
      field.changed = { [weak view] value in
        state.pasted = value
        view?.refresh()
      }
      field.submitted = use
      view.action(
        AuthButton(
          title: "Use Code", kind: .link,
          enabled: !state.pasted.trimmingCharacters(in: .whitespaces).isEmpty,
          identifier: "pairing.use-code", action: use))
    }
  }
#endif
