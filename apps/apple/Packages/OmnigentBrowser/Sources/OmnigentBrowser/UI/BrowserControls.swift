public import CoreGraphics
internal import Foundation
public import OmnigentPlatform
internal import QuartzCore
internal import UniformTypeIdentifiers
internal import os
#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
enum BrowserTouchBackground { case system, surface, grouped }
/// Evaluates `mac` on macOS and `touch` on iOS/iPadOS.
nonisolated public func browserValue<Value>(mac: @autoclosure () -> Value, touch: @autoclosure () -> Value) -> Value {
  #if os(macOS)
    mac()
  #else
    touch()
  #endif
}
extension String {
  nonisolated var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
  nonisolated var searchWords: [String] { lowercased().split(whereSeparator: \.isWhitespace).map(Self.init) }
}
extension URL {
  nonisolated var cleanHost: String? { host(percentEncoded: false) }
}
extension Logger { nonisolated static func browser(_ category: String) -> Self { Self(subsystem: "ai.omnigent.browser", category: category) } }
/// Horizontal progress bar shared by local and remote browser panes.
public final class BrowserProgressBar: NativeLayoutView {
  #if os(macOS)
    private let indicator = NSProgressIndicator()
  #else
    private let indicator = UIProgressView()
  #endif
  private var lastState: (visible: Bool, fraction: Double, indeterminate: Bool)?
  /// Creates a bar sized by its superview.
  public override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      (indicator.style, indicator.maxValue, indicator.isIndeterminate) = (.bar, 1, false)
    #endif
    addSubview(indicator)
  }
  /// Updates visibility, determinate progress (`0...1`), and indeterminate state.
  public func update(visible: Bool, value: Double, indeterminate: Bool = false) {
    let fraction = value.isFinite ? min(1, max(0, value)) : 0
    if let last = lastState, last.visible == visible, last.indeterminate == indeterminate,
      !visible || last.fraction == fraction
    {
      return
    }
    lastState = (visible, fraction, indeterminate)
    isHidden = !visible
    #if os(macOS)
      indicator.isIndeterminate = indeterminate
      if indeterminate && visible { indicator.startAnimation(nil) } else {
        indicator.stopAnimation(nil)
        indicator.doubleValue = fraction
      }
    #else
      (indicator.isHidden, indicator.progress) = (indeterminate, Float(fraction))
    #endif
  }
}
extension NativeView {
  /// Styles an address-bar pill capsule with focus border and translucent fill.
  public func styleBrowserAddressCapsule(focused: Bool, height: CGFloat, continuous: Bool = true) {
    setSurface(background: NativeColor.primaryLabel.withAlphaComponent(focused ? 0.11 : 0.07), border: NativeColor.controlAccent.withAlphaComponent(0.6), borderWidth: focused ? 1.5 : 0, cornerRadius: height / 2, continuous: continuous)
  }
  func addSubviews(_ views: [NativeView]) { views.forEach(addSubview) }
  func leadingX(in rect: CGRect, offset: CGFloat, width: CGFloat) -> CGFloat { isLayoutRightToLeft ? rect.maxX - offset - width : rect.minX + offset }
  func placeCentered(_ child: NativeView, in rect: CGRect, inset: CGFloat, top: (CGSize) -> CGFloat) {
    let size = child.contentSizeThatFits(width: max(1, rect.width - inset))
    child.place(x: floor(rect.midX - size.width / 2), y: top(size), width: size.width, height: size.height)
  }
  func applyPopoverShadow() { if let target = shadowLayer { (target.shadowOpacity, target.shadowRadius, target.shadowOffset) = (0.22, 8, CGSize(width: 0, height: browserValue(mac: -4, touch: 4))) } }
}
extension NativePopover {
  func toggle(_ content: () -> NativeView, size: CGSize, from anchor: NativeView) { if isPresented { close() } else { present(content(), size: size, from: anchor) } }
}
extension NSAttributedString {
  @MainActor static func styled(_ text: String, font: NativeFont = .preferredFont(forTextStyle: .body), color: NativeColor = .primaryLabel) -> NSAttributedString {
    NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
  }
}
extension NativeLabel {
  static func browser(_ text: String = "", secondary: Bool = false, lines: Int = 1, style: NativeFont.TextStyle = .body) -> NativeLabel {
    NativeLabel(text, font: .preferredFont(forTextStyle: style), secondary: secondary, lines: lines)
  }
}
extension NativeStack {
  static func centered(_ views: [NativeView], spacing: CGFloat = 8) -> NativeStack { NativeStack(.vertical, spacing: spacing, alignment: .center).withSpace().with(views).withSpace() }
  @discardableResult func with(_ view: NativeView, fixed: CGFloat? = nil, share: CGFloat? = nil) -> Self {
    if let fixed { append(view, fixed: fixed) } else if let share { append(view, share: share) } else { append(view) }
    return self
  }
  @discardableResult func with(_ views: [NativeView], fixed: CGFloat? = nil, share: CGFloat? = nil) -> Self {
    views.forEach { with($0, fixed: fixed, share: share) }
    return self
  }
  @discardableResult func withSpace() -> Self {
    appendSpace()
    return self
  }
}
extension NativeButton {
  static func plain(_ title: String, symbol: String? = nil, id: String? = nil, pressed: (@MainActor () -> Void)? = nil) -> NativeButton {
    let button = NativeButton(title, symbol: symbol, role: .standard, id: id, iconOnly: symbol != nil, pressed: pressed)
    #if os(macOS)
      button.isBordered = false
    #else
      if symbol != nil { button.configuration?.contentInsets = .zero }
    #endif
    return button
  }
  static func bordered(_ title: String, symbol: String? = nil, role: NativeButtonRole = .standard, id: String? = nil, pressed: (@MainActor () -> Void)? = nil) -> NativeButton {
    let button = NativeButton(title, symbol: symbol, role: role, id: id, pressed: pressed)
    #if !os(macOS)
      if role == .standard {
        var config = UIButton.Configuration.bordered()
        (config.title, config.image, config.imagePadding) = (title, symbol.flatMap { UIImage(systemName: $0) }, 4)
        button.configuration = config
      }
    #endif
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
    groups.reduce(into: []) { result, entries in
      guard var items = entries.isEmpty ? nil : entries else { return }
      if !result.isEmpty { items[0].separatorBefore = true }
      result.append(contentsOf: items)
    }
  }
}
final class BrowserMessagePanel: NativeLayoutView {
  private let content = NativeStack(.vertical, spacing: 14)
  static func unavailable(requested: BrowserEngineKind, error: BrowserError, controller: BrowserController) -> BrowserMessagePanel {
    let fallback: [NativeButton] = requested == .system ? [] : [.bordered("Use \(BrowserEngineKind.system.displayName)", role: .primary) { controller.switchEngine(to: .system) }]
    return BrowserMessagePanel(title: "\(requested.displayName) is unavailable", message: error.localizedDescription, actions: fallback + [.bordered("Retry") { controller.retry() }], id: "browser.engineUnavailable")
  }
  static func certificate(_ prompt: BrowserCertificatePrompt, allowsProceeding: Bool, resolve: @escaping (Bool) -> Void) -> BrowserMessagePanel {
    let host = prompt.url?.cleanHost
    let proceed: [NativeButton] = prompt.isOverridable && allowsProceeding ? [.bordered("Proceed to \(host ?? "the site") (unsafe)", id: "browser.certificate.proceed") { resolve(true) }] : []
    let detail = prompt.subject.isEmpty && prompt.issuer.isEmpty ? "" : "Certificate: \(prompt.subject), issued by \(prompt.issuer). Error \(prompt.errorCode)."
    return BrowserMessagePanel(title: "Your connection is not private", message: "\(host ?? "This site") may be impersonating the real site. \(prompt.message)", detail: detail, actions: [.bordered("Go Back", role: .primary, id: "browser.certificate.back") { resolve(false) }] + proceed, id: "browser.certificate.interstitial")
  }
  private init(title: String, message text: String, detail: String? = nil, actions: [NativeButton], id: String) {
    super.init(frame: .zero)
    identify(id)
    let (tint, heading) = (detail != nil ? NativeColor.systemRed : .primaryLabel, NativeLabel.browser(title, lines: 0, style: .title2))
    heading.textColor = tint
    let header = NativeStack(.horizontal, spacing: 10).with(NativeIcon(symbol: detail == nil ? "exclamationmark.triangle" : "exclamationmark.shield.fill", pointSize: 24, tintColor: tint), fixed: 30).with(heading, share: 1)
    let (body, message) = (NSMutableAttributedString(attributedString: .styled(text)), NativeSelectableText())
    if let detail, !detail.isEmpty { body.append(.styled("\n\n\(detail)", font: .monospaced(size: 12), color: .systemGray)) }
    #if os(macOS)
      message.textField.attributedStringValue = body
    #else
      message.textView.attributedText = body
    #endif
    addSubview(content.with(header).with(NativeScrollPane(content: message), share: 1).with(NativeWrapRow(spacing: 8, views: actions)))
    setSurface(background: .windowBackground)
    onAppearanceChange { [weak self] in self?.setSurface(background: .windowBackground) }
  }
  override func arrange(in rect: CGRect) {
    let width = max(1, min(rect.width - 48, 520))
    let height = min(max(1, rect.height - 48), content.contentSizeThatFits(width: width).height)
    content.place(x: floor((rect.width - width) / 2), y: max(24, floor((rect.height - height) / 2)), width: width, height: height)
  }
}
final class BrowserBanner: NativeBlurSurface {
  convenience init(error: BrowserError, dismiss: (@MainActor () -> Void)? = nil) {
    self.init(text: error.localizedDescription, symbol: "exclamationmark.triangle.fill", actions: dismiss.map { [.plain("Dismiss", symbol: "xmark", pressed: $0)] } ?? [], lines: 3, id: dismiss == nil ? "browser.errorBanner" : "browser.tab.errorBanner")
  }
  convenience init(blocked: BrowserBlockedPopup, open: @escaping @MainActor () -> Void, dismiss: @escaping @MainActor () -> Void) {
    self.init(text: "Popup blocked: \(blocked.url?.absoluteString ?? "a window")", symbol: "rectangle.on.rectangle.slash", actions: (blocked.url == nil ? [] : [.bordered("Open", pressed: open)]) + [.plain("Dismiss", symbol: "xmark", pressed: dismiss)], id: "browser.popupBlocked")
  }
  private init(text: String, symbol: String, actions: [NativeButton], lines: Int = 1, id: String) {
    let label = NativeLabel.browser(text, lines: lines, style: .callout)
    label.setToolTip(text)
    super.init(style: .popover, cornerRadius: 8, content: NativeStack(.horizontal, spacing: 8, insets: ContentInsets(horizontal: 10, vertical: 8)).with(NativeIcon(symbol: symbol, tintColor: .primaryLabel), fixed: 20).with(label, share: 1).with(actions))
    identify(id)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = min(limit.width ?? 480, 480)
    let measured = super.preferredSize(in: .init(width: width, height: limit.height))
    return CGSize(width: min(width, max(measured.width, 120)), height: max(34, measured.height))
  }
}
final class BrowserRowList: NativeLayoutView {
  let list: NativeListView<Int, Int>
  private var onSelect: ((Int) -> Void)?
  private var currentReuseID = "browser.row"
  var emptyView: NativeView? { get { list.emptyView } set { list.emptyView = newValue } }
  var selectionChanged: ((Int) -> Void)? {
    get { onSelect }
    set { (onSelect, list.selectionMode) = (newValue, newValue == nil ? .none : .single()) }
  }
  init(rowHeight: CGFloat) {
    list = NativeListView(style: .plain, rowHeight: .fixed(rowHeight))
    super.init(frame: .zero)
    (list.usesAlternatingRowBackgrounds, list.onSelectionChanged) = (true, { [weak self] in self?.onSelect?($0.first ?? -1) })
    #if !os(macOS)
      (list.showsSeparators, list.tableView.separatorInset, list.tableView.keyboardDismissMode) = (true, .zero, .onDrag)
    #endif
    addSubview(list)
  }
  func setEmpty(_ text: String, secondary: Bool = false, lines: Int = 0, style: NativeFont.TextStyle = .body) {
    let label = NativeLabel.browser(text, secondary: secondary, lines: lines, style: style)
    label.align(.center)
    emptyView = NativeStack.centered([label])
  }
  func show<Item, Row: NativeView>(_ items: [Item], make: @escaping () -> Row, update: @escaping (Row, Item) -> Void) {
    let reuseID = String(reflecting: Row.self)
    let changed = reuseID != currentReuseID
    (currentReuseID, list.reuseID, list.makeRow) = (reuseID, { _ in reuseID }, { _ in make() })
    list.configureRow = { view, index, _ in if let row = view as? Row, items.indices.contains(index) { update(row, items[index]) } }
    list.apply(rows: Array(items.indices), forceReload: changed)
  }
}
final class BrowserTextEditor: NativeLayoutView {
  let editor = BrowserTextEditorControl()
  private let placeholder = NativeLabel.browser("", secondary: true), placeholderHost = NativeLayoutView()
  #if os(macOS)
    private let scrollView = NSScrollView()
  #endif
  var changed: ((String) -> Void)?
  var text: String {
    get { editor.rawText }
    set { (editor.rawText, placeholder.isHidden) = (newValue, !newValue.isEmpty) }
  }
  init(_ title: String, identifier: String) {
    super.init(frame: .zero)
    (placeholder.value, placeholderHost.hitTestBehavior, editor.font) = (title, .ignoreAll, .preferredFont(forTextStyle: .body))
    placeholder.configureAccessibility(isElement: false)
    placeholderHost.addSubview(placeholder)
    editor.configureAccessibility(id: identifier, label: title)
    #if os(macOS)
      (editor.delegate, scrollView.documentView, scrollView.hasVerticalScroller, scrollView.autohidesScrollers, scrollView.borderType) = (self, editor, true, true, .bezelBorder)
      (editor.textContainerInset, editor.isRichText, editor.allowsUndo, editor.autoresizingMask, editor.isVerticallyResizable, editor.isHorizontallyResizable) = (CGSize(width: 2, height: 6), false, true, [.width], true, false)
      editor.textContainer?.widthTracksTextView = true
      addSubview(scrollView)
    #else
      (editor.delegate, editor.adjustsFontForContentSizeCategory) = (self, true)
      editor.setSurface(background: .surfaceFill, cornerRadius: 8)
      addSubview(editor)
    #endif
    addSubview(placeholderHost)
  }
  fileprivate func update() {
    placeholder.isHidden = !text.isEmpty
    changed?(text)
  }
  override func arrange(in rect: CGRect) {
    #if os(macOS)
      scrollView.place(in: rect)
      let (size, limit) = (scrollView.contentSize, CGFloat.greatestFiniteMagnitude)
      (editor.minSize, editor.maxSize) = (size, CGSize(width: limit, height: limit))
      if editor.frame.width != size.width || editor.frame.height < size.height { editor.setFrameSize(CGSize(width: size.width, height: max(editor.frame.height, size.height))) }
    #else
      editor.place(in: rect)
    #endif
    placeholderHost.place(in: rect)
    placeholder.place(x: 8, y: 8, width: max(0, rect.width - 16), height: placeholder.intrinsicContentSize.height)
  }
}
final class BrowserOffscreenHost {
  #if os(macOS)
    private var panel: NSPanel?
  #endif
  func mount(_ view: BrowserPlatformView, viewport: CGSize) {
    #if os(macOS)
      let panel = NSPanel(contentRect: NSRect(origin: CGPoint(x: -40_000, y: -40_000), size: viewport), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
      (panel.isReleasedWhenClosed, panel.ignoresMouseEvents, panel.hidesOnDeactivate, panel.isExcludedFromWindowsMenu, panel.collectionBehavior) = (false, true, false, true, [.transient, .ignoresCycle])
      (view.frame, view.autoresizingMask, panel.contentView, self.panel) = (NSRect(origin: .zero, size: viewport), [.width, .height], view, panel)
      panel.orderBack(nil)
    #endif
  }
  func close() {
    #if os(macOS)
      panel?.contentView = nil
      panel?.close()
      panel = nil
    #endif
  }
}
#if os(macOS)
  typealias BrowserTextEditorControl = NSTextView
  typealias BrowserTextFieldBase = NSTextField
  extension NSTextField {
    /// Configures a borderless, single-line address input field for a pill capsule.
    public func configureBrowserAddressInput(placeholder: String = "Search or enter address") {
      (isBordered, drawsBackground, focusRingType, lineBreakMode, placeholderString) = (false, false, .none, .byTruncatingMiddle, placeholder)
    }
    /// Disables automatic spelling and text replacement on the active field editor.
    public func disableBrowserAddressAutocorrect() {
      if let editor = currentEditor() as? NSTextView { (editor.isAutomaticTextReplacementEnabled, editor.isAutomaticSpellingCorrectionEnabled) = (false, false) }
    }
  }
  func currentCGContext() -> CGContext? { NSGraphicsContext.current?.cgContext }
  func revealFileInFinder(_ url: URL) -> Bool {
    NSWorkspace.shared.activateFileViewerSelecting([url])
    return true
  }
  func observeAppTermination(_ handler: @escaping @MainActor () -> Void) -> (any NSObjectProtocol)? {
    NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated(handler) }
  }
  func resolvedExternalApplication(for url: URL) -> (available: Bool, name: String?) {
    guard let appURL = NSWorkspace.shared.urlForApplication(toOpen: url) else { return (false, nil) }
    let bundle = Bundle(url: appURL)
    return (true, bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String ?? appURL.deletingPathExtension().lastPathComponent)
  }
  extension NativeImage {
    static func render(size: CGSize, description: String? = nil, draw: @escaping (CGContext, CGRect) -> Void) -> NativeImage {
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
    func preferredFont(for style: NativeFont.TextStyle) -> NativeFont { .preferredFont(forTextStyle: style) }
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
      (panel.allowedContentTypes, panel.message) = ([.html], message)
      panel.beginSheetModal(for: window) { if $0 == .OK, let url = panel.url { picked(url) } }
    }
  }
  extension NativeScrollPane { func dismissKeyboardOnDrag() {} }
  extension NativeSearchField { func dismissKeyboard() {} }
  extension NativeSegmentsBase {
    var chosenSegment: Int { get { selectedSegment } set { selectedSegment = newValue } }
    func configureSymbolSegments(_ items: [(symbol: String, title: String)], target: AnyObject, action: Selector) {
      (segmentCount, self.target, self.action) = (items.count, target, action)
      for (index, item) in items.enumerated() {
        setImage(NSImage(systemSymbolName: item.symbol, accessibilityDescription: item.title), forSegment: index)
        setToolTip(item.title, forSegment: index)
      }
    }
  }
  extension NativeButton {
    func setTint(_ color: NativeColor?) { contentTintColor = color }
    func clearTouchInsets() {}
    func setToggleStyle() { setButtonType(.pushOnPushOff) }
    func setEscapeKey(_ enabled: Bool) { keyEquivalent = enabled ? "\u{1b}" : "" }
    func styleLeadingMenuRow(image: NativeImage?) { (self.image, imagePosition, alignment) = (image, .imageLeading, .natural) }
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
    func setReturnKey(search: Bool) {}
  }
  extension NSTextView { fileprivate var rawText: String { get { string } set { string = newValue } } }
  extension BrowserTextEditor: NSTextViewDelegate {
    func configureAddressInput() {}
    func dismissKeyboard() {}
    func textDidChange(_ notification: Notification) { update() }
  }
