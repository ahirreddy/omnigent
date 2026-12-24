internal import OmnigentPlatform

#if os(macOS)
  internal import AppKit
#else
  internal import UIKit
#endif

#if os(macOS)
  /// Wait for AppKit to remove a sheet before presenting a follow-up in the same window.
  private final class BrowserSheetWindow: NSWindow {
    var completed: (() -> Void)?
  }

#else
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

/// Compact controls for standalone windows. Workspace tabs have an omnibox and profile tools.
final class BrowserToolbar: NativeLayoutView {
  private let controller: BrowserController
  private let back = BrowserButton("Back", icon: "chevron.backward", style: .plain)
  private let forward = BrowserButton("Forward", icon: "chevron.forward", style: .plain)
  private let load = BrowserButton("Reload", icon: "arrow.clockwise", style: .plain)
  private let address = BrowserTextField("Address", identifier: "browser.address")
  private let issue = BrowserLabel.browserLabel("", lines: 0)
  private let downloads: BrowserDownloadsButton
  private let picker: BrowserEnginePicker
  private let navigation = NativeObservation()
  private let url = NativeObservation()
  #if os(macOS)
    private let progress = NSProgressIndicator()
    private let step: CGFloat = 30
  #else
    private let progress = UIProgressView(progressViewStyle: .default)
    private let step: CGFloat = 44
  #endif

  init(controller: BrowserController) {
    self.controller = controller
    downloads = BrowserDownloadsButton(presenter: controller.presenter)
    picker = BrowserEnginePicker(controller: controller)
    super.init(frame: .zero)
    issue.font = .preferredFont(forTextStyle: .caption1)
    issue.textColor = .systemRed
    issue.isHidden = true
    #if os(macOS)
      progress.style = .bar
      progress.maxValue = 1
      progress.isIndeterminate = false
    #else
      address.autocapitalizationType = .none
      address.autocorrectionType = .no
      address.keyboardType = .URL
      address.returnKeyType = .go
    #endif
    for child in [back, forward, load, address, downloads, picker, progress, issue]
      as [BrowserPlatformView]
    {
      addSubview(child)
    }
    back.pressed = { controller.tab?.goBack() }
    forward.pressed = { controller.tab?.goForward() }
    load.pressed = {
      guard let tab = controller.tab else { return }
      if tab.state.isLoading { tab.stopLoading() } else { tab.reload() }
    }
    address.submit = { [weak self] in self?.submitAddress() }
    url.bind {
      controller.tab?.state.url ?? controller.requestedURL
    } update: { [weak self] in
      self?.address.value = $0?.absoluteString ?? ""
    }
    navigation.observe { [weak self] in self?.update() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func update() {
    let state = controller.tab?.state
    let loading = state?.isLoading == true
    back.isEnabled = state?.canGoBack == true
    forward.isEnabled = state?.canGoForward == true
    load.isEnabled = state != nil
    load.setLabel(loading ? "Stop" : "Reload", icon: loading ? "xmark" : "arrow.clockwise")
    progress.isHidden = !loading
    let value = state?.estimatedProgress ?? 0
    #if os(macOS)
      progress.doubleValue = value.isFinite ? value : 0
    #else
      progress.progress = value.isFinite ? Float(value) : 0
    #endif
  }

  private func submitAddress() {
    do {
      try controller.load(addressText: address.value)
      issue.isHidden = true
      #if os(iOS)
        address.resignFirstResponder()
      #endif
    } catch {
      issue.browserText = error.localizedDescription
      issue.isHidden = false
    }
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? 520
    let error = issue.isHidden ? 0 : issue.contentSizeThatFits(width: max(1, width - 16)).height + 4
    return CGSize(width: width, height: step + 14 + error)
  }

  override func arrange(in rect: CGRect) {
    let room = max(1, rect.width - 16)
    let slot = min(step, floor(room / 7))
    let menu = min(max(74, picker.intrinsicContentSize.width), floor(room / 4))
    let widths = [slot, slot, slot, max(0, room - slot * 4 - menu - 8), slot, menu]
    var offset: CGFloat = 8
    let children: [BrowserPlatformView] = [back, forward, load, address, downloads, picker]
    for (child, width) in zip(children, widths) {
      if child === address || child === downloads { offset += 4 }
      let height = child === address ? min(step, max(24, child.intrinsicContentSize.height)) : step
      child.place(
        in: CGRect(
          x: isLayoutRightToLeft ? rect.width - offset - width : offset,
          y: 5 + (step - height) / 2, width: width, height: height))
      offset += width
    }
    issue.frame = CGRect(x: 8, y: step + 8, width: room, height: max(0, rect.height - step - 14))
    progress.frame = CGRect(x: 0, y: rect.height - 3, width: rect.width, height: 3)
  }
}

/// Engine commands are backed by the controller's offered engines, even before activation.
final class BrowserEnginePicker: NativeLayoutView {
  private let controller: BrowserController
  private let observation = NativeObservation()
  #if os(macOS)
    private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
  #else
    private let popup = UIButton(configuration: .plain())
  #endif

  init(controller: BrowserController) {
    self.controller = controller
    super.init(frame: .zero)
    popup.browserID("browser.enginePicker")
    addSubview(popup)
    observation.observe { [weak self] in self?.update() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { popup.intrinsicContentSize }

  private func update() {
    let options = controller.offeredEngines
    let current = controller.activeEngine ?? controller.preferences.engine
    #if os(macOS)
      let menu = NSMenu()
      for kind in options {
        let item = menu.addItem(
          withTitle: kind.displayName, action: #selector(selectEngine(_:)), keyEquivalent: "")
        item.representedObject = kind
        item.target = self
        item.state = kind == current ? .on : .off
      }
      popup.menu = menu
      popup.selectItem(withTitle: current.displayName)
    #else
      popup.configuration?.title = current.displayName
      popup.showsMenuAsPrimaryAction = true
      popup.menu = UIMenu(
        children: options.map { [controller] option in
          UIAction(title: option.displayName, state: option == current ? .on : .off) { _ in
            controller.switchEngine(to: option)
          }
        })
    #endif
    invalidateMeasurement()
  }

  #if os(macOS)
    @objc private func selectEngine(_ sender: NSMenuItem) {
      if let engine = sender.representedObject as? BrowserEngineKind {
        controller.switchEngine(to: engine)
      }
    }
  #endif
}
