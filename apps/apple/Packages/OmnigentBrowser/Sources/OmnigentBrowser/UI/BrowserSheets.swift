internal import OmnigentPlatform

#if os(macOS)
  internal import AppKit
#else
  internal import UIKit
#endif

/// Presentation belongs to the page's window, including when a settings sheet opens another editor.
enum BrowserSheets {
  private static var sheets: [ObjectIdentifier: NativeSheet] = [:]
  private static var completions: [ObjectIdentifier: () -> Void] = [:]

  static func present(
    _ content: NativeView, from source: NativeView, width: CGFloat, height: CGFloat,
    initialFocus: NativeView? = nil
  ) {
    let key = ObjectIdentifier(content)
    guard
      let handle = NativeViewContext(view: source).presentSheet(
        "", size: CGSize(width: width, height: height), showsDone: false,
        onDismiss: {
          sheets.removeValue(forKey: key)
          if let completed = completions.removeValue(forKey: key) {
            // AppKit clears attachedSheet after returning from beginSheet's completion.
            Task { @MainActor in completed() }
          }
        },
        content: { _ in content })
    else { return }
    sheets[key] = handle
    if let panel = content as? BrowserSheetPanel {
      panel.closed = { [weak panel] in if let panel { dismiss(from: panel) } }
    }
    if let focus = (initialFocus as? NativeTextField)?.textField ?? initialFocus {
      Task { @MainActor in
        #if os(macOS)
          focus.window?.makeFirstResponder(focus)
        #else
          focus.becomeFirstResponder()
        #endif
      }
    }
  }

  static func dismiss(from content: NativeView, completion: (() -> Void)? = nil) {
    let key = ObjectIdentifier(content)
    if let sheet = sheets[key] {
      if let completion { completions[key] = completion }
      sheet.dismiss()
      return
    }
    #if os(macOS)
      if let window = content.window, let parent = window.sheetParent { parent.endSheet(window) }
      completion?()
    #else
      guard let controller = content.containingController,
        controller.presentingViewController != nil
      else {
        completion?()
        return
      }
      controller.dismiss(animated: true, completion: completion)
    #endif
  }

  static func confirm(
    from source: NativeView, title: String, message: String, destructive: String,
    perform: @escaping @MainActor () -> Void
  ) {
    NativeViewContext(view: source).choose(
      title, message: message,
      choices: [
        NativeChoice(destructive, role: .destructive, perform: perform),
        NativeChoice("Cancel", role: .cancel) {},
      ])
  }
}

/// Common sizing and default/cancel shortcuts for browser sheets.
class BrowserSheetPanel: NativeLayoutView {
  let heading: NativeLabel
  let done: NativeButton
  let cancel = NativeButton.bordered("Cancel", role: .cancel)
  let issue = NativeLabel.browser("", lines: 0, style: .callout)
  var closed: (() -> Void)?

  init(title: String, action: String = "Done", cancelable: Bool = false) {
    heading = .browser(title, lines: 0, style: .title2)
    done = .bordered(action, role: .primary)
    super.init(frame: .zero)
    issue.textColor = .systemRed
    issue.isHidden = true
    cancel.isHidden = !cancelable
    cancel.onPress = { [weak self] in self?.dismissSheet() }
    done.onPress = { [weak self] in self?.dismissSheet() }
    for child in [heading, issue, cancel, done] as [NativeView] { addSubview(child) }
  }

  func dismissSheet() {
    if let closed { closed() } else { BrowserSheets.dismiss(from: self) }
  }

