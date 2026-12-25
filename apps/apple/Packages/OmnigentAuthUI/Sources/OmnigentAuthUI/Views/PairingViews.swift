import CoreImage
import CoreImage.CIFilterBuiltins
import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  import AVFoundation
  import AVKit
  import Foundation
  public import UIKit
#endif

/// A scannable QR image for server pairing and mobile links.
public struct QRCodeTile: AuthContent {
  private let label: String
  private let image: CGImage?
  /// Creates a white QR tile encoding `text` with an accessibility `label`.
  public init(text: String, label: String) { (self.label, image) = (label, Self.render(text)) }
  /// Renders the QR code on a white tile so it scans in dark mode too.
  public func render(in view: AuthView) { add(to: view) }
  fileprivate func add(to view: AuthView, limit: CGFloat? = nil) {
    let tile = view.row(
      "qr", height: { _, width in min(limit ?? width, width) }, make: { QRImage(frame: .zero) })
    tile.show(image, label: label)
    tile.identify("pairing.qr-code")
  }
  static func render(_ text: String) -> CGImage? {
    let filter = CIFilter.qrCodeGenerator()
    (filter.message, filter.correctionLevel) = (Data(text.utf8), "M")
    return filter.outputImage.flatMap { CIContext().createCGImage($0, from: $0.extent) }
  }
}

