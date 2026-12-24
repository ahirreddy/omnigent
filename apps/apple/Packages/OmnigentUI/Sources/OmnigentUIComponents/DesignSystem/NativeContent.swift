public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

#if os(macOS)
  /// AppKit text field configured for displaying content.
  public typealias ContentLabel = NSTextField
  /// AppKit button that supports pointer presses and accessibility activation.
  public typealias ContentButton = MacPressButton
#else
  /// UIKit label for displaying content.
  public typealias ContentLabel = UILabel
  /// UIKit button that delivers its primary action to accessibility clients.
  public typealias ContentButton = TouchPrimaryActionButton
#endif

/// A label that is measured at its final wrapping width.
@MainActor
public func contentLabel(
  _ text: String, font: NativeFont, color: NativeColor = .primaryText,
  lines: Int = 0, selectable: Bool = false
) -> ContentLabel {
  #if os(macOS)
    let label = NSTextField(labelWithString: text)
    label.maximumNumberOfLines = lines
    label.cell?.wraps = lines != 1
    label.cell?.isScrollable = false
    label.isSelectable = selectable
  #else
    let label = UILabel()
    label.text = text
    label.numberOfLines = lines
  #endif
  label.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
  label.font = font
  label.textColor = color
  return label
}

/// One native control, retaining its action as long as it is on screen.
@MainActor public final class ContentAction: ContentButton {
  /// The current action, replaceable while the button remains mounted.
  public var invoke: @MainActor () -> Void
  /// Creates a labeled action, optionally displaying only its symbol.
  public init(
    _ label: String, symbol: String? = nil, iconOnly: Bool = false,
    in context: NativeViewContext, action: @escaping @MainActor () -> Void
  ) {
    invoke = action
    super.init(frame: .zero)
    #if os(macOS)
      isBordered = false
      title = iconOnly ? "" : label
      font = context.font(.body)
      if let symbol {
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        imagePosition = iconOnly ? .imageOnly : .imageLeading
      }
      contentTintColor = context.controlAccent
      setAccessibilityLabel(label)
      if iconOnly { toolTip = label }
      target = self
      self.action = #selector(pressed)
    #else
      var style = UIButton.Configuration.plain()
      style.title = iconOnly ? nil : label
      style.image = symbol.flatMap { UIImage(systemName: $0) }
      style.imagePadding = 5
      style.contentInsets = .init(top: 4, leading: 6, bottom: 4, trailing: 6)
      configuration = style
      tintColor = context.controlAccent
      accessibilityLabel = label
      addTarget(self, action: #selector(pressed), for: .primaryActionTriggered)
    #endif
    isEnabled = context.isEnabled
  }

  /// An action button requires a handler supplied by its owner.
  @available(*, unavailable)
  public required init?(coder: NSCoder) { nil }

  @objc private func pressed() {
    guard isEnabled else { return }
    invoke()
  }

  public override var intrinsicContentSize: CGSize {
    let size = super.intrinsicContentSize
    #if os(macOS)
      let minimum: CGFloat = 22
    #else
      let minimum: CGFloat = 40
    #endif
    return CGSize(width: max(minimum, size.width), height: max(minimum, size.height))
  }
}

/// Rebinds just the subtree reading observable state.
@MainActor public final class ObservedContent: NativeSlot {
  private let observation = NativeObservation()

  /// Renders once and replaces the content only when the observed value changes.
  public init<Value: Equatable>(
    reading read: @escaping @MainActor () -> Value,
    render: @escaping @MainActor (Value) -> NativeView?
  ) {
    super.init(frame: .zero)
    observation.bind(read) { [weak self] value in self?.content = render(value) }
  }

  /// Renders again when a property read during rendering changes.
  public init(_ render: @escaping @MainActor () -> NativeView?) {
    super.init(frame: .zero)
    observation.observe { [weak self] in self?.content = render() }
  }

  /// Observed content requires a render closure.
  @available(*, unavailable)
  public required init?(coder: NSCoder) { nil }
}

/// A container that fixes either dimension while measuring the other from its child.
@MainActor public final class SizedContent: NativeSlot {
  let width: CGFloat?
  let height: CGFloat?

  /// Constrains the supplied view to the specified width, height or both.
  public init(_ view: NativeView, width: CGFloat? = nil, height: CGFloat? = nil) {
    self.width = width
    self.height = height
    super.init(frame: .zero)
    content = view
  }

  /// A size constraint requires a child view supplied in code.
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

/// Creates a tinted system symbol within a square of the requested size.
@MainActor public func contentIcon(
  _ name: String, size: CGFloat = 16, color: NativeColor = .secondaryText
) -> NativeView {
  #if os(macOS)
    let icon = NSImageView()
    icon.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
    icon.symbolConfiguration = .init(pointSize: size, weight: .regular)
    icon.contentTintColor = color
    icon.imageScaling = .scaleProportionallyUpOrDown
  #else
    let icon = UIImageView(
      image: UIImage(
        systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size)))
    icon.tintColor = color
    icon.contentMode = .scaleAspectFit
  #endif
  return SizedContent(icon, width: size, height: size)
}

/// Draws a horizontal or vertical separator.
@MainActor public func contentDivider(vertical: Bool = false) -> NativeView {
  let line = NativeView(frame: .zero)
  #if os(macOS)
    line.wantsLayer = true
    line.layer?.backgroundColor = NSColor.separatorColor.cgColor
  #else
    line.backgroundColor = .separator
  #endif
  return vertical ? SizedContent(line, width: 1) : SizedContent(line, height: 1)
}

extension NativeView {
  /// Sets the accessibility identifier and returns the same view for layout.
  @discardableResult public func named(_ identifier: String) -> Self {
    identify(identifier)
    return self
  }

