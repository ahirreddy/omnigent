public import Foundation
public import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
  import UniformTypeIdentifiers
#endif
typealias WorkspaceLabel = NativeLabel
typealias WorkspaceButton = NativeButton
typealias WorkspaceInput = NativeTextField
typealias WorkspacePopover = NativePopover
typealias WorkspaceSegments = NativeSegments
typealias WorkspaceMenuButton = NativeMenuButton
typealias WorkspaceCommand = NativeMenuItem
typealias WorkspaceControlRow = NativeWrapRow
typealias WorkspaceRule = NativeRule
typealias WorkspaceSymbol = NativeIcon
class WorkspaceInteractiveRow: NativeLayoutView { func performAccessibilityActivate() -> Bool { false } }
class AdjustableSliderSurface: WorkspaceSurface { func adjustSlider(by delta: CGFloat) {} }
final class CommentDraft: WorkspaceSurface {
  var changed: (() -> Void)?
  var send: (() -> Void)? {
    didSet {
      #if os(macOS)
        field.submitted = send
      #endif
    }
  }
  var cancel: (() -> Void)? {
    didSet {
      #if os(macOS)
        field.escaped = cancel
      #endif
    }
  }
  var trimmed: String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
  private let minimumLines: CGFloat
  #if os(macOS)
    private let field: WorkspaceInput
    private var rawText: String { get { field.value } set { field.value = newValue } }
  #else
    private let field = UITextView()
    private let prompt: WorkspaceLabel
    private var rawText: String { get { field.text ?? "" } set { field.text = newValue } }
  #endif
  var value: String {
    get { rawText }
    set {
      guard newValue != rawText else { return }
      rawText = newValue
      edited()
    }
  }
  init(_ placeholder: String, id: String, lines: CGFloat) {
    minimumLines = lines
    #if os(macOS)
      field = WorkspaceInput(placeholder, id: id)
      super.init(frame: .zero)
      addSubview(field)
      (field.font, field.textField.maximumNumberOfLines) = (WorkspaceTextStyle.body.font, 8)
      if let cell = field.textField.cell { (cell.usesSingleLineMode, cell.wraps, cell.isScrollable) = (false, true, false) }
      field.changed = { [weak self] _ in self?.edited() }
    #else
      prompt = WorkspaceLabel(placeholder, style: .small, secondary: true, lines: 1)
      super.init(frame: .zero)
      field.identify(id, label: placeholder)
      (field.font, field.adjustsFontForContentSizeCategory, field.delegate, prompt.isUserInteractionEnabled) = (.preferredFont(forTextStyle: .body), true, self, false)
      field.setSurface(background: .secondarySystemFill, cornerRadius: 8)
      addSubviews([field, prompt])
    #endif
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  func focus() {
    #if os(macOS)
      field.focus()
      (field.textField.currentEditor() as? NSTextView)?.selectedRange = NSRange(location: value.utf16.count, length: 0)
    #else
      _ = field.becomeFirstResponder()
    #endif
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = max(1, limit.width ?? bounds.width)
    #if os(macOS)
      let (line, fit) = (ceil(WorkspaceTextStyle.body.font.boundingRectForFont.height), field.contentSizeThatFits(width: width).height)
    #else
      let (line, fit) = (ceil(field.font?.lineHeight ?? 20), field.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    #endif
    return CGSize(width: width, height: min(line * 8 + 12, max(fit, line * minimumLines + 12)))
  }
  override func placeContents() {
    field.place(in: bounds)
    #if !os(macOS)
      prompt.place(x: 6, y: 8, width: bounds.width - 12, height: prompt.intrinsicContentSize.height)
    #endif
  }
  fileprivate func edited() {
    #if !os(macOS)
      prompt.isHidden = !rawText.isEmpty
    #endif
    changed?()
    invalidateMeasurement()
  }
}
private final class FilteredTapRecognizer: BaseTapRecognizer {
  private weak var owner: NativeView?
  let shouldBegin: @MainActor (CGPoint) -> Bool
  let onTap: @MainActor (CGPoint) -> Void
  init(owner: NativeView, shouldBegin: @escaping @MainActor (CGPoint) -> Bool, onTap: @escaping @MainActor (CGPoint) -> Void) {
    (self.owner, self.shouldBegin, self.onTap) = (owner, shouldBegin, onTap)
    super.init(target: nil, action: nil)
    #if os(macOS)
      (target, action, delegate) = (self, #selector(fired), self)
    #else
      cancelsTouchesInView = false
      addTarget(self, action: #selector(fired))
    #endif
  }
  #if os(macOS)
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
  #endif
  @objc private func fired() {
    guard let owner else { return }
    let point = location(in: owner)
    #if os(macOS)
      onTap(point)
    #else
      if shouldBegin(point) { onTap(point) }
    #endif
  }
}
#if os(macOS)
  typealias NativePanGesture = NSPanGestureRecognizer
  private typealias BaseTapRecognizer = NSClickGestureRecognizer
  extension FilteredTapRecognizer: NSGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
      owner.map { shouldBegin($0.convert(event.locationInWindow, from: nil)) } ?? false
    }
  }
  extension WorkspaceInteractiveRow { override func accessibilityPerformPress() -> Bool { performAccessibilityActivate() } }
  extension AdjustableSliderSurface {
    func configureSliderAccessibility() {
      setAccessibilityElement(true)
      setAccessibilityRole(.slider)
    }
    func updateSliderAccessibilityValue(_ value: CGFloat) { setAccessibilityValue(value) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func accessibilityPerformIncrement() -> Bool { stepSlider(16) }
    override func accessibilityPerformDecrement() -> Bool { stepSlider(-16) }
    private func stepSlider(_ delta: CGFloat) -> Bool {
      adjustSlider(by: delta)
      return true
    }
  }
  nonisolated func platformValue<Value>(mac: @autoclosure () -> Value, touch: @autoclosure () -> Value) -> Value { mac() }
  func currentCGContext() -> CGContext? { NSGraphicsContext.current?.cgContext }
  func configureSingleDrag(_ pan: NativePanGesture) { pan.delaysPrimaryMouseButtonEvents = true }
  extension OmnigentPlatform.Pasteboard {
    static func copyMarkdown(text: String, html: String?) {
      let item = NSPasteboardItem()
      item.setString(text, forType: .string)
      if let html { item.setString(html, forType: .html) }
      NSPasteboard.general.clearContents()
      NSPasteboard.general.writeObjects([item])
    }
  }
  extension NativeColor { static var findHighlight: NativeColor { .findHighlightColor } }
  extension NativeView {
    var isCompactSizeClass: Bool { false }
    func enableClipping() {
      wantsLayer = true
      layer?.masksToBounds = true
    }
    func applyTouchSurfaceFill() {}
    func configureRedrawLayer() {}
    func currentAccessibilityLabel() -> String { accessibilityLabel() ?? "" }
    func applyDirection(_ context: NativeViewContext) { applyLayoutDirection(context.layoutDirection) }
    func setMobileAccessibilityActions(_ actions: @escaping @MainActor () -> [WorkspaceCommand]) {}
    func setMacAccessibilityActions(_ actions: [(String, @MainActor () -> Bool)]) { setAccessibilityCustomActions(actions.map { NSAccessibilityCustomAction(name: $0, handler: $1) }) }
    func addDoubleTap(target: AnyObject, action: Selector) {
      let tap = NSClickGestureRecognizer(target: target, action: action)
      (tap.numberOfClicksRequired, tap.delaysPrimaryMouseButtonEvents) = (2, false)
      addGestureRecognizer(tap)
    }
    func scaledCaptionRowHeight(_ base: CGFloat) -> CGFloat { 30 }
    func changedFileRowHeights(minimum: CGFloat) -> (base: CGFloat, nested: CGFloat) { (26, 34) }
    func styleSearchControls(matchCase: NativeButton, regex: NativeButton, filters: NativeButton, fields: [NativeTextField]) {
      for button in [matchCase, regex, filters] {
        button.setButtonType(.toggle)
        button.controlSize = .small
      }
      (matchCase.font, regex.font) = (.systemFont(ofSize: 11, weight: .semibold), .monospaced(size: 11, weight: .semibold))
      for field in fields { field.font = .systemFont(ofSize: 12) }
    }
  }
  extension NativeListView {
    func disableTouchEstimates(sectionHeaderHeight: CGFloat? = nil) {}
    func refreshVisibleTouchHeaders<Header: NativeView>(as _: Header.Type, _ update: (Header, Int) -> Void) {}
  }
  extension NativeFont {
    nonisolated var isMonospacedFace: Bool { isFixedPitch }
    static func caption2Scaled(_ base: NativeFont) -> NativeFont { base }
    func italicVariant() -> NativeFont { NSFontManager.shared.convert(self, toHaveTrait: .italicFontMask) }
  }
  extension NativeLabel {
    convenience init(_ value: String = "", style: WorkspaceTextStyle, secondary: Bool = false, lines: Int = 0) { self.init(value, font: style.font, secondary: secondary, lines: lines) }
    func setSelectable(_ enabled: Bool = true) { isSelectable = enabled }
  }
  extension NativeSelectableText {
    func setLineLimit(_ count: Int, lineBreakMode: NSLineBreakMode? = nil) {
      textField.maximumNumberOfLines = count
      if let lineBreakMode { textField.lineBreakMode = lineBreakMode }
    }
  }
  extension NativeSegments {
    func setSegmentSymbols(_ symbols: [String]) {
      for (index, symbol) in symbols.enumerated() { setImage(NSImage(systemSymbolName: symbol, accessibilityDescription: nil), forSegment: index) }
    }
  }
  extension NativeButton {
    func makeTransparent() { isTransparent = true }
    func setBorderless(small: Bool = false, toggle: Bool = false) {
      isBordered = false
      if small { controlSize = .small }
      if toggle { setButtonType(.toggle) }
    }
    func setAccentLinkStyle() { (contentTintColor, controlSize) = (.controlAccentColor, .small) }
    func setMacCaptionFont() { font = .preferredFont(forTextStyle: .caption1) }
    func styleBreadcrumb() { (isBordered, font, contentTintColor) = (false, .preferredFont(forTextStyle: .caption1), .secondaryLabelColor) }
    func styleDisclosure() { (symbolConfiguration, contentTintColor) = (.init(pointSize: 10, weight: .medium), .secondaryLabelColor) }
    func setMacImageLeading(_ leading: Bool) { imagePosition = leading ? .imageLeading : .imageOnly }
    func setMacKey(_ key: String, command: Bool = false, shift: Bool = false) { (keyEquivalent, keyEquivalentModifierMask) = (key, [command ? .command : [], shift ? .shift : []]) }
    func styleLeadingText(rtl: Bool = false, wraps: Bool = false, truncateMiddle: Bool = false) {
      (isBordered, alignment) = (false, rtl ? .right : .left)
      if wraps { cell?.wraps = true }
      if truncateMiddle { cell?.lineBreakMode = .byTruncatingMiddle }
    }
  }
  extension NativeTextField {
    func setBorderless() { (textField.isBordered, textField.drawsBackground, textField.focusRingType) = (false, false, .none) }
    func configureReturnKey(search: Bool = false, go submit: Bool = false) {}
    func dismissKeyboard() {}
  }
  extension NativeScrollPane {
    func hideHorizontalScroller() { scrollView.hasHorizontalScroller = false }
    func legacyHorizontalScrollerHeight(overflows: Bool) -> CGFloat { scrollView.scrollerStyle == .legacy && overflows ? 16 : 0 }
  }
  extension WorkspaceTextStyle {
    private static let specs: [Self: (CGFloat, NSFont.Weight)] = [
      .title: (16, .semibold), .heading: (13, .semibold), .body: (13, .regular), .small: (12, .regular), .caption: (11, .regular)]
    var font: NativeFont { Self.specs[self].map { .systemFont(ofSize: $0.0, weight: $0.1) } ?? CodeTypography.shared.nativeFont(size: 12) }
  }
#else
  typealias NativePanGesture = UIPanGestureRecognizer
  private typealias BaseTapRecognizer = UITapGestureRecognizer
  extension CommentDraft: UITextViewDelegate { func textViewDidChange(_ textView: UITextView) { edited() } }
  extension WorkspaceInteractiveRow { override func accessibilityActivate() -> Bool { performAccessibilityActivate() } }
  extension AdjustableSliderSurface {
    func configureSliderAccessibility() { (isAccessibilityElement, accessibilityTraits) = (true, .adjustable) }
    func updateSliderAccessibilityValue(_ value: CGFloat) { accessibilityValue = "\(Int(value))" }
    override func accessibilityIncrement() { adjustSlider(by: 16) }
    override func accessibilityDecrement() { adjustSlider(by: -16) }
  }
  nonisolated func platformValue<Value>(mac: @autoclosure () -> Value, touch: @autoclosure () -> Value) -> Value { touch() }
  func currentCGContext() -> CGContext? { UIGraphicsGetCurrentContext() }
  func configureSingleDrag(_ pan: NativePanGesture) { pan.maximumNumberOfTouches = 1 }
  extension OmnigentPlatform.Pasteboard {
    static func copyMarkdown(text: String, html: String?) {
      var item: [String: Any] = [UTType.utf8PlainText.identifier: Data(text.utf8)]
      if let html { item[UTType.html.identifier] = Data(html.utf8) }
      UIPasteboard.general.items = [item]
    }
  }
  extension NativeColor { static var findHighlight: NativeColor { .systemYellow } }
  extension NativeView {
    var isCompactSizeClass: Bool { traitCollection.horizontalSizeClass == .compact }
    func enableClipping() { clipsToBounds = true }
    func applyTouchSurfaceFill() { setSurface(background: .surfaceFill) }
    func configureRedrawLayer() { (isOpaque, contentMode) = (false, .redraw) }
    func currentAccessibilityLabel() -> String { accessibilityLabel ?? "" }
    func applyDirection(_ context: NativeViewContext) {
      let direction: UISemanticContentAttribute = context.isRightToLeft ? .forceRightToLeft : .forceLeftToRight
      guard semanticContentAttribute != direction else { return }
      semanticContentAttribute = direction
      requestLayout()
    }
    func setMobileAccessibilityActions(_ actions: @escaping @MainActor () -> [WorkspaceCommand]) {
      accessibilityCustomActionsBlock = {
        actions().map { command in
          UIAccessibilityCustomAction(name: command.title) { _ in
            command.perform()
            return true
          }
        }
      }
    }
    func setMacAccessibilityActions(_ actions: [(String, @MainActor () -> Bool)]) {}
    func addDoubleTap(target: AnyObject, action: Selector) {
      let tap = UITapGestureRecognizer(target: target, action: action)
      (tap.numberOfTapsRequired, tap.cancelsTouchesInView, isUserInteractionEnabled) = (2, false, true)
      addGestureRecognizer(tap)
    }
    func scaledCaptionRowHeight(_ base: CGFloat) -> CGFloat { ceil(UIFontMetrics(forTextStyle: .caption1).scaledValue(for: base, compatibleWith: traitCollection)) }
    func changedFileRowHeights(minimum: CGFloat) -> (base: CGFloat, nested: CGFloat) {
      let nameHeight = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection).lineHeight
      let smallHeight = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 10), compatibleWith: traitCollection).lineHeight
      let (badgeHeight, scale) = (max(16, ceil(smallHeight) + 3), max(1, traitCollection.displayScale))
      let height = { max(minimum, ceil((max(badgeHeight, $0) + 34) * scale) / scale) }
      return (height(nameHeight), height(nameHeight + smallHeight))
    }
    func styleSearchControls(matchCase: NativeButton, regex: NativeButton, filters: NativeButton, fields: [NativeTextField]) {}
  }
  extension NativeListView {
    func disableTouchEstimates(sectionHeaderHeight: CGFloat? = nil) {
      tableView.estimatedRowHeight = 0
      guard let sectionHeaderHeight else { return }
      (tableView.sectionHeaderHeight, tableView.estimatedSectionHeaderHeight, tableView.sectionFooterHeight, tableView.estimatedSectionFooterHeight) = (sectionHeaderHeight, 0, 0, 0)
    }
    func refreshVisibleTouchHeaders<Header: NativeView>(as _: Header.Type, _ update: (Header, Int) -> Void) {
      for section in Set((tableView.indexPathsForVisibleRows ?? []).map(\.section)) {
        if let header = tableView.headerView(forSection: section)?.contentView.subviews.first(where: { $0 is Header }) as? Header { update(header, section) }
      }
    }
  }
  extension NativeFont {
    nonisolated var isMonospacedFace: Bool { fontDescriptor.symbolicTraits.contains(.traitMonoSpace) }
    static func caption2Scaled(_ base: NativeFont) -> NativeFont { UIFontMetrics(forTextStyle: .caption2).scaledFont(for: base) }
    func italicVariant() -> NativeFont { fontDescriptor.withSymbolicTraits([fontDescriptor.symbolicTraits, .traitItalic]).map { UIFont(descriptor: $0, size: pointSize) } ?? self }
  }
  extension NativeLabel {
    convenience init(_ value: String = "", style: WorkspaceTextStyle, secondary: Bool = false, lines: Int = 0) {
      self.init(value, font: style.font, secondary: secondary, lines: lines)
      adjustsFontForContentSizeCategory = style != .code
    }
    func setSelectable(_ enabled: Bool = true) {}
  }
  extension NativeSelectableText {
    func setLineLimit(_ count: Int, lineBreakMode: NSLineBreakMode? = nil) {
      textView.textContainer.maximumNumberOfLines = count
      if let lineBreakMode { textView.textContainer.lineBreakMode = lineBreakMode }
    }
  }
  extension NativeSegments { func setSegmentSymbols(_ symbols: [String]) {} }
  extension NativeButton {
    func makeTransparent() {}
    func setBorderless(small: Bool = false, toggle: Bool = false) {}
    func setAccentLinkStyle() {}
    func setMacCaptionFont() {}
    func styleBreadcrumb() {
      configuration?.contentInsets = .zero
      configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
        var attributes = $0
        attributes.font = .preferredFont(forTextStyle: .caption1)
        return attributes
      }
    }
    func styleDisclosure() { isAccessibilityElement = false }
    func setMacImageLeading(_ leading: Bool) {}
    func setMacKey(_ key: String, command: Bool = false, shift: Bool = false) {}
    func styleLeadingText(rtl: Bool = false, wraps: Bool = false, truncateMiddle: Bool = false) {
      contentHorizontalAlignment = .leading
      if wraps { configuration?.titleLineBreakMode = .byWordWrapping }
    }
  }
  extension NativeTextField {
    func setBorderless() { textField.borderStyle = .none }
    func configureReturnKey(search: Bool = false, go submit: Bool = false) {
      if search { textField.returnKeyType = .search }
      if submit { textField.returnKeyType = .go }
    }
    func dismissKeyboard() { textField.resignFirstResponder() }
  }
  extension NativeScrollPane {
    func hideHorizontalScroller() { scrollView.showsHorizontalScrollIndicator = false }
    func legacyHorizontalScrollerHeight(overflows: Bool) -> CGFloat { 0 }
  }
  extension WorkspaceTextStyle {
    private static let styles: [Self: UIFont.TextStyle] = [.title: .title3, .heading: .headline, .body: .body, .small: .callout, .caption: .caption1]
    var font: NativeFont { Self.styles[self].map { .preferredFont(forTextStyle: $0) } ?? CodeTypography.shared.nativeFont(size: 12) }
  }
