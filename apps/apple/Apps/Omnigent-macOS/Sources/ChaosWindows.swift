#if DEBUG
  import AppKit
  import OmnigentUIComponents

  @MainActor
  enum ChaosWindows {
    struct NoWindow: Error {}
    static let changes = 7
    static var visibleWindows: [NSWindow] {
      NSApp.windows.filter { $0.isVisible && $0.canBecomeKey }
    }
    static var activeWindow: NSWindow? { NSApp.keyWindow ?? visibleWindows.first }

    static func waitForWindow(maxAttempts: Int? = nil) async throws {
      var attempts = 0
      while activeWindow == nil {
        if let maxAttempts, attempts >= maxAttempts { throw NoWindow() }
        attempts += 1
        try await Task.sleep(for: .milliseconds(500))
      }
    }
    static func frames() -> String {
      NSApp.windows.filter(\.isVisible).map {
        let screen = $0.screen.map { "\($0.visibleFrame)" } ?? "none"
        return "\(ChaosLog.describe($0)) \($0.frame) min \($0.minSize) on \(screen)"
      }.joined(separator: "; ")
    }
    static func probeFrames() {
      _ = NotificationCenter.default.addObserver(
        forName: NSWindow.didResizeNotification, object: nil, queue: .main
      ) { note in
        guard let window = note.object as? NSWindow else { return }
        MainActor.assumeIsolated {
          LoopProbe.record("window frame \(window.windowNumber)", "\(window.frame)")
          ChaosLog.recordIfOversized(window)
        }
      }
    }
    static func change(_ window: NSWindow, choice: Int, look: Int, log: (String) -> Void) {
      switch choice {
      case 0:
        log("window minimize and restore")
        window.miniaturize(nil)
        ChaosInput.after(1) { window.deminiaturize(nil) }
      case 1:
        log("window zoom")
        window.zoom(nil)
      case 2:
        log("window full screen")
        window.toggleFullScreen(nil)
      case 3:
        log("window smallest")
        window.setFrame(
          CGRect(origin: window.frame.origin, size: smallestSize(of: window)), display: true)
      case 4:
        let looks: [NSAppearance.Name?] = [nil, .aqua, .darkAqua]
        let name = looks[look % looks.count]
        log("appearance \(name?.rawValue ?? "system")")
        NSApp.appearance = name.flatMap(NSAppearance.init(named:))
      case 5:
        log("window off screen and back")
        let frame = window.frame
        window.setFrameOrigin(CGPoint(x: -40_000, y: -40_000))
        ChaosInput.after(1) { window.setFrame(frame, display: true) }
      default:
        log("window new")
        ChaosInput.press(.shortcut("n"), [.command, .shift], in: window)
      }
    }
    static func smallestSize(of window: NSWindow) -> CGSize {
      let content = window.frameRect(
        forContentRect: CGRect(origin: .zero, size: window.contentMinSize)
      ).size
      let titleBar = window.frame.height - window.contentLayoutRect.height
      return CGSize(
        width: max(window.minSize.width, content.width, 100),
        height: max(window.minSize.height, content.height, titleBar + 40))
    }
    nonisolated static func sweepHeights(from start: CGFloat, to end: CGFloat, steps: Int)
      -> [CGFloat]
    {
      let count = max(1, steps)
      return (0...count).map { (start + (end - start) * CGFloat($0) / CGFloat(count)).rounded() }
    }
    static func sweep(_ window: NSWindow, width: CGFloat, heights: [CGFloat], pause: TimeInterval) {
      let top = window.frame.maxY
      for (index, height) in heights.enumerated() {
        ChaosInput.after(pause * Double(index)) {
          window.setFrame(
            CGRect(x: window.frame.minX, y: top - height, width: width, height: height),
            display: true)
        }
      }
    }
  }
#endif
