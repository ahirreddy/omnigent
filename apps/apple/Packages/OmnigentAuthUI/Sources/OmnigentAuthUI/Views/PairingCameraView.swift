#if os(iOS)
  import AVFoundation
  import AVKit
  import UIKit

  final class PairingCameraView: UIView {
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
      guard let self, visible, self.generation == generation else { return }
      onCode?(code)
    }

    override init(frame: CGRect) {
      super.init(frame: frame)
      backgroundColor = .black
      preview.videoGravity = .resizeAspectFill
      capture.attach(to: preview)
      layer.addSublayer(preview)
      status.textColor = .white
      status.textAlignment = .center
      status.numberOfLines = 0
      status.font = .preferredFont(forTextStyle: .callout)
      status.adjustsFontForContentSizeCategory = true
      flip.configuration = .filled()
      flip.configuration?.image = UIImage(systemName: "camera.rotate")
      flip.configuration?.imagePadding = 6
      flip.isHidden = true
      flip.accessibilityIdentifier = "pairing.switch-camera"
      flip.addAction(UIAction { [weak self] _ in self?.switchCamera() }, for: .touchUpInside)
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
      let center = NotificationCenter.default
      center.addObserver(
        self, selector: #selector(checkCamera), name: UIApplication.didBecomeActiveNotification,
        object: nil)
      center.addObserver(
        self, selector: #selector(stop), name: UIApplication.didEnterBackgroundNotification,
        object: nil)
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

    func update(forward: [String], backward: [String]) {
      directions.forward = forward
      directions.backward = backward
      apply()
    }

    private func switchCamera() {
      directions.prefersForward.toggle()
      apply()
    }

    private func apply() {
      let camera = directions.camera
      flip.isHidden = !directions.canSwitch
      flip.accessibilityValue = camera.map { $0.forward ? "Forward-facing" : "Backward-facing" }
      flip.configuration?.title =
        camera?.forward == true ? "Use Backward Camera" : "Use Forward Camera"
      if camera == nil { status.text = "No camera is available." }
      guard selected != camera else { return }
      selected = camera
      generation += 1
      rotationObservation = nil
      rotation = nil
      preview.isHidden = true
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
        status.text = nil
        preview.isHidden = false
      }
    }

    private func orientPreview(device: AVCaptureDevice, forward: Bool) {
      if let connection = preview.connection, connection.isVideoMirroringSupported {
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = forward
      }
      let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: preview)
      rotation = coordinator
      setPreviewAngle()
      let angle = \AVCaptureDevice.RotationCoordinator.videoRotationAngleForHorizonLevelPreview
      rotationObservation = coordinator.observe(angle) { [weak self] _, _ in
        Task { @MainActor in self?.setPreviewAngle() }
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
      authorization = nil
      discoveryGeneration += 1
      directionCoordinator = nil
      update(forward: [], backward: [])
    }
  }
#endif
