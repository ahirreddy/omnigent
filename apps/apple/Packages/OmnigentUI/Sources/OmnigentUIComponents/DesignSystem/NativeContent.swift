public import OmnigentPlatform
import QuartzCore

#if os(macOS)
  public import AppKit
  /// AppKit text field configured for displaying content.
  public typealias ContentLabel = NSTextField
  /// AppKit button that supports pointer presses and accessibility activation.
  public typealias ContentButton = MacPressButton
#else
  public import UIKit
  /// UIKit label for displaying content.
  public typealias ContentLabel = UILabel
  /// UIKit button that delivers its primary action to accessibility clients.
  public typealias ContentButton = TouchPrimaryActionButton
#endif
/// Creates a label measured at its final wrapping width.
@MainActor
public func contentLabel(
  _ text: String, font: NativeFont, color: NativeColor = .primaryText,
  lines: Int = 0, selectable: Bool = false
) -> ContentLabel {
  let label = NativeLabel(text, font: font, lines: lines)
  label.textColor = color
  label.configureContentLabel(selectable: selectable)
  return label
}
/// Cross-platform button bound to a mutable main-actor action.
@MainActor public final class ContentAction: ContentButton {
  /// Replaceable action invoked when pressed.
  public var invoke: @MainActor () -> Void
  /// Creates a labeled action button, optionally displaying only its symbol.
  public init(
    _ label: String, symbol: String? = nil, iconOnly: Bool = false,
    in context: NativeViewContext, action: @escaping @MainActor () -> Void
  ) {
    invoke = action
    super.init(frame: .zero)
    configurePlatformAction(label, symbol: symbol, iconOnly: iconOnly, in: context)
    configureAccessibility(label: label)
    isEnabled = context.isEnabled
  }
  /// Unavailable coder initializer.
  @available(*, unavailable)
  public required init?(coder: NSCoder) { nil }
  @objc fileprivate func pressed() { if isEnabled { invoke() } }
  public override var intrinsicContentSize: CGSize {
    let size = super.intrinsicContentSize
    return CGSize(
      width: max(Self.minimumIntrinsicSide, size.width),
      height: max(Self.minimumIntrinsicSide, size.height))
  }
}
/// Container slot that re-renders whenever observed values change.
@MainActor public final class ObservedContent: NativeSlot {
  private let observation = NativeObservation()
  /// Renders once and replaces content only when the observed value changes.
  public init<Value: Equatable>(
    reading read: @escaping @MainActor () -> Value,
    render: @escaping @MainActor (Value) -> NativeView?
  ) {
    super.init(frame: .zero)
    observation.bind(read) { [weak self] value in self?.content = render(value) }
  }
  /// Re-renders when any property read during rendering changes.
  public init(_ render: @escaping @MainActor () -> NativeView?) {
    super.init(frame: .zero)
    observation.observe { [weak self] in self?.content = render() }
  }
  /// Unavailable coder initializer.
  @available(*, unavailable)
  public required init?(coder: NSCoder) { nil }
}
/// Slot constraining its child to an optional fixed width or height.
@MainActor public final class SizedContent: NativeSlot {
  let width: CGFloat?
  let height: CGFloat?
  /// Constrains the supplied view to the requested width, height, or both.
  public init(_ view: NativeView, width: CGFloat? = nil, height: CGFloat? = nil) {
    (self.width, self.height) = (width, height)
    super.init(frame: .zero)
    content = view
  }
  /// Unavailable coder initializer.
  @available(*, unavailable)
  public required init?(coder: NSCoder) { nil }
  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    if let width, let height { return CGSize(width: width, height: height) }
    let fit =
      content?.contentSizeThatFits(width: width ?? limit.width, height: height ?? limit.height)
      ?? .zero
    return CGSize(width: width ?? fit.width, height: height ?? fit.height)
  }
}
/// Creates a tinted SF Symbol icon view.
@MainActor public func contentIcon(
  _ name: String, size: CGFloat = 16, color: NativeColor = .secondaryText
) -> NativeView {
  SizedContent(
    NativeIcon(symbol: name, pointSize: size, tintColor: color), width: size, height: size)
}
/// Creates a horizontal or vertical hairline divider.
@MainActor public func contentDivider(vertical: Bool = false) -> NativeView {
  NativeRule(vertical ? .vertical : .horizontal)
}
extension NativeView {
  /// Sets the view's accessibility identifier and returns `self`.
  @discardableResult public func named(_ identifier: String) -> Self {
    identify(identifier)
    return self
  }
  /// Immediate parent in the native view hierarchy.
  public var contentParent: NativeView? { parentView }
  /// Whether the view currently belongs to a window.
  public var contentIsAttached: Bool { isAttachedToWindow }
  func addSublayer(_ sublayer: CALayer, masksToBounds: Bool? = nil) {
    backingLayer?.addSublayer(sublayer)
    if let masksToBounds { backingLayer?.masksToBounds = masksToBounds }
  }
  func setLayerZPosition(_ value: CGFloat) { backingLayer?.zPosition = value }
  func setLayerShadow(
    opacity: Float, radius: CGFloat, offset: CGSize = CGSize(width: 0, height: 1),
    path: CGPath? = nil
  ) {
    guard let target = backingLayer else { return }
    (target.shadowColor, target.shadowOpacity, target.shadowRadius, target.shadowOffset) = (
      NativeColor.black.cgColor, opacity, radius, offset
    )
    if let path { target.shadowPath = path }
  }
}
class InteractiveRowButton: ContentButton, NativeMeasuring {
  var onPress: (@MainActor () -> Void)?
  private(set) var isHovered = false
  #if os(macOS)
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func highlight(_ flag: Bool) {
      super.highlight(flag)
      updateHighlight()
    }
    override func layout() {
      super.layout()
      arrange(in: bounds)
    }
  #else
    override var isHighlighted: Bool {
      didSet { if oldValue != isHighlighted { updateHighlight() } }
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      arrange(in: bounds)
    }
    override func sizeThatFits(_ size: CGSize) -> CGSize { preferredSize(in: .init(size)) }
  #endif
  override init(frame: CGRect) {
    super.init(frame: frame)
    configureInteractiveRowButton()
    configureAccessibility(role: .button, isElement: true)
    onHover { [weak self] inside in
      self?.isHovered = inside
      self?.updateHighlight()
    }
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  func preferredSize(in limit: ControlSizeLimit) -> CGSize { .zero }
  func arrange(in rect: CGRect) {}
  func updateHighlight() {}
  @objc fileprivate func pressed() { if isEnabled { onPress?() } }
}
@MainActor func contentErrorState(
  symbol: String, symbolSize: CGFloat = 36, title: String, message: String,
  retryTitle: String = "Retry", retryID: String? = nil, in context: NativeViewContext,
  retry: (@MainActor () -> Void)? = nil
) -> NativeView {
  let stack = NativeStack(
    spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large), alignment: .center,
    views: [
      contentIcon(symbol, size: symbolSize), context.formHeading(title),
      contentLabel(message, font: context.font(.body), color: .secondaryText),
    ])
  if let retry {
    let button = ContentAction(retryTitle, in: context, action: retry)
    if let retryID { button.identify(retryID) }
    stack.append(button)
  }
  return NativeScrollPane(content: stack, centersShortContent: true)
}
/// Creates a button that presents a contextual menu of entries.
@MainActor public func contentMenu(
  _ title: String, symbol: String? = "ellipsis", iconOnly: Bool = true,
  sectionTitle: String? = nil, in context: NativeViewContext,
  entries: @escaping @MainActor () -> [TabMenuEntry]
) -> ContentAction {
  let button = ContentAction(title, symbol: symbol, iconOnly: iconOnly, in: context) {}
  button.attachTabMenu(title: title, sectionTitle: sectionTitle, entries: entries)
  return button
}
/// Makes a composite view clickable as a single labeled activation target.
public final class PressableContent: NativeSlot {
  let button: ContentAction
  /// Wraps `view` under an invisible button with the given label and action.
  public init(
    _ view: NativeView, label: String, in context: NativeViewContext,
    action: @escaping @MainActor () -> Void
  ) {
    button = ContentAction(label, iconOnly: true, in: context, action: action)
    super.init(frame: .zero)
    content = view
    button.makeTransparentOverlay()
    addSubview(button)
  }
  /// Unavailable coder initializer.
  @available(*, unavailable)
  public required init?(coder: NSCoder) { nil }
  public override func arrange(in rect: CGRect) {
    super.arrange(in: rect)
    button.place(in: rect)
  }
}
/// Creates an expandable disclosure section bound to `expanded`.
@MainActor public func contentDisclosure(
  _ title: String, identifier: String? = nil, expanded: NativeValue<Bool>,
  in context: NativeViewContext, detail: @escaping @MainActor () -> NativeView
) -> NativeView {
  ObservedContent(
    { expanded.value },
    { open in
      let button = ContentAction(
        title, symbol: open ? "chevron.down" : "chevron.right", in: context
      ) { expanded.value.toggle() }
      button.alignLeading()
      button.configureAccessibility(id: identifier, value: open ? "Expanded" : "Collapsed")
      return NativeStack(
        .vertical, spacing: Theme.Spacing.small, views: open ? [button, detail()] : [button])
    })
}
/// Creates a small symbol-and-text caption row.
@MainActor public func contentCaption(
  _ text: String, symbol: String, in context: NativeViewContext,
  color: NativeColor = .secondaryText, selectable: Bool = false
) -> NativeView {
  let line = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
  line.append(contentIcon(symbol, size: 14, color: color))
  line.append(
    contentLabel(text, font: context.font(.caption1), color: color, selectable: selectable),
    share: 1)
  return line
}
/// Creates a button that copies text and shows brief confirmation feedback.
@MainActor public func contentCopy(
  _ text: String, label: String = "Copy", showsLabel: Bool = false, in context: NativeViewContext
) -> ContentAction {
  let button = ContentAction(label, symbol: "doc.on.doc", iconOnly: !showsLabel, in: context) {}
  let copy = context.copyWithConfirmation
  var restore: Task<Void, Never>?
  func show(_ copied: Bool, on target: ContentAction) {
    let title = copied ? "Copied" : label
    target.configureAccessibility(label: title)
    if !showsLabel { target.explain(title) }
    target.setPresentation(
      title: showsLabel ? title : nil, symbol: copied ? "checkmark" : "doc.on.doc")
  }
  button.invoke = { [weak button] in
    guard let button else { return }
    copy(text, confirmation: "Copied")
    show(true, on: button)
    restore?.cancel()
    restore = Task { [weak button] in
      do { try await Task.sleep(for: Theme.Timing.pause(.seconds(2))) } catch { return }
      if let button { show(false, on: button) }
    }
  }
  return button
}
#if os(macOS)
  extension NativeView {
    /// Supplies a tooltip on macOS or an accessibility hint on iOS.
    public func explain(_ hint: String?) { toolTip = hint }
    var backingLayer: CALayer? {
      wantsLayer = true
      return layer
    }
    var currentGraphicsContext: CGContext? { NSGraphicsContext.current?.cgContext }
    func setTransparentForRedraw() {}
    func setCustomAccessibilityActions(
      _ actions: [(name: String, perform: @MainActor @Sendable () -> Bool)]
    ) {
      setAccessibilityCustomActions(
        actions.map { item in
          let perform = item.perform
          return NSAccessibilityCustomAction(name: item.name) {
            MainActor.assumeIsolated { perform() }
          }
        })
    }
  }
  extension ContentLabel {
    fileprivate func configureContentLabel(selectable: Bool) {
      cell?.isScrollable = false
      isSelectable = selectable
    }
    /// Updates a label only when its text has changed.
    public func setContent(_ text: String) { if stringValue != text { stringValue = text } }
  }
  extension ContentButton {
    func cancelButtonTracking() { cancelPress() }
    func setKeyEquivalent(_ key: String) { keyEquivalent = key }
  }
  extension NativeButton { func setAccentFill(_ color: NativeColor) { bezelColor = color } }
  extension NativeSegments { func clearSelection() { selectedSegment = -1 } }
  extension ContentAction {
    fileprivate static let minimumIntrinsicSide: CGFloat = 22
    fileprivate func configurePlatformAction(
      _ label: String, symbol: String?, iconOnly: Bool, in context: NativeViewContext
    ) {
      (isBordered, title, font, contentTintColor, target, action) = (
        false, iconOnly ? "" : label, context.font(.body), context.controlAccent, self,
        #selector(pressed)
      )
      if let symbol {
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        imagePosition = iconOnly ? .imageOnly : .imageLeading
      }
      if iconOnly { toolTip = label }
    }
    func setPresentation(title: String? = nil, symbol: String? = nil) {
      if let title { self.title = title }
      if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
      (parentView as? NativeLayoutView)?.invalidateMeasurement()
    }
    func setTintColor(_ color: NativeColor) { contentTintColor = color }
    func setSelectedState(_ selected: Bool) { state = selected ? .on : .off }
    func alignLeading() { alignment = .left }
    func applyProminentChrome(primary: Bool, in context: NativeViewContext) {
      (isBordered, bezelStyle) = (true, .push)
      if primary { bezelColor = context.controlAccent }
    }
    func applyLinkStyle(
      title: String? = nil, font: NativeFont, color: NativeColor, rtl: Bool? = nil
    ) {
      if let title { self.title = title }
      (self.font, alignment, lineBreakMode, contentTintColor) = (
        font, rtl.map { $0 ? .right : .left } ?? .natural, .byTruncatingTail, color
      )
      cell?.lineBreakMode = .byTruncatingTail
    }
    fileprivate func makeTransparentOverlay() { (image, title, isTransparent) = (nil, "", true) }
    fileprivate func attachTabMenu(
      title: String, sectionTitle: String?, entries: @escaping @MainActor () -> [TabMenuEntry]
    ) {
      setAccessibilityRole(.popUpButton)
      cell?.setAccessibilityRole(.popUpButton)
      invoke = { [weak self] in
        guard let self else { return }
        let menu = NSMenu(title: title)
        MacTabMenu.append(entries(), to: menu)
        if let sectionTitle, let index = menu.items.firstIndex(where: \.isSeparatorItem) {
          menu.insertItem(.sectionHeader(title: sectionTitle), at: index + 1)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY), in: self)
      }
    }
  }
  extension InteractiveRowButton {
    fileprivate func configureInteractiveRowButton() {
      (title, isBordered, target, action) = ("", false, self, #selector(pressed))
    }
  }
  /// Keeps the responder in place while tracking a press in a hosted view.
  public class MacPressButton: NSButton {
    final class AccessibleCell: NSButtonCell {
      override func accessibilityPerformPress() -> Bool {
        (unsafe controlView as? MacPressButton)?.accessibilityPerformPress() ?? false
      }
    }
    private var trackingPress = false
    public override var isEnabled: Bool { didSet { if !isEnabled { cancelPress() } } }
    func cancelPress() {
      guard trackingPress else { return }
      trackingPress = false
      highlight(false)
    }
    public override func mouseDown(with event: NSEvent) {
      guard isEnabled else { return }
      trackingPress = true
      highlight(true)
    }
    public override func mouseDragged(with event: NSEvent) {
      if trackingPress { highlight(bounds.contains(convert(event.locationInWindow, from: nil))) }
    }
    public override func mouseUp(with event: NSEvent) {
      guard trackingPress else { return }
      cancelPress()
      if bounds.contains(convert(event.locationInWindow, from: nil)) {
        _ = accessibilityPerformPress()
      }
    }
    public override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      cancelPress()
    }
    public override func accessibilityPerformPress() -> Bool {
      isEnabled && sendAction(action, to: target)
    }
  }
  final class MacDeferredMenuButton: NSPopUpButton, NSMenuDelegate {
    var entries: (() -> [TabMenuEntry])? { didSet { needsItems = true } }
    private var needsItems = true
    override init(frame: NSRect, pullsDown flag: Bool) {
      super.init(frame: frame, pullsDown: flag)
      menu?.delegate = self
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    func menuNeedsUpdate(_ menu: NSMenu) {
      guard needsItems, let entries else { return }
      needsItems = false
      while menu.numberOfItems > 1 { menu.removeItem(at: menu.numberOfItems - 1) }
      MacTabMenu.append(entries(), to: menu)
    }
  }
#else
  extension NativeView {
    /// Supplies a tooltip on macOS or an accessibility hint on iOS.
    public func explain(_ hint: String?) { accessibilityHint = hint }
    var backingLayer: CALayer? { layer }
    var currentGraphicsContext: CGContext? { UIGraphicsGetCurrentContext() }
    func setTransparentForRedraw() { (isOpaque, contentMode) = (false, .redraw) }
    func setCustomAccessibilityActions(
      _ actions: [(name: String, perform: @MainActor @Sendable () -> Bool)]
    ) {
      accessibilityCustomActions = actions.map { item in
        let perform = item.perform
        return UIAccessibilityCustomAction(name: item.name) { _ in perform() }
      }
    }
  }
  extension ContentLabel {
    fileprivate func configureContentLabel(selectable: Bool) {}
    /// Updates a label only when its text has changed.
    public func setContent(_ text: String) { if self.text != text { self.text = text } }
  }
  extension ContentButton {
    func cancelButtonTracking() { cancelTracking(with: nil) }
    func setKeyEquivalent(_ key: String) {}
  }
  extension NativeButton {
    func setAccentFill(_ color: NativeColor) { configuration?.baseBackgroundColor = color }
  }
  extension NativeSegments { func clearSelection() { selectedSegmentIndex = -1 } }
  extension ContentAction {
    fileprivate static let minimumIntrinsicSide: CGFloat = 40
    fileprivate func configurePlatformAction(
      _ label: String, symbol: String?, iconOnly: Bool, in context: NativeViewContext
    ) {
      var style = UIButton.Configuration.plain()
      (style.title, style.image, style.imagePadding, style.contentInsets) = (
        iconOnly ? nil : label, symbol.flatMap { UIImage(systemName: $0) }, 5,
        NSDirectionalEdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6)
      )
      (configuration, tintColor) = (style, context.controlAccent)
      addTarget(self, action: #selector(pressed), for: .primaryActionTriggered)
    }
    func setPresentation(title: String? = nil, symbol: String? = nil) {
      if let title { configuration?.title = title }
      if let symbol { configuration?.image = UIImage(systemName: symbol) }
      (parentView as? NativeLayoutView)?.invalidateMeasurement()
    }
    func setTintColor(_ color: NativeColor) { tintColor = color }
    func setSelectedState(_ selected: Bool) { isSelected = selected }
    func alignLeading() { contentHorizontalAlignment = .leading }
    func applyProminentChrome(primary: Bool, in context: NativeViewContext) {
      var style = primary ? UIButton.Configuration.filled() : .bordered()
      (style.title, style.image, style.imagePadding) = (
        configuration?.title, configuration?.image, 6
      )
      configuration = style
    }
    func applyLinkStyle(
      title: String? = nil, font: NativeFont, color: NativeColor, rtl: Bool? = nil
    ) {
      var config = configuration ?? .plain()
      (config.contentInsets, config.titleLineBreakMode) = (.zero, .byTruncatingTail)
      if let text = title ?? config.title {
        config.attributedTitle = AttributedString(text, attributes: AttributeContainer().font(font))
      }
      (configuration, contentHorizontalAlignment, tintColor) = (
        config, rtl.map { $0 ? .right : .left } ?? .leading, color
      )
    }
    fileprivate func makeTransparentOverlay() {
      configuration = nil
      setTitle(nil, for: .normal)
    }
    fileprivate func attachTabMenu(
      title: String, sectionTitle: String?, entries: @escaping @MainActor () -> [TabMenuEntry]
    ) {
      showsMenuAsPrimaryAction = true
      menu = UIMenu(children: [
        UIDeferredMenuElement.uncached { complete in
          MainActor.assumeIsolated { complete(MobileTabMenu.elements(entries())) }
        }
      ])
    }
  }
  extension InteractiveRowButton {
    fileprivate func configureInteractiveRowButton() {
      addTarget(self, action: #selector(pressed), for: .primaryActionTriggered)
    }
  }
  /// Routes VoiceOver activation to the same primary action as a tap.
  public class TouchPrimaryActionButton: UIButton {
    public override func accessibilityActivate() -> Bool {
      guard isEnabled, !isHidden, window != nil else { return false }
      sendActions(for: .primaryActionTriggered)
      return true
    }
  }
#endif
/// A bound checkbox on macOS or a labeled switch on iOS.
public final class ContentToggle: NativeSlot {
  private let selection: NativeValue<Bool>
  private let observer = NativeObservation()
  #if os(macOS)
    private let toggle = NSButton()
  #else
    private let toggle = NativeToggle()
  #endif
  /// Creates a toggle with a visible label and optional accessibility identifier.
  public init(
    _ title: String, isOn selection: NativeValue<Bool>, identifier: String? = nil,
    in context: NativeViewContext
  ) {
    self.selection = selection
    super.init(frame: .zero)
    toggle.configureAccessibility(id: identifier, label: title)
    toggle.isEnabled = context.isEnabled
    configurePlatformToggle(title, in: context)
    observer.bind({ selection.value }, update: { [weak self] value in self?.syncToggle(value) })
  }
  /// Unavailable coder initializer.
  @available(*, unavailable)
  public required init?(coder: NSCoder) { nil }
  /// Controls whether the user can change the selection.
  public func setEnabled(_ enabled: Bool) { toggle.isEnabled = enabled }
}
extension NativeViewContext {
  /// Builds a heading that VoiceOver can navigate to.
  public func formHeading(_ text: String) -> NativeView {
    let heading = contentLabel(text, font: font(.headline))
    heading.configureAccessibility(role: .header)
    return heading
  }
  /// Displays supporting text in the form's caption style.
  public func formDetail(_ text: String, color: NativeColor = .secondaryText) -> NativeView {
    contentLabel(text, font: font(.caption1), color: color)
  }
  /// Groups controls on a card under an optional heading.
  public func formSection(_ title: String? = nil, views: [NativeView] = []) -> NativeStack {
    let section = NativeStack(
      .vertical, spacing: Theme.Spacing.medium, insets: ContentInsets(Theme.Spacing.large),
      views: (title.map { [formHeading($0)] } ?? []) + views)
    section.backdrop = ThemeBackdrop(.card(tint: .surface, stroke: .border), in: self, radius: 12)
    return section
  }
  func stackedField(_ title: String, _ control: NativeView) -> NativeView {
    NativeStack(
      spacing: Theme.Spacing.small,
      views: [contentLabel(title, font: font(.callout), color: .secondaryText), control])
  }
  /// Presents a labeled choice menu with each option's current availability.
  public func formChoice<Value: Equatable>(
    _ title: String, selection: NativeValue<Value>, options: [(Value, String)],
    identifier: String? = nil, stacked: Bool = false,
    enabled: @escaping @MainActor (Value) -> Bool = { _ in true }
  ) -> NativeView {
    let control = BoundChoicePicker(
      title, selection: selection, options: options, identifier: identifier, stacked: stacked,
      isEnabled: isEnabled && !options.isEmpty, enabled: enabled)
    return stacked
      ? stackedField(title, control) : ContentPair(contentLabel(title, font: font(.body)), control)
  }
}
private final class BoundChoicePicker: NativeSlot {
  private let observer = NativeObservation()
  init<Value: Equatable>(
    _ title: String, selection: NativeValue<Value>, options: [(Value, String)],
    identifier: String?, stacked: Bool, isEnabled: Bool,
    enabled: @escaping @MainActor (Value) -> Bool
  ) {
    let items = options.enumerated().map { index, option in
      NativeMenuItem(title: option.1, identifier: String(index), isEnabled: enabled(option.0))
    }
    let picker = NativeChoicePicker(items: items, label: title, id: identifier) { chosen in
      if let index = Int(chosen), options.indices.contains(index), enabled(options[index].0) {
        selection.value = options[index].0
      }
    }
    picker.isEnabled = isEnabled
    picker.configureFormStyle(stacked: stacked)
    super.init(frame: .zero)
    content = picker
    observer.bind(
      { selection.value },
      update: { [weak picker] value in
        guard let picker else { return }
        let index = options.firstIndex { $0.0 == value }
        picker.selectedID = index.map(String.init)
        picker.syncFormSelection(title: title, selectedLabel: index.map { options[$0].1 })
      })
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}
/// Runs an asynchronous load for the lifetime of its mounted view.
public final class ContentLoad: NativeSlot {
  private var pending: Task<Void, Never>?
  private let operation: @MainActor (@escaping @MainActor (NativeView?) -> Void) async -> Void
  /// Shows a placeholder while visible and lets the operation supply replacement content.
  public init(
    _ placeholder: NativeView? = nil,
    operation: @escaping @MainActor (@escaping @MainActor (NativeView?) -> Void) async -> Void
  ) {
    self.operation = operation
    super.init(frame: .zero)
    content = placeholder
    attachmentDidChange = { [weak self] attached in self?.activate(attached) }
  }
  /// Unavailable coder initializer.
  @available(*, unavailable)
  public required init?(coder: NSCoder) { nil }
  private func activate(_ attached: Bool) {
    pending?.cancel()
    pending = nil
    guard attached else { return }
    pending = Task { [weak self, operation] in
      guard !Task.isCancelled else { return }
      await operation { [weak self] view in if !Task.isCancelled { self?.content = view } }
    }
  }
}
final class ContentFormHost<Input>: NativeSlot {
  let input: NativeValue<Input>
  init(_ configuration: Input, build: (NativeValue<Input>) -> NativeView) {
    input = .local(configuration)
    super.init(frame: .zero)
    content = build(input)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}
extension ContentField {
  /// Retains edits locally while an owner publishes its next snapshot.
  public convenience init(
    _ prompt: String, value: String, secure: Bool = false, lines: ClosedRange<Int> = 1...1,
    in context: NativeViewContext, onEdit: @escaping @MainActor (String) -> Void
  ) {
    self.init(
      prompt, text: Self.buffer(value, onEdit: onEdit), secure: secure, lines: lines, in: context)
  }
  /// Applies an external value and replaces the callback for subsequent edits.
  public func update(value: String, onEdit: @escaping @MainActor (String) -> Void) {
    bind(Self.buffer(value, onEdit: onEdit))
  }
  private static func buffer(_ value: String, onEdit: @escaping @MainActor (String) -> Void)
    -> NativeValue<String>
  {
    var buffer = value
    return NativeValue(
      { buffer },
      {
        buffer = $0
        onEdit($0)
      })
  }
}
class ContentMenuHost: NativeSlot {
  let entries: @MainActor (NativeView) -> [TabMenuEntry]
  init(_ view: NativeView?, entries: @escaping @MainActor (NativeView) -> [TabMenuEntry]) {
    self.entries = entries
    super.init(frame: .zero)
    content = view
    configurePlatformContextMenu()
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  #if os(macOS)
    override func menu(for event: NSEvent) -> NSMenu? {
      let commands = entries(self)
      guard !commands.isEmpty else { return nil }
      let menu = NSMenu()
      MacTabMenu.append(commands, to: menu)
      return menu
    }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction] {
      entries(self).compactMap { entry in
        guard case .action(let item) = entry, item.enabled else { return nil }
        return NSAccessibilityCustomAction(name: item.title) {
          MainActor.assumeIsolated { item.run() }
          return true
        }
      }
    }
  #endif
}
extension NativeView {
  /// Provides the view's spoken accessibility label.
  public func describeContent(_ label: String) { configureAccessibility(label: label) }
  /// Sets the view's opacity as a fraction of full visibility.
  public func fade(_ fraction: CGFloat) { setOpacity(fraction) }
}
final class ContentPair: NativeLayoutView {
  private let leading: NativeView
  private let trailing: NativeView
  private let minimumLeading: CGFloat
  private let spacing: CGFloat
  init(
    _ leading: NativeView, _ trailing: NativeView, minimumLeading: CGFloat = 150,
    spacing: CGFloat = Theme.Spacing.medium
  ) {
    (self.leading, self.trailing, self.minimumLeading, self.spacing) = (
      leading, trailing, minimumLeading, spacing
    )
    super.init(frame: .zero)
    addSubview(leading)
    addSubview(trailing)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    position(width: limit.width, bounds: nil)
  }
  override func arrange(in rect: CGRect) { _ = position(width: rect.width, bounds: rect) }
  private func position(width proposed: CGFloat?, bounds: CGRect?) -> CGSize {
    let actionSize = trailing.contentSizeThatFits(width: proposed)
    let width =
      proposed ?? max(minimumLeading, leading.contentSizeThatFits().width) + spacing
      + actionSize.width
    let actionWidth = min(width, actionSize.width)
    let wraps = width < minimumLeading + spacing + actionWidth
    let titleWidth = wraps ? width : width - spacing - actionWidth
    let title = leading.contentSizeThatFits(width: titleWidth)
    let height =
      wraps ? title.height + spacing + actionSize.height : max(title.height, actionSize.height)
    if let rect = bounds {
      let rtl = isLayoutRightToLeft
      leading.place(
        x: rtl ? rect.maxX - titleWidth : rect.minX,
        y: wraps ? rect.minY : rect.midY - title.height / 2, width: titleWidth,
        height: title.height)
      trailing.place(
        x: rtl ? rect.minX : rect.maxX - actionWidth,
        y: wraps ? rect.maxY - actionSize.height : rect.midY - actionSize.height / 2,
        width: actionWidth, height: actionSize.height)
    }
    return CGSize(width: width, height: height)
  }
}
final class ContentColumn: NativeSlot {
  var maximum: CGFloat { didSet { if maximum != oldValue { invalidateMeasurement() } } }
  var insets: ContentInsets { didSet { if insets != oldValue { invalidateMeasurement() } } }
  init(_ child: NativeView, maximum: CGFloat, insets: ContentInsets = .zero) {
    (self.maximum, self.insets) = (maximum, insets)
    super.init(frame: .zero)
    content = child
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? min(Theme.transcriptWidth, maximum) + insets.horizontal
    let fit =
      content?.contentSizeThatFits(
        width: min(maximum, max(0, width - insets.horizontal)), height: limit.height) ?? .zero
    return CGSize(width: width, height: fit.height + insets.vertical)
  }
  override func arrange(in rect: CGRect) {
    let area = insets.inset(rect, rtl: isLayoutRightToLeft)
    let width = min(maximum, area.width)
    content?.place(x: area.midX - width / 2, y: area.minY, width: width, height: area.height)
  }
}
/// Segmented picker bound to an integer index.
@MainActor public final class ContentSegments: NativeSlot {
  private let observation = NativeObservation()
  private let picker: NativeSegments
  /// Binds a row of labeled segments to the index of the selected option.
  public init(
    _ title: String, labels: [String], selection: NativeValue<Int>, in context: NativeViewContext
  ) {
    picker = NativeSegments(label: title)
    super.init(frame: .zero)
    picker.isEnabled = context.isEnabled
    picker.show(labels, selected: -1)
    picker.onSelect = { selection.value = $0 }
    content = picker
    observation.bind(
      { selection.value },
      update: { [weak picker] index in
        guard let picker else { return }
        if labels.indices.contains(index) {
          picker.show(labels, selected: index)
        } else {
          picker.clearSelection()
        }
      })
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}
#if os(macOS)
  extension ContentToggle {
    fileprivate func configurePlatformToggle(_ title: String, in context: NativeViewContext) {
      toggle.setButtonType(.switch)
      (toggle.title, toggle.font, toggle.target, toggle.action) = (
        title, context.font(.body), self, #selector(changed)
      )
      content = toggle
    }
    fileprivate func syncToggle(_ value: Bool) { toggle.state = value ? .on : .off }
    @objc private func changed() { selection.value = toggle.state == .on }
  }
  extension NativeChoicePicker {
    fileprivate func configureFormStyle(stacked: Bool) {
      lineBreakMode = .byTruncatingTail
      if stacked { controlSize = .large }
    }
    fileprivate func syncFormSelection(title: String, selectedLabel: String?) {
      if selectedLabel == nil { selectItem(at: -1) }
    }
  }
  extension ContentMenuHost { fileprivate func configurePlatformContextMenu() {} }
  extension NativeView {
    /// Opens the system share interface for the supplied text.
    public func shareContent(_ text: String) {
      NSSharingServicePicker(items: [text]).show(relativeTo: bounds, of: self, preferredEdge: .minY)
    }
  }
#else
  extension ContentToggle {
    fileprivate func configurePlatformToggle(_ title: String, in context: NativeViewContext) {
      toggle.onChange = { [selection] in selection.value = $0 }
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
      row.append(contentLabel(title, font: context.font(.body)), share: 1)
      row.append(toggle)
      content = row
    }
    fileprivate func syncToggle(_ value: Bool) { toggle.isOn = value }
  }
  extension NativeChoicePicker {
    fileprivate func configureFormStyle(stacked: Bool) {
      guard stacked else { return }
      contentHorizontalAlignment = .leading
      configuration?.background.backgroundColor = .tertiarySystemFill
      configuration?.contentInsets = NSDirectionalEdgeInsets(
        top: 10, leading: 12, bottom: 10, trailing: 12)
    }
    fileprivate func syncFormSelection(title: String, selectedLabel: String?) {
      let label = selectedLabel ?? title
      configuration?.title = label
      configureAccessibility(label: "\(title), \(label)")
    }
  }
  extension ContentMenuHost: UIContextMenuInteractionDelegate {
    fileprivate func configurePlatformContextMenu() {
      addInteraction(UIContextMenuInteraction(delegate: self))
      accessibilityCustomActionsBlock = { [weak self] in
        guard let self else { return [] }
        return MobileTabMenu.accessible(self.entries(self)).map { item in
          UIAccessibilityCustomAction(name: item.title) { _ in
            item.run()
            return true
          }
        }
      }
    }
    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      let items = entries(self)
      guard !items.isEmpty else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
        MobileTabMenu.menu(items)
      }
    }
  }
  extension NativeView {
    /// Opens the system share interface for the supplied text.
    public func shareContent(_ text: String) {
      presentFromFront(UIActivityViewController(activityItems: [text], applicationActivities: nil))
    }
  }
#endif
