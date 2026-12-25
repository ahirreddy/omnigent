internal import CoreGraphics
internal import Foundation
internal import OmnigentPlatform
internal import QuartzCore
internal import UniformTypeIdentifiers

#if os(macOS)
  internal import AppKit
#else
  internal import UIKit
#endif
enum BrowserTouchBackground {
  case system
  case surface
  case grouped
}
final class BrowserProgressBar: NativeLayoutView {
  fileprivate let indicator = BrowserProgressIndicator()
  override init(frame: CGRect) {
    super.init(frame: frame)
    configurePlatform()
    addSubview(indicator)
  }
  func update(visible: Bool, value: Double, indeterminate: Bool = false) {
    isHidden = !visible
    applyProgress(
      value.isFinite ? min(1, max(0, value)) : 0, visible: visible, indeterminate: indeterminate)
  }
}
extension NativeView {
  func addSubviews(_ views: [NativeView]) { for view in views { addSubview(view) } }
  func applyPopoverShadow() {
    guard let target = shadowLayer else { return }
    (target.shadowOpacity, target.shadowRadius, target.shadowOffset) = (
      0.22, 8, CGSize(width: 0, height: browserValue(mac: -4, touch: 4)))
  }
}
extension NativePopover {
  func toggle(_ content: () -> NativeView, size: CGSize, from anchor: NativeView) {
    if isPresented { close() } else { present(content(), size: size, from: anchor) }
  }
}
extension NSAttributedString {
  @MainActor static func styled(
    _ text: String, font: NativeFont = .preferredFont(forTextStyle: .body),
    color: NativeColor = .primaryLabel) -> NSAttributedString {
    NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
  }
}
extension NativeLabel {
  static func browser(_ text: String = "", secondary: Bool = false, lines: Int = 1,
    style: NativeFont.TextStyle = .body) -> NativeLabel {
    NativeLabel(text, font: .preferredFont(forTextStyle: style), secondary: secondary, lines: lines)
  }
}
extension NativeStack {
  static func centered(_ views: [NativeView], spacing: CGFloat = 8) -> NativeStack {
    let stack = NativeStack(.vertical, spacing: spacing, alignment: .center)
    stack.appendSpace()
    for view in views { stack.append(view) }
    stack.appendSpace()
    return stack
  }
}
extension NativeButton {
  static func plain(_ title: String, symbol: String? = nil, id: String? = nil,
    pressed: (@MainActor () -> Void)? = nil) -> NativeButton {
    let button = NativeButton(
      title, symbol: symbol, role: .standard, id: id, iconOnly: symbol != nil, pressed: pressed)
    button.finishPlain(hasSymbol: symbol != nil)
    return button
  }
  static func bordered(
    _ title: String, symbol: String? = nil, role: NativeButtonRole = .standard, id: String? = nil,
    pressed: (@MainActor () -> Void)? = nil) -> NativeButton {
    let button = NativeButton(title, symbol: symbol, role: role, id: id, pressed: pressed)
    button.finishBordered(title: title, symbol: symbol, role: role)
    return button
  }
  func update(title: String, symbol: String? = nil) {
    setTitle(title)
    setSymbol(symbol)
    setHelp(symbol != nil ? title : nil)
  }
}
extension NativeMenuItem {
  static func grouped(_ groups: [[NativeMenuItem]]) -> [NativeMenuItem] {
    var result: [NativeMenuItem] = []
    for var entries in groups where !entries.isEmpty {
      if !result.isEmpty { entries[0].separatorBefore = true }
      result.append(contentsOf: entries)
    }
    return result
  }
}
final class BrowserMessagePanel: NativeLayoutView {
  private let content = NativeStack(.vertical, spacing: 14)
  static func unavailable(
    requested: BrowserEngineKind, error: BrowserError, controller: BrowserController
  ) -> BrowserMessagePanel {
    var buttons = requested == .system ? [NativeButton]()
      : [.bordered("Use \(BrowserEngineKind.system.displayName)", role: .primary) {
          controller.switchEngine(to: .system)
        }]
    buttons.append(.bordered("Retry") { controller.retry() })
    let panel = BrowserMessagePanel(
      title: "\(requested.displayName) is unavailable", message: error.localizedDescription,
      actions: buttons)
    panel.identify("browser.engineUnavailable")
    return panel
  }
  static func certificate(
    _ prompt: BrowserCertificatePrompt, allowsProceeding: Bool, resolve: @escaping (Bool) -> Void
  ) -> BrowserMessagePanel {
    let host = prompt.url?.host(percentEncoded: false)
    var actions = [
      NativeButton.bordered("Go Back", role: .primary, id: "browser.certificate.back") {
        resolve(false)
      }]
    if prompt.isOverridable && allowsProceeding {
      actions.append(
        .bordered("Proceed to \(host ?? "the site") (unsafe)", id: "browser.certificate.proceed") {
          resolve(true)
        })
    }
    let detail = prompt.subject.isEmpty && prompt.issuer.isEmpty ? ""
      : "Certificate: \(prompt.subject), issued by \(prompt.issuer). Error \(prompt.errorCode)."
    let panel = BrowserMessagePanel(title: "Your connection is not private",
      message: "\(host ?? "This site") may be impersonating the real site. \(prompt.message)",
      detail: detail, actions: actions)
    panel.identify("browser.certificate.interstitial")
    return panel
  }
  private init(title: String, message text: String, detail: String? = nil, actions: [NativeButton])
  {
    super.init(frame: .zero)
    let tint: NativeColor = detail != nil ? .systemRed : .primaryLabel
    let heading = NativeLabel.browser(title, lines: 0, style: .title2)
    heading.textColor = tint
    let header = NativeStack(.horizontal, spacing: 10)
    header.append(NativeIcon(
        symbol: detail == nil ? "exclamationmark.triangle" : "exclamationmark.shield.fill",
        pointSize: 24, tintColor: tint), fixed: 30)
    header.append(heading, share: 1)
    let body = NSMutableAttributedString(attributedString: .styled(text))
    if let detail, !detail.isEmpty {
      body.append(.styled("\n\n\(detail)", font: .monospaced(size: 12), color: .systemGray))
    }
    let message = NativeSelectableText()
    message.setAttributed(body)
    content.append(header)
    content.append(NativeScrollPane(content: message), share: 1)
    content.append(NativeWrapRow(spacing: 8, views: actions))
    addSubview(content)
    setSurface(background: .windowBackground)
    onAppearanceChange { [weak self] in self?.setSurface(background: .windowBackground) }
  }
  override func arrange(in rect: CGRect) {
    let width = max(1, min(rect.width - 48, 520))
    let height = min(max(1, rect.height - 48), content.contentSizeThatFits(width: width).height)
    content.place(x: floor((rect.width - width) / 2), y: max(24, floor((rect.height - height) / 2)),
      width: width, height: height)
  }
}
final class BrowserBanner: NativeBlurSurface {
  convenience init(error: BrowserError, dismiss: (@MainActor () -> Void)? = nil) {
    self.init(text: error.localizedDescription, symbol: "exclamationmark.triangle.fill",
      actions: dismiss.map { [NativeButton.plain("Dismiss", symbol: "xmark", pressed: $0)] } ?? [],
      lines: 3)
    identify(dismiss == nil ? "browser.errorBanner" : "browser.tab.errorBanner")
  }
  convenience init(blocked: BrowserBlockedPopup, open: @escaping @MainActor () -> Void,
    dismiss: @escaping @MainActor () -> Void) {
    var actions: [NativeButton] = blocked.url == nil ? [] : [.bordered("Open", pressed: open)]
    actions.append(.plain("Dismiss", symbol: "xmark", pressed: dismiss))
    self.init(text: "Popup blocked: \(blocked.url?.absoluteString ?? "a window")",
      symbol: "rectangle.on.rectangle.slash", actions: actions)
    identify("browser.popupBlocked")
  }
  private init(text: String, symbol: String, actions: [NativeButton], lines: Int = 1) {
    let label = NativeLabel.browser(text, lines: lines, style: .callout)
    label.setToolTip(text)
    let row = NativeStack(
      .horizontal, spacing: 8, insets: ContentInsets(horizontal: 10, vertical: 8))
    row.append(NativeIcon(symbol: symbol, tintColor: .primaryLabel), fixed: 20)
    row.append(label, share: 1)
    for button in actions { row.append(button) }
    super.init(style: .popover, cornerRadius: 8, content: row)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = min(limit.width ?? 480, 480)
    let measured = super.preferredSize(in: .init(width: width, height: limit.height))
    return CGSize(width: min(width, max(measured.width, 120)), height: max(34, measured.height))
  }
}
final class BrowserRowList: NativeLayoutView {
  fileprivate let list: NativeListView<Int, Int>
  private var onSelect: ((Int) -> Void)?
  private var currentReuseID = "browser.row"
  var emptyView: NativeView? { get { list.emptyView } set { list.emptyView = newValue } }
  var selectionChanged: ((Int) -> Void)? {
    get { onSelect }
    set {
      onSelect = newValue
      list.selectionMode = newValue == nil ? .none : .single()
    }
  }
  init(rowHeight: CGFloat) {
    list = NativeListView(style: .plain, rowHeight: .fixed(rowHeight))
    super.init(frame: .zero)
    list.usesAlternatingRowBackgrounds = true
    list.onSelectionChanged = { [weak self] in self?.onSelect?($0.first ?? -1) }
    configurePlatform()
    addSubview(list)
  }
  func setEmpty(
    _ text: String, secondary: Bool = false, lines: Int = 0, style: NativeFont.TextStyle = .body) {
    let label = NativeLabel.browser(text, secondary: secondary, lines: lines, style: style)
    label.align(.center)
    emptyView = NativeStack.centered([label])
  }
  func show<Item, Row: NativeView>(
    _ items: [Item], make: @escaping () -> Row, update: @escaping (Row, Item) -> Void) {
    let reuseID = String(reflecting: Row.self)
    let changed = reuseID != currentReuseID
    currentReuseID = reuseID
    list.reuseID = { _ in reuseID }
    list.makeRow = { _ in make() }
    list.configureRow = { view, index, _ in
      if let row = view as? Row, items.indices.contains(index) { update(row, items[index]) }
    }
    list.apply(rows: Array(items.indices), forceReload: changed)
  }
}
final class BrowserTextEditor: NativeLayoutView {
  let editor = BrowserTextEditorControl()
  fileprivate let placeholder = NativeLabel.browser("", secondary: true)
  private let placeholderHost = NativeLayoutView()
  fileprivate var scrollView: NativeView?
  var changed: ((String) -> Void)?
  var text: String {
    get { editor.rawText }
    set {
      editor.rawText = newValue
      placeholder.isHidden = !newValue.isEmpty
    }
  }
  init(_ title: String, identifier: String) {
    super.init(frame: .zero)
    placeholder.value = title
    placeholder.configureAccessibility(isElement: false)
    placeholderHost.hitTestBehavior = .ignoreAll
    placeholderHost.addSubview(placeholder)
    editor.configureAccessibility(id: identifier, label: title)
    editor.font = .preferredFont(forTextStyle: .body)
    configurePlatform()
    addSubview(placeholderHost)
  }
  fileprivate func update() {
    placeholder.isHidden = !text.isEmpty
    changed?(text)
  }
  override func arrange(in rect: CGRect) {
    arrangeEditor(in: rect)
    placeholderHost.place(in: rect)
    placeholder.place(
      x: 8, y: 8, width: max(0, rect.width - 16), height: placeholder.intrinsicContentSize.height)
  }
}
#if os(macOS)
  private typealias BrowserProgressIndicator = NSProgressIndicator
  typealias BrowserTextEditorControl = NSTextView
  typealias BrowserTextFieldBase = NSTextField
  nonisolated func browserValue<Value>(
    mac: @autoclosure () -> Value, touch: @autoclosure () -> Value) -> Value { mac() }
  func currentCGContext() -> CGContext? { NSGraphicsContext.current?.cgContext }
  func revealFileInFinder(_ url: URL) -> Bool {
    NSWorkspace.shared.activateFileViewerSelecting([url])
    return true
  }
  func observeAppTermination(_ handler: @escaping @MainActor () -> Void) -> (any NSObjectProtocol)?
  {
    NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: .main
    ) { _ in MainActor.assumeIsolated(handler) }
  }
  func resolvedExternalApplication(for url: URL) -> (available: Bool, name: String?) {
    guard let appURL = NSWorkspace.shared.urlForApplication(toOpen: url) else {
      return (false, nil)
    }
    let bundle = Bundle(url: appURL)
    let name = bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
      ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
      ?? appURL.deletingPathExtension().lastPathComponent
    return (true, name)
  }
  final class BrowserOffscreenHost {
    private var panel: NSPanel?
    func mount(_ view: BrowserPlatformView, viewport: CGSize) {
      let panel = NSPanel(
        contentRect: NSRect(origin: CGPoint(x: -40_000, y: -40_000), size: viewport),
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
      (panel.isReleasedWhenClosed, panel.ignoresMouseEvents, panel.hidesOnDeactivate,
        panel.isExcludedFromWindowsMenu, panel.collectionBehavior
      ) = (false, true, false, true, [.transient, .ignoresCycle])
      (view.frame, view.autoresizingMask, panel.contentView) = (
        NSRect(origin: .zero, size: viewport), [.width, .height], view)
      panel.orderBack(nil)
      self.panel = panel
    }
    func close() {
      panel?.contentView = nil
      panel?.close()
      panel = nil
    }
  }
  class BrowserTintAwareView: NativeLayoutView { var onTintChange: (() -> Void)? }
  extension NativeImage {
    static func render(
      size: CGSize, description: String? = nil, draw: @escaping (CGContext, CGRect) -> Void
    ) -> NativeImage {
      let image = NSImage(size: size, flipped: true) { _ in
        guard let context = NSGraphicsContext.current?.cgContext else { return false }
        draw(context, CGRect(origin: .zero, size: size))
        return true
      }
      image.accessibilityDescription = description
      return image
    }
  }
  extension NativeView {
    var isCompactWidth: Bool { false }
    var isAccessibilityTextSize: Bool { false }
    fileprivate var shadowLayer: CALayer? {
      wantsLayer = true
      return layer
    }
    func preferredFont(for style: NativeFont.TextStyle) -> NativeFont {
      .preferredFont(forTextStyle: style)
    }
    func keyboardAdjustedBounds(in rect: CGRect) -> CGRect { rect }
    func applyTouchBackground(_ style: BrowserTouchBackground) {}
    func hideAccessibilityElements() {}
    func configureCanvasRedraw() { layerContentsRedrawPolicy = .duringViewResize }
    func setMobileCustomActions(_ actions: [(String, @MainActor () -> Bool)]) {}
    func dismissContainingSheet(completion: (() -> Void)?) {
      if let window, let parent = window.sheetParent { parent.endSheet(window) }
      completion?()
    }
    func pickHTMLFile(message: String? = nil, picked: @escaping @MainActor (URL) -> Void) {
      guard let window else { return }
      let panel = NSOpenPanel()
      panel.allowedContentTypes = [.html]
      if let message { panel.message = message }
      panel.beginSheetModal(for: window) { if $0 == .OK, let url = panel.url { picked(url) } }
    }
  }
  extension NativeSelectableText {
    func setAttributed(_ value: NSAttributedString) { textField.attributedStringValue = value }
  }
  extension NativeScrollPane {
    func hideHorizontalIndicator() { scrollView.hasHorizontalScroller = false }
    func dismissKeyboardOnDrag() {}
  }
  extension NativeSearchField { func dismissKeyboard() {} }
  extension NativeSegmentsBase {
    var chosenSegment: Int { get { selectedSegment } set { selectedSegment = newValue } }
    func configureSymbolSegments(
      _ items: [(symbol: String, title: String)], target: AnyObject, action: Selector) {
      (segmentCount, self.target, self.action) = (items.count, target, action)
      for (index, item) in items.enumerated() {
        setImage(NSImage(systemSymbolName: item.symbol, accessibilityDescription: item.title),
          forSegment: index)
        setToolTip(item.title, forSegment: index)
      }
    }
  }
  extension NativeMenuButton {
    func styleBookmarkFolder() {
      isBordered = false
      (cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      font = .preferredFont(forTextStyle: .callout)
    }
    func setTouchPrimaryTint() {}
  }
  extension NativeButton {
    fileprivate func finishPlain(hasSymbol: Bool) { isBordered = false }
    fileprivate func finishBordered(title: String, symbol: String?, role: NativeButtonRole) {}
    func setTint(_ color: NativeColor?) { contentTintColor = color }
    func clearTouchInsets() {}
    func setToggleStyle() { setButtonType(.pushOnPushOff) }
    func setEscapeKey(_ enabled: Bool) { keyEquivalent = enabled ? "\u{1b}" : "" }
    func styleLeadingMenuRow(image: NativeImage?) {
      (self.image, imagePosition, alignment) = (image, .imageLeading, .natural)
    }
    func styleBookmarkLink() {
      font = .preferredFont(forTextStyle: .callout)
      cell?.lineBreakMode = .byTruncatingTail
    }
    func styleCompactTouchButton() {}
    func setSymbolTextStyle(_ style: NativeFont.TextStyle) {}
  }
  extension NativeTextField {
    func selectAllText() { textField.selectText(nil) }
    func resignFocus() { if textField.currentEditor() != nil { window?.makeFirstResponder(nil) } }
    func focusIfVisible() { focus() }
    func setReturnKey(search: Bool = false, go: Bool = false) {}
  }
  extension BrowserProgressBar {
    fileprivate func configurePlatform() {
      (indicator.style, indicator.maxValue, indicator.isIndeterminate) = (.bar, 1, false)
    }
    fileprivate func applyProgress(_ fraction: Double, visible: Bool, indeterminate: Bool) {
      indicator.isIndeterminate = indeterminate
      if indeterminate && visible {
        indicator.startAnimation(nil)
      } else {
        indicator.stopAnimation(nil)
        indicator.doubleValue = fraction
      }
    }
  }
  extension BrowserRowList {
    var selectionTable: NSTableView { list.tableView }
    fileprivate func configurePlatform() {}
  }
  extension NSTextView {
    fileprivate var rawText: String { get { string } set { string = newValue } }
  }
  extension BrowserTextEditor: NSTextViewDelegate {
    func configureAddressInput() {}
    func dismissKeyboard() {}
    fileprivate func configurePlatform() {
      let scroll = NSScrollView()
      (scrollView, editor.delegate) = (scroll, self)
      (scroll.documentView, scroll.hasVerticalScroller, scroll.autohidesScrollers,
        scroll.borderType) = (editor, true, true, .bezelBorder)
      (editor.textContainerInset, editor.isRichText, editor.allowsUndo, editor.autoresizingMask,
        editor.isVerticallyResizable, editor.isHorizontallyResizable
      ) = (CGSize(width: 2, height: 6), false, true, [.width], true, false)
      editor.textContainer?.widthTracksTextView = true
      addSubview(scroll)
    }
    fileprivate func arrangeEditor(in rect: CGRect) {
      guard let scroll = scrollView as? NSScrollView else { return }
      scroll.place(in: rect)
      (editor.minSize, editor.maxSize) = (
        scroll.contentSize, CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
      )
      if editor.frame.width != scroll.contentSize.width
        || editor.frame.height < scroll.contentSize.height {
        editor.setFrameSize(CGSize(width: scroll.contentSize.width,
            height: max(editor.frame.height, scroll.contentSize.height)))
      }
    }
    func textDidChange(_ notification: Notification) { update() }
  }
#else
  private typealias BrowserProgressIndicator = UIProgressView
  typealias BrowserTextEditorControl = UITextView
  typealias BrowserTextFieldBase = UITextField
  nonisolated func browserValue<Value>(
    mac: @autoclosure () -> Value, touch: @autoclosure () -> Value) -> Value { touch() }
  func currentCGContext() -> CGContext? { UIGraphicsGetCurrentContext() }
  func revealFileInFinder(_ url: URL) -> Bool { false }
  func observeAppTermination(_ handler: @escaping @MainActor () -> Void) -> (any NSObjectProtocol)?
  { nil }
  func resolvedExternalApplication(for url: URL) -> (available: Bool, name: String?) { (true, nil) }
  final class BrowserOffscreenHost {
    func mount(_ view: BrowserPlatformView, viewport: CGSize) {}
    func close() {}
  }
  class BrowserTintAwareView: NativeLayoutView {
    var onTintChange: (() -> Void)?
    override func tintColorDidChange() {
      super.tintColorDidChange()
      onTintChange?()
    }
  }
  private final class HTMLDocumentPickerDelegate: NSObject, UIDocumentPickerDelegate {
    static var active: [ObjectIdentifier: HTMLDocumentPickerDelegate] = [:]
    let picked: @MainActor (URL) -> Void
    init(picked: @escaping @MainActor (URL) -> Void) { self.picked = picked }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
    ) {
      Self.active.removeValue(forKey: ObjectIdentifier(self))
      if let url = urls.first { picked(url) }
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
      Self.active.removeValue(forKey: ObjectIdentifier(self))
    }
  }
  extension NativeImage {
    static func render(
      size: CGSize, description: String? = nil, draw: @escaping (CGContext, CGRect) -> Void
    ) -> NativeImage {
      UIGraphicsImageRenderer(size: size).image {
        draw($0.cgContext, CGRect(origin: .zero, size: size))
      }
    }
  }
  extension NativeView {
    var isCompactWidth: Bool { traitCollection.horizontalSizeClass == .compact }
    var isAccessibilityTextSize: Bool {
      traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    }
    fileprivate var shadowLayer: CALayer? { layer }
    func preferredFont(for style: NativeFont.TextStyle) -> NativeFont {
      .preferredFont(forTextStyle: style, compatibleWith: traitCollection)
    }
    func keyboardAdjustedBounds(in rect: CGRect) -> CGRect {
      var area = rect.inset(by: safeAreaInsets)
      let keyboard = keyboardLayoutGuide.layoutFrame
      if keyboard.height > 0 {
        area.size.height = max(0, min(area.height, keyboard.minY - area.minY))
      }
      return area
    }
    func applyTouchBackground(_ style: BrowserTouchBackground) {
      switch style {
      case .system: backgroundColor = .systemBackground
      case .surface: setSurface(background: .surfaceFill)
      case .grouped: backgroundColor = .systemGroupedBackground
      }
    }
    func hideAccessibilityElements() { accessibilityElementsHidden = true }
    func configureCanvasRedraw() { (isOpaque, contentMode) = (false, .redraw) }
    func setMobileCustomActions(_ actions: [(String, @MainActor () -> Bool)]) {
      accessibilityCustomActions = actions.map { title, perform in
        UIAccessibilityCustomAction(name: title) { _ in perform() }
      }
    }
    func dismissContainingSheet(completion: (() -> Void)?) {
      guard let controller = containingController, controller.presentingViewController != nil else {
        completion?()
        return
      }
      controller.dismiss(animated: true, completion: completion)
    }
    func pickHTMLFile(message: String? = nil, picked: @escaping @MainActor (URL) -> Void) {
      let delegate = HTMLDocumentPickerDelegate(picked: picked)
      HTMLDocumentPickerDelegate.active[ObjectIdentifier(delegate)] = delegate
      let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.html])
      picker.delegate = delegate
      (containingController ?? window?.rootViewController)?.present(picker, animated: true)
    }
  }
  extension NativeSelectableText {
    func setAttributed(_ value: NSAttributedString) { textView.attributedText = value }
  }
  extension NativeScrollPane {
    func hideHorizontalIndicator() { scrollView.showsHorizontalScrollIndicator = false }
    func dismissKeyboardOnDrag() { scrollView.keyboardDismissMode = .onDrag }
  }
  extension NativeSearchField { func dismissKeyboard() { searchField.resignFirstResponder() } }
  extension NativeSegmentsBase {
    var chosenSegment: Int { get { selectedSegmentIndex } set { selectedSegmentIndex = newValue } }
    func configureSymbolSegments(
      _ items: [(symbol: String, title: String)], target: AnyObject, action: Selector) {
      addTarget(target, action: action, for: .valueChanged)
      for (index, item) in items.enumerated() {
        let icon = UIImage(systemName: item.symbol)
        icon?.accessibilityLabel = item.title
        insertSegment(with: icon, at: index, animated: false)
      }
    }
  }
  extension NativeMenuButton {
    func styleBookmarkFolder() {
      configuration?.baseForegroundColor = .label
      configuration?.titleLineBreakMode = .byTruncatingTail
    }
    func setTouchPrimaryTint() { configuration?.baseForegroundColor = .label }
  }
  extension NativeButton {
    fileprivate func finishPlain(hasSymbol: Bool) {
      if hasSymbol { configuration?.contentInsets = .zero }
    }
    fileprivate func finishBordered(title: String, symbol: String?, role: NativeButtonRole) {
      guard role == .standard else { return }
      var config = UIButton.Configuration.bordered()
      (config.title, config.image, config.imagePadding) = (
        title, symbol.flatMap { UIImage(systemName: $0) }, 4)
      configuration = config
    }
    func setTint(_ color: NativeColor?) { configuration?.baseForegroundColor = color }
    func clearTouchInsets() { configuration?.contentInsets = .zero }
    func setToggleStyle() {}
    func setEscapeKey(_ enabled: Bool) {}
    func styleLeadingMenuRow(image: NativeImage?) {
      configuration?.image = image
      configuration?.imagePadding = 8
      contentHorizontalAlignment = .leading
    }
    func styleBookmarkLink() { setTint(.primaryLabel) }
    func styleCompactTouchButton() {
      configuration?.contentInsets = .init(top: 4, leading: 6, bottom: 4, trailing: 6)
      configuration?.titleLineBreakMode = .byWordWrapping
    }
    func setSymbolTextStyle(_ style: NativeFont.TextStyle) {
      configuration?.preferredSymbolConfigurationForImage = .init(textStyle: style)
    }
  }
  extension NativeTextField {
    func selectAllText() { textField.selectAll(nil) }
    func resignFocus() { textField.resignFirstResponder() }
    func focusIfVisible() { if window?.isHidden == false { focus() } }
    func setReturnKey(search: Bool = false, go: Bool = false) {
      if search { textField.returnKeyType = .search }
      if go { textField.returnKeyType = .go }
    }
  }
  extension BrowserProgressBar {
    fileprivate func configurePlatform() {}
    fileprivate func applyProgress(_ fraction: Double, visible: Bool, indeterminate: Bool) {
      (indicator.isHidden, indicator.progress) = (indeterminate, Float(fraction))
    }
  }
  extension BrowserRowList {
    fileprivate func configurePlatform() {
      (list.showsSeparators, list.tableView.separatorInset, list.tableView.keyboardDismissMode) = (
        true, .zero, .onDrag)
    }
  }
  extension UITextView { fileprivate var rawText: String { get { text } set { text = newValue } } }
  extension BrowserTextEditor: UITextViewDelegate {
    func configureAddressInput() {
      (editor.autocorrectionType, editor.autocapitalizationType) = (.no, .none)
    }
    func dismissKeyboard() { editor.resignFirstResponder() }
    fileprivate func configurePlatform() {
      (editor.delegate, editor.adjustsFontForContentSizeCategory) = (self, true)
      editor.setSurface(background: .surfaceFill, cornerRadius: 8)
      addSubview(editor)
    }
    fileprivate func arrangeEditor(in rect: CGRect) { editor.place(in: rect) }
    func textViewDidChange(_ textView: UITextView) { update() }
  }
#endif
