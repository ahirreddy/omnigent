#if os(iOS)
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
      if let id = backward.first { return Camera(id: id, forward: false) }
      return forward.first.map { Camera(id: $0, forward: true) }
    }
  }
#endif
