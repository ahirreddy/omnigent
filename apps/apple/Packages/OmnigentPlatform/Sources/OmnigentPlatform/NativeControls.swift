public import Foundation
import QuartzCore

#if os(macOS)
  public import AppKit
  /// Platform base class for single- or multi-line labels.
  public typealias NativeLabelBase = NSTextField
  /// Platform base class for standard push/toggle buttons.
  public typealias NativeButtonBase = NSButton
  /// Platform base class for segmented controls.
  public typealias NativeSegmentsBase = NSSegmentedControl
  /// Platform base class for SF Symbol image views.
  public typealias NativeIconBase = NSImageView
  /// Platform base class for binary switch controls.
  public typealias NativeToggleBase = NSSwitch
  /// Platform base class for single-choice pop-up pickers.
  public typealias NativeChoicePickerBase = NSPopUpButton
  /// Platform base class for numeric step controls.
  public typealias NativeStepperBase = NSStepper
#else
  public import UIKit
  /// Platform base class for single- or multi-line labels.
  public typealias NativeLabelBase = UILabel
  /// Platform base class for standard push/toggle buttons.
  public typealias NativeButtonBase = UIButton
  /// Platform base class for segmented controls.
  public typealias NativeSegmentsBase = UISegmentedControl
  /// Platform base class for SF Symbol image views.
  public typealias NativeIconBase = UIImageView
  /// Platform base class for binary switch controls.
  public typealias NativeToggleBase = UISwitch
  /// Platform base class for single-choice pop-up pickers.
  public typealias NativeChoicePickerBase = UIButton
  /// Platform base class for numeric step controls.
  public typealias NativeStepperBase = UIStepper
#endif

// MARK: - NativeLabel

/// Theme-free platform text label using system semantic colors and fonts.
@MainActor
public final class NativeLabel: NativeLabelBase {
  /// Creates a non-editable label with optional font, secondary tint, and line limit.
  public init(
    _ text: String = "", font: NativeFont? = nil, secondary: Bool = false, lines: Int = 0
  ) {
    super.init(frame: .zero)
    if let font { self.font = font }
    #if os(macOS)
      isEditable = false
      isBezeled = false
      isBordered = false
      drawsBackground = false
      maximumNumberOfLines = lines
      cell?.wraps = lines != 1
      textColor = secondary ? .secondaryLabelColor : .labelColor
    #else
      adjustsFontForContentSizeCategory = true
      numberOfLines = lines
      textColor = secondary ? .secondaryLabel : .label
    #endif
    lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
    value = text
  }

  /// Creates a label displaying styled inline text.
  public convenience init(attributed: AttributedString, selectable: Bool = true) {
    self.init()
    let styled = NSAttributedString(attributed)
    #if os(macOS)
      attributedStringValue = styled
      isSelectable = selectable
    #else
      attributedText = styled
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// Current plain text value; ignores redundant identical assignments.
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
    get {
      #if os(macOS)
        textColor == .secondaryLabelColor
      #else
        textColor == .secondaryLabel
      #endif
    }
    set {
      #if os(macOS)
        textColor = newValue ? .secondaryLabelColor : .labelColor
      #else
        textColor = newValue ? .secondaryLabel : .label
      #endif
    }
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

  /// Sets paragraph text alignment across platforms.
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
    /// Maximum number of wrapped lines (`0` allows unlimited lines).
    public var maximumNumberOfLines: Int {
      get { numberOfLines }
      set {
        numberOfLines = newValue
        lineBreakMode = newValue == 1 ? .byTruncatingTail : .byWordWrapping
      }
    }
  #endif
}

// MARK: - NativeSelectableText

/// Multi-line read-only text control that allows user text selection and copying.
@MainActor
public final class NativeSelectableText: NativeLayoutView {
  #if os(macOS)
    /// Underlying selectable AppKit text field.
    public let textField: NSTextField
  #else
    /// Underlying selectable UIKit text view.
    public let textView: UITextView
  #endif

