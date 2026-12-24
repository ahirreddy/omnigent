#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// One button choice presented by ``NativeViewContext/choose(_:message:choices:animated:)``.
public struct NativeChoice {
  /// Visual and keyboard role for an alert choice.
  public nonisolated enum Role: Equatable, Sendable {
    case standard
    case cancel
    case destructive
  }

  /// Button title shown in the alert.
  public let title: String
  /// Semantic action role (default, cancel, or destructive).
  public let role: Role
  /// Optional accessibility identifier for the button.
  public let identifier: String?
  /// Invoked on the main actor when the user selects this choice.
  public let perform: @MainActor () -> Void

  /// Creates an alert choice.
  public init(
    _ title: String, role: Role = .standard, identifier: String? = nil,
    perform: @escaping @MainActor () -> Void
  ) {
    self.title = title
    self.role = role
    self.identifier = identifier
    self.perform = perform
  }
}

extension NativeViewContext {
  /// Presents a multi-button alert in the originating window.
  @discardableResult
  public func choose(
    _ title: String, message: String? = nil, choices: [NativeChoice], animated: Bool = true
  ) -> Bool {
    guard !choices.isEmpty else { return false }
    #if os(macOS)
      guard let window = unsafe presentationAnchor?.window, window.attachedSheet == nil else {
        return false
      }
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
        if choices.indices.contains(index) {
          choices[index].perform()
        } else {
          choices.first(where: { $0.role == .cancel })?.perform()
        }
      }
    #else
      guard let anchor = presentationAnchor, let window = anchor.window,
        let presenter = anchor.containingController ?? window.rootViewController,
        presenter.presentedViewController == nil, !presenter.isBeingDismissed
      else { return false }
      let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
      for choice in choices {
        let style: UIAlertAction.Style =
          switch choice.role {
          case .standard: .default
          case .cancel: .cancel
          case .destructive: .destructive
          }
        let action = UIAlertAction(title: choice.title, style: style) { _ in choice.perform() }
        action.accessibilityIdentifier = choice.identifier
        alert.addAction(action)
      }
      presenter.present(alert, animated: animated)
    #endif
    return true
  }

  /// Blocks interactive closing during an in-flight operation. Its owner can still call dismiss.
  public func setInteractiveDismissDisabled(_ disabled: Bool) {
    #if os(macOS)
      guard let panel = unsafe presentationAnchor?.window as? ContentPanel else { return }
      panel.blocksDismissal = disabled
      panel.standardWindowButton(.closeButton)?.isEnabled = !disabled
    #else
      guard let controller = presentationAnchor?.containingController else { return }
      let presenter = controller.navigationController ?? controller
      presenter.isModalInPresentation = disabled
      if controller is SheetContentController {
        controller.navigationItem.rightBarButtonItem?.isEnabled = !disabled
      }
    #endif
  }

  /// A single acknowledgment, shared by session and workspace error handlers.
  @discardableResult
  public func acknowledge(
    _ title: String, message: String, onDismiss: @escaping @MainActor () -> Void = {}
  ) -> Bool {
    confirm(
      title, message: message, accept: nil, cancel: String(localized: "OK"),
      onCancel: onDismiss, action: onDismiss)
  }

  /// Performs a sensitive change only after an explicit choice in the originating window.
  @discardableResult
  public func confirm(
    _ title: String, message: String, accept: String?, identifier: String? = nil,
    destructive: Bool = false, cancel: String = String(localized: "Cancel"),
    onCancel: @escaping @MainActor () -> Void = {}, action: @escaping @MainActor () -> Void
  ) -> Bool {
    #if os(macOS)
      guard let window = unsafe presentationAnchor?.window, window.attachedSheet == nil else {
        return false
      }
      let alert = NSAlert()
      alert.messageText = title
      alert.informativeText = message
      let cancelButton = alert.addButton(withTitle: cancel)
      cancelButton.keyEquivalent = "\r"
      if let accept {
        let confirmButton = alert.addButton(withTitle: accept)
        confirmButton.hasDestructiveAction = destructive
        confirmButton.identify(identifier)
      }
      alert.beginSheetModal(for: window) { response in
        if response == .alertSecondButtonReturn { action() } else { onCancel() }
      }
    #else
      guard let anchor = presentationAnchor, let window = anchor.window,
        let presenter = anchor.containingController ?? window.rootViewController,
        presenter.presentedViewController == nil, !presenter.isBeingDismissed
      else { return false }
      let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: cancel, style: .cancel) { _ in onCancel() })
      if let accept {
        let style: UIAlertAction.Style = destructive ? .destructive : .default
        let confirm = UIAlertAction(title: accept, style: style) { _ in action() }
        confirm.accessibilityIdentifier = identifier
        alert.addAction(confirm)
      }
      presenter.present(alert, animated: true)
    #endif
    return true
  }

  /// Presents in the originating window, even when another scene has keyboard focus.
  @discardableResult
  public func presentSheet(
    _ title: String, size: CGSize = CGSize(width: 580, height: 540),
    fullScreen: Bool = false, showsDone: Bool = true,
    onDismiss: @escaping @MainActor () -> Void = {},
    content: @MainActor (NativeViewContext) -> NativeView
  ) -> NativeSheet? {
    #if os(macOS)
      guard let parent = unsafe presentationAnchor?.window, parent.attachedSheet == nil else {
        return nil
      }
      let panel = ContentPanel(
        contentRect: CGRect(origin: .zero, size: size),
        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
      panel.isReleasedWhenClosed = false
      panel.title = title
      let root = panel.installRoot(size: size)
      let handle = NativeSheet(onDismiss: onDismiss)
      panel.presentation = handle
      handle.close = { [weak parent, weak panel] in
        guard let parent, let panel, panel.sheetParent === parent else { return }
        parent.endSheet(panel)
      }
      var environment = self
      environment.presentationAnchor = root
      environment.dismiss = { [weak handle] in handle?.dismiss() }
      let body = content(environment)
      root.addSubview(showsDone ? panel.wrappingWithFooter(body) : body)
      parent.beginSheet(panel) { [handle] _ in handle.finish() }
    #else
      guard let anchor = presentationAnchor, let window = anchor.window,
        let presenter = anchor.containingController ?? window.rootViewController,
        presenter.presentedViewController == nil, !presenter.isBeingDismissed
      else { return nil }
      let controller = SheetContentController()
      let root = controller.body
      controller.title = title
      controller.showsDone = showsDone
      let navigation = UINavigationController(rootViewController: controller)
      navigation.isNavigationBarHidden = !showsDone && title.isEmpty
      navigation.modalPresentationStyle = fullScreen ? .fullScreen : .formSheet
      navigation.preferredContentSize = size
      controller.loadViewIfNeeded()
      let handle = NativeSheet(onDismiss: onDismiss)
      controller.presentation = handle
      handle.close = { [weak navigation, weak handle] in
        navigation?.dismiss(animated: true) { handle?.finish() }
      }
      var environment = self
      environment.presentationAnchor = root
      environment.dismiss = { [weak handle] in handle?.dismiss() }
      root.addSubview(content(environment))
      navigation.presentationController?.delegate = controller
      presenter.present(navigation, animated: true)
    #endif
    return handle
  }
}

