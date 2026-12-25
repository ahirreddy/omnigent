public import Foundation
import QuartzCore

#if os(macOS)
  public import AppKit
  /// Platform base class for interactive controls.
  public typealias NativeControl = NSControl
  /// Platform base class for labels.
  public typealias NativeLabelBase = NSTextField
  /// Platform base class for buttons.
  public typealias NativeButtonBase = NSButton
  /// Platform base class for segmented controls.
  public typealias NativeSegmentsBase = NSSegmentedControl
  /// Platform base class for icon views.
  public typealias NativeIconBase = NSImageView
  /// Platform base class for binary switches.
  public typealias NativeToggleBase = NSSwitch
  /// Platform base class for single-choice pickers.
  public typealias NativeChoicePickerBase = NSPopUpButton
  /// Platform base class for numeric steppers.
  public typealias NativeStepperBase = NSStepper
#else
  public import UIKit
  /// Platform base class for interactive controls.
  public typealias NativeControl = UIControl
  /// Platform base class for labels.
  public typealias NativeLabelBase = UILabel
  /// Platform base class for buttons.
  public typealias NativeButtonBase = UIButton
  /// Platform base class for segmented controls.
  public typealias NativeSegmentsBase = UISegmentedControl
  /// Platform base class for icon views.
  public typealias NativeIconBase = UIImageView
  /// Platform base class for binary switches.
  public typealias NativeToggleBase = UISwitch
  /// Platform base class for single-choice pickers.
  public typealias NativeChoicePickerBase = UIButton
  /// Platform base class for numeric steppers.
  public typealias NativeStepperBase = UIStepper
#endif

extension NativeControl {
  /// Binds `action` to `self` on the platform's primary activation event.
  public func bindSelfAction(_ action: Selector, press: Bool = false) {
    #if os(macOS)
      (target, self.action) = (self, action)
    #else
      addTarget(self, action: action, for: press ? .primaryActionTriggered : .valueChanged)
    #endif
  }
}

extension NativeView {
  fileprivate func identifyOptional(_ id: String?, label: String?) {
    if let label { identify(id, label: label) } else { identify(id) }
  }
}

