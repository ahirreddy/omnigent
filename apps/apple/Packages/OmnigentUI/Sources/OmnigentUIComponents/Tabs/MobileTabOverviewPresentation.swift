#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// Presents the tab collection directly above the requesting workspace window.
  struct MobileTabOverviewPresentation: NativeControlConfiguration {
    let overview: TabGridOverview
    let fallback: TabPreviewCapture

    typealias Coordinator = Void
    typealias Control = Anchor
    func makeControl(context: Context) -> Anchor {
      let anchor = Anchor()
      anchor.isUserInteractionEnabled = false
      anchor.accessibilityElementsHidden = true
      return anchor
    }

    func refresh(_ anchor: Anchor, context: Context) {
      anchor.update(overview, environment: context.environment, fallback: fallback)
    }

    static func releaseControl(_ anchor: Anchor, coordinator: ()) { anchor.stop() }

    final class Anchor: UIView, UIAdaptivePresentationControllerDelegate {
      private var overview: TabGridOverview?
      private var environment = NativeViewContext()
      private var capture: TabPreviewCapture?
      private var grid: MobileTabOverviewController?
      private var scheduled = false

      func update(
        _ next: TabGridOverview, environment: NativeViewContext, fallback: TabPreviewCapture
      ) {
        overview = next
        self.environment = environment
        capture = environment.tabPreviewCapture
        self.environment.tabPreviewCapture = capture ?? fallback
        if let grid {
          configure(grid, for: next)
        } else {
          schedulePresentation()
        }
      }

      override func didMoveToWindow() {
        super.didMoveToWindow()
        schedulePresentation()
      }

      private func schedulePresentation() {
        guard !scheduled, grid == nil, overview != nil, window != nil else { return }
        scheduled = true
        MainRunLoop.perform { [weak self] in
          MainActor.assumeIsolated { self?.presentGrid() }
        }
      }

      private func presentGrid() {
        scheduled = false
        guard grid == nil, let overview, let window, window.rootViewController != nil else {
          return
        }
        if let selected = overview.state.selected {
          if let capture {
            capture.capture(selected.id)
          } else {
            environment.tabPreviewCapture?.captureOverview(selected, in: window)
          }
        }
        let controller = MobileTabOverviewController()
        controller.modalPresentationStyle = .overFullScreen
        configure(controller, for: overview)
        grid = controller
        // The collection animates its selected card between the two layouts.
        presentFromFront(controller, animated: false)
        controller.presentationController?.delegate = self
      }

      private func configure(
        _ controller: MobileTabOverviewController, for overview: TabGridOverview
      ) {
        controller.overrideUserInterfaceStyle = environment.colorScheme == .dark ? .dark : .light
        controller.show(overview, environment: environment)
        controller.view.tintColor = ThemeColor.controlTint.resolve(in: environment)
      }

      func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if presentationController.presentedViewController === grid { overview?.dismiss() }
      }

      func stop() {
        overview = nil
        if let grid, grid.presentingViewController != nil, !grid.isBeingDismissed {
          grid.dismiss(animated: false)
        }
        grid = nil
      }
    }
  }
#endif