/// A sheet can be closed from an action, a change in the model, or the system.
@MainActor public final class NativeSheet {
  fileprivate var close: (@MainActor () -> Void)?
  private var completion: (@MainActor () -> Void)?

  fileprivate init(onDismiss: @escaping @MainActor () -> Void) {
    completion = onDismiss
  }

  /// Starts dismissal once. The completion runs when the sheet is gone.
  public func dismiss() {
    let action = close
    close = nil
    action?()
  }

  fileprivate func finish() {
    close = nil
    let action = completion
    completion = nil
    action?()
  }
}

#if os(macOS)
  private final class ContentPanel: NSPanel {
    var presentation: NativeSheet?

    weak var doneButton: NSButton?
    var blocksDismissal = false {
      didSet { doneButton?.isEnabled = !blocksDismissal }
    }

    func installRoot(size: CGSize) -> NativeLayoutView {
      let container = NSViewController()
      let root = NativeLayoutView(frame: CGRect(origin: .zero, size: size))
      container.view = root
      contentViewController = container
      setContentSize(size)
      return root
    }

    func wrappingWithFooter(_ content: NSView) -> NSView {
      let stack = NativeStack(.vertical)
      let footer = NativeStack(
        .horizontal, insets: .init(horizontal: 16, vertical: 12), alignment: .center)
      let done = NSButton(
        title: String(localized: "Done"), target: self,
        action: #selector(NSWindow.performClose(_:)))
      done.bezelStyle = .rounded
      done.identify("sheet-done")
      doneButton = done
      done.isEnabled = !blocksDismissal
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
  private final class SheetContentController: UIViewController,
    UIAdaptivePresentationControllerDelegate
  {
    let body = NativeLayoutView(frame: .zero)
    var showsDone = true
    var presentation: NativeSheet?

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = .systemBackground
      view.addSubview(body)
      guard showsDone else { return }
      navigationItem.rightBarButtonItem = UIBarButtonItem(
        systemItem: .done,
        primaryAction: UIAction { [weak self] _ in self?.presentation?.dismiss() })
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      let safe = view.safeAreaLayoutGuide.layoutFrame
      let bottom = max(safe.minY, min(safe.maxY, view.keyboardLayoutGuide.layoutFrame.minY))
      body.place(
        in: CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: bottom - safe.minY))
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
      presentation?.finish()
    }
  }
#endif

/// Retains one anchored popover and releases its content on programmatic or user dismissal.
@MainActor
public final class NativePopover: NSObject {
  private var onDismiss: (@MainActor () -> Void)?
  #if os(macOS)
    private var panel: NSPopover?
  #else
    private weak var controller: UIViewController?
  #endif

  /// Whether a popover is currently shown.
  public var isPresented: Bool {
    #if os(macOS)
      panel?.isShown == true
    #else
      controller != nil
    #endif
  }

  /// Shows `view` anchored to `anchor`, closing any previously presented popover first.
  public func present(
    _ view: NativeView, size: CGSize, from anchor: NativeView, animated: Bool = true,
    dismiss: (@MainActor () -> Void)? = nil
  ) {
    close(animated: false)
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
      popover.animates = animated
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
      owner.present(content, animated: animated)
    #endif
  }

  /// Dismisses the active popover, if any, and fires the dismissal handler once.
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

  private func finishDismiss() {
    let done = onDismiss
    onDismiss = nil
    done?()
  }
}

#if os(macOS)
  extension NativePopover: NSPopoverDelegate {
    /// Clears popover state and invokes the dismissal handler when the user closes the popover.
    public func popoverDidClose(_ notification: Notification) {
      guard notification.object as? NSPopover === panel else { return }
      panel = nil
      finishDismiss()
    }
  }
#else
  extension NativePopover: UIPopoverPresentationControllerDelegate {
    /// Clears popover state and invokes the dismissal handler when the user dismisses the popover.
    public func presentationControllerDidDismiss(
      _ presentationController: UIPresentationController
    ) {
      guard presentationController.presentedViewController === controller else { return }
      controller = nil
      finishDismiss()
    }
  }
#endif