  /// Supplies a tooltip on macOS or an accessibility hint on iOS.
  public func explain(_ hint: String?) {
    #if os(macOS)
      toolTip = hint
    #else
      accessibilityHint = hint
    #endif
  }
}

extension ContentLabel {
  /// Updates a label only when its text has changed.
  public func setContent(_ text: String) {
    #if os(macOS)
      if stringValue != text { stringValue = text }
    #else
      if self.text != text { self.text = text }
    #endif
  }
}

/// Builds a menu button whose entries are read when the user opens it.
@MainActor public func contentMenu(
  _ title: String, symbol: String? = "ellipsis", iconOnly: Bool = true,
  sectionTitle: String? = nil,
  in context: NativeViewContext, entries: @escaping @MainActor () -> [TabMenuEntry]
) -> ContentAction {
  let button = ContentAction(title, symbol: symbol, iconOnly: iconOnly, in: context) {}
  #if os(macOS)
    button.setAccessibilityRole(.popUpButton)
    button.cell?.setAccessibilityRole(.popUpButton)
    button.invoke = { [weak button] in
      guard let button else { return }
      let menu = NSMenu(title: title)
      MacTabMenu.append(entries(), to: menu)
      if let sectionTitle, let index = menu.items.firstIndex(where: \.isSeparatorItem) {
        menu.insertItem(.sectionHeader(title: sectionTitle), at: index + 1)
      }
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
    }
  #else
    button.showsMenuAsPrimaryAction = true
    button.menu = UIMenu(children: [
      UIDeferredMenuElement.uncached { complete in
        MainActor.assumeIsolated { complete(MobileTabMenu.elements(entries())) }
      }
    ])
  #endif
  return button
}

extension NativeView {
  /// The immediate parent in the native view hierarchy.
  public var contentParent: NativeView? {
    #if os(macOS)
      return unsafe superview
    #else
      return superview
    #endif
  }
  /// Whether the view currently belongs to a window.
  public var contentIsAttached: Bool {
    #if os(macOS)
      return unsafe window != nil
    #else
      return window != nil
    #endif
  }
}

/// Makes a single composite label clickable without adding a constraint or rebuilding its children.
public final class PressableContent: NativeSlot {
  let button: ContentAction

  /// Makes the entire view a single labeled activation target.
  public init(
    _ view: NativeView, label: String, in context: NativeViewContext,
    action: @escaping @MainActor () -> Void
  ) {
    button = ContentAction(label, iconOnly: true, in: context, action: action)
    super.init(frame: .zero)
    content = view
    #if os(macOS)
      button.image = nil
      button.title = ""
      button.isTransparent = true
    #else
      button.configuration = nil
      button.setTitle(nil, for: .normal)
    #endif
    addSubview(button)
  }

  /// The target requires content and an action supplied in code.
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
  in context: NativeViewContext,
  detail: @escaping @MainActor () -> NativeView
) -> NativeView {
  ObservedContent(
    reading: { expanded.value },
    render: { open in
      let stack = NativeStack(.vertical, spacing: Theme.Spacing.small)
      let button = ContentAction(
        title, symbol: open ? "chevron.down" : "chevron.right", in: context
      ) {
        expanded.value.toggle()
      }
      #if os(macOS)
        button.alignment = .left
        button.setAccessibilityValue(open ? "Expanded" : "Collapsed")
      #else
        button.contentHorizontalAlignment = .leading
        button.accessibilityValue = open ? "Expanded" : "Collapsed"
      #endif
      button.identify(identifier)
      stack.append(button)
      if open { stack.append(detail()) }
      return stack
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

/// Creates a copy action with an optional visible label.
@MainActor public func contentCopy(
  _ text: String, label: String = "Copy", showsLabel: Bool = false, in context: NativeViewContext
) -> ContentAction {
  CopyButton(text: text, label: label, showsLabel: showsLabel).makeView(in: context)
}

#if os(macOS)
  /// Keeps the responder in place while tracking a press in a hosted view.
  public class MacPressButton: NSButton {
    /// Some AppKit containers expose the cell itself to assistive clients.
    final class AccessibleCell: NSButtonCell {
      override func accessibilityPerformPress() -> Bool {
        (unsafe controlView as? MacPressButton)?.accessibilityPerformPress() ?? false
      }
    }

    private var trackingPress = false

    public override var isEnabled: Bool {
      didSet { if !isEnabled { cancelPress() } }
    }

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
      guard trackingPress else { return }
      highlight(bounds.contains(convert(event.locationInWindow, from: nil)))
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

  /// The first menu item is the pull-down face. Populate the commands when AppKit requests them.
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

  typealias MacTableRowChanges = NativeTableRowDiff
#endif

#if os(iOS)
  /// Routes VoiceOver activation to the same primary action as a tap.
  public class TouchPrimaryActionButton: UIButton {
    public override func accessibilityActivate() -> Bool {
      guard isEnabled, !isHidden, window != nil else { return false }
      sendActions(for: .primaryActionTriggered)
      return true
    }
  }
#endif