/// Cross-platform system text label.
@MainActor
public final class NativeLabel: NativeLabelBase {
  /// Creates a non-editable label with optional font, secondary tint, and line limit.
  public init(
    _ text: String = "", font: NativeFont? = nil, secondary: Bool = false, lines: Int = 0
  ) {
    super.init(frame: .zero)
    if let font { self.font = font }
    #if os(macOS)
      (isEditable, isBezeled, isBordered, drawsBackground) = (false, false, false, false)
      maximumNumberOfLines = lines
      cell?.wraps = lines != 1
    #else
      adjustsFontForContentSizeCategory = true
      numberOfLines = lines
    #endif
    textColor = secondary ? .secondaryLabel : .primaryLabel
    lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
    value = text
  }
  /// Creates a label displaying styled inline text.
  public convenience init(attributed: AttributedString, selectable: Bool = true) {
    self.init()
    let styled = NSAttributedString(attributed)
    #if os(macOS)
      (attributedStringValue, isSelectable) = (styled, selectable)
    #else
      attributedText = styled
    #endif
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  /// Current plain text value, ignoring redundant assignments.
  public var value: String {
    get {
      #if os(macOS)
        stringValue
      #else
        text ?? ""
      #endif
    }
    set {
      #if os(macOS)
        if newValue != stringValue { stringValue = newValue }
      #else
        if newValue != text { text = newValue }
      #endif
    }
  }
  /// Switches between primary and secondary system label colors.
  public var isSecondary: Bool {
    get { textColor == .secondaryLabel }
    set { textColor = newValue ? .secondaryLabel : .primaryLabel }
  }
  /// Marks this label as an accessibility heading.
  public var isHeading: Bool {
    get {
      #if os(macOS)
        accessibilityRole() == .init(rawValue: "AXHeading")
      #else
        accessibilityTraits.contains(.header)
      #endif
    }
    set {
      #if os(macOS)
        let role: NSAccessibility.Role = newValue ? .init(rawValue: "AXHeading") : .staticText
        setAccessibilityRole(role)
        cell?.setAccessibilityRole(role)
      #else
        if newValue {
          accessibilityTraits.insert(.header)
        } else {
          accessibilityTraits.remove(.header)
        }
      #endif
    }
  }
  /// Single-line width including AppKit cell horizontal insets.
  public var lineWidth: CGFloat {
    #if os(macOS)
      ceil(cell?.cellSize.width ?? intrinsicContentSize.width)
    #else
      ceil(intrinsicContentSize.width)
    #endif
  }
  /// Wrapped text height for `width` points.
  public func height(for width: CGFloat) -> CGFloat {
    width > 0 ? contentSizeThatFits(width: width).height : 0
  }
  /// Sets paragraph text alignment.
  public func align(_ textAlignment: NSTextAlignment) {
    #if os(macOS)
      alignment = textAlignment
    #else
      self.textAlignment = textAlignment
    #endif
  }
  #if os(macOS)
    /// Styled attributed text displayed by the label.
    public var attributedText: NSAttributedString? {
      get { attributedStringValue }
      set { attributedStringValue = newValue ?? NSAttributedString() }
    }
    public override var maximumNumberOfLines: Int {
      didSet {
        cell?.wraps = maximumNumberOfLines != 1
        lineBreakMode = maximumNumberOfLines == 1 ? .byTruncatingTail : .byWordWrapping
      }
    }
  #else
    /// Maximum wrapped lines (`0` for unlimited).
    public var maximumNumberOfLines: Int {
      get { numberOfLines }
      set {
        numberOfLines = newValue
        lineBreakMode = newValue == 1 ? .byTruncatingTail : .byWordWrapping
      }
    }
  #endif
}

/// Multi-line read-only text control allowing selection and copying.
@MainActor
public final class NativeSelectableText: NativeLayoutView {
  #if os(macOS)
    /// Underlying selectable AppKit text field.
    public let textField: NSTextField
  #else
    /// Underlying selectable UIKit text view.
    public let textView: UITextView
  #endif
  /// Creates a selectable text view with the given text, font, and secondary tint.
  public init(
    _ text: String = "", font: NativeFont = .preferredFont(forTextStyle: .body),
    secondary: Bool = false
  ) {
    #if os(macOS)
      let control = NSTextField(wrappingLabelWithString: text)
      control.isSelectable = true
      textField = control
    #else
      let control = UITextView()
      (control.isScrollEnabled, control.isEditable, control.isSelectable) = (false, false, true)
      control.backgroundColor = .clear
      control.textContainerInset = .zero
      control.textContainer.lineFragmentPadding = 0
      control.adjustsFontForContentSizeCategory = true
      control.text = text
      textView = control
    #endif
    control.font = font
    control.textColor = secondary ? .secondaryLabel : .primaryLabel
    super.init(frame: .zero)
    addSubview(control)
  }
  /// Plain text content.
  public var text: String {
    get {
      #if os(macOS)
        textField.stringValue
      #else
        textView.text ?? ""
      #endif
    }
    set {
      guard text != newValue else { return }
      #if os(macOS)
        textField.stringValue = newValue
      #else
        textView.text = newValue
      #endif
      invalidateMeasurement()
    }
  }
  /// Font applied to the displayed text.
  public var font: NativeFont {
    get {
      #if os(macOS)
        textField.font ?? .preferredFont(forTextStyle: .body)
      #else
        textView.font ?? .preferredFont(forTextStyle: .body)
      #endif
    }
    set {
      #if os(macOS)
        textField.font = newValue
      #else
        textView.font = newValue
      #endif
      invalidateMeasurement()
    }
  }
  /// Foreground text color.
  public var textColor: NativeColor {
    get {
      #if os(macOS)
        textField.textColor ?? .primaryLabel
      #else
        textView.textColor ?? .primaryLabel
      #endif
    }
    set {
      #if os(macOS)
        textField.textColor = newValue
      #else
        textView.textColor = newValue
      #endif
    }
  }
  /// Paragraph alignment.
  public var alignment: NSTextAlignment {
    get {
      #if os(macOS)
        textField.alignment
      #else
        textView.textAlignment
      #endif
    }
    set {
      #if os(macOS)
        textField.alignment = newValue
      #else
        textView.textAlignment = newValue
      #endif
    }
  }
  /// Updates accessibility identifier and spoken label on the inner control.
  public func setAccessibility(_ id: String?, label: String? = nil) {
    #if os(macOS)
      textField.identify(id)
      textField.cell?.setAccessibilityIdentifier(id)
      textField.setAccessibilityLabel(label)
    #else
      (textView.accessibilityIdentifier, textView.accessibilityLabel) = (id, label)
    #endif
  }
  /// Measured height for `width` points.
  public func height(for width: CGFloat) -> CGFloat {
    width > 0 ? preferredSize(in: .init(width: width)).height : 0
  }
  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    #if os(macOS)
      textField.contentSizeThatFits(width: limit.width, height: limit.height)
    #else
      let measured = textView.sizeThatFits(
        CGSize(
          width: max(1, limit.width ?? .greatestFiniteMagnitude),
          height: .greatestFiniteMagnitude))
      return CGSize(
        width: min(ceil(measured.width), limit.width ?? ceil(measured.width)),
        height: min(ceil(measured.height), limit.height ?? ceil(measured.height)))
    #endif
  }
  public override func arrange(in rect: CGRect) {
    #if os(macOS)
      textField.place(in: rect)
    #else
      textView.place(in: rect)
    #endif
  }
}