  func showIssue(_ text: String?) {
    issue.value = text ?? ""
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
  func placeSheet(in rect: CGRect, leading: NativeView? = nil) -> CGRect {
    #if os(macOS)
      let frame = rect.insetBy(dx: 20, dy: 20)
    #else
      let frame = rect.inset(by: safeAreaInsets).insetBy(dx: 16, dy: 16)
    #endif
    let width = max(1, frame.width)
    let height = heading.isHidden ? 0 : heading.height(for: width)
    heading.place(x: frame.minX, y: frame.minY, width: width, height: height)
    let bottom = frame.maxY - controlHeight
    let doneWidth = min(width, max(76, ceil(done.intrinsicContentSize.width) + 8))
    let rtl = isLayoutRightToLeft
    done.place(
      x: rtl ? frame.minX : frame.maxX - doneWidth, y: bottom,
      width: doneWidth, height: controlHeight)
    if !cancel.isHidden {
      let cancelWidth = max(76, ceil(cancel.intrinsicContentSize.width))
      cancel.place(
        x: rtl ? done.frame.maxX + 8 : done.frame.minX - 8 - cancelWidth,
        y: bottom, width: cancelWidth, height: controlHeight)
    }
    if let leading {
      let available = width - doneWidth - 8 - (cancel.isHidden ? 0 : cancel.frame.width + 8)
      let size = max(1, min(available, ceil(leading.intrinsicContentSize.width) + 4))
      leading.place(
        x: rtl ? frame.maxX - size : frame.minX, y: bottom, width: size, height: controlHeight)
    }
    let issueHeight = issue.isHidden ? 0 : min(frame.height / 4, issue.height(for: width)) + 8
    issue.place(x: frame.minX, y: bottom - issueHeight, width: width, height: issueHeight)
    let top = heading.frame.maxY + (heading.isHidden ? 0 : 12)
    return CGRect(
      x: frame.minX, y: top, width: width, height: max(0, bottom - top - issueHeight - 12))
  }
}

/// Compact controls for standalone windows. Workspace tabs have an omnibox and profile tools.
final class BrowserToolbar: NativeLayoutView {
  private let controller: BrowserController
  private let back = NativeButton.plain("Back", symbol: "chevron.backward")
  private let forward = NativeButton.plain("Forward", symbol: "chevron.forward")
  private let load = NativeButton.plain("Reload", symbol: "arrow.clockwise")
  private let address = NativeTextField("Address", id: "browser.address", contentType: .URL)
  private let issue = NativeLabel.browser("", lines: 0, style: .caption1)
  private let row: NativeStack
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
    let downloads = BrowserDownloadsButton(presenter: controller.presenter)
    let picker = BrowserEnginePicker(controller: controller)
    row = NativeStack(
      .horizontal, spacing: 4, insets: ContentInsets(horizontal: 8, vertical: 5),
      alignment: .center)
    super.init(frame: .zero)
    issue.textColor = .systemRed
    issue.isHidden = true
    #if os(macOS)
      progress.style = .bar
      progress.maxValue = 1
      progress.isIndeterminate = false
    #else
      address.textField.returnKeyType = .go
    #endif
    for button in [back, forward, load] { row.append(button, fixed: step) }
    row.append(address, share: 1)
    row.append(downloads, fixed: step)
    row.append(picker)
    for child in [row, issue, progress] as [NativeView] { addSubview(child) }
    back.onPress = { controller.tab?.goBack() }
    forward.onPress = { controller.tab?.goForward() }
    load.onPress = {
      guard let tab = controller.tab else { return }
      if tab.state.isLoading { tab.stopLoading() } else { tab.reload() }
    }
    address.submitted = { [weak self] in self?.submitAddress() }
    url.bind {
      controller.tab?.state.url ?? controller.requestedURL
    } update: { [weak self] in
      self?.address.value = $0?.absoluteString ?? ""
    }
    navigation.observe { [weak self] in self?.update() }
  }

  private func update() {
    let state = controller.tab?.state
    let loading = state?.isLoading == true
    back.isEnabled = state?.canGoBack == true
    forward.isEnabled = state?.canGoForward == true
    load.isEnabled = state != nil
    load.update(title: loading ? "Stop" : "Reload", symbol: loading ? "xmark" : "arrow.clockwise")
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
      address.resignFocus()
    } catch {
      issue.value = error.localizedDescription
      issue.isHidden = false
    }
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? 520
    let error = issue.isHidden ? 0 : issue.height(for: max(1, width - 16)) + 4
    return CGSize(width: width, height: step + 14 + error)
  }

  override func arrange(in rect: CGRect) {
    row.place(x: 0, y: 0, width: rect.width, height: step + 10)
    issue.place(
      x: 8, y: step + 8, width: max(1, rect.width - 16), height: max(0, rect.height - step - 14))
    progress.place(x: 0, y: rect.height - 3, width: rect.width, height: 3)
  }
}

/// Engine commands are backed by the controller's offered engines, even before activation.
final class BrowserEnginePicker: NativeLayoutView {
  private let controller: BrowserController
  private let observation = NativeObservation()
  private let picker = NativeChoicePicker(id: "browser.enginePicker")

  init(controller: BrowserController) {
    self.controller = controller
    super.init(frame: .zero)
    addSubview(picker)
    picker.onSelect = { raw in
      if let kind = BrowserEngineKind(rawValue: raw) { controller.switchEngine(to: kind) }
    }
    observation.observe { [weak self] in self?.update() }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { picker.intrinsicContentSize }

  private func update() {
    let current = controller.activeEngine ?? controller.preferences.engine
    picker.items = controller.offeredEngines.map { kind in
      NativeMenuItem(title: kind.displayName, identifier: kind.rawValue)
    }
    picker.selectedID = current.rawValue
    invalidateMeasurement()
  }
}
