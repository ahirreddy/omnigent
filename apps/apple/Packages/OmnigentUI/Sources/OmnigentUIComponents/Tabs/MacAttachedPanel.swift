#if os(macOS)
  public import AppKit
  public import OmnigentPlatform

  /// Presents a native sheet on the window that contains this anchor.
  public struct MacAttachedPanel<Panel: NSPanel>: NativeControlConfiguration {
    /// Closes the sheet and runs the supplied action after dismissal.
    public typealias Dismiss = ((() -> Void)?) -> Void

    private let make: (@escaping Dismiss) -> Panel
    private let update: (Panel, NativeViewContext) -> Void
    private let dismissed: () -> Void

    /// Creates a presenter that updates its panel in the current environment.
    public init(
      make: @escaping (@escaping Dismiss) -> Panel,
      update: @escaping (Panel, NativeViewContext) -> Void, dismissed: @escaping () -> Void
    ) {
      self.make = make
      self.update = update
      self.dismissed = dismissed
    }

    /// The anchor manages its own panel without a separate coordinator.
    public typealias Coordinator = Void
    /// The view that locates the presenting window.
    public typealias Control = Anchor

    /// Creates the invisible anchor for the presenting window.
    public func makeControl(context: Context) -> Anchor {
      let anchor = Anchor()
      anchor.setAccessibilityElement(false)
      return anchor
    }

    /// Keeps the panel and its callbacks in sync with the current request.
    public func refresh(_ anchor: Anchor, context: Context) {
      anchor.show(self, in: context.environment)
    }

    /// Ends the sheet when its presenting view leaves the hierarchy.
    public static func releaseControl(_ anchor: Anchor, coordinator: ()) { anchor.stop() }

    /// Connects the native sheet to the window containing the presenter.
    public final class Anchor: NSView {
      private var request: MacAttachedPanel?
      private var environment = NativeViewContext()
      private var scheduled = false
      private var panel: Panel?
      private var afterDismiss: (() -> Void)?

      override public func hitTest(_ point: CGPoint) -> NSView? { nil }

      override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        schedule()
      }

      fileprivate func show(_ request: MacAttachedPanel, in environment: NativeViewContext) {
        self.request = request
        self.environment = environment
        if let panel { request.update(panel, environment) } else { schedule() }
      }

      private func schedule() {
        guard request != nil, panel == nil, !scheduled, unsafe window != nil else { return }
        scheduled = true
        MainRunLoop.perform { [weak self] in MainActor.assumeIsolated { self?.present() } }
      }

      private func present() {
        scheduled = false
        guard let request, panel == nil, let owner = unsafe window else { return }
        let panel = request.make { [weak self] action in
          self?.afterDismiss = action
          if let sheet = self?.panel { sheet.sheetParent?.endSheet(sheet) }
        }
        self.panel = panel
        request.update(panel, environment)
        owner.beginSheet(panel) { [weak self, weak panel] _ in
          guard let self, let panel, self.panel === panel else { return }
          let action = afterDismiss
          afterDismiss = nil
          self.panel = nil
          self.request?.dismissed()
          self.request = nil
          action?()
        }
      }

      fileprivate func stop() {
        request = nil
        afterDismiss = nil
        if let panel {
          self.panel = nil
          panel.sheetParent?.endSheet(panel)
        }
      }
    }
  }
#endif