/// Semantic button styling roles.
public nonisolated enum NativeButtonRole: Equatable, Sendable {
  case standard, primary, cancel, link, destructive
}

/// Cross-platform native button with role styling, optional SF Symbol, and busy spinner.
@MainActor
public final class NativeButton: NativeButtonBase {
  /// Invoked when the button is activated.
  public var onPress: (@MainActor () -> Void)?
  /// Visual and keyboard role.
  public var buttonRole: NativeButtonRole { didSet { if buttonRole != oldValue { applyRole() } } }
  /// Displays an inline activity indicator while busy.
  public var isBusy = false { didSet { if isBusy != oldValue { applyBusy() } } }
  private var iconOnly: Bool
  private var symbolName: String?
  private var labelText: String
  #if os(macOS)
    private var spinner: NSProgressIndicator?
  #endif
  /// Creates a native button configured for `role`.
  public init(
    _ label: String, symbol: String? = nil, role: NativeButtonRole = .standard, id: String? = nil,
    iconOnly: Bool = false, pressed: (@MainActor () -> Void)? = nil
  ) {
    (self.buttonRole, self.iconOnly, self.symbolName, self.labelText, self.onPress) = (
      role, iconOnly, symbol, label, pressed
    )
    super.init(frame: .zero)
    bindSelfAction(#selector(triggerPress), press: true)
    #if os(macOS)
      keyEquivalentModifierMask = []
    #else
      isPointerInteractionEnabled = true
    #endif
    applyRole()
    identify(id, label: label)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  /// Updates title and accessibility label.
  public func setTitle(_ label: String) {
    labelText = label
    #if os(macOS)
      if !iconOnly { title = label }
      if toolTip == nil { toolTip = label }
      setAccessibilityLabel(label)
      cell?.setAccessibilityLabel(label)
    #else
      if !iconOnly { configuration?.title = label }
      accessibilityLabel = label
    #endif
  }
  /// Updates the displayed SF Symbol image.
  public func setSymbol(_ symbol: String?) {
    symbolName = symbol
    #if os(macOS)
      if !isBusy { image = NativeImage.plainSymbol(symbol) }
      let isImageOnly = iconOnly || labelText.isEmpty
      imagePosition =
        (image == nil && !isBusy) ? .noImage : (isImageOnly ? .imageOnly : .imageLeading)
    #else
      configuration?.image = NativeImage.plainSymbol(symbol)
    #endif
  }
  /// Sets tooltip and accessibility help text.
  public func setHelp(_ help: String?) {
    #if os(macOS)
      toolTip = help ?? labelText
    #else
      (toolTip, accessibilityHint) = (help, help)
    #endif
  }
  /// Applies a selected/toggled visual state.
  public func setSelected(_ selected: Bool) {
    #if os(macOS)
      state = selected ? .on : .off
    #else
      isSelected = selected
      configuration?.background.backgroundColor =
        selected ? tintColor.withAlphaComponent(0.15) : .clear
      accessibilityValue = selected ? String(localized: "On") : String(localized: "Off")
    #endif
  }
  /// Removes default macOS key equivalents while retaining primary accent styling.
  public func disableKeyEquivalent() {
    #if os(macOS)
      keyEquivalent = ""
      if buttonRole == .primary { bezelColor = .controlAccentColor }
    #endif
  }
  /// Applies compact toolbar sizing on macOS.
  public func applyCompactChrome() {
    #if os(macOS)
      controlSize = .small
      imageScaling = .scaleProportionallyDown
    #endif
  }
  /// Fires ``onPress`` programmatically when enabled and visible.
  public func performPress() {
    guard isEnabled && !isHidden else { return }
    onPress?()
  }
  @objc private func triggerPress() { performPress() }
  private func activateIfPossible() -> Bool {
    guard isEnabled, !isHidden, onPress != nil else { return false }
    performPress()
    return true
  }
  #if os(macOS)
    private func applyRole() {
      isBordered = !iconOnly && buttonRole != .link
      bezelStyle = isBordered ? .rounded : .inline
      title = iconOnly ? "" : labelText
      contentTintColor =
        buttonRole == .link ? .linkColor : (buttonRole == .destructive ? .systemRed : nil)
      hasDestructiveAction = buttonRole == .destructive
      keyEquivalent = buttonRole == .primary ? "\r" : (buttonRole == .cancel ? "\u{1b}" : "")
      keyEquivalentModifierMask = []
      toolTip = toolTip ?? labelText
      setSymbol(symbolName)
      applyBusy()
    }
    private func applyBusy() {
      if !isBusy {
        spinner?.stopAnimation(nil)
        spinner?.removeFromSuperview()
        spinner = nil
        image = NativeImage.plainSymbol(symbolName)
        imagePosition =
          image == nil ? .noImage : (iconOnly || labelText.isEmpty ? .imageOnly : .imageLeading)
        return
      }
      let indicator =
        spinner
        ?? {
          let view = NSProgressIndicator()
          (view.controlSize, view.style) = (.small, .spinning)
          view.setAccessibilityElement(false)
          addSubview(view)
          spinner = view
          return view
        }()
      image = NSImage(size: CGSize(width: 16, height: 16))
      imagePosition = iconOnly || labelText.isEmpty ? .imageOnly : .imageLeading
      indicator.startAnimation(nil)
      needsLayout = true
    }
    public override func layout() {
      super.layout()
      guard let spinner, let box = cell?.imageRect(forBounds: bounds) else { return }
      spinner.frame = CGRect(x: box.midX - 8, y: box.midY - 8, width: 16, height: 16)
    }
    public override func highlight(_ flag: Bool) {
      super.highlight(flag)
      if !isBordered { alphaValue = flag ? 0.65 : 1.0 }
    }
    public override func accessibilityPerformPress() -> Bool { activateIfPossible() }
  #else
    private func applyRole() {
      var style: UIButton.Configuration = .plain()
      switch buttonRole {
      case .primary: (style, role) = (.filled(), .primary)
      case .cancel: (style, role) = (.gray(), .cancel)
      case .destructive:
        style.baseForegroundColor = .systemRed
        role = .destructive
      case .link, .standard: role = .normal
      }
      style.title = iconOnly ? nil : labelText
      style.image = NativeImage.plainSymbol(symbolName)
      style.imagePadding = 4
      style.titleLineBreakMode = .byTruncatingTail
      style.showsActivityIndicator = isBusy
      if buttonRole == .standard {
        style.contentInsets = .init(top: 2, leading: 4, bottom: 2, trailing: 4)
      }
      configuration = style
    }
    private func applyBusy() { configuration?.showsActivityIndicator = isBusy }
    public override var isHighlighted: Bool {
      didSet {
        guard isHighlighted != oldValue, buttonRole != .primary, buttonRole != .cancel else {
          return
        }
        alpha = isHighlighted ? 0.65 : 1.0
      }
    }
    public override func accessibilityActivate() -> Bool { activateIfPossible() }
  #endif
}

/// Cross-platform segmented control for mutually exclusive choices.
@MainActor
public final class NativeSegments: NativeSegmentsBase {
  private var titles: [String] = []
  /// Invoked with the selected segment index.
  public var onSelect: ((Int) -> Void)?
  /// Creates a segmented control with spoken accessibility label and optional identifier.
  public init(label: String, id: String? = nil) {
    super.init(frame: .zero)
    identify(id, label: label)
    #if os(macOS)
      trackingMode = .selectOne
    #endif
    bindSelfAction(#selector(segmentActivated))
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  /// Currently selected segment index, or `-1` when none is selected.
  public var selectedIndex: Int {
    #if os(macOS)
      selectedSegment
    #else
      selectedSegmentIndex
    #endif
  }
  /// Updates segment titles when changed and selects `selected`.
  public func show(_ names: [String], selected: Int) {
    if titles != names {
      titles = names
      #if os(macOS)
        segmentCount = names.count
        for (index, title) in names.enumerated() {
          setLabel(title, forSegment: index)
          setToolTip(title, forSegment: index)
        }
      #else
        removeAllSegments()
        for (index, title) in names.enumerated() {
          insertSegment(withTitle: title, at: index, animated: false)
        }
      #endif
    }
    guard names.indices.contains(selected) else { return }
    #if os(macOS)
      if selectedSegment != selected { selectedSegment = selected }
    #else
      if selectedSegmentIndex != selected { selectedSegmentIndex = selected }
    #endif
  }
  @objc private func segmentActivated() {
    if titles.indices.contains(selectedIndex) { onSelect?(selectedIndex) }
  }
}

/// Cross-platform binary switch backed by `NSSwitch` or `UISwitch`.
@MainActor
public final class NativeToggle: NativeToggleBase {
  /// Invoked when the user toggles the switch.
  public var onChange: ((Bool) -> Void)?
  /// Creates a native switch control.
  public init(
    isOn: Bool = false, label: String? = nil, id: String? = nil,
    onChange: ((Bool) -> Void)? = nil
  ) {
    self.onChange = onChange
    super.init(frame: .zero)
    self.isOn = isOn
    identifyOptional(id, label: label)
    bindSelfAction(#selector(toggleChanged))
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  #if os(macOS)
    /// Current on/off state.
    public var isOn: Bool {
      get { state == .on }
      set {
        let next: NSControl.StateValue = newValue ? .on : .off
        if state != next { state = next }
      }
    }
  #endif
  @objc private func toggleChanged() { onChange?(isOn) }
}

/// Cross-platform single-selection pop-up picker.
@MainActor
public final class NativeChoicePicker: NativeChoicePickerBase {
  /// Available menu choices.
  public var items: [NativeMenuItem] = [] { didSet { rebuildMenu() } }
  /// Currently selected entry identifier (`identifier ?? title`).
  public var selectedID: String? { didSet { if selectedID != oldValue { syncSelection() } } }
  /// Invoked with the chosen entry identifier.
  public var onSelect: ((String) -> Void)?
  /// Creates a single-choice pop-up picker.
  public init(
    items: [NativeMenuItem] = [], selectedID: String? = nil, label: String? = nil,
    id: String? = nil, onSelect: ((String) -> Void)? = nil
  ) {
    (self.items, self.selectedID, self.onSelect) = (items, selectedID, onSelect)
    #if os(macOS)
      super.init(frame: .zero, pullsDown: false)
      autoenablesItems = false
      bindSelfAction(#selector(selectionChanged))
    #else
      super.init(frame: .zero)
      (showsMenuAsPrimaryAction, changesSelectionAsPrimaryAction) = (true, true)
      var style = UIButton.Configuration.plain()
      style.indicator = .popup
      configuration = style
    #endif
    identifyOptional(id, label: label)
    rebuildMenu()
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  /// Title of the currently selected choice.
  public var selectedTitle: String? { resolvedSelectedItem()?.title }
  private func itemID(for entry: NativeMenuItem) -> String { entry.identifier ?? entry.title }
  private func resolvedSelectedItem() -> NativeMenuItem? {
    if let selectedID, let match = items.first(where: { itemID(for: $0) == selectedID }) {
      return match
    }
    return items.first(where: \.isSelected) ?? items.first
  }
  #if os(macOS)
    private func rebuildMenu() {
      removeAllItems()
      for (index, entry) in items.enumerated() {
        if entry.separatorBefore && (menu?.items.isEmpty == false) { menu?.addItem(.separator()) }
        let menuItem = NSMenuItem(
          title: entry.title, action: nil, keyEquivalent: entry.keyEquivalent)
        menuItem.image = NativeImage.plainSymbol(entry.symbol)
        (menuItem.isEnabled, menuItem.toolTip, menuItem.tag) = (entry.isEnabled, entry.help, index)
        if let identifier = entry.identifier {
          menuItem.identifier = NSUserInterfaceItemIdentifier(identifier)
          menuItem.setAccessibilityIdentifier(identifier)
        }
        menu?.addItem(menuItem)
      }
      syncSelection()
    }
    private func syncSelection() {
      if let activeID = resolvedSelectedItem().map(itemID(for:)),
        let index = items.firstIndex(where: { itemID(for: $0) == activeID })
      {
        selectItem(withTag: index)
      }
    }
    @objc private func selectionChanged() {
      guard let chosen = selectedItem, items.indices.contains(chosen.tag) else { return }
      let entry = items[chosen.tag]
      let chosenID = itemID(for: entry)
      selectedID = chosenID
      entry.perform()
      onSelect?(chosenID)
    }
  #else
    private func rebuildMenu() { syncSelection() }
    private func syncSelection() {
      let resolved = resolvedSelectedItem()
      let activeID = resolved.map(itemID(for:))
      configuration?.title = resolved?.title
      guard !items.isEmpty else {
        menu = nil
        return
      }
      let mapped = items.map { entry in
        let entryID = itemID(for: entry)
        var copy = entry
        copy.isSelected = entryID == activeID
        let originalPerform = entry.perform
        copy.perform = { [weak self] in
          self?.selectedID = entryID
          originalPerform()
          self?.onSelect?(entryID)
        }
        return copy
      }
      menu = UIMenu(options: .singleSelection, children: NativeMenu.makeUIElements(mapped))
    }
  #endif
}

/// Cross-platform numeric stepper backed by `NSStepper` or `UIStepper`.
@MainActor
public final class NativeStepper: NativeStepperBase {
  /// Invoked when the stepper value changes.
  public var onChange: ((Double) -> Void)?
  /// Creates a numeric stepper with initial `value`, inclusive `range`, and `step`.
  public init(
    value: Double = 0, range: ClosedRange<Double> = 0...100, step: Double = 1,
    label: String? = nil, id: String? = nil, onChange: ((Double) -> Void)? = nil
  ) {
    self.onChange = onChange
    super.init(frame: .zero)
    (self.range, self.step, self.value) = (range, step, value)
    #if os(macOS)
      valueWraps = false
    #else
      wraps = false
    #endif
    bindSelfAction(#selector(stepperChanged))
    identifyOptional(id, label: label)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  #if os(macOS)
    /// Current numeric value clamped to ``range``.
    public var value: Double {
      get { doubleValue }
      set {
        let clamped = min(range.upperBound, max(range.lowerBound, newValue))
        if doubleValue != clamped { doubleValue = clamped }
      }
    }
  #endif
  /// Inclusive lower and upper bounds.
  public var range: ClosedRange<Double> {
    get {
      #if os(macOS)
        minValue...max(minValue, maxValue)
      #else
        minimumValue...max(minimumValue, maximumValue)
      #endif
    }
    set {
      #if os(macOS)
        (minValue, maxValue) = (newValue.lowerBound, newValue.upperBound)
      #else
        (minimumValue, maximumValue) = (newValue.lowerBound, newValue.upperBound)
      #endif
    }
  }
  /// Increment applied per step.
  public var step: Double {
    get {
      #if os(macOS)
        increment
      #else
        stepValue
      #endif
    }
    set {
      #if os(macOS)
        increment = newValue
      #else
        stepValue = newValue
      #endif
    }
  }
  @objc private func stepperChanged() { onChange?(value) }
}

/// Visual blur material for ``NativeBlurSurface``.
public nonisolated enum NativeBlurStyle: Equatable, Sendable { case hudWindow, popover, sidebar }

/// Translucent system material backdrop hosting optional child content.
@MainActor
open class NativeBlurSurface: NativeLayoutView {
  #if os(macOS)
    /// Underlying AppKit visual effect view.
    public let effectView = NSVisualEffectView()
  #else
    /// Underlying UIKit visual effect view.
    public let effectView = UIVisualEffectView(effect: nil)
  #endif
  /// Active system blur style.
  public var style: NativeBlurStyle { didSet { if style != oldValue { applyStyle() } } }
  /// Continuous corner radius in points.
  public var cornerRadius: CGFloat {
    didSet { if cornerRadius != oldValue { applyCornerRadius() } }
  }
  /// Optional managed child view placed inside ``contentView``.
  public var content: NativeView? {
    didSet {
      guard content !== oldValue else { return }
      oldValue?.removeFromSuperview()
      if let content { contentView.addSubview(content) }
      invalidateMeasurement()
    }
  }
  /// Container view where foreground subviews should be added.
  public var contentView: NativeView {
    #if os(macOS)
      self
    #else
      effectView.contentView
    #endif
  }
  /// Creates a blur surface with the requested style, corner radius, and optional child.
  public init(
    style: NativeBlurStyle = .popover, cornerRadius: CGFloat = 0, content: NativeView? = nil
  ) {
    (self.style, self.cornerRadius, self.content) = (style, cornerRadius, content)
    super.init(frame: .zero)
    addSubview(effectView)
    if let content { contentView.addSubview(content) }
    applyStyle()
    applyCornerRadius()
  }
  open override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    guard let content, !content.isHidden else {
      return CGSize(width: limit.width ?? 0, height: limit.height ?? 0)
    }
    return content.contentSizeThatFits(width: limit.width, height: limit.height)
  }
  open override func arrange(in rect: CGRect) {
    effectView.place(in: rect)
    guard let content, !content.isHidden else { return }
    #if os(macOS)
      content.place(in: rect)
    #else
      content.place(in: effectView.contentView.bounds)
    #endif
  }
  private func applyStyle() {
    #if os(macOS)
      effectView.state = .followsWindowActiveState
      effectView.material =
        style == .hudWindow ? .hudWindow : (style == .sidebar ? .sidebar : .popover)
      effectView.blendingMode = style == .popover ? .withinWindow : .behindWindow
    #else
      effectView.effect = UIBlurEffect(
        style: style == .hudWindow ? .systemThinMaterial : .systemMaterial)
    #endif
  }
  private func applyCornerRadius() {
    #if os(macOS)
      effectView.wantsLayer = true
      effectView.layer?.cornerRadius = cornerRadius
      effectView.layer?.cornerCurve = .continuous
      effectView.layer?.masksToBounds = cornerRadius > 0
    #else
      effectView.layer.cornerRadius = cornerRadius
      effectView.layer.cornerCurve = .continuous
      effectView.clipsToBounds = cornerRadius > 0
    #endif
  }
}

/// System-separator hairline rule that tracks appearance changes.
@MainActor
public final class NativeRule: NativeLayoutView {
  /// Axis along which the rule spans.
  public let axis: NativeStack.Axis
  /// Stroke thickness in points.
  public let thickness: CGFloat
  /// Creates a horizontal or vertical separator rule.
  public init(_ axis: NativeStack.Axis = .horizontal, thickness: CGFloat = 1) {
    (self.axis, self.thickness) = (axis, thickness)
    super.init(frame: .zero)
    configureAccessibility(isElement: false)
    setSurface(background: .separator)
    onAppearanceChange { [weak self] in self?.setSurface(background: .separator) }
  }
  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    switch axis {
    case .horizontal: CGSize(width: limit.width ?? 1, height: thickness)
    case .vertical: CGSize(width: thickness, height: limit.height ?? 1)
    }
  }
}

/// Decorative SF Symbol image view using system semantic tinting.
@MainActor
public final class NativeIcon: NativeIconBase {
  /// Creates an icon optionally configured with an SF Symbol, point size, and tint color.
  public init(symbol: String? = nil, pointSize: CGFloat? = nil, tintColor: NativeColor? = nil) {
    super.init(frame: .zero)
    #if os(macOS)
      imageScaling = .scaleProportionallyUpOrDown
      setAccessibilityElement(false)
    #else
      contentMode = .scaleAspectFit
      isAccessibilityElement = false
    #endif
    show(symbol: symbol, pointSize: pointSize, tintColor: tintColor)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  /// Displays `symbol` (or clears the image when `nil`) with optional point size and tint.
  public func show(symbol: String?, pointSize: CGFloat? = nil, tintColor: NativeColor? = nil) {
    #if os(macOS)
      image = NativeImage.plainSymbol(symbol)
      if let pointSize { symbolConfiguration = .init(pointSize: pointSize, weight: .regular) }
      contentTintColor = tintColor ?? .secondaryLabel
    #else
      image = symbol.flatMap {
        UIImage(
          systemName: $0,
          withConfiguration: pointSize.map { UIImage.SymbolConfiguration(pointSize: $0) })
      }
      self.tintColor = tintColor ?? .secondaryLabel
    #endif
  }
}

/// Rounded bordered card surface using system semantic fill and separator colors.
@MainActor
open class NativeCardView: NativeLayoutView {
  /// Corner radius in points.
  public var cornerRadius: CGFloat { didSet { if cornerRadius != oldValue { applyColors() } } }
  /// Border hairline width in points.
  public var borderWidth: CGFloat { didSet { if borderWidth != oldValue { applyColors() } } }
  /// Optional custom fill color; defaults to ``NativeColor/surfaceFill``.
  public var fillColor: NativeColor? { didSet { applyColors() } }
  /// Optional custom border color; defaults to ``NativeColor/separator``.
  public var borderColor: NativeColor? { didSet { applyColors() } }
  /// Padding around ``content``.
  public var insets: ContentInsets { didSet { if insets != oldValue { invalidateMeasurement() } } }
  /// Optional managed child view placed inside ``insets``.
  public var content: NativeView? {
    didSet {
      guard content !== oldValue else { return }
      oldValue?.removeFromSuperview()
      if let content { addSubview(content) }
      invalidateMeasurement()
    }
  }
  /// Creates a card container with optional chrome and child view.
  public init(
    cornerRadius: CGFloat = 12, borderWidth: CGFloat = 0.5, insets: ContentInsets = .zero,
    content: NativeView? = nil
  ) {
    (self.cornerRadius, self.borderWidth, self.insets, self.content) = (
      cornerRadius, borderWidth, insets, content
    )
    super.init(frame: .zero)
    if let content { addSubview(content) }
    applyColors()
    onAppearanceChange { [weak self] in self?.applyColors() }
  }
  open override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    guard let content, !content.isHidden else {
      return CGSize(
        width: limit.width ?? insets.horizontal, height: limit.height ?? insets.vertical)
    }
    let measured = content.contentSizeThatFits(
      width: limit.width.map { max(0, $0 - insets.horizontal) },
      height: limit.height.map { max(0, $0 - insets.vertical) })
    return CGSize(
      width: measured.width + insets.horizontal, height: measured.height + insets.vertical)
  }
  open override func arrange(in rect: CGRect) {
    guard let content, !content.isHidden else { return }
    content.place(in: insets.inset(rect, rtl: isLayoutRightToLeft))
  }
  private func applyColors() {
    setSurface(
      background: fillColor ?? .surfaceFill, border: borderColor ?? .separator,
      borderWidth: borderWidth, cornerRadius: cornerRadius, continuous: false)
  }
}
