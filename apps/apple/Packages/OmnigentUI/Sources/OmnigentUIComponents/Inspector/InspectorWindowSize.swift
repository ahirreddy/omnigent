#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// Keeps a chat's width when its workspace opens, up to the screen's usable width.
  struct InspectorWindowSize: NativeControlConfiguration {
    var isPresented: Bool
    var width: CGFloat
    var enabled: Bool

    typealias Coordinator = Void
    typealias Control = Probe
    func makeControl(context: Context) -> Probe { Probe() }

    func refresh(_ view: Probe, context: Context) {
      view.update(self)
    }

    final class Probe: NSView {
      private var presentation: InspectorWindowSize?
      private var growth: (width: CGFloat, shift: CGFloat)?
      private var pending: Task<Void, Never>?

      override func viewWillMove(toWindow next: NSWindow?) {
        if let window = unsafe self.window, next !== window {
          NotificationCenter.default.removeObserver(self, name: nil, object: window)
          restore(window)
          growth = nil
        }
        super.viewWillMove(toWindow: next)
      }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window = unsafe self.window else { return }
        for name in [NSWindow.didExitFullScreenNotification, NSWindow.didResizeNotification] {
          NotificationCenter.default.addObserver(
            self, selector: #selector(windowRestored), name: name, object: window)
        }
        schedule()
      }

      func update(_ next: InspectorWindowSize) {
        presentation = next
        schedule()
      }

      @objc private func windowRestored() {
        if growth != nil, presentation?.isPresented == false { schedule() }
      }

      private var needsResize: Bool {
        guard let presentation else { return false }
        if !presentation.isPresented { return growth != nil }
        return presentation.enabled && presentation.width > 0 && growth == nil
      }

      private func schedule() {
        guard pending == nil, needsResize else { return }
        pending = Task { @MainActor [weak self] in
          guard let self else { return }
          self.pending = nil
          self.apply()
        }
      }

      private func apply() {
        guard needsResize, let window = unsafe self.window, let presentation else { return }
        guard presentation.isPresented else {
          restore(window)
          return
        }
        guard let area = window.screen?.visibleFrame, canResize(window) else { return }
        var frame = window.frame
        let extra = min(presentation.width.rounded(), area.width - frame.width)
        guard extra > 0 else { return }
        frame.size.width += extra
        let moved = frame.maxX > area.maxX ? max(area.minX, area.maxX - frame.width) : frame.minX
        growth = (extra, moved - frame.minX)
        frame.origin.x = moved
        window.setFrame(frame, display: true)
      }

      private func restore(_ window: NSWindow) {
        guard let growth, let area = window.screen?.visibleFrame, canResize(window) else { return }
        self.growth = nil
        var frame = window.frame
        let minWidth = max(
          window.minSize.width,
          window.frameRect(forContentRect: CGRect(origin: .zero, size: window.contentMinSize)).width
        )
        frame.size.width = max(minWidth, frame.width - growth.width)
        if growth.shift != 0 {
          frame.origin.x = max(area.minX, min(frame.minX - growth.shift, area.maxX - frame.width))
        }
        window.setFrame(frame, display: true)
      }

      private func canResize(_ window: NSWindow) -> Bool {
        window.styleMask.contains(.resizable) && !window.styleMask.contains(.fullScreen)
          && !window.isZoomed
      }
    }
  }
#endif
