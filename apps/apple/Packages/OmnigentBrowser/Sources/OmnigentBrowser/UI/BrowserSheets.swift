internal import OmnigentPlatform
#if os(macOS)
  internal import AppKit
#else
  internal import UIKit
#endif
enum BrowserSheets {
  private static var sheets: [ObjectIdentifier: NativeSheet] = [:], completions: [ObjectIdentifier: () -> Void] = [:]
  static func present(_ content: NativeView, from source: NativeView, width: CGFloat, height: CGFloat, initialFocus: NativeView? = nil) {
    let key = ObjectIdentifier(content)
    guard let handle = NativeViewContext(view: source).presentSheet("", size: CGSize(width: width, height: height), showsDone: false, onDismiss: {
      sheets.removeValue(forKey: key)
      if let completed = completions.removeValue(forKey: key) { Task { @MainActor in completed() } }
    }, content: { _ in content }) else { return }
    sheets[key] = handle
    if let panel = content as? BrowserSheetPanel { panel.closed = { [weak panel] in if let panel { dismiss(from: panel) } } }
    if let focus = (initialFocus as? NativeTextField)?.textField ?? initialFocus { Task { @MainActor in focus.focusKeyboard() } }
  }
  static func dismiss(from content: NativeView, completion: (() -> Void)? = nil) {
    let key = ObjectIdentifier(content)
    if let sheet = sheets[key] {
      if let completion { completions[key] = completion }
      sheet.dismiss()
    } else { content.dismissContainingSheet(completion: completion) }
  }
  static func confirm(from source: NativeView, title: String, message: String, destructive: String, perform: @escaping @MainActor () -> Void) {
    NativeViewContext(view: source).choose(title, message: message, choices: [NativeChoice(destructive, role: .destructive, perform: perform), NativeChoice("Cancel", role: .cancel) {}])
  }
}
class BrowserSheetPanel: NativeLayoutView {
  let heading: NativeLabel, done: NativeButton, cancel = NativeButton.bordered("Cancel", role: .cancel), issue = NativeLabel.browser("", lines: 0, style: .callout)
  var closed: (() -> Void)?
  private var bodyView, leadingAction: NativeView?
  var controlHeight: CGFloat { browserValue(mac: 30, touch: 44) }
  init(title: String, action: String = "Done", cancelable: Bool = false, body: NativeView? = nil) {
    (heading, done) = (.browser(title, lines: 0, style: .title2), .bordered(action, role: .primary))
    super.init(frame: .zero)
    let close: @MainActor () -> Void = { [weak self] in self?.dismissSheet() }
    (issue.textColor, issue.isHidden, cancel.isHidden, cancel.onPress, done.onPress) = (.systemRed, true, !cancelable, close, close)
    addSubviews([heading, issue, cancel, done])
    if let body { setBody(body) }
  }
  func setBody(_ body: NativeView, leading: NativeView? = nil) {
    (bodyView, leadingAction) = (body, leading)
    addSubview(body)
    if let leading { addSubview(leading) }
  }
  func dismissSheet() { if let closed { closed() } else { BrowserSheets.dismiss(from: self) } }
  func showIssue(_ text: String?) {
    (issue.value, issue.isHidden) = (text ?? "", text == nil)
    requestLayout()
  }
  override func arrange(in rect: CGRect) { bodyView?.place(in: placeSheet(in: rect, leading: leadingAction)) }
  func placeSheet(in rect: CGRect, leading: NativeView? = nil) -> CGRect {
    let frame = safeContentRect(in: rect).insetBy(dx: browserValue(mac: 20, touch: 16), dy: browserValue(mac: 20, touch: 16))
    let (width, bottom, rtl) = (max(1, frame.width), frame.maxY - controlHeight, isLayoutRightToLeft)
    heading.place(x: frame.minX, y: frame.minY, width: width, height: heading.isHidden ? 0 : heading.height(for: width))
    let doneWidth = min(width, max(76, ceil(done.intrinsicContentSize.width) + 8))
    done.place(x: rtl ? frame.minX : frame.maxX - doneWidth, y: bottom, width: doneWidth, height: controlHeight)
    if !cancel.isHidden {
      let cancelWidth = max(76, ceil(cancel.intrinsicContentSize.width))
      cancel.place(x: rtl ? done.frame.maxX + 8 : done.frame.minX - 8 - cancelWidth, y: bottom, width: cancelWidth, height: controlHeight)
    }
    if let leading {
      let size = max(1, min(width - doneWidth - 8 - (cancel.isHidden ? 0 : cancel.frame.width + 8), ceil(leading.intrinsicContentSize.width) + 4))
      leading.place(x: rtl ? frame.maxX - size : frame.minX, y: bottom, width: size, height: controlHeight)
    }
    let issueHeight = issue.isHidden ? 0 : min(frame.height / 4, issue.height(for: width)) + 8
    issue.place(x: frame.minX, y: bottom - issueHeight, width: width, height: issueHeight)
    let top = heading.frame.maxY + (heading.isHidden ? 0 : 12)
    return CGRect(x: frame.minX, y: top, width: width, height: max(0, bottom - top - issueHeight - 12))
  }
}
final class BrowserToolbar: NativeLayoutView {
  private let controller: BrowserController, back = NativeButton.plain("Back", symbol: "chevron.backward"), forward = NativeButton.plain("Forward", symbol: "chevron.forward"), load = NativeButton.plain("Reload", symbol: "arrow.clockwise"), address = NativeTextField("Address", id: "browser.address", contentType: .URL), issue = NativeLabel.browser("", lines: 0, style: .caption1), row = NativeStack(.horizontal, spacing: 4, insets: ContentInsets(horizontal: 8, vertical: 5)), navigation = NativeObservation(), url = NativeObservation(), progress = BrowserProgressBar(frame: .zero), step: CGFloat = browserValue(mac: 30, touch: 44)
  init(controller: BrowserController) {
    self.controller = controller
    super.init(frame: .zero)
    (issue.textColor, issue.isHidden) = (.systemRed, true)
    address.setReturnKey(search: false)
    row.with([back, forward, load], fixed: step).with(address, share: 1).with(BrowserDownloadsButton(presenter: controller.presenter), fixed: step).with(BrowserEnginePicker(controller: controller))
    addSubviews([row, issue, progress])
    back.onPress = { controller.tab?.goBack() }
    forward.onPress = { controller.tab?.goForward() }
    address.submitted = { [weak self] in self?.submitAddress() }
    load.onPress = { if let tab = controller.tab { if tab.state.isLoading { tab.stopLoading() } else { tab.reload() } } }
    url.bind { controller.tab?.state.url ?? controller.requestedURL } update: { [weak self] in self?.address.value = $0?.absoluteString ?? "" }
    navigation.observe { [weak self] in self?.update() }
  }
  private func update() {
    let (state, loading) = (controller.tab?.state, controller.tab?.state.isLoading == true)
    (back.isEnabled, forward.isEnabled, load.isEnabled) = (state?.canGoBack == true, state?.canGoForward == true, state != nil)
    load.update(title: loading ? "Stop" : "Reload", symbol: loading ? "xmark" : "arrow.clockwise")
    progress.update(visible: loading, value: state?.estimatedProgress ?? 0)
  }
  private func submitAddress() {
    do {
      try controller.load(addressText: address.value)
      issue.isHidden = true
      address.resignFocus()
    } catch { (issue.value, issue.isHidden) = (error.localizedDescription, false) }
    invalidateMeasurement()
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? 520
    return CGSize(width: width, height: step + 14 + (issue.isHidden ? 0 : issue.height(for: max(1, width - 16)) + 4))
  }
  override func arrange(in rect: CGRect) {
    row.place(x: 0, y: 0, width: rect.width, height: step + 10)
    issue.place(x: 8, y: step + 8, width: max(1, rect.width - 16), height: max(0, rect.height - step - 14))
    progress.place(x: 0, y: rect.height - 3, width: rect.width, height: 3)
  }
}
final class BrowserEnginePicker: NativeLayoutView {
  private let observation = NativeObservation(), picker = NativeChoicePicker(id: "browser.enginePicker")
  init(controller: BrowserController) {
    super.init(frame: .zero)
    addSubview(picker)
    picker.onSelect = { if let kind = BrowserEngineKind(rawValue: $0) { controller.switchEngine(to: kind) } }
    observation.observe { [weak self] in
      guard let self else { return }
      (picker.items, picker.selectedID) = (controller.offeredEngines.map { NativeMenuItem(title: $0.displayName, identifier: $0.rawValue) }, (controller.activeEngine ?? controller.preferences.engine).rawValue)
      invalidateMeasurement()
    }
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { picker.intrinsicContentSize }
}
