#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
/// One button choice presented by ``NativeViewContext/choose(_:message:choices:animated:)``.
public struct NativeChoice {
  /// Visual and keyboard role for an alert choice.
  public nonisolated enum Role: Equatable, Sendable { case standard, cancel, destructive }
  /// Button title shown in the alert.
  public let title: String
  /// Semantic action role.
  public let role: Role
  /// Optional accessibility identifier.
  public let identifier: String?
  /// Main-actor handler invoked when chosen.
  public let perform: @MainActor () -> Void
  /// Creates an alert choice.
  public init(_ title: String, role: Role = .standard, identifier: String? = nil, perform: @escaping @MainActor () -> Void) {
    (self.title, self.role, self.identifier, self.perform) = (title, role, identifier, perform)
  }
}
extension NativeViewContext {
  #if os(macOS)
    private var sheetHostWindow: NSWindow? {
      if let window = unsafe presentationAnchor?.window, window.attachedSheet == nil { window } else { nil }
    }
  #else
    private var modalPresenter: UIViewController? {
      guard let anchor = presentationAnchor, let window = anchor.window,
        let presenter = anchor.containingController ?? window.rootViewController,
        presenter.presentedViewController == nil, !presenter.isBeingDismissed else { return nil }
      return presenter
    }
  #endif
  /// Presents a multi-button alert in the originating window.
  @discardableResult
  public func choose(_ title: String, message: String? = nil, choices: [NativeChoice], animated: Bool = true) -> Bool {
    guard !choices.isEmpty else { return false }
    return presentAlert(title, message: message, choices: choices, animated: animated)
  }
  #if os(macOS)
    private func presentAlert(_ title: String, message: String?, choices: [NativeChoice], animated: Bool) -> Bool {
      guard let window = sheetHostWindow else { return false }
      let alert = NSAlert()
      alert.messageText = title
      if let message { alert.informativeText = message }
      for choice in choices {
        let button = alert.addButton(withTitle: choice.title)
        if choice.role == .destructive { button.hasDestructiveAction = true }
        if choice.role == .cancel { button.keyEquivalent = "\u{1b}" }
        if let identifier = choice.identifier { button.identify(identifier) }
      }
      alert.beginSheetModal(for: window) { response in
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        if choices.indices.contains(index) { choices[index].perform() }
        else { choices.first { $0.role == .cancel }?.perform() }
      }
      return true
    }
  #else
    private func presentAlert(_ title: String, message: String?, choices: [NativeChoice], animated: Bool) -> Bool {
      guard let presenter = modalPresenter else { return false }
      let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
      for choice in choices {
        let style: UIAlertAction.Style = switch choice.role {
        case .standard: .default
        case .cancel: .cancel
        case .destructive: .destructive
        }
        let action = UIAlertAction(title: choice.title, style: style) { _ in choice.perform() }
        action.accessibilityIdentifier = choice.identifier
        alert.addAction(action)
      }
      presenter.present(alert, animated: animated)
      return true
    }
  #endif
  /// Enables or disables interactive closing of the active presented sheet.
  public func setInteractiveDismissDisabled(_ disabled: Bool) {
    #if os(macOS)
      guard let panel = unsafe presentationAnchor?.window as? ContentPanel else { return }
      panel.blocksDismissal = disabled
      panel.standardWindowButton(.closeButton)?.isEnabled = !disabled
    #else
      guard let controller = presentationAnchor?.containingController else { return }
      (controller.navigationController ?? controller).isModalInPresentation = disabled
      if controller is SheetContentController { controller.navigationItem.rightBarButtonItem?.isEnabled = !disabled }
    #endif
  }
  /// Presents a single-button OK acknowledgment alert.
  @discardableResult
  public func acknowledge(_ title: String, message: String, onDismiss: @escaping @MainActor () -> Void = {}) -> Bool {
    confirm(title, message: message, accept: nil, cancel: String(localized: "OK"), onCancel: onDismiss, action: onDismiss)
  }
  /// Presents a confirmation alert in the originating window.
  @discardableResult
  public func confirm(
    _ title: String, message: String, accept: String?, identifier: String? = nil,
    destructive: Bool = false, cancel: String = String(localized: "Cancel"),
    onCancel: @escaping @MainActor () -> Void = {}, action: @escaping @MainActor () -> Void
  ) -> Bool {
    #if os(macOS)
      guard let window = sheetHostWindow else { return false }
      let alert = NSAlert()
      (alert.messageText, alert.informativeText) = (title, message)
      alert.addButton(withTitle: cancel).keyEquivalent = "\r"
      if let accept {
        let confirmButton = alert.addButton(withTitle: accept)
        confirmButton.hasDestructiveAction = destructive
        confirmButton.identify(identifier)
      }
      alert.beginSheetModal(for: window) { response in if response == .alertSecondButtonReturn { action() } else { onCancel() } }
      return true
    #else
      var choices = [NativeChoice(cancel, role: .cancel, perform: onCancel)]
      if let accept { choices.append(NativeChoice(accept, role: destructive ? .destructive : .standard, identifier: identifier, perform: action)) }
      return choose(title, message: message, choices: choices)
    #endif
  }
  /// Presents a modal sheet in the originating window and returns its dismissal handle.
  @discardableResult
  public func presentSheet(
    _ title: String, size: CGSize = CGSize(width: 580, height: 540), fullScreen: Bool = false,
    showsDone: Bool = true, onDismiss: @escaping @MainActor () -> Void = {},
    content: @MainActor (NativeViewContext) -> NativeView
  ) -> NativeSheet? {
    let handle = NativeSheet(onDismiss: onDismiss)
    var environment = self
    environment.dismiss = { [weak handle] in handle?.dismiss() }
    #if os(macOS)
      guard let parent = sheetHostWindow else { return nil }
      let panel = ContentPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
      (panel.isReleasedWhenClosed, panel.title, panel.presentation) = (false, title, handle)
      let root = panel.installRoot(size: size)
      handle.close = { [weak parent, weak panel] in if let parent, let panel, panel.sheetParent === parent { parent.endSheet(panel) } }
      environment.presentationAnchor = root
      let body = content(environment)
      root.addSubview(showsDone ? panel.wrappingWithFooter(body) : body)
      parent.beginSheet(panel) { [handle] _ in handle.finish() }
    #else
      guard let presenter = modalPresenter else { return nil }
      let controller = SheetContentController()
      (controller.title, controller.showsDone, controller.presentation) = (title, showsDone, handle)
      let navigation = UINavigationController(rootViewController: controller)
      (navigation.isNavigationBarHidden, navigation.modalPresentationStyle, navigation.preferredContentSize) = (
        !showsDone && title.isEmpty, fullScreen ? .fullScreen : .formSheet, size)
      controller.loadViewIfNeeded()
      handle.close = { [weak navigation, weak handle] in navigation?.dismiss(animated: true) { handle?.finish() } }
      environment.presentationAnchor = controller.body
      controller.body.addSubview(content(environment))
      navigation.presentationController?.delegate = controller
      presenter.present(navigation, animated: true)
    #endif
    return handle
  }
}
@MainActor private func take<Value>(_ slot: inout Value?) -> Value? {
  defer { slot = nil }
  return slot
}
/// Handle controlling dismissal of a sheet presented via ``NativeViewContext/presentSheet``.
@MainActor public final class NativeSheet {
  fileprivate var close: (@MainActor () -> Void)?
  private var completion: (@MainActor () -> Void)?
  fileprivate init(onDismiss: @escaping @MainActor () -> Void) { completion = onDismiss }
  /// Initiates dismissal at most once.
  public func dismiss() { take(&close)?() }
  fileprivate func finish() {
    close = nil
    take(&completion)?()
  }
}
#if os(macOS)
  private final class ContentPanel: NSPanel {
    var presentation: NativeSheet?
    weak var doneButton: NSButton?
    var blocksDismissal = false { didSet { doneButton?.isEnabled = !blocksDismissal } }
    func installRoot(size: CGSize) -> NativeLayoutView {
      let (container, root) = (NSViewController(), NativeLayoutView(frame: CGRect(origin: .zero, size: size)))
      (container.view, contentViewController) = (root, container)
      setContentSize(size)
      return root
    }
    func wrappingWithFooter(_ content: NSView) -> NSView {
      let stack = NativeStack(.vertical)
      let footer = NativeStack(.horizontal, insets: .init(horizontal: 16, vertical: 12), alignment: .center)
      let done = NSButton(title: String(localized: "Done"), target: self, action: #selector(NSWindow.performClose(_:)))
      (done.bezelStyle, done.isEnabled, doneButton) = (.rounded, !blocksDismissal, done)
      done.identify("sheet-done")
      footer.appendSpace()
      footer.append(done)
      stack.append(content, share: 1)
      stack.append(footer)
      return stack
    }
    override func cancelOperation(_ sender: Any?) {
      guard !blocksDismissal else { return }
      // A field editor can send cancelOperation before AppKit checks key equivalents.
      var pending = contentView.map { [$0] } ?? []
      while let view = pending.popLast() {
        guard !view.isHidden, view.alphaValue > 0 else { continue }
        if let button = view as? NSButton, button.keyEquivalent == "\u{1b}", button.isEnabled {
          button.performClick(sender)
          return
        }
        pending.append(contentsOf: view.subviews.reversed())
      }
      presentation?.dismiss()
    }
    override func performClose(_ sender: Any?) {
      guard !blocksDismissal else { return }
      if sheetParent != nil { presentation?.dismiss() } else { super.performClose(sender) }
    }
  }
#else
  private final class SheetContentController: UIViewController, UIAdaptivePresentationControllerDelegate {
    let body = NativeLayoutView(frame: .zero)
    var showsDone = true
    var presentation: NativeSheet?
    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = .systemBackground
      view.addSubview(body)
      if showsDone {
        navigationItem.rightBarButtonItem = UIBarButtonItem(
          systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.presentation?.dismiss() })
      }
    }
    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      let safe = view.safeAreaLayoutGuide.layoutFrame
      let bottom = max(safe.minY, min(safe.maxY, view.keyboardLayoutGuide.layoutFrame.minY))
      body.place(x: safe.minX, y: safe.minY, width: safe.width, height: bottom - safe.minY)
    }
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { presentation?.finish() }
  }
