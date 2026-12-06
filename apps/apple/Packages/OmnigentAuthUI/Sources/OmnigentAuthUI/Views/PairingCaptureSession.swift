#if os(iOS)
  import AVFoundation
  import Foundation

  /// Capture inputs, outputs and delegate callbacks all run on the serial capture queue.
  /// Only the preview layer attaches to the session on the main actor, before capture starts.
  nonisolated final class PairingCaptureSession: NSObject, @unchecked Sendable,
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
        self.generation = generation
        lastCode = nil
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
        switch self {
        case .unavailable: "This camera is unavailable."
        case .noCodes: "This camera cannot scan QR codes."
        }
      }
    }
  }
#endif
