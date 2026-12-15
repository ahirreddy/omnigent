import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Retains one anchored panel and releases its content on either programmatic or user dismissal.
final class WorkspacePopover: NSObject {
  private var onDismiss: (() -> Void)?
  #if os(macOS)
    private var panel: NSPopover?
  #else
    private weak var controller: UIViewController?
  #endif

  func present(
    _ view: NativeView, size: CGSize, from anchor: NativeView, dismiss: (() -> Void)? = nil
  ) {
    close()
    #if os(macOS)
      guard unsafe anchor.window != nil else { return }
      let content = NSViewController()
      view.frame = NSRect(origin: .zero, size: size)
      content.view = view
      content.preferredContentSize = size
      let popover = NSPopover()
      panel = popover
      onDismiss = dismiss
      popover.behavior = .transient
      popover.delegate = self
      popover.contentViewController = content
      popover.contentSize = size
      popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    #else
      guard let owner = anchor.containingController, owner.presentedViewController == nil else {
        return
      }
      let content = UIViewController()
      content.view.backgroundColor = .systemBackground
      content.view.addSubview(view)
      view.translatesAutoresizingMaskIntoConstraints = false
      let guide = content.view.safeAreaLayoutGuide
      NSLayoutConstraint.activate([
        view.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
        view.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
        view.topAnchor.constraint(equalTo: guide.topAnchor),
        view.bottomAnchor.constraint(equalTo: content.view.keyboardLayoutGuide.topAnchor),
      ])
      content.modalPresentationStyle = .popover
      content.preferredContentSize = size
      let popover = content.popoverPresentationController
      popover?.sourceView = anchor
      popover?.sourceRect = anchor.bounds
      popover?.delegate = self
      popover?.adaptiveSheetPresentationController.detents = [.medium(), .large()]
      controller = content
      onDismiss = dismiss
      owner.present(content, animated: WorkspaceTheme.animates)
    #endif
  }

  func close() {
    #if os(macOS)
      panel?.delegate = nil
      panel?.close()
      panel = nil
    #else
      controller?.dismiss(animated: WorkspaceTheme.animates)
      controller = nil
    #endif
    dismissed()
  }

  private func dismissed() {
    let done = onDismiss
    onDismiss = nil
    done?()
  }
}

#if os(macOS)
  extension WorkspacePopover: NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) {
      guard notification.object as? NSPopover === panel else { return }
      panel = nil
      dismissed()
    }
  }
#else
  extension WorkspacePopover: UIPopoverPresentationControllerDelegate {
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
      guard presentationController.presentedViewController === controller else { return }
      controller = nil
      dismissed()
    }
  }
#endif