#endif
/// Retains one anchored popover and releases its content on dismissal.
@MainActor
public final class NativePopover: NSObject {
  private var onDismiss: (@MainActor () -> Void)?
  #if os(macOS)
    private var panel: NSPopover?
  #else
    private weak var controller: UIViewController?
  #endif
  /// Whether a popover is currently presented.
  public var isPresented: Bool {
    #if os(macOS)
      panel?.isShown == true
    #else
      controller != nil
    #endif
  }
  /// Presents `view` anchored to `anchor`, replacing any active popover.
  public func present(_ view: NativeView, size: CGSize, from anchor: NativeView, animated: Bool = true, dismiss: (@MainActor () -> Void)? = nil) {
    close(animated: false)
    #if os(macOS)
      guard unsafe anchor.window != nil else { return }
      let content = NSViewController()
      (view.frame, content.view, content.preferredContentSize) = (NSRect(origin: .zero, size: size), view, size)
      let popover = NSPopover()
      (panel, onDismiss, popover.behavior, popover.animates, popover.delegate) = (popover, dismiss, .transient, animated, self)
      (popover.contentViewController, popover.contentSize) = (content, size)
      popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    #else
      guard let owner = anchor.containingController, owner.presentedViewController == nil else { return }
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
      (content.modalPresentationStyle, content.preferredContentSize) = (.popover, size)
      if let popover = content.popoverPresentationController {
        (popover.sourceView, popover.sourceRect, popover.delegate) = (anchor, anchor.bounds, self)
        popover.adaptiveSheetPresentationController.detents = [.medium(), .large()]
      }
      (controller, onDismiss) = (content, dismiss)
      owner.present(content, animated: animated)
    #endif
  }
  /// Dismisses the active popover, if any, and invokes the dismissal callback once.
  public func close(animated: Bool = true) {
    #if os(macOS)
      panel?.delegate = nil
      panel?.close()
      panel = nil
    #else
      controller?.dismiss(animated: animated)
      controller = nil
    #endif
    finishDismiss()
  }
  private func finishDismiss() { take(&onDismiss)?() }
}
#if os(macOS)
  extension NSAlert {
    /// Builds an `NSAlert` with the given title, message, style, and button titles.
    @MainActor public static func make(
      _ title: String, message: String, style: Style = .informational, buttons: [String] = []
    ) -> NSAlert {
      let alert = NSAlert()
      (alert.alertStyle, alert.messageText, alert.informativeText) = (style, title, message)
      for label in buttons { alert.addButton(withTitle: label) }
      return alert
    }
  }
  extension NativePopover: NSPopoverDelegate {
    /// Clears popover state when the user closes the popover.
    public func popoverDidClose(_ notification: Notification) {
      guard notification.object as? NSPopover === panel else { return }
      panel = nil
      finishDismiss()
    }
  }
#else
  extension NativePopover: UIPopoverPresentationControllerDelegate {
    /// Clears popover state when the user dismisses the popover.
    public func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
      guard presentationController.presentedViewController === controller else { return }
      controller = nil
      finishDismiss()
    }
  }
#endif