/// Keeps QR modules crisp at any display scale with a white border in every appearance.
private final class QRImage: NativeLayoutView {
  private let tile = NativeLayoutView(frame: .zero)
  private let code = CALayer()
  private let failure = NativeLabel("The code could not be drawn.")
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(tile)
    failure.textColor = .darkGray
    failure.align(.center)
    tile.setSurface(background: .white, cornerRadius: 12, continuous: false)
    #if os(macOS)
      tile.layer?.addSublayer(code)
    #else
      tile.layer.addSublayer(code)
    #endif
    configureAccessibility(role: .image, isElement: true)
    (code.magnificationFilter, code.minificationFilter) = (.nearest, .nearest)
    tile.addSubview(failure)
  }
  func show(_ image: CGImage?, label: String) {
    (code.contents, failure.isHidden) = (image, image != nil)
    configureAccessibility(label: image == nil ? "The code could not be drawn." : label)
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

/// A pairing code view for Settings › Phone.
public struct PairingQRCodeView: AuthContent {
  private let code: PairingCode
  /// Creates a QR code view for `code`.
  public init(code: PairingCode) { self.code = code }
  /// Displays the server pairing QR code.
  public func render(in view: AuthView) { add(to: view, limit: nil) }
  fileprivate func add(to view: AuthView, limit: CGFloat?) {
    QRCodeTile(
      text: code.text, label: "Pairing code for \(ServerIdentity.hostLabel(code.serverURL))"
    ).add(to: view, limit: limit)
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
    (self.servers, sharingServer, isStarting, sharing) = (servers, nil, false, nil)
  }
  /// Creates the pane with app-owned Mac sharing controls for the selected server.
  public init(
    servers: [String], sharingServer: String?, isStarting: Bool,
    sharing: @escaping (String?) -> AuthPlatformView
  ) {
    (self.servers, self.sharingServer, self.isStarting, self.sharing) = (
      servers, sharingServer, isStarting, sharing
    )
  }
  /// Keeps the picked URL while it is available, locking the picker during sharing.
  public func render(in view: AuthView) {
    view.identify("pairing.settings")
    let state = view.state(Selection())
    let urls = sharingServer.flatMap { servers.contains($0) ? nil : [$0] + servers } ?? servers
    if let sharingServer { state.selected = sharingServer }
    if state.selected.map({ !urls.contains($0) }) != false { state.selected = urls.first }
    if let selected = state.selected, let index = urls.firstIndex(of: selected) {
      view.label("pair-title", "Pair your iPhone", style: .headline)
      view.label("pair-server", "Server")
      let unlocked = !isStarting && sharingServer == nil
      view.picker(
        "pairing.server-picker", label: "Server", choices: urls.map(ServerIdentity.hostLabel),
        selected: index, enabled: unlocked
      ) { [weak view] index in
        state.selected = urls[index]
        view?.refresh()
      }
      if unlocked {
        if sharing != nil {
          view.action(
            AuthButton(
              "Connect directly with a separate sign-in", role: .link,
              icon: state.showDirectCode ? "chevron.down" : "chevron.forward", id: "pairing.direct",
              action: view.refreshing { state.showDirectCode.toggle() }))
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
        "no-server", "Connect to a server first. Its pairing code shows here.", secondary: true
      ).identify("pairing.no-servers")
    }
    if let sharing { view.embed(sharing(sharingServer ?? state.selected), key: "pairing.sharing") }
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

/// Confirmation screen shown before connecting to a scanned server URL.
public struct PairingConfirmationView: AuthContent {
  private let confirmation: PairingConfirmation
  private let connect: @MainActor () -> Void
  private let cancel: @MainActor () -> Void
  /// Creates the scanned-server confirmation screen.
  public init(
    confirmation: PairingConfirmation, connect: @escaping @MainActor () -> Void,
    cancel: @escaping @MainActor () -> Void
  ) { (self.confirmation, self.connect, self.cancel) = (confirmation, connect, cancel) }
  /// Displays the host, full URL, optional loopback warning, and confirmation actions.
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
    view.confirm(
      cancel: .cancel(id: "pairing.cancel", action: cancel), primary: "Connect",
      id: "pairing.connect", action: connect)
  }
}

extension AuthView {
  fileprivate func embed(_ content: AuthPlatformView, key: String) {
    let slot = row(
      key,
      height: { _, width in
        if let measuring = content as? any NativeMeasuring {
          return measuring.preferredSize(in: .init(width: width)).height
        }
        #if os(macOS)
          return max(content.fittingSize.height, content.intrinsicContentSize.height, 0)
        #else
          return content.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel
          ).height
        #endif
      },
      make: { NativeSlot(frame: .zero) }
    )
    slot.content = content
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
      (self.origin, self.host, self.serverURL, self.install) = (origin, host, serverURL, install)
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
    public init(origin: String, needsScan: Bool) { (id, self.needsScan) = (origin, needsScan) }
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
      (self.servers, self.readCameraCode, self.disconnect, self.forget) = (
        servers, readCameraCode, disconnect, forget
      )
    }
  }

  /// Saved Mac relay routes, including ones that need a new camera scan.
  public struct PairedMacsSection: AuthContent {
    /// Creates the paired Macs section.
    public init() {}
    /// Displays paired origins with disconnect and forget actions.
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
              "Disconnect", role: .link, label: "Disconnect \(server.id)", id: "\(key).disconnect"
            ) { actions.disconnect(server.id) }, gap: 6)
        }
        view.action(
          AuthButton(
            "Forget Pairing", role: .destructive, label: "Forget pairing for \(server.id)",
            id: "\(key).forget"
          ) { actions.forget(server.id) }, gap: 6)
      }
    }
  }

  /// Camera and paste-field sheet for scanning a Mac pairing code before connecting.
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
          (confirmation, problem) = (
            try PairingCode(parsing: text).confirmation(validator: validator), nil
          )
        } catch { problem = error.message }
      }
    }
    /// Creates the pairing scanner sheet.
    public init(validator: ServerURLValidator, connect: @escaping @MainActor (String) -> Void) {
      (self.validator, self.connect) = (validator, connect)
    }
    /// Displays a scanner or a confirmation before connecting.
    public func render(in view: AuthView) {
      let (state, dismiss) = (view.state(Scan()), view.options.dismiss)
      view.presentation = .sheet
      let close = AuthButton("Cancel", role: .link, id: "pairing.close") { dismiss?() }
      view.buttons([close], key: "close")
      view.label("scanner-title", "Scan Pairing Code", style: .headline, gap: 4)
      let reset = view.refreshing {
        (state.problem, state.relay, state.confirmation) = (nil, nil, nil)
      }
      if let relay = state.relay {
        view.heading(
          "Connect through this Mac?", icon: "laptopcomputer",
          subtitle: "Open the workspace using the account signed in on this Mac.")
        view.label("mac", "Mac", secondary: true)
        view.label("host", relay.host, style: .headline, gap: 4)
        view.label("server", "Server", secondary: true)
        view.label("origin", relay.origin, style: .headline, gap: 4)
        view.confirm(
          cancel: .cancel(id: "pairing.cancel", action: reset), primary: "Connect",
          id: "pairing.connect"
        ) { [weak view] in
          do {
            try relay.connect()
            dismiss?()
          } catch {
            state.problem = "The pairing could not be saved. Scan the Mac’s code again."
            view?.refresh()
          }
        }
      } else if let direct = state.confirmation {
        PairingConfirmationView(
          confirmation: direct,
          connect: {
            connect(direct.serverURL)
            dismiss?()
          }, cancel: reset
        ).render(in: view)
      } else {
        view.registerCancelKey(close.action)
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
            (state.relay, state.problem) = (scanned, nil)
          } else {
            state.checkDirect(text, with: validator)
          }
        } catch let rejection as ServerURLRejection where rejection == .unsupportedForMacSharing {
          state.problem = rejection.message
        } catch { state.problem = error.localizedDescription }
        view.refresh()
      }
      if let camera {
        _ = view.row(
          "injected-camera", height: { _, _ in 160 },
          make: { camera { [weak state] in state?.cameraCode?($0) } })
      } else {
        view.label(
          "directions",
          "On your Mac, open Omnigent Settings \u{203A} Phone and point the camera at the code.",
          secondary: true)
        let scanner = view.row(
          "camera", height: { _, _ in 320 }, make: { PairingCameraView(frame: .zero) })
        (scanner.onCode, scanner.layer.cornerRadius, scanner.clipsToBounds) = (
          state.cameraCode, 16, true
        )
        scanner.identify("pairing.camera")
      }
    }
    private func pasteField(in view: AuthView, state: Scan) {
      let field = view.textField(
        "pairing.paste-field", title: "Pairing code", content: .URL, prompt: "omnigent:pair?…")
      if field.value != state.pasted { field.value = state.pasted }
      let use = view.refreshing { state.checkDirect(state.pasted, with: validator) }
      field.changed = { [weak view] value in
        state.pasted = value
        view?.refresh()
      }
      field.submitted = use
      view.action(
        AuthButton(
          "Use Code", role: .link, enabled: !state.pasted.trimmedSpaces.isEmpty,
          id: "pairing.use-code", action: use))
    }
  }

  /// Camera identifiers are relative to the display that contains the scanner preview.
  struct PairingCameraDirections: Equatable {
    struct Camera: Equatable {
      let id: String
      let forward: Bool
    }
    var forward: [String] = []
    var backward: [String] = []
    var prefersForward = false
    var canSwitch: Bool { !forward.isEmpty && !backward.isEmpty }
    var camera: Camera? {
      if prefersForward, let id = forward.first { return Camera(id: id, forward: true) }
      return backward.first.map { Camera(id: $0, forward: false) }
        ?? forward.first.map { Camera(id: $0, forward: true) }
    }
  }

  private final class PairingCameraView: UIView {
    var onCode: ((String) -> Void)?
    private let preview = AVCaptureVideoPreviewLayer()
    private let flip = UIButton(type: .system)
    private let status = UILabel()
    private var directions = PairingCameraDirections()
    private var selected: PairingCameraDirections.Camera?
    private var directionCoordinator: NSObject?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?
    private var authorization: Task<Void, Never>?
    private var discoveryGeneration = 0
    private var visible = false
    private var generation = 0
    private lazy var capture = PairingCaptureSession { [weak self] generation, code in
      if let self, visible, self.generation == generation { onCode?(code) }
    }
    override init(frame: CGRect) {
      super.init(frame: frame)
      (backgroundColor, preview.videoGravity) = (.black, .resizeAspectFill)
      capture.attach(to: preview)
      layer.addSublayer(preview)
      (status.textColor, status.textAlignment, status.numberOfLines) = (.white, .center, 0)
      (status.font, status.adjustsFontForContentSizeCategory) = (
        .preferredFont(forTextStyle: .callout), true
      )
      var style = UIButton.Configuration.filled()
      (style.image, style.imagePadding) = (UIImage(systemName: "camera.rotate"), 6)
      (flip.configuration, flip.isHidden, flip.accessibilityIdentifier) = (
        style, true, "pairing.switch-camera"
      )
      flip.addAction(
        UIAction { [weak self] _ in
          self?.directions.prefersForward.toggle()
          self?.apply()
        }, for: .touchUpInside)
      for control in [status, flip] {
        control.translatesAutoresizingMaskIntoConstraints = false
        addSubview(control)
      }
      NSLayoutConstraint.activate([
        status.centerYAnchor.constraint(equalTo: centerYAnchor),
        status.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
        status.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
        flip.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
        flip.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
      ])
      for (name, selector) in [
        (UIApplication.didBecomeActiveNotification, #selector(checkCamera)),
        (UIApplication.didEnterBackgroundNotification, #selector(stop)),
      ] {
        NotificationCenter.default.addObserver(self, selector: selector, name: name, object: nil)
      }
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override func layoutSubviews() {
      super.layoutSubviews()
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      preview.frame = bounds
      CATransaction.commit()
    }
    override func didMoveToWindow() {
      super.didMoveToWindow()
      visible = window != nil
      if visible { checkCamera() } else { stop() }
    }
    @objc private func checkCamera() {
      guard visible, authorization == nil, directionCoordinator == nil, selected == nil else {
        return
      }
      status.text = "Starting camera…"
      switch AVCaptureDevice.authorizationStatus(for: .video) {
      case .authorized: discover()
      case .notDetermined:
        authorization = Task { [weak self] in
          let allowed = await AVCaptureDevice.requestAccess(for: .video)
          guard !Task.isCancelled, let self else { return }
          authorization = nil
          if allowed { discover() } else { showPermissionMessage() }
        }
      default: showPermissionMessage()
      }
    }
    private func showPermissionMessage() {
      status.text = "Allow camera access in Settings to scan a Mac pairing code."
    }
    private func discover() {
      if #available(iOS 27.1, *) {
        let observing = discoveryGeneration
        directionCoordinator = AVCaptureDeviceDirectionCoordinator(
          view: self,
          deviceTypes: [
            .builtInWideAngleCamera, .builtInOuterUltraWideCamera, .builtInInnerUltraWideCamera,
            .builtInUltraWideCamera,
          ]
        ) { [weak self] map in
          guard let self, visible, discoveryGeneration == observing else { return }
          update(
            forward: map.forwardFacingDeviceDescriptors.map(\.uniqueID),
            backward: map.backwardFacingDeviceDescriptors.map(\.uniqueID))
        }
      } else {
        let devices = AVCaptureDevice.DiscoverySession(
          deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified
        ).devices
        update(
          forward: devices.filter { $0.position == .front }.map(\.uniqueID),
          backward: devices.filter { $0.position == .back }.map(\.uniqueID))
      }
    }
    private func update(forward: [String], backward: [String]) {
      (directions.forward, directions.backward) = (forward, backward)
      apply()
    }
    private func apply() {
      let camera = directions.camera
      (flip.isHidden, flip.accessibilityValue) = (
        !directions.canSwitch, camera.map { $0.forward ? "Forward-facing" : "Backward-facing" }
      )
      flip.configuration?.title =
        camera?.forward == true ? "Use Backward Camera" : "Use Forward Camera"
      if camera == nil { status.text = "No camera is available." }
      guard selected != camera else { return }
      (selected, rotationObservation, rotation, preview.isHidden) = (camera, nil, nil, true)
      generation += 1
      if camera != nil { status.text = "Starting camera…" }
      capture.select(camera?.id, generation: generation) { [weak self] generation, problem in
        guard let self, self.generation == generation, let camera else { return }
        if let problem {
          status.text = problem
          return
        }
        if let device = AVCaptureDevice(uniqueID: camera.id) {
          orientPreview(device: device, forward: camera.forward)
        }
        (status.text, preview.isHidden) = (nil, false)
      }
    }
    private func orientPreview(device: AVCaptureDevice, forward: Bool) {
      if let connection = preview.connection, connection.isVideoMirroringSupported {
        (connection.automaticallyAdjustsVideoMirroring, connection.isVideoMirrored) = (
          false, forward
        )
      }
      let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: preview)
      rotation = coordinator
      setPreviewAngle()
      rotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview) {
        [weak self] _, _ in Task { @MainActor in self?.setPreviewAngle() }
      }
    }
    private func setPreviewAngle() {
      if let angle = rotation?.videoRotationAngleForHorizonLevelPreview,
        let connection = preview.connection, connection.isVideoRotationAngleSupported(angle)
      {
        connection.videoRotationAngle = angle
      }
    }
    @objc private func stop() {
      authorization?.cancel()
      (authorization, directionCoordinator) = (nil, nil)
      discoveryGeneration += 1
      update(forward: [], backward: [])
    }
  }

  /// Capture inputs, outputs and delegate callbacks all run on the serial capture queue.
  private nonisolated final class PairingCaptureSession: NSObject, @unchecked Sendable,
    AVCaptureMetadataOutputObjectsDelegate
  {
    private let queue = DispatchQueue(label: "ai.omnigent.pairing.camera")
    private let session = AVCaptureSession()
    private var output: AVCaptureMetadataOutput?
    private var generation = 0
    private var lastCode: String?
    private let read: @MainActor @Sendable (Int, String) -> Void
    init(read: @escaping @MainActor @Sendable (Int, String) -> Void) { self.read = read }
    @MainActor func attach(to preview: AVCaptureVideoPreviewLayer) { preview.session = session }
    func select(
      _ id: String?, generation: Int,
      ready: @escaping @MainActor @Sendable (Int, String?) -> Void
    ) {
      queue.async { [self] in
        (self.generation, lastCode) = (generation, nil)
        session.beginConfiguration()
        for input in session.inputs { session.removeInput(input) }
        if let output { session.removeOutput(output) }
        output = nil
        var problem: String?
        if let id {
          do { try configure(id) } catch { problem = error.localizedDescription }
        }
        session.commitConfiguration()
        if id != nil, problem == nil {
          if !session.isRunning { session.startRunning() }
          if !session.isRunning { problem = "The camera could not start." }
        } else if session.isRunning {
          session.stopRunning()
        }
        Task { @MainActor [problem] in ready(generation, problem) }
      }
    }
    private func configure(_ id: String) throws {
      guard let device = AVCaptureDevice(uniqueID: id) else { throw CameraError.unavailable }
      let input = try AVCaptureDeviceInput(device: device)
      guard session.canAddInput(input) else { throw CameraError.unavailable }
      session.addInput(input)
      let metadata = AVCaptureMetadataOutput()
      guard session.canAddOutput(metadata) else { throw CameraError.noCodes }
      session.addOutput(metadata)
      output = metadata
      guard metadata.availableMetadataObjectTypes.contains(.qr) else { throw CameraError.noCodes }
      metadata.metadataObjectTypes = [.qr]
      metadata.setMetadataObjectsDelegate(self, queue: queue)
    }
    func metadataOutput(
      _ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject],
      from connection: AVCaptureConnection
    ) {
      guard output === self.output else { return }
      let value = objects.lazy.compactMap {
        ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue
      }.first
      guard value != lastCode else { return }
      lastCode = value
      if let value { Task { @MainActor [generation, read] in read(generation, value) } }
    }
    private enum CameraError: LocalizedError {
      case unavailable, noCodes
      var errorDescription: String? {
        self == .unavailable ? "This camera is unavailable." : "This camera cannot scan QR codes."
      }
    }
  }
#endif