#else
  typealias BrowserTextEditorControl = UITextView
  typealias BrowserTextFieldBase = UITextField
  func currentCGContext() -> CGContext? { UIGraphicsGetCurrentContext() }
  func revealFileInFinder(_ url: URL) -> Bool { false }
  func observeAppTermination(_ handler: @escaping @MainActor () -> Void) -> (any NSObjectProtocol)? { nil }
  func resolvedExternalApplication(for url: URL) -> (available: Bool, name: String?) { (true, nil) }
  private final class HTMLDocumentPickerDelegate: NSObject, UIDocumentPickerDelegate {
    static let active = NSMapTable<UIDocumentPickerViewController, HTMLDocumentPickerDelegate>.weakToStrongObjects()
    let picked: @MainActor (URL) -> Void
    init(picked: @escaping @MainActor (URL) -> Void) { self.picked = picked }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
      Self.active.removeObject(forKey: controller)
      if let url = urls.first { picked(url) }
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { Self.active.removeObject(forKey: controller) }
  }
  extension NativeImage {
    static func render(size: CGSize, description: String? = nil, draw: @escaping (CGContext, CGRect) -> Void) -> NativeImage {
      UIGraphicsImageRenderer(size: size).image { draw($0.cgContext, CGRect(origin: .zero, size: size)) }
    }
  }
  extension NativeView {
    var isCompactWidth: Bool { traitCollection.horizontalSizeClass == .compact }
    var isAccessibilityTextSize: Bool { traitCollection.preferredContentSizeCategory.isAccessibilityCategory }
    fileprivate var shadowLayer: CALayer? { layer }
    func preferredFont(for style: NativeFont.TextStyle) -> NativeFont { .preferredFont(forTextStyle: style, compatibleWith: traitCollection) }
    func keyboardAdjustedBounds(in rect: CGRect) -> CGRect {
      var area = rect.inset(by: safeAreaInsets)
      let keyboard = keyboardLayoutGuide.layoutFrame
      if keyboard.height > 0 { area.size.height = max(0, min(area.height, keyboard.minY - area.minY)) }
      return area
    }
    func applyTouchBackground(_ style: BrowserTouchBackground) {
      if style == .surface { setSurface(background: .surfaceFill) }
      else { backgroundColor = style == .system ? .systemBackground : .systemGroupedBackground }
    }
    func hideAccessibilityElements() { accessibilityElementsHidden = true }
    func configureCanvasRedraw() { (isOpaque, contentMode) = (false, .redraw) }
    func setMobileCustomActions(_ actions: [(String, @MainActor () -> Bool)]) { accessibilityCustomActions = actions.map { title, perform in UIAccessibilityCustomAction(name: title) { _ in perform() } } }
    func dismissContainingSheet(completion: (() -> Void)?) { if let controller = containingController, controller.presentingViewController != nil { controller.dismiss(animated: true, completion: completion) } else { completion?() } }
    func pickHTMLFile(message: String? = nil, picked: @escaping @MainActor (URL) -> Void) {
      guard let presenter = containingController ?? window?.rootViewController,
        presenter.presentedViewController == nil, !presenter.isBeingDismissed, !presenter.isBeingPresented
      else { return }
      let (delegate, picker) = (HTMLDocumentPickerDelegate(picked: picked), UIDocumentPickerViewController(forOpeningContentTypes: [.html]))
      HTMLDocumentPickerDelegate.active.setObject(delegate, forKey: picker)
      picker.delegate = delegate
      presenter.present(picker, animated: true)
    }
  }
  extension NativeScrollPane { func dismissKeyboardOnDrag() { scrollView.keyboardDismissMode = .onDrag } }
  extension NativeSearchField { func dismissKeyboard() { searchField.resignFirstResponder() } }
  extension NativeSegmentsBase {
    var chosenSegment: Int { get { selectedSegmentIndex } set { selectedSegmentIndex = newValue } }
    func configureSymbolSegments(_ items: [(symbol: String, title: String)], target: AnyObject, action: Selector) {
      addTarget(target, action: action, for: .valueChanged)
      for (index, item) in items.enumerated() {
        let icon = UIImage(systemName: item.symbol)
        icon?.accessibilityLabel = item.title
        insertSegment(with: icon, at: index, animated: false)
      }
    }
  }
  extension NativeButton {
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
    func setSymbolTextStyle(_ style: NativeFont.TextStyle) { configuration?.preferredSymbolConfigurationForImage = .init(textStyle: style) }
  }
  extension NativeTextField {
    func selectAllText() { textField.selectAll(nil) }
    func resignFocus() { textField.resignFirstResponder() }
    func focusIfVisible() { if window?.isHidden == false { focus() } }
    func setReturnKey(search: Bool) { textField.returnKeyType = search ? .search : .go }
  }
  extension UITextView { fileprivate var rawText: String { get { text } set { text = newValue } } }
  extension BrowserTextEditor: UITextViewDelegate {
    func configureAddressInput() { (editor.autocorrectionType, editor.autocapitalizationType) = (.no, .none) }
    func dismissKeyboard() { editor.resignFirstResponder() }
    func textViewDidChange(_ textView: UITextView) { update() }
  }
#endif
