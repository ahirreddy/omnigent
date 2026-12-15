import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Popovers for the color palette and annotation editor. Only the latter adapts to a phone sheet.
final class BrowserDesignPopover: NSObject {
  #if os(macOS)
    private var popover: NSPopover?
    var isPresented: Bool { popover != nil }
  #else
    private var controller: UIViewController?
    var isPresented: Bool { controller != nil }
  #endif
  private var dismissed: (() -> Void)?

  func present(
    _ content: BrowserPlatformView, from source: BrowserPlatformView, anchor: CGRect, size: CGSize,
    above: Bool, focus: BrowserPlatformView? = nil, dismissed: (() -> Void)? = nil
  ) {
    guard !isPresented, source.window != nil else { return }
    self.dismissed = dismissed
    let controller = NativeViewController()
    content.frame = CGRect(origin: .zero, size: size)
    controller.view = content
    controller.preferredContentSize = size
    #if os(macOS)
      let popover = NSPopover()
      self.popover = popover
      popover.behavior = .transient
      popover.contentViewController = controller
      popover.delegate = self
      popover.show(relativeTo: anchor, of: source, preferredEdge: above ? .minY : .maxY)
      if let focus { content.window?.makeFirstResponder(focus) }
    #else
      guard let presenter = BrowserSheets.presenter(of: source) else { return }
      self.controller = controller
      if focus != nil && source.traitCollection.horizontalSizeClass == .compact {
        controller.modalPresentationStyle = .pageSheet
        controller.sheetPresentationController?.detents = [.medium()]
        controller.sheetPresentationController?.delegate = self
      } else {
        controller.modalPresentationStyle = .popover
        let popover = controller.popoverPresentationController
        popover?.sourceView = source
        popover?.sourceRect = anchor
        popover?.permittedArrowDirections = above ? .down : .up
        popover?.delegate = self
      }
      presenter.present(controller, animated: true) { focus?.becomeFirstResponder() }
    #endif
  }

  func reposition(_ anchor: CGRect) {
    #if os(macOS)
      if popover?.positioningRect != anchor { popover?.positioningRect = anchor }
    #else
      let popover = controller?.popoverPresentationController
      if popover?.sourceRect != anchor { popover?.sourceRect = anchor }
    #endif
  }

  func close() {
    dismissed = nil
    #if os(macOS)
      popover?.delegate = nil
      popover?.close()
      popover = nil
    #else
      controller?.dismiss(animated: true)
      controller = nil
    #endif
  }

  private func completed() {
    let action = dismissed
    dismissed = nil
    action?()
  }
}

#if os(macOS)
  extension BrowserDesignPopover: NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) {
      popover = nil
      completed()
    }
  }
#else
  extension BrowserDesignPopover: UIPopoverPresentationControllerDelegate,
    UISheetPresentationControllerDelegate
  {
    func adaptivePresentationStyle(for controller: UIPresentationController)
      -> UIModalPresentationStyle
    { .none }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
      guard presentationController.presentedViewController === controller else { return }
      controller = nil
      completed()
    }
  }
#endif
