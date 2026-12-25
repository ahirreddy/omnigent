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

#if os(macOS)
  typealias NativePanGesture = NSPanGestureRecognizer

  nonisolated func platformValue<Value>(
    mac: @autoclosure () -> Value, touch: @autoclosure () -> Value
  ) -> Value { mac() }
  func currentCGContext() -> CGContext? { NSGraphicsContext.current?.cgContext }
  func configureSingleDrag(_ pan: NativePanGesture) { pan.delaysPrimaryMouseButtonEvents = true }

  class WorkspaceInteractiveRow: NativeLayoutView {
    func performAccessibilityActivate() -> Bool { false }
    override func accessibilityPerformPress() -> Bool { performAccessibilityActivate() }
  }

  class AdjustableSliderSurface: WorkspaceSurface {
    func adjustSlider(by delta: CGFloat) {}
    func configureSliderAccessibility() {
      setAccessibilityElement(true)
      setAccessibilityRole(.slider)
    }
    func updateSliderAccessibilityValue(_ value: CGFloat) { setAccessibilityValue(value) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func accessibilityPerformIncrement() -> Bool {
      adjustSlider(by: 16)
      return true
    }
    override func accessibilityPerformDecrement() -> Bool {
      adjustSlider(by: -16)
      return true
    }
  }

  final class CommentDraft: WorkspaceSurface {
    var changed: (() -> Void)?
    var send: (() -> Void)? { didSet { field.submitted = send } }
    var cancel: (() -> Void)? { didSet { field.escaped = cancel } }
    var trimmed: String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
    var value: String {
      get { field.value }
      set {
        guard newValue != field.value else { return }
        field.value = newValue
        edited()
      }
    }
    private let minimumLines: CGFloat
    private let field: WorkspaceInput

    init(_ placeholder: String, id: String, lines: CGFloat) {
      (minimumLines, field) = (lines, WorkspaceInput(placeholder, id: id))
      super.init(frame: .zero)
      addSubview(field)
      field.font = WorkspaceTextStyle.body.font
      field.textField.maximumNumberOfLines = 8
      field.textField.cell?.usesSingleLineMode = false
      field.textField.cell?.wraps = true
      field.textField.cell?.isScrollable = false
      field.changed = { [weak self] _ in self?.edited() }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func focus() {
      field.focus()
      (field.textField.currentEditor() as? NSTextView)?.selectedRange = NSRange(
        location: value.utf16.count, length: 0)
    }
    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let width = max(1, limit.width ?? bounds.width)
      let line = ceil(WorkspaceTextStyle.body.font.boundingRectForFont.height)
      return CGSize(
        width: width,
        height: min(
          line * 8 + 12,
          max(field.contentSizeThatFits(width: width).height, line * minimumLines + 12)))
    }
    private func edited() {
      changed?()
      invalidateMeasurement()
    }
  }

  private final class FilteredClickRecognizer: NSClickGestureRecognizer,
    NSGestureRecognizerDelegate
  {
    private weak var owner: NSView?
    let shouldBegin: @MainActor (CGPoint) -> Bool
    let onTap: @MainActor (CGPoint) -> Void
    init(
      owner: NSView, shouldBegin: @escaping @MainActor (CGPoint) -> Bool,
      onTap: @escaping @MainActor (CGPoint) -> Void
    ) {
      (self.owner, self.shouldBegin, self.onTap) = (owner, shouldBegin, onTap)
      super.init(target: nil, action: nil)
      (target, action, delegate) = (self, #selector(fired), self)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    @objc private func fired() { if let owner { onTap(location(in: owner)) } }
    func gestureRecognizer(
      _ gestureRecognizer: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent
    ) -> Bool { owner.map { shouldBegin($0.convert(event.locationInWindow, from: nil)) } ?? false }
  }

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
    func applyDirection(_ context: NativeViewContext) {
      applyLayoutDirection(context.layoutDirection)
    }
    func setMobileAccessibilityActions(_ actions: @escaping @MainActor () -> [WorkspaceCommand]) {}
    func setMacAccessibilityActions(_ actions: [(String, @MainActor () -> Bool)]) {
      setAccessibilityCustomActions(
        actions.map { NSAccessibilityCustomAction(name: $0, handler: $1) })
    }
    func addFilteredTap(
      shouldBegin: @escaping @MainActor (CGPoint) -> Bool,
      onTap: @escaping @MainActor (CGPoint) -> Void
    ) {
      addGestureRecognizer(
        FilteredClickRecognizer(owner: self, shouldBegin: shouldBegin, onTap: onTap))
    }
    func addDoubleTap(target: AnyObject, action: Selector) {
      let tap = NSClickGestureRecognizer(target: target, action: action)
      tap.numberOfClicksRequired = 2
      tap.delaysPrimaryMouseButtonEvents = false
      addGestureRecognizer(tap)
    }
    func scaledCaptionRowHeight(_ base: CGFloat) -> CGFloat { 30 }
    func changedFileRowHeights(minimum: CGFloat) -> (base: CGFloat, nested: CGFloat) { (26, 34) }
    func styleSearchControls(
      matchCase: NativeButton, regex: NativeButton, filters: NativeButton, fields: [NativeTextField]
    ) {
      for button in [matchCase, regex, filters] {
        button.setButtonType(.toggle)
        button.controlSize = .small
      }
      matchCase.font = .systemFont(ofSize: 11, weight: .semibold)
      regex.font = .monospaced(size: 11, weight: .semibold)
      for field in fields { field.font = .systemFont(ofSize: 12) }
    }
  }

  extension NativeListView {
    func disableTouchEstimates(sectionHeaderHeight: CGFloat? = nil) {}
    func refreshVisibleTouchHeaders<Header: NativeView>(
      as _: Header.Type, _ update: (Header, Int) -> Void
    ) {}
  }

  extension NativeFont {
    nonisolated var isMonospacedFace: Bool { isFixedPitch }
    static func caption2Scaled(_ base: NativeFont) -> NativeFont { base }
    func italicVariant() -> NativeFont {
      NSFontManager.shared.convert(self, toHaveTrait: .italicFontMask)
    }
  }

  extension NativeLabel {
    convenience init(
      _ value: String = "", style: WorkspaceTextStyle, secondary: Bool = false, lines: Int = 0
    ) { self.init(value, font: style.font, secondary: secondary, lines: lines) }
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
      for (index, symbol) in symbols.enumerated() {
        setImage(
          NSImage(systemSymbolName: symbol, accessibilityDescription: nil), forSegment: index)
      }
    }
  }

  extension NativeButton {
    func makeTransparent() { isTransparent = true }
    func setBorderless(small: Bool = false, toggle: Bool = false) {
      isBordered = false
      if small { controlSize = .small }
      if toggle { setButtonType(.toggle) }
    }
    func setAccentLinkStyle() {
      contentTintColor = .controlAccentColor
      controlSize = .small
    }
    func setMacCaptionFont() { font = .preferredFont(forTextStyle: .caption1) }
    func styleBreadcrumb() {
      isBordered = false
      font = .preferredFont(forTextStyle: .caption1)
      contentTintColor = .secondaryLabelColor
    }
    func styleDisclosure() {
      symbolConfiguration = .init(pointSize: 10, weight: .medium)
      contentTintColor = .secondaryLabelColor
    }
    func setMacImageLeading(_ leading: Bool) {
      imagePosition = leading ? .imageLeading : .imageOnly
    }
    func setMacKey(_ key: String, command: Bool = false, shift: Bool = false) {
      keyEquivalent = key
      var mask: NSEvent.ModifierFlags = []
      if command { mask.insert(.command) }
      if shift { mask.insert(.shift) }
      keyEquivalentModifierMask = mask
    }
    func styleLeadingText(rtl: Bool = false, wraps: Bool = false, truncateMiddle: Bool = false) {
      isBordered = false
      alignment = rtl ? .right : .left
      if wraps { cell?.wraps = true }
      if truncateMiddle { cell?.lineBreakMode = .byTruncatingMiddle }
    }
  }

  extension NativeTextField {
    func setBorderless() {
      textField.isBordered = false
      textField.drawsBackground = false
      textField.focusRingType = .none
    }
    func configureReturnKey(search: Bool = false, go: Bool = false) {}
    func dismissKeyboard() {}
  }

  extension NativeScrollPane {
    func hideHorizontalScroller() { scrollView.hasHorizontalScroller = false }
    func legacyHorizontalScrollerHeight(overflows: Bool) -> CGFloat {
      scrollView.scrollerStyle == .legacy && overflows ? 16 : 0
    }
  }

  extension WorkspaceTextStyle {
    var font: NativeFont {
      switch self {
      case .title: .systemFont(ofSize: 16, weight: .semibold)
      case .heading: .systemFont(ofSize: 13, weight: .semibold)
      case .body: .systemFont(ofSize: 13)
      case .small: .systemFont(ofSize: 12)
      case .caption: .systemFont(ofSize: 11)
      case .code: CodeTypography.shared.nativeFont(size: 12)
      }
    }
  }
#else
  typealias NativePanGesture = UIPanGestureRecognizer

  nonisolated func platformValue<Value>(
    mac: @autoclosure () -> Value, touch: @autoclosure () -> Value
  ) -> Value { touch() }
  func currentCGContext() -> CGContext? { UIGraphicsGetCurrentContext() }
  func configureSingleDrag(_ pan: NativePanGesture) { pan.maximumNumberOfTouches = 1 }

  class WorkspaceInteractiveRow: NativeLayoutView {
    func performAccessibilityActivate() -> Bool { false }
    override func accessibilityActivate() -> Bool { performAccessibilityActivate() }
  }

  class AdjustableSliderSurface: WorkspaceSurface {
    func adjustSlider(by delta: CGFloat) {}
    func configureSliderAccessibility() {
      isAccessibilityElement = true
      accessibilityTraits = .adjustable
    }
    func updateSliderAccessibilityValue(_ value: CGFloat) { accessibilityValue = "\(Int(value))" }
    override func accessibilityIncrement() { adjustSlider(by: 16) }
    override func accessibilityDecrement() { adjustSlider(by: -16) }
  }

  final class CommentDraft: WorkspaceSurface, UITextViewDelegate {
    var changed: (() -> Void)?
    var send: (() -> Void)?
    var cancel: (() -> Void)?
    var trimmed: String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
    var value: String {
      get { field.text }
      set {
        guard newValue != field.text else { return }
        field.text = newValue
        edited()
      }
    }
    private let minimumLines: CGFloat
    private let field = UITextView()
    private let prompt: WorkspaceLabel

    init(_ placeholder: String, id: String, lines: CGFloat) {
      (minimumLines, prompt) = (
        lines, WorkspaceLabel(placeholder, style: .small, secondary: true, lines: 1)
      )
      super.init(frame: .zero)
      field.font = .preferredFont(forTextStyle: .body)
      field.adjustsFontForContentSizeCategory = true
      field.identify(id, label: placeholder)
      field.delegate = self
      field.setSurface(background: .secondarySystemFill, cornerRadius: 8)
      prompt.isUserInteractionEnabled = false
      addSubviews([field, prompt])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func focus() { _ = field.becomeFirstResponder() }
    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let width = max(1, limit.width ?? bounds.width)
      let line = ceil(field.font?.lineHeight ?? 20)
      let fit = field.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
      return CGSize(width: width, height: min(line * 8 + 12, max(fit, line * minimumLines + 12)))
    }
    override func placeContents() {
      field.place(in: bounds)
      prompt.place(x: 6, y: 8, width: bounds.width - 12, height: prompt.intrinsicContentSize.height)
    }
    func textViewDidChange(_ textView: UITextView) { edited() }
    private func edited() {
      prompt.isHidden = !field.text.isEmpty
      changed?()
      invalidateMeasurement()
    }
  }

  private final class FilteredTapRecognizer: UITapGestureRecognizer {
    private weak var owner: UIView?
    let shouldBegin: @MainActor (CGPoint) -> Bool
    let onTap: @MainActor (CGPoint) -> Void
    init(
      owner: UIView, shouldBegin: @escaping @MainActor (CGPoint) -> Bool,
      onTap: @escaping @MainActor (CGPoint) -> Void
    ) {
      (self.owner, self.shouldBegin, self.onTap) = (owner, shouldBegin, onTap)
      super.init(target: nil, action: nil)
      cancelsTouchesInView = false
      addTarget(self, action: #selector(fired))
    }
    @objc private func fired() {
      guard let owner else { return }
      let point = location(in: owner)
      if shouldBegin(point) { onTap(point) }
    }
  }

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
    func configureRedrawLayer() {
      isOpaque = false
      contentMode = .redraw
    }
    func currentAccessibilityLabel() -> String { accessibilityLabel ?? "" }
    func applyDirection(_ context: NativeViewContext) {
      let direction: UISemanticContentAttribute =
        context.isRightToLeft ? .forceRightToLeft : .forceLeftToRight
      if semanticContentAttribute != direction {
        semanticContentAttribute = direction
        requestLayout()
      }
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
    func addFilteredTap(
      shouldBegin: @escaping @MainActor (CGPoint) -> Bool,
      onTap: @escaping @MainActor (CGPoint) -> Void
    ) {
      addGestureRecognizer(
        FilteredTapRecognizer(owner: self, shouldBegin: shouldBegin, onTap: onTap))
    }
    func addDoubleTap(target: AnyObject, action: Selector) {
      let tap = UITapGestureRecognizer(target: target, action: action)
      tap.numberOfTapsRequired = 2
      tap.cancelsTouchesInView = false
      isUserInteractionEnabled = true
      addGestureRecognizer(tap)
    }
    func scaledCaptionRowHeight(_ base: CGFloat) -> CGFloat {
      ceil(
        UIFontMetrics(forTextStyle: .caption1).scaledValue(
          for: base, compatibleWith: traitCollection))
    }
    func changedFileRowHeights(minimum: CGFloat) -> (base: CGFloat, nested: CGFloat) {
      let nameHeight = UIFont.preferredFont(
        forTextStyle: .caption1, compatibleWith: traitCollection
      ).lineHeight
      let smallHeight = UIFontMetrics(forTextStyle: .caption2)
        .scaledFont(for: .systemFont(ofSize: 10), compatibleWith: traitCollection).lineHeight
      let badgeHeight = max(16, ceil(smallHeight) + 3)
      let scale = max(1, traitCollection.displayScale)
      func height(_ textHeight: CGFloat) -> CGFloat {
        max(minimum, ceil((max(badgeHeight, textHeight) + 34) * scale) / scale)
      }
      return (height(nameHeight), height(nameHeight + smallHeight))
    }
    func styleSearchControls(
      matchCase: NativeButton, regex: NativeButton, filters: NativeButton, fields: [NativeTextField]
    ) {}
  }

  extension NativeListView {
    func disableTouchEstimates(sectionHeaderHeight: CGFloat? = nil) {
      tableView.estimatedRowHeight = 0
      if let sectionHeaderHeight {
        tableView.sectionHeaderHeight = sectionHeaderHeight
        tableView.estimatedSectionHeaderHeight = 0
        tableView.sectionFooterHeight = 0
        tableView.estimatedSectionFooterHeight = 0
      }
    }
    func refreshVisibleTouchHeaders<Header: NativeView>(
      as _: Header.Type, _ update: (Header, Int) -> Void
    ) {
      for section in Set((tableView.indexPathsForVisibleRows ?? []).map(\.section)) {
        if let host = tableView.headerView(forSection: section),
          let header = host.contentView.subviews.first(where: { $0 is Header }) as? Header
        {
          update(header, section)
        }
      }
    }
  }

  extension NativeFont {
    nonisolated var isMonospacedFace: Bool {
      fontDescriptor.symbolicTraits.contains(.traitMonoSpace)
    }
    static func caption2Scaled(_ base: NativeFont) -> NativeFont {
      UIFontMetrics(forTextStyle: .caption2).scaledFont(for: base)
    }
    func italicVariant() -> NativeFont {
      fontDescriptor.withSymbolicTraits([fontDescriptor.symbolicTraits, .traitItalic]).map {
        UIFont(descriptor: $0, size: pointSize)
      } ?? self
    }
  }

  extension NativeLabel {
    convenience init(
      _ value: String = "", style: WorkspaceTextStyle, secondary: Bool = false, lines: Int = 0
    ) {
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
    func configureReturnKey(search: Bool = false, go: Bool = false) {
      if search { textField.returnKeyType = .search }
      if go { textField.returnKeyType = .go }
    }
    func dismissKeyboard() { textField.resignFirstResponder() }
  }

  extension NativeScrollPane {
    func hideHorizontalScroller() { scrollView.showsHorizontalScrollIndicator = false }
    func legacyHorizontalScrollerHeight(overflows: Bool) -> CGFloat { 0 }
  }

  extension WorkspaceTextStyle {
    var font: NativeFont {
      switch self {
      case .title: .preferredFont(forTextStyle: .title3)
      case .heading: .preferredFont(forTextStyle: .headline)
      case .body: .preferredFont(forTextStyle: .body)
      case .small: .preferredFont(forTextStyle: .callout)
      case .caption: .preferredFont(forTextStyle: .caption1)
      case .code: CodeTypography.shared.nativeFont(size: 12)
      }
    }
  }
#endif

enum WorkspaceTextStyle {
  case title
  case heading
  case body
  case small
  case caption
  case code
}

extension NativeView {
  func addSubviews(_ views: [NativeView]) { for child in views { addSubview(child) } }

  func installChild<Child: NativeView>(_ slot: inout Child?, _ next: Child?) {
    guard slot !== next else { return }
    slot?.removeFromSuperview()
    slot = next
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
  func placeLeading(
    _ child: NativeView, leading: CGFloat, top: CGFloat, width: CGFloat, height: CGFloat,
    in rect: CGRect
  ) {
    let clamped = max(0, width)
    child.place(
      x: isLayoutRightToLeft ? rect.width - leading - clamped : leading, y: floor(top),
      width: clamped, height: height)
  }

  func placeCentered(
    _ child: NativeView, leading: CGFloat, width: CGFloat, height: CGFloat, in rect: CGRect
  ) {
    placeLeading(
      child, leading: leading, top: (rect.height - height) / 2, width: width, height: height,
      in: rect)
  }
}

extension RandomAccessCollection where Index == Int, Element: Comparable {
  func edgeIndex(for value: Element) -> Int {
    var lower = 0
    var upper = count
    while lower < upper {
      let middle = lower + (upper - lower) / 2
      if self[middle] <= value { lower = middle + 1 } else { upper = middle }
    }
    return Swift.max(0, lower - 1)
  }
}

extension NativeLabel {
  convenience init(inline: AttributedString) { self.init(attributed: inline, selectable: true) }
}

extension NativeButton {
  var invoke: (@MainActor () -> Void)? {
    get { onPress }
    set { onPress = newValue }
  }
  func rename(_ label: String) {
    setTitle(label)
    setHelp(label)
  }
  func toggle(_ selected: Bool) { setSelected(selected) }
}

extension NativeSegments {
  var choose: ((Int) -> Void)? {
    get { onSelect }
    set { onSelect = newValue }
  }
}

extension NativeMenuButton {
  var commands: @MainActor () -> [NativeMenuItem] {
    get { items }
    set { items = newValue }
  }
}

extension NativeWrapRow {
  var trailing: Bool {
    get { alignsTrailing }
    set { alignsTrailing = newValue }
  }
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

  /// Background of added lines.
  public static func addedBackground(_ scheme: InterfaceScheme) -> NativeColor {
    scheme == .dark ? rgb(0.16, 0.33, 0.20, 0.55) : rgb(0.86, 0.97, 0.88)
  }
  /// Background of removed lines.
  public static func removedBackground(_ scheme: InterfaceScheme) -> NativeColor {
    scheme == .dark ? rgb(0.42, 0.16, 0.18, 0.55) : rgb(1.0, 0.90, 0.90)
  }
  static func lineBackground(_ kind: DiffLineKind?, _ scheme: InterfaceScheme) -> NativeColor {
    switch kind {
    case .added: addedBackground(scheme)
    case .removed: removedBackground(scheme)
    case .context: .clear
    case nil: NativeColor.secondaryLabel.withAlphaComponent(0.06)
    }
  }
  /// Stronger tint marking the changed span of a paired line.
  public static func spanBackground(_ kind: DiffLineKind, _ scheme: InterfaceScheme) -> NativeColor
  {
    switch kind {
    case .added: NativeColor.systemGreen.withAlphaComponent(scheme == .dark ? 0.45 : 0.30)
    case .removed: NativeColor.systemRed.withAlphaComponent(scheme == .dark ? 0.45 : 0.25)
    case .context: .clear
    }
  }
  /// Background of hunk headers.
  public static func hunkBackground(_ scheme: InterfaceScheme) -> NativeColor {
    scheme == .dark ? rgb(0.17, 0.20, 0.30) : rgb(0.93, 0.95, 1.0)
  }
  /// Gutter background.
  public static func gutterBackground(_ scheme: InterfaceScheme) -> NativeColor {
    scheme == .dark
      ? NativeColor.white.withAlphaComponent(0.03) : NativeColor.black.withAlphaComponent(0.025)
  }
  /// Badge color for each changed file status.
  public static func statusColor(_ status: ChangeStatus) -> NativeColor {
    switch status {
    case .created: .systemGreen
    case .modified: .systemOrange
    case .deleted: .systemRed
    case .unknown: .secondaryLabel
    }
  }
  /// Highlight color of a search match.
  public static func matchBackground(_ scheme: InterfaceScheme) -> NativeColor {
    NativeColor.systemYellow.withAlphaComponent(scheme == .dark ? 0.35 : 0.45)
  }
  /// Color for a syntax token.
  public static func tokenColor(_ token: SyntaxToken, _ scheme: InterfaceScheme) -> NativeColor {
    let pair: (NativeColor, NativeColor) =
      switch token {
      case .keyword: (rgb(0.99, 0.47, 0.66), rgb(0.61, 0.14, 0.58))
      case .string: (rgb(0.99, 0.55, 0.40), rgb(0.77, 0.10, 0.09))
      case .comment: (rgb(0.50, 0.55, 0.60), rgb(0.36, 0.42, 0.47))
      case .number: (rgb(0.82, 0.75, 0.47), rgb(0.11, 0.00, 0.81))
      case .type: (rgb(0.36, 0.85, 1.0), rgb(0.04, 0.31, 0.47))
      }
    return scheme == .dark ? pair.0 : pair.1
  }
  private static func rgb(
    _ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1
  ) -> NativeColor { NativeColor(red: red, green: green, blue: blue, alpha: alpha) }
}

extension WorkspaceFailure {
  var presentationTitle: String {
    switch kind {
    case .notConnected: "Not Connected"
    case .invalidInput: "Invalid Request"
    case .notFound: "Not Found"
    case .notChanged: "No Changes"
    case .unavailable: "No Workspace"
    case .forbidden: "No Access"
    case .runnerOffline: "Agent Is Asleep"
    case .searchDisabled: "Search Unavailable"
    case .searchFailed: "Search Failed"
    case .server: "Could Not Load"
    }
  }
}

struct PathMenu {
  typealias Command = WorkspaceCommand
  static var fileManagerName: String { platformValue(mac: "Finder", touch: "Files") }
  let path: String
  let source: any WorkspaceDataSource
  let actions: WorkspaceActions
  var isFile = true
  var leadingCommands: [Command] = []

  var commandGroups: [[Command]] {
    var file: [Command] = []
    if isFile {
      if let quickLook = actions.quickLook {
        file.append(
          Command(title: String(localized: "Quick Look"), symbol: "eye") { quickLook(path) })
      }
      if let share = actions.share {
        file.append(
          Command(title: String(localized: "Share…"), symbol: "square.and.arrow.up") { share(path) }
        )
      }
      if let download = actions.download {
        file.append(
          Command(
            title: String(localized: "Download…"), symbol: "arrow.down.circle",
            identifier: "workspace.download"
          ) { download(path) })
      }
    }
    var location = [Command(title: String(localized: "Copy Path")) { Pasteboard.copy(path) }]
    if let absolute = source.absoluteLocation(of: path) {
      location.append(
        Command(title: String(localized: "Copy Absolute Path")) { Pasteboard.copy(absolute) })
      if let reveal = actions.reveal {
        location.append(
          Command(title: String(localized: "Reveal in \(Self.fileManagerName)")) {
            reveal(absolute)
          }
        )
      }
      if let open = actions.openExternally {
        location.append(Command(title: String(localized: "Open in Editor")) { open(absolute) })
      }
    }
    var groups = [leadingCommands, file, location].filter { !$0.isEmpty }
    if let mention = actions.mention {
      groups.append([Command(title: String(localized: "Mention in Message")) { mention(path) }])
    }
    return groups
  }

  var menuItems: [NativeMenuItem] {
    commandGroups.enumerated().flatMap { groupIndex, group in
      group.enumerated().map { itemIndex, command in
        var item = command
        if groupIndex > 0 && itemIndex == 0 { item.separatorBefore = true }
        return item
      }
    }
  }

  var listActions: [NativeListAction] {
    menuItems.map {
      NativeListAction(
        title: $0.title, symbol: $0.symbol, identifier: $0.identifier,
        isDestructive: $0.isDestructive,
        isEnabled: $0.isEnabled, separatorBefore: $0.separatorBefore, perform: $0.perform)
    }
  }
}

extension PathMenu {
  init(
    entry: WorkspaceEntry, model: FileTreeModel, source: any WorkspaceDataSource,
    actions: WorkspaceActions
  ) {
    let root = Command(title: String(localized: "Show Folder as Tree Root"), symbol: "folder") {
      Task { await model.showFolder(entry.path) }
    }
    self.init(
      path: entry.path, source: source, actions: actions, isFile: !entry.kind.isDirectory,
      leadingCommands: entry.kind.isDirectory ? [root] : [])
  }

  init(file: ChangedFile, source: any WorkspaceDataSource, actions: WorkspaceActions) {
    self.init(path: file.path, source: source, actions: actions, isFile: file.status != .deleted)
  }
}
