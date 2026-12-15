public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Holds a native picker open while the provider refreshes its contents.
public final class PullRequestPopover: NSObject {
  #if os(macOS)
    private let popover = NSPopover()
  #else
    private weak var controller: UIViewController?
  #endif

  /// Whether the picker is currently presented.
  public var isShown: Bool {
    #if os(macOS)
      popover.isShown
    #else
      controller != nil
    #endif
  }

  /// Sets the preferred size as the picker content changes.
  public func resize(_ size: CGSize) {
    #if os(macOS)
      if popover.contentSize != size { popover.contentSize = size }
    #else
      controller?.preferredContentSize = size
    #endif
  }

  /// Dismisses the picker.
  public func close() {
    #if os(macOS)
      popover.close()
    #else
      controller?.dismiss(animated: false)
    #endif
  }

  /// Presents a picker anchored to a button, optionally keeping it compact on a phone.
  public func present(
    _ body: NativeView, size: CGSize, from button: NativeView, compact: Bool = false,
    in context: NativeViewContext
  ) {
    #if os(macOS)
      let controller = NSViewController()
      controller.view = body
      popover.contentViewController = controller
      popover.contentSize = size
      popover.behavior = .transient
      popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
    #else
      let controller = UIViewController()
      self.controller = controller
      controller.view = body
      body.backgroundColor = .systemBackground
      controller.modalPresentationStyle = .popover
      controller.preferredContentSize = size
      controller.popoverPresentationController?.sourceView = button
      controller.popoverPresentationController?.sourceRect = button.bounds
      if compact { controller.popoverPresentationController?.delegate = self }
      button.containingController?.present(controller, animated: !context.accessibilityReduceMotion)
    #endif
  }
}

#if os(iOS)
  extension PullRequestPopover: UIPopoverPresentationControllerDelegate {
    /// Keeps a compact picker in its popover when the available width changes.
    public func adaptivePresentationStyle(
      for controller: UIPresentationController,
      traitCollection: UITraitCollection
    ) -> UIModalPresentationStyle {
      .none
    }
  }
#endif
