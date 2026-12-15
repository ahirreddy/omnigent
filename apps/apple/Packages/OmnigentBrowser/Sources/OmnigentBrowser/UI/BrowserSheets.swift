import OmnigentPlatform

#if os(macOS)
  import AppKit

  /// Wait for AppKit to remove a sheet before presenting a follow-up in the same window.
  private final class BrowserSheetWindow: NSWindow {
    var completed: (() -> Void)?
  }

#else
  import UIKit
#endif

/// Presentation belongs to the page's window, including when a settings sheet opens another editor.
enum BrowserSheets {
  static func present(
    _ content: BrowserPlatformView, from source: BrowserPlatformView, width: CGFloat,
    height: CGFloat, initialFocus: BrowserPlatformView? = nil
  ) {
    let controller = NativeViewController()
    controller.view = content
    present(
      controller, from: source, size: CGSize(width: width, height: height),
      initialFocus: initialFocus)
  }

  static func present(
    _ controller: NativeViewController, from source: BrowserPlatformView, size: CGSize,
    initialFocus: BrowserPlatformView? = nil
  ) {
    #if os(macOS)
      guard let window = source.window, window.attachedSheet == nil else { return }
      controller.view.frame.size = size
      let sheet = BrowserSheetWindow(contentViewController: controller)
      sheet.styleMask = [.titled, .resizable]
      sheet.isReleasedWhenClosed = false
      sheet.contentMinSize = CGSize(width: min(size.width, 360), height: min(size.height, 290))
      sheet.setContentSize(size)
      sheet.initialFirstResponder = initialFocus
      window.beginSheet(sheet) { _ in
        guard let completed = sheet.completed else { return }
        sheet.completed = nil
        // AppKit clears attachedSheet after returning from this completion.
        Task { @MainActor in completed() }
      }
    #else
      guard let presenter = presenter(of: source) else { return }
      controller.modalPresentationStyle = .formSheet
      controller.preferredContentSize = size
      presenter.present(controller, animated: true) { initialFocus?.becomeFirstResponder() }
    #endif
  }

  static func dismiss(from content: BrowserPlatformView, completion: (() -> Void)? = nil) {
    #if os(macOS)
      if let window = content.window, let parent = window.sheetParent {
        if let sheet = window as? BrowserSheetWindow {
          sheet.completed = completion
          parent.endSheet(sheet)
          return
        }
        parent.endSheet(window)
      }
      completion?()
    #else
      guard let controller = presenter(of: content), controller.presentingViewController != nil
      else {
        completion?()
        return
      }
      controller.dismiss(animated: true, completion: completion)
    #endif
  }

  #if os(iOS)
    static func presenter(of source: UIView) -> UIViewController? {
      var responder: UIResponder? = source
      while let current = responder {
        if let controller = current as? UIViewController { return controller }
        responder = current.next
      }
      return source.window?.rootViewController
    }
  #endif

  static func confirm(
    from source: BrowserPlatformView, title: String, message: String, destructive: String,
    perform: @escaping () -> Void
  ) {
    #if os(macOS)
      guard let window = source.window else { return }
      let alert = NSAlert()
      alert.messageText = title
      alert.informativeText = message
      alert.addButton(withTitle: destructive).hasDestructiveAction = true
      alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
      alert.beginSheetModal(for: window) { result in
        if result == .alertFirstButtonReturn { perform() }
      }
    #else
      let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: destructive, style: .destructive) { _ in perform() })
      alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
      presenter(of: source)?.present(alert, animated: true)
    #endif
  }
}

/// Common sizing and default/cancel shortcuts for browser sheets.
class BrowserSheetPanel: NativeLayoutView {
  let heading: BrowserLabel
  let done: BrowserButton
  let cancel = BrowserButton("Cancel")
  let issue = BrowserLabel.browserLabel("", lines: 0)
  var closed: (() -> Void)?

  init(title: String, action: String = "Done", cancelable: Bool = false) {
    heading = BrowserLabel.browserLabel(title, lines: 0)
    done = BrowserButton(action, style: .primary)
    super.init(frame: .zero)
    heading.font = .preferredFont(forTextStyle: .title2)
    issue.textColor = .systemRed
    issue.font = .preferredFont(forTextStyle: .callout)
    issue.isHidden = true
    cancel.isHidden = !cancelable
    cancel.pressed = { [weak self] in self?.dismissSheet() }
    done.pressed = { [weak self] in self?.dismissSheet() }
    #if os(macOS)
      cancel.keyEquivalent = "\u{1b}"
      done.keyEquivalent = "\r"
    #endif
    for child in [heading, issue, cancel, done] as [BrowserPlatformView] { addSubview(child) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func dismissSheet() {
    if let closed { closed() } else { BrowserSheets.dismiss(from: self) }
  }

  func showIssue(_ text: String?) {
    issue.browserText = text ?? ""
    issue.isHidden = text == nil
    requestLayout()
  }

  var controlHeight: CGFloat {
    #if os(macOS)
      30
    #else
      44
    #endif
  }

  /// Space between the heading and the row of actions.
  func placeSheet(in rect: CGRect, leading: BrowserPlatformView? = nil) -> CGRect {
    #if os(macOS)
      let frame = rect.insetBy(dx: 20, dy: 20)
    #else
      let frame = rect.inset(by: safeAreaInsets).insetBy(dx: 16, dy: 16)
    #endif
    let width = max(1, frame.width)
    let height = heading.isHidden ? 0 : heading.contentSizeThatFits(width: width).height
    heading.frame = CGRect(x: frame.minX, y: frame.minY, width: width, height: height)
    let bottom = frame.maxY - controlHeight
    let doneWidth = min(width, max(76, ceil(done.intrinsicContentSize.width) + 8))
    done.frame = CGRect(
      x: isLayoutRightToLeft ? frame.minX : frame.maxX - doneWidth, y: bottom,
      width: doneWidth, height: controlHeight)
    if !cancel.isHidden {
      let cancelWidth = max(76, ceil(cancel.intrinsicContentSize.width))
      cancel.frame = CGRect(
        x: isLayoutRightToLeft ? done.frame.maxX + 8 : done.frame.minX - 8 - cancelWidth,
        y: bottom, width: cancelWidth, height: controlHeight)
    }
    if let leading {
      let available = width - doneWidth - 8 - (cancel.isHidden ? 0 : cancel.frame.width + 8)
      let size = max(1, min(available, ceil(leading.intrinsicContentSize.width) + 4))
      leading.frame = CGRect(
        x: isLayoutRightToLeft ? frame.maxX - size : frame.minX, y: bottom,
        width: size, height: controlHeight)
    }
    let issueHeight =
      issue.isHidden ? 0 : min(frame.height / 4, issue.contentSizeThatFits(width: width).height) + 8
    issue.frame = CGRect(x: frame.minX, y: bottom - issueHeight, width: width, height: issueHeight)
    let top = heading.frame.maxY + (heading.isHidden ? 0 : 12)
    return CGRect(
      x: frame.minX, y: top, width: width, height: max(0, bottom - top - issueHeight - 12))
  }
}