#endif
enum WorkspaceTextStyle { case title, heading, body, small, caption, code }
protocol WorkspaceSlotHost: NativeView {}
extension NativeView: WorkspaceSlotHost {}
extension WorkspaceSlotHost {
  func installChild<Child: NativeView>(_ slot: ReferenceWritableKeyPath<Self, Child?>, _ next: Child?) {
    let old = self[keyPath: slot]
    guard old !== next else { return }
    self[keyPath: slot] = next
    old?.removeFromSuperview()
    if let next { addSubview(next) }
  }
  func reuseChild<Child: NativeView>(_ slot: ReferenceWritableKeyPath<Self, Child?>, make: () -> Child) -> Child {
    if let existing = self[keyPath: slot] { return existing }
    let child = make()
    installChild(slot, child)
    return child
  }
  func reuseChild<Child: NativeView>(_ slot: ReferenceWritableKeyPath<Self, NativeView?>, make: () -> Child) -> Child {
    if let existing = self[keyPath: slot] as? Child { return existing }
    let child = make()
    installChild(slot, child)
    return child
  }
}
extension NativeView {
  func addSubviews(_ views: [NativeView]) { for child in views { addSubview(child) } }
  func addFilteredTap(shouldBegin: @escaping @MainActor (CGPoint) -> Bool, onTap: @escaping @MainActor (CGPoint) -> Void) { addGestureRecognizer(FilteredTapRecognizer(owner: self, shouldBegin: shouldBegin, onTap: onTap)) }
  func installChild<Child: NativeView>(_ slot: inout Child?, _ next: Child?) {
    guard slot !== next else { return }
    let old = slot
    slot = next
    old?.removeFromSuperview()
    if let next { addSubview(next) }
  }
}
extension NativeListView {
  func syncSelection(_ target: RowID?, moved: Bool) {
    setSelection(target.map { [$0] } ?? [])
    if moved, let target { reveal(target, position: .nearest) }
  }
}
extension NativeLayoutView {
  // swiftlint:disable:next function_parameter_count
  func placeLeading(_ child: NativeView, leading: CGFloat, top: CGFloat, width: CGFloat, height: CGFloat, in rect: CGRect) {
    let clamped = max(0, width)
    child.place(x: isLayoutRightToLeft ? rect.width - leading - clamped : leading, y: floor(top), width: clamped, height: height)
  }
  func placeCentered(_ child: NativeView, leading: CGFloat, width: CGFloat, height: CGFloat, in rect: CGRect) { placeLeading(child, leading: leading, top: (rect.height - height) / 2, width: width, height: height, in: rect) }
}
extension RandomAccessCollection where Index == Int, Element: Comparable {
  func edgeIndex(for value: Element) -> Int {
    var (lower, upper) = (0, count)
    while lower < upper {
      let middle = lower + (upper - lower) / 2
      if self[middle] <= value { lower = middle + 1 } else { upper = middle }
    }
    return Swift.max(0, lower - 1)
  }
}
extension NativeLabel { convenience init(inline: AttributedString) { self.init(attributed: inline, selectable: true) } }
extension NativeButton {
  var invoke: (@MainActor () -> Void)? { get { onPress } set { onPress = newValue } }
  func rename(_ label: String) {
    setTitle(label)
    setHelp(label)
  }
  func toggle(_ selected: Bool) { setSelected(selected) }
}
extension NativeSegments { var choose: ((Int) -> Void)? { get { onSelect } set { onSelect = newValue } } }
extension NativeMenuButton { var commands: @MainActor () -> [NativeMenuItem] { get { items } set { items = newValue } } }
extension NativeWrapRow {
  var trailing: Bool { get { alignsTrailing } set { alignsTrailing = newValue } }
  func show(_ controls: [NativeView]) { setViews(controls) }
}
/// Colors and metrics for workspace diff and file views.
public enum WorkspaceTheme {
  /// Monospaced body font sized by code typography preferences.
  public static var code: NativeFont { CodeTypography.shared.nativeFont(size: 12) }
  /// Line-number gutter font.
  public static var gutter: NativeFont { CodeTypography.shared.nativeFont(size: 11) }
  /// Row height for one code line.
  public static var lineHeight: CGFloat { (17 * CodeTypography.shared.scale).rounded() }
  static var animates = !UserDefaults.standard.bool(forKey: "OmnigentDisableAnimations")
  private static let tokenColors: [SyntaxToken: (NativeColor, NativeColor)] = [
    .keyword: (rgb(0.99, 0.47, 0.66), rgb(0.61, 0.14, 0.58)), .string: (rgb(0.99, 0.55, 0.40), rgb(0.77, 0.10, 0.09)),
    .comment: (rgb(0.50, 0.55, 0.60), rgb(0.36, 0.42, 0.47)), .number: (rgb(0.82, 0.75, 0.47), rgb(0.11, 0.00, 0.81)),
    .type: (rgb(0.36, 0.85, 1.0), rgb(0.04, 0.31, 0.47))]
  /// Background of added lines.
  public static func addedBackground(_ scheme: InterfaceScheme) -> NativeColor { scheme == .dark ? rgb(0.16, 0.33, 0.20, 0.55) : rgb(0.86, 0.97, 0.88) }
  /// Background of removed lines.
  public static func removedBackground(_ scheme: InterfaceScheme) -> NativeColor { scheme == .dark ? rgb(0.42, 0.16, 0.18, 0.55) : rgb(1.0, 0.90, 0.90) }
  static func lineBackground(_ kind: DiffLineKind?, _ scheme: InterfaceScheme) -> NativeColor {
    kind == .added ? addedBackground(scheme) : kind == .removed ? removedBackground(scheme) : kind == .context ? .clear : NativeColor.secondaryLabel.withAlphaComponent(0.06)
  }
  /// Stronger tint marking the changed span of a paired line.
  public static func spanBackground(_ kind: DiffLineKind, _ scheme: InterfaceScheme) -> NativeColor {
    kind == .added ? NativeColor.systemGreen.withAlphaComponent(scheme == .dark ? 0.45 : 0.30) : kind == .removed ? NativeColor.systemRed.withAlphaComponent(scheme == .dark ? 0.45 : 0.25) : .clear
  }
  /// Background of hunk headers.
  public static func hunkBackground(_ scheme: InterfaceScheme) -> NativeColor { scheme == .dark ? rgb(0.17, 0.20, 0.30) : rgb(0.93, 0.95, 1.0) }
  /// Gutter background.
  public static func gutterBackground(_ scheme: InterfaceScheme) -> NativeColor { (scheme == .dark ? NativeColor.white : .black).withAlphaComponent(scheme == .dark ? 0.03 : 0.025) }
  /// Badge color for each changed file status.
  public static func statusColor(_ status: ChangeStatus) -> NativeColor { status == .created ? .systemGreen : status == .modified ? .systemOrange : status == .deleted ? .systemRed : .secondaryLabel }
  /// Highlight color of a search match.
  public static func matchBackground(_ scheme: InterfaceScheme) -> NativeColor { NativeColor.systemYellow.withAlphaComponent(scheme == .dark ? 0.35 : 0.45) }
  /// Color for a syntax token.
  public static func tokenColor(_ token: SyntaxToken, _ scheme: InterfaceScheme) -> NativeColor { tokenColors[token].map { scheme == .dark ? $0.0 : $0.1 } ?? .primaryLabel }
  private static func rgb(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> NativeColor { NativeColor(red: red, green: green, blue: blue, alpha: alpha) }
}
extension WorkspaceFailure {
  private static let titles: [Kind: String] = [
    .notConnected: "Not Connected", .invalidInput: "Invalid Request", .notFound: "Not Found", .notChanged: "No Changes",
    .unavailable: "No Workspace", .forbidden: "No Access", .runnerOffline: "Agent Is Asleep",
    .searchDisabled: "Search Unavailable", .searchFailed: "Search Failed", .server: "Could Not Load"]
  var presentationTitle: String { Self.titles[kind] ?? "Could Not Load" }
}
struct PathMenu {
  typealias Command = WorkspaceCommand
  static var fileManagerName: String { platformValue(mac: "Finder", touch: "Files") }
  let path: String
  let source: any WorkspaceDataSource
  let actions: WorkspaceActions
  var isFile = true
  var leadingCommands: [Command] = []
  var menuItems: [NativeMenuItem] {
    func item(_ title: String, _ action: ((String) -> Void)?, _ arg: String, symbol: String? = nil, id: String? = nil) -> Command? {
      action.map { handler in Command(title: title, symbol: symbol, identifier: id) { handler(arg) } }
    }
    let file = isFile ? [
      item(String(localized: "Quick Look"), actions.quickLook, path, symbol: "eye"),
      item(String(localized: "Share…"), actions.share, path, symbol: "square.and.arrow.up"),
      item(String(localized: "Download…"), actions.download, path, symbol: "arrow.down.circle", id: "workspace.download"),
    ].compactMap(\.self) : []
    var location = [Command(title: String(localized: "Copy Path")) { Pasteboard.copy(path) }]
    if let absolute = source.absoluteLocation(of: path) {
      location += [
        Command(title: String(localized: "Copy Absolute Path")) { Pasteboard.copy(absolute) },
        item(String(localized: "Reveal in \(Self.fileManagerName)"), actions.reveal, absolute),
        item(String(localized: "Open in Editor"), actions.openExternally, absolute),
      ].compactMap(\.self)
    }
    let mention = [item(String(localized: "Mention in Message"), actions.mention, path)].compactMap(\.self)
    return [leadingCommands, file, location, mention].filter { !$0.isEmpty }.enumerated().flatMap { groupIndex, group in
      group.enumerated().map { itemIndex, command in
        var entry = command
        if groupIndex > 0 && itemIndex == 0 { entry.separatorBefore = true }
        return entry
      }
    }
  }
  var listActions: [NativeListAction] {
    menuItems.map { NativeListAction(title: $0.title, symbol: $0.symbol, identifier: $0.identifier, isDestructive: $0.isDestructive, isEnabled: $0.isEnabled, separatorBefore: $0.separatorBefore, perform: $0.perform) }
  }
}
extension PathMenu {
  init(entry: WorkspaceEntry, model: FileTreeModel, source: any WorkspaceDataSource, actions: WorkspaceActions) {
    let root = Command(title: String(localized: "Show Folder as Tree Root"), symbol: "folder") { Task { await model.showFolder(entry.path) } }
    self.init(path: entry.path, source: source, actions: actions, isFile: !entry.kind.isDirectory, leadingCommands: entry.kind.isDirectory ? [root] : [])
  }
  init(file: ChangedFile, source: any WorkspaceDataSource, actions: WorkspaceActions) { self.init(path: file.path, source: source, actions: actions, isFile: file.status != .deleted) }
}