  /// Creates a selectable text view with the given content and styling.
  public init(
    _ text: String = "", font: NativeFont = .preferredFont(forTextStyle: .body),
    secondary: Bool = false
  ) {
    #if os(macOS)
      let control = NSTextField(wrappingLabelWithString: text)
      control.isSelectable = true
      control.font = font
      control.textColor = secondary ? .secondaryLabelColor : .labelColor
      textField = control
    #else
      let control = UITextView()
      control.isScrollEnabled = false
      control.isEditable = false
      control.isSelectable = true
      control.backgroundColor = .clear
      control.textContainerInset = .zero
      control.textContainer.lineFragmentPadding = 0
      control.adjustsFontForContentSizeCategory = true
      control.font = font
      control.textColor = secondary ? .secondaryLabel : .label
      control.text = text
      textView = control
    #endif
    super.init(frame: .zero)
    #if os(macOS)
      addSubview(textField)
    #else
      addSubview(textView)
    #endif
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
      #if os(macOS)
        guard textField.stringValue != newValue else { return }
        textField.stringValue = newValue
      #else
        guard textView.text != newValue else { return }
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

  /// Semantic foreground color.
  public var textColor: NativeColor {
    get {
      #if os(macOS)
        textField.textColor ?? .labelColor
      #else
        textView.textColor ?? .label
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

  /// Text alignment for the selectable block.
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

  /// Updates accessibility identity and spoken label on the inner text control.
  public func setAccessibility(_ id: String?, label: String? = nil) {
    #if os(macOS)
      textField.identify(id)
      textField.cell?.setAccessibilityIdentifier(id)
      textField.setAccessibilityLabel(label)
    #else
      textView.accessibilityIdentifier = id
      textView.accessibilityLabel = label
    #endif
  }

  /// Measured height for `width` points.
  public func height(for width: CGFloat) -> CGFloat {
    width > 0 ? preferredSize(in: .init(width: width)).height : 0
  }

  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let proposed = limit.width ?? .greatestFiniteMagnitude
    #if os(macOS)
      return textField.contentSizeThatFits(width: limit.width, height: limit.height)
    #else
      let measured = textView.sizeThatFits(
        CGSize(width: max(1, proposed), height: .greatestFiniteMagnitude))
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

// MARK: - NativeButton

/// Semantic button presentation roles using standard system styling.
public nonisolated enum NativeButtonRole: Equatable, Sendable {
  case standard
  case primary
  case cancel
  case link
  case destructive
}

/// Cross-platform native button with role styling, optional SF Symbol, busy spinner, and toggle state.
@MainActor
public final class NativeButton: NativeButtonBase {
  /// Handler invoked when the user activates the button.
  public var onPress: (@MainActor () -> Void)?
  /// Visual and keyboard role.
  public var buttonRole: NativeButtonRole {
    didSet { if buttonRole != oldValue { applyRole() } }
  }
  /// Shows an inline spinning indicator while an action is in flight.
  public var isBusy = false {
    didSet { if isBusy != oldValue { applyBusy() } }
  }
  private var iconOnly: Bool
  private var symbolName: String?
  private var labelText: String
  #if os(macOS)
    private var spinner: NSProgressIndicator?
  #endif

  /// Creates a native button configured with system styling for `role`.
  public init(
    _ label: String, symbol: String? = nil, role: NativeButtonRole = .standard, id: String? = nil,
    iconOnly: Bool = false, pressed: (@MainActor () -> Void)? = nil
  ) {
    self.buttonRole = role
    self.iconOnly = iconOnly
    self.symbolName = symbol
    self.labelText = label
    self.onPress = pressed
    super.init(frame: .zero)
    #if os(macOS)
      target = self
      action = #selector(triggerPress)
      keyEquivalentModifierMask = []
    #else
      isPointerInteractionEnabled = true
      addTarget(self, action: #selector(triggerPress), for: .primaryActionTriggered)
    #endif
    applyRole()
    identify(id, label: label)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// Updates the displayed title and accessibility label.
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

  /// Updates the SF Symbol image shown on the button.
  public func setSymbol(_ symbol: String?) {
    symbolName = symbol
    #if os(macOS)
      if !isBusy {
        image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
      }
      let isImageOnly = iconOnly || labelText.isEmpty
      imagePosition =
        (image == nil && !isBusy) ? .noImage : (isImageOnly ? .imageOnly : .imageLeading)
    #else
      configuration?.image = symbol.flatMap { UIImage(systemName: $0) }
    #endif
  }

  /// Sets tooltip / accessibility help text.
  public func setHelp(_ help: String?) {
    #if os(macOS)
      toolTip = help ?? labelText
    #else
      toolTip = help
      accessibilityHint = help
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

  /// Fires ``onPress`` programmatically if the button is enabled and visible.
  public func performPress() {
    guard isEnabled && !isHidden else { return }
    onPress?()
  }

  @objc private func triggerPress() { performPress() }

  private func applyRole() {
    #if os(macOS)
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
    #else
      var style: UIButton.Configuration
      switch buttonRole {
      case .primary:
        style = .filled()
        role = .primary
      case .cancel:
        style = .gray()
        role = .cancel
      case .destructive:
        style = .plain()
        style.baseForegroundColor = .systemRed
        role = .destructive
      case .link, .standard:
        style = .plain()
        role = .normal
      }
      style.title = iconOnly ? nil : labelText
      style.image = symbolName.flatMap { UIImage(systemName: $0) }
      style.imagePadding = 4
      style.titleLineBreakMode = .byTruncatingTail
      style.showsActivityIndicator = isBusy
      if buttonRole == .standard {
        style.contentInsets = .init(top: 2, leading: 4, bottom: 2, trailing: 4)
      }
      configuration = style
    #endif
  }

  private func applyBusy() {
    #if os(macOS)
      if !isBusy {
        spinner?.stopAnimation(nil)
        spinner?.removeFromSuperview()
        spinner = nil
        image = symbolName.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        imagePosition =
          image == nil ? .noImage : (iconOnly || labelText.isEmpty ? .imageOnly : .imageLeading)
        return
      }
      let indicator = spinner ?? NSProgressIndicator()
      if spinner == nil {
        indicator.controlSize = .small
        indicator.style = .spinning
        indicator.setAccessibilityElement(false)
        addSubview(indicator)
        spinner = indicator
      }
      image = NSImage(size: CGSize(width: 16, height: 16))
      imagePosition = iconOnly || labelText.isEmpty ? .imageOnly : .imageLeading
      indicator.startAnimation(nil)
      needsLayout = true
    #else
      configuration?.showsActivityIndicator = isBusy
    #endif
  }

  #if os(macOS)
    public override func layout() {
      super.layout()
      guard let spinner, let box = cell?.imageRect(forBounds: bounds) else { return }
      spinner.frame = CGRect(x: box.midX - 8, y: box.midY - 8, width: 16, height: 16)
    }

    public override func highlight(_ flag: Bool) {
      super.highlight(flag)
      if !isBordered {
        alphaValue = flag ? 0.65 : 1.0
      }
    }

    public override func accessibilityPerformPress() -> Bool {
      guard isEnabled, !isHidden, onPress != nil else { return false }
      performPress()
      return true
    }
  #else
    public override var isHighlighted: Bool {
      didSet {
        guard isHighlighted != oldValue else { return }
        if buttonRole != .primary && buttonRole != .cancel {
          alpha = isHighlighted ? 0.65 : 1.0
        }
      }
    }

    public override func accessibilityActivate() -> Bool {
      guard isEnabled, !isHidden, onPress != nil else { return false }
      performPress()
      return true
    }
  #endif
}

// MARK: - NativeSegments

/// Cross-platform segmented control for mutually exclusive choices.
@MainActor
public final class NativeSegments: NativeSegmentsBase {
  private var titles: [String] = []
  /// Invoked with the newly chosen segment index.
  public var onSelect: ((Int) -> Void)?

  /// Creates a segmented control with spoken accessibility label and optional identifier.
  public init(label: String, id: String? = nil) {
    super.init(frame: .zero)
    identify(id, label: label)
    #if os(macOS)
      trackingMode = .selectOne
      target = self
      action = #selector(segmentActivated)
    #else
      addTarget(self, action: #selector(segmentActivated), for: .valueChanged)
    #endif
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

  /// Replaces segment titles only when changed and updates the selected index.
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
    let index = selectedIndex
    if titles.indices.contains(index) { onSelect?(index) }
  }
}

// MARK: - NativeToggle

/// Cross-platform binary switch backed by `NSSwitch` on macOS and `UISwitch` on iOS.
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
    if let label { identify(id, label: label) } else { identify(id) }
    #if os(macOS)
      target = self
      action = #selector(toggleChanged)
    #else
      addTarget(self, action: #selector(toggleChanged), for: .valueChanged)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  #if os(macOS)
    /// Current on/off state of the switch.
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

// MARK: - NativeChoicePicker

/// Cross-platform single-selection pop-up picker backed by `NSPopUpButton` / `UIButton`.
@MainActor
public final class NativeChoicePicker: NativeChoicePickerBase {
  /// Available choice entries. Each item's identity defaults to `identifier ?? title`.
  public var items: [NativeMenuItem] = [] { didSet { rebuildMenu() } }
  /// Currently selected choice identifier (`item.identifier ?? item.title`).
  public var selectedID: String? { didSet { if selectedID != oldValue { syncSelection() } } }
  /// Invoked with the selected item's identifier when the user chooses an entry.
  public var onSelect: ((String) -> Void)?

  /// Creates a single-choice pop-up picker.
  public init(
    items: [NativeMenuItem] = [], selectedID: String? = nil, label: String? = nil,
    id: String? = nil, onSelect: ((String) -> Void)? = nil
  ) {
    self.items = items
    self.selectedID = selectedID
    self.onSelect = onSelect
    #if os(macOS)
      super.init(frame: .zero, pullsDown: false)
      autoenablesItems = false
      target = self
      action = #selector(selectionChanged)
    #else
      super.init(frame: .zero)
      showsMenuAsPrimaryAction = true
      changesSelectionAsPrimaryAction = true
      var style = UIButton.Configuration.plain()
      style.indicator = .popup
      configuration = style
    #endif
    if let label { identify(id, label: label) } else { identify(id) }
    rebuildMenu()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// Title of the currently selected entry, if any.
  public var selectedTitle: String? { resolvedSelectedItem()?.title }

  private func itemID(for entry: NativeMenuItem) -> String { entry.identifier ?? entry.title }

  private func resolvedSelectedItem() -> NativeMenuItem? {
    if let selectedID, let match = items.first(where: { itemID(for: $0) == selectedID }) {
      return match
    }
    return items.first(where: \.isSelected) ?? items.first
  }

  private func rebuildMenu() {
    #if os(macOS)
      removeAllItems()
      for (index, entry) in items.enumerated() {
        if entry.separatorBefore && (menu?.items.isEmpty == false) { menu?.addItem(.separator()) }
        let menuItem = NSMenuItem(
          title: entry.title, action: nil, keyEquivalent: entry.keyEquivalent)
        menuItem.image = entry.symbol.flatMap {
          NSImage(systemSymbolName: $0, accessibilityDescription: nil)
        }
        menuItem.isEnabled = entry.isEnabled
        menuItem.toolTip = entry.help
        menuItem.tag = index
        if let identifier = entry.identifier {
          menuItem.identifier = NSUserInterfaceItemIdentifier(identifier)
          menuItem.setAccessibilityIdentifier(identifier)
        }
        menu?.addItem(menuItem)
      }
    #endif
    syncSelection()
  }

  private func syncSelection() {
    let resolved = resolvedSelectedItem()
    let activeID = resolved.map(itemID(for:))
    #if os(macOS)
      if let activeID, let index = items.firstIndex(where: { itemID(for: $0) == activeID }) {
        selectItem(withTag: index)
      }
    #else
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
    #endif
  }

  #if os(macOS)
    @objc private func selectionChanged() {
      guard let chosen = selectedItem, items.indices.contains(chosen.tag) else { return }
      let entry = items[chosen.tag]
      let chosenID = itemID(for: entry)
      selectedID = chosenID
      entry.perform()
      onSelect?(chosenID)
    }
  #endif
}

// MARK: - NativeStepper

/// Cross-platform numeric stepper backed by `NSStepper` on macOS and `UIStepper` on iOS.
@MainActor
public final class NativeStepper: NativeStepperBase {
  /// Invoked with the new value when the user steps up or down.
  public var onChange: ((Double) -> Void)?

  /// Creates a numeric stepper with initial `value`, inclusive `range`, and `step` increment.
  public init(
    value: Double = 0, range: ClosedRange<Double> = 0...100, step: Double = 1,
    label: String? = nil, id: String? = nil, onChange: ((Double) -> Void)? = nil
  ) {
    self.onChange = onChange
    super.init(frame: .zero)
    self.range = range
    self.step = step
    self.value = value
    #if os(macOS)
      valueWraps = false
      target = self
      action = #selector(stepperChanged)
    #else
      wraps = false
      addTarget(self, action: #selector(stepperChanged), for: .valueChanged)
    #endif
    if let label { identify(id, label: label) } else { identify(id) }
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

  /// Inclusive minimum and maximum bounds for ``value``.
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
        minValue = newValue.lowerBound
        maxValue = newValue.upperBound
      #else
        minimumValue = newValue.lowerBound
        maximumValue = newValue.upperBound
      #endif
    }
  }

  /// Increment applied on each step action.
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

// MARK: - NativeBlurSurface

/// Visual material style for ``NativeBlurSurface``.
public nonisolated enum NativeBlurStyle: Equatable, Sendable {
  case hudWindow
  case popover
  case sidebar
}

/// Cross-platform translucent material backdrop backed by `NSVisualEffectView` / `UIVisualEffectView`.
@MainActor
open class NativeBlurSurface: NativeLayoutView {
  #if os(macOS)
    /// Underlying AppKit visual effect view.
    public let effectView = NSVisualEffectView()
  #else
    /// Underlying UIKit visual effect view.
    public let effectView = UIVisualEffectView(effect: nil)
  #endif

  /// Active system blur material.
  public var style: NativeBlurStyle { didSet { if style != oldValue { applyStyle() } } }
  /// Corner radius in points using a continuous corner curve.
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

  /// Container view where subviews rendered over the blur surface should be added.
  public var contentView: NativeView {
    #if os(macOS)
      self
    #else
      effectView.contentView
    #endif
  }

  /// Creates a blur surface with the requested material style and optional child content.
  public init(
    style: NativeBlurStyle = .popover, cornerRadius: CGFloat = 0, content: NativeView? = nil
  ) {
    self.style = style
    self.cornerRadius = cornerRadius
    self.content = content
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

// MARK: - NativeRule

/// A system-separator hairline rule that updates automatically on appearance changes.
@MainActor
public final class NativeRule: NativeLayoutView {
  /// Axis along which the rule spans.
  public let axis: NativeStack.Axis
  /// Stroke thickness in points.
  public let thickness: CGFloat

  /// Creates a horizontal or vertical separator rule.
  public init(_ axis: NativeStack.Axis = .horizontal, thickness: CGFloat = 1) {
    self.axis = axis
    self.thickness = thickness
    super.init(frame: .zero)
    #if os(macOS)
      wantsLayer = true
      applyColor()
    #else
      backgroundColor = .separator
      isAccessibilityElement = false
    #endif
  }

  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    switch axis {
    case .horizontal: CGSize(width: limit.width ?? 1, height: thickness)
    case .vertical: CGSize(width: thickness, height: limit.height ?? 1)
    }
  }

  #if os(macOS)
    private func applyColor() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.backgroundColor = NSColor.separatorColor.cgColor
      }
    }

    public override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      applyColor()
    }
  #endif
}

// MARK: - NativeIcon

/// Decorative SF Symbol image view using system semantic tinting.
@MainActor
public final class NativeIcon: NativeIconBase {
  /// Creates an icon optionally populated with an SF Symbol, point size, and tint color.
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

  /// Displays `symbol` (or clears the image if nil) with optional point size and semantic tint.
  public func show(
    symbol: String?, pointSize: CGFloat? = nil, tintColor: NativeColor? = nil
  ) {
    #if os(macOS)
      image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
      if let pointSize {
        symbolConfiguration = .init(pointSize: pointSize, weight: .regular)
      }
      contentTintColor = tintColor ?? .secondaryLabelColor
    #else
      if let symbol {
        let config = pointSize.map { UIImage.SymbolConfiguration(pointSize: $0) }
        image = UIImage(systemName: symbol, withConfiguration: config)
      } else {
        image = nil
      }
      self.tintColor = tintColor ?? .secondaryLabel
    #endif
  }
}

// MARK: - NativeCardView

/// Rounded bordered surface using system background and separator colors, refreshed on appearance changes.
@MainActor
open class NativeCardView: NativeLayoutView {
  /// Corner radius in points.
  public var cornerRadius: CGFloat {
    didSet { if cornerRadius != oldValue { applyChrome() } }
  }
  /// Border hairline width in points.
  public var borderWidth: CGFloat {
    didSet { if borderWidth != oldValue { applyChrome() } }
  }
  /// Optional custom fill color; defaults to system control/secondary surface background.
  public var fillColor: NativeColor? {
    didSet { applyColors() }
  }
  /// Optional custom border color; defaults to system separator color.
  public var borderColor: NativeColor? {
    didSet { applyColors() }
  }
  /// Insets applied when hosting a single ``content`` child.
  public var insets: ContentInsets {
    didSet { if insets != oldValue { invalidateMeasurement() } }
  }
  /// Optional managed child view placed inside ``insets``.
  public var content: NativeView? {
    didSet {
      guard content !== oldValue else { return }
      oldValue?.removeFromSuperview()
      if let content { addSubview(content) }
      invalidateMeasurement()
    }
  }

  /// Creates a card container with system semantic background and border chrome.
  public init(
    cornerRadius: CGFloat = 12, borderWidth: CGFloat = 0.5, insets: ContentInsets = .zero,
    content: NativeView? = nil
  ) {
    self.cornerRadius = cornerRadius
    self.borderWidth = borderWidth
    self.insets = insets
    self.content = content
    super.init(frame: .zero)
    #if os(macOS)
      wantsLayer = true
    #else
      registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) {
        (view: Self, _: UITraitCollection) in
        view.applyColors()
      }
    #endif
    if let content { addSubview(content) }
    applyChrome()
    applyColors()
  }

  open override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    guard let content, !content.isHidden else {
      return CGSize(
        width: limit.width ?? insets.horizontal, height: limit.height ?? insets.vertical)
    }
    let innerWidth = limit.width.map { max(0, $0 - insets.horizontal) }
    let innerHeight = limit.height.map { max(0, $0 - insets.vertical) }
    let measured = content.contentSizeThatFits(width: innerWidth, height: innerHeight)
    return CGSize(
      width: measured.width + insets.horizontal, height: measured.height + insets.vertical)
  }

  open override func arrange(in rect: CGRect) {
    guard let content, !content.isHidden else { return }
    content.place(in: insets.inset(rect, rtl: isLayoutRightToLeft))
  }

  private func applyChrome() {
    #if os(macOS)
      layer?.cornerRadius = cornerRadius
      layer?.borderWidth = borderWidth
    #else
      layer.cornerRadius = cornerRadius
      layer.borderWidth = borderWidth
    #endif
  }

  private func applyColors() {
    #if os(macOS)
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.backgroundColor = (fillColor ?? .controlBackgroundColor).cgColor
        layer?.borderColor = (borderColor ?? .separatorColor).cgColor
      }
    #else
      backgroundColor = fillColor ?? .secondarySystemBackground
      layer.borderColor = (borderColor ?? .separator).resolvedColor(with: traitCollection).cgColor
    #endif
  }

  #if os(macOS)
    open override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      applyColors()
    }
  #else
    open override func layoutSubviews() {
      super.layoutSubviews()
      layer.borderColor = (borderColor ?? .separator).resolvedColor(with: traitCollection).cgColor
    }
  #endif
}
