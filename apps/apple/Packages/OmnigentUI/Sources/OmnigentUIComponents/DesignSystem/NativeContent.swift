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

/// Action button retaining its handler while mounted.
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

  @objc fileprivate func pressed() {
    if isEnabled { invoke() }
  }

  public override var intrinsicContentSize: CGSize {
    let size = super.intrinsicContentSize
    return CGSize(
      width: max(Self.minimumIntrinsicSide, size.width),
      height: max(Self.minimumIntrinsicSide, size.height))
  }
}

/// Rebinds only the subtree reading observable state.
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

/// Container that fixes either dimension while measuring the other from its child.
@MainActor public final class SizedContent: NativeSlot {
  let width: CGFloat?
  let height: CGFloat?

  /// Constrains the supplied view to the requested width, height, or both.
  public init(_ view: NativeView, width: CGFloat? = nil, height: CGFloat? = nil) {
    self.width = width
    self.height = height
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

/// Creates a tinted SF Symbol inside a square of the requested size.
@MainActor public func contentIcon(
  _ name: String, size: CGFloat = 16, color: NativeColor = .secondaryText
) -> NativeView {
  SizedContent(
    NativeIcon(symbol: name, pointSize: size, tintColor: color), width: size, height: size)
}

/// Creates a horizontal or vertical hairline separator.
@MainActor public func contentDivider(vertical: Bool = false) -> NativeView {
  NativeRule(vertical ? .vertical : .horizontal)
}

extension NativeView {
  /// Sets the accessibility identifier and returns the same view.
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
    target.shadowColor = NativeColor.black.cgColor
    target.shadowOpacity = opacity
    target.shadowRadius = radius
    target.shadowOffset = offset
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

  @objc fileprivate func pressed() {
    if isEnabled { onPress?() }
  }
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

/// Builds a menu button whose entries are evaluated when opened.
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

/// Binds a disclosure button to expansion state and builds details when opened.
@MainActor public func contentDisclosure(
  _ title: String, identifier: String? = nil, expanded: NativeValue<Bool>,
  in context: NativeViewContext, detail: @escaping @MainActor () -> NativeView
) -> NativeView {
  ObservedContent(
    reading: { expanded.value },
    render: { open in
      let button = ContentAction(
        title, symbol: open ? "chevron.down" : "chevron.right", in: context
      ) { expanded.value.toggle() }
      button.alignLeading()
      button.configureAccessibility(id: identifier, value: open ? "Expanded" : "Collapsed")
      return NativeStack(
        .vertical, spacing: Theme.Spacing.small, views: open ? [button, detail()] : [button])
    })
}

/// Places a small symbol beside a wrapping caption.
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

/// Creates a copy action with an optional visible label and brief copied feedback.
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
      _ actions: [(name: String, perform: @MainActor () -> Bool)]
    ) {
      setAccessibilityCustomActions(
        actions.map { item in
          NSAccessibilityCustomAction(name: item.name) {
            MainActor.assumeIsolated { item.perform() }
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
    public func setContent(_ text: String) {
      if stringValue != text { stringValue = text }
    }
  }

  extension ContentButton {
    func cancelButtonTracking() { cancelPress() }
    func setKeyEquivalent(_ key: String) { keyEquivalent = key }
  }

  extension NativeButton {
    func setAccentFill(_ color: NativeColor) { bezelColor = color }
  }

  extension NativeSegments {
    func clearSelection() { selectedSegment = -1 }
  }

  extension ContentAction {
    fileprivate static let minimumIntrinsicSide: CGFloat = 22

    fileprivate func configurePlatformAction(
      _ label: String, symbol: String?, iconOnly: Bool, in context: NativeViewContext
    ) {
      isBordered = false
      title = iconOnly ? "" : label
      font = context.font(.body)
      if let symbol {
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        imagePosition = iconOnly ? .imageOnly : .imageLeading
      }
      contentTintColor = context.controlAccent
      if iconOnly { toolTip = label }
      target = self
      action = #selector(pressed)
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
      isBordered = true
      bezelStyle = .push
      if primary { bezelColor = context.controlAccent }
    }

    func applyLinkStyle(
      title: String? = nil, font: NativeFont, color: NativeColor, rtl: Bool? = nil
    ) {
      if let title { self.title = title }
      self.font = font
      alignment = rtl.map { $0 ? .right : .left } ?? .natural
      lineBreakMode = .byTruncatingTail
      cell?.lineBreakMode = .byTruncatingTail
      contentTintColor = color
    }

    fileprivate func makeTransparentOverlay() {
      image = nil
      title = ""
      isTransparent = true
    }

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
      title = ""
      isBordered = false
      target = self
      action = #selector(pressed)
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

    func setTransparentForRedraw() {
      isOpaque = false
      contentMode = .redraw
    }

    func setCustomAccessibilityActions(
      _ actions: [(name: String, perform: @MainActor () -> Bool)]
    ) {
      accessibilityCustomActions = actions.map { item in
        UIAccessibilityCustomAction(name: item.name) { _ in item.perform() }
      }
    }
  }

  extension ContentLabel {
    fileprivate func configureContentLabel(selectable: Bool) {}

    /// Updates a label only when its text has changed.
    public func setContent(_ text: String) {
      if self.text != text { self.text = text }
    }
  }

  extension ContentButton {
    func cancelButtonTracking() { cancelTracking(with: nil) }
    func setKeyEquivalent(_ key: String) {}
  }

  extension NativeButton {
    func setAccentFill(_ color: NativeColor) { configuration?.baseBackgroundColor = color }
  }

  extension NativeSegments {
    func clearSelection() { selectedSegmentIndex = -1 }
  }

  extension ContentAction {
    fileprivate static let minimumIntrinsicSide: CGFloat = 40

    fileprivate func configurePlatformAction(
      _ label: String, symbol: String?, iconOnly: Bool, in context: NativeViewContext
    ) {
      var style = UIButton.Configuration.plain()
      style.title = iconOnly ? nil : label
      style.image = symbol.flatMap { UIImage(systemName: $0) }
      style.imagePadding = 5
      style.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6)
      configuration = style
      tintColor = context.controlAccent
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
      style.title = configuration?.title
      style.image = configuration?.image
      style.imagePadding = 6
      configuration = style
    }

    func applyLinkStyle(
      title: String? = nil, font: NativeFont, color: NativeColor, rtl: Bool? = nil
    ) {
      var config = configuration ?? .plain()
      config.contentInsets = .zero
      config.titleLineBreakMode = .byTruncatingTail
      if let text = title ?? config.title {
        config.attributedTitle = AttributedString(text, attributes: AttributeContainer().font(font))
      }
      configuration = config
      contentHorizontalAlignment = rtl.map { $0 ? .right : .left } ?? .leading
      tintColor = color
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
