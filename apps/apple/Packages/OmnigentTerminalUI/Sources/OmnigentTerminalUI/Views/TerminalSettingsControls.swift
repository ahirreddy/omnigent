import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias TerminalScroll = NSScrollView
  typealias TerminalStepper = NSStepper
  typealias TerminalSwitch = NSSwitch
  typealias TerminalPickerBase = NSPopUpButton
  typealias TerminalControl = NSControl
#else
  import UIKit
  typealias TerminalScroll = UIScrollView
  typealias TerminalStepper = UIStepper
  typealias TerminalSwitch = UISwitch
  typealias TerminalPickerBase = UIButton
  typealias TerminalControl = UIControl
#endif

/// Both platforms use the same option order, selection and action.
final class TerminalPicker: TerminalPickerBase {
  private var choices: [String] = []
  var changed: ((Int) -> Void)?

  func display(_ titles: [String], selection: Int) {
    guard titles.indices.contains(selection) else { return }
    let rebuild = choices != titles
    choices = titles
    #if os(macOS)
      if rebuild {
        let menu = NSMenu()
        for (index, title) in titles.enumerated() {
          let item = menu.addItem(
            withTitle: title, action: #selector(choose(_:)), keyEquivalent: "")
          item.tag = index
          item.target = self
        }
        self.menu = menu
        invalidateIntrinsicContentSize()
      }
      if rebuild || selection != indexOfSelectedItem {
        selectItem(at: selection)
        unsafe superview?.needsLayout = true
      }
    #else
      if !rebuild, configuration?.title == titles[selection] { return }
      var style = UIButton.Configuration.gray()
      style.title = titles[selection]
      style.titleLineBreakMode = .byWordWrapping
      style.image = UIImage(systemName: "chevron.up.chevron.down")
      style.imagePlacement = .trailing
      style.imagePadding = 8
      configuration = style
      accessibilityValue = titles[selection]
      showsMenuAsPrimaryAction = true
      menu = UIMenu(
        children: titles.enumerated().map { index, title in
          UIAction(title: title, state: index == selection ? .on : .off) { [weak self] _ in
            self?.changed?(index)
          }
        })
    #endif
  }

  #if os(macOS)
    @objc private func choose(_ sender: NSMenuItem) {
      guard isEnabled, choices.indices.contains(sender.tag) else { return }
      changed?(sender.tag)
    }
  #endif
}

/// A settings row that stacks the title and editor when they cannot fit side by side.
final class TerminalSetting: NativeView {
  let caption: TerminalText
  let control: TerminalControl
  private let companion: TerminalPicker?
  private let identifierKey: String
  #if os(macOS)
    private var reveal: AppKitSettingsRow?
    override var isFlipped: Bool { true }
  #endif

  init(
    _ title: String, identifier: String, control: TerminalControl, companion: TerminalPicker? = nil
  ) {
    self.control = control
    self.companion = companion
    self.identifierKey = identifier
    caption = .terminalLabel(title)
    super.init(frame: .zero)
    addSubview(caption)
    if let companion { addSubview(companion) }
    addSubview(control)
    #if os(macOS)
      wantsLayer = true
      layer?.cornerRadius = 8
      caption.setAccessibilityElement(false)
      control.setAccessibilityIdentifier(identifier)
      control.setAccessibilityLabel(title)
      companion?.setAccessibilityLabel(title)
      companion?.setAccessibilityIdentifier(identifier + "-choices")
      reveal = AppKitSettingsRow(identifier, row: self, control: control)
    #else
      layer.cornerRadius = 8
      caption.isAccessibilityElement = false
      control.accessibilityIdentifier = identifier
      control.accessibilityLabel = title
      companion?.accessibilityLabel = title
      companion?.accessibilityIdentifier = identifier + "-choices"
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func update(_ context: NativeViewContext) {
    control.isEnabled = context.isEnabled
    companion?.isEnabled = context.isEnabled
    #if os(macOS)
      let color = reveal?.update(in: context) ?? .controlBackgroundColor
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.backgroundColor = color.cgColor
      }
    #else
      backgroundColor =
        context.markedSettingsRow?.anchor == identifierKey
        ? context.settingsMarkColor : .secondarySystemGroupedBackground
      if let request = context.requestedSettingsRow, request.anchor == identifierKey {
        Task { @MainActor [weak self] in
          guard let self, window != nil else { return }
          if let scroll = superview?.superview as? UIScrollView {
            scroll.scrollRectToVisible(convert(bounds, to: scroll), animated: false)
          }
          context.foundSettingsRow?.value = request
          unsafe UIAccessibility.post(notification: .layoutChanged, argument: control)
        }
      }
    #endif
  }

  #if os(macOS)
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      reveal?.revealIfMounted()
    }

    override func layout() {
      super.layout()
      _ = height(at: bounds.width, place: true)
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      _ = height(at: bounds.width, place: true)
    }
  #endif

  func height(at width: CGFloat, place: Bool = false) -> CGFloat {
    let available = max(1, width - 24)
    var controlSize = control.intrinsicContentSize
    #if os(macOS)
      if let picker = control as? TerminalPicker {
        controlSize.width = max(controlSize.width, ceil(picker.attributedTitle.size().width) + 40)
      }
    #endif
    controlSize.width = min(available, max(1, controlSize.width))
    #if os(iOS)
      if let button = control as? UIButton {
        controlSize.height = max(
          44,
          button.sizeThatFits(
            CGSize(width: controlSize.width, height: .greatestFiniteMagnitude)
          ).height)
      }
    #endif
    var companionSize = companion?.intrinsicContentSize ?? .zero
    #if os(iOS)
      if companion != nil { companionSize.height = max(44, companionSize.height) }
    #endif
    companionSize.width = min(companionSize.width, max(0, available - controlSize.width - 8))
    let groupWidth = controlSize.width + (companion == nil ? 0 : companionSize.width + 8)
    let groupHeight = max(controlSize.height, companionSize.height)
    let stack = caption.intrinsicContentSize.width + groupWidth + 12 > available
    let labelWidth = stack ? available : max(1, available - groupWidth - 12)
    let labelHeight = caption.height(for: labelWidth)
    let body = stack ? labelHeight + 6 + groupHeight : max(labelHeight, groupHeight)
    if place {
      let rtl = NativeViewContext(view: self).isRightToLeft
      caption.frame = CGRect(
        x: rtl ? width - labelWidth - 12 : 12,
        y: stack ? 8 : (body - labelHeight) / 2 + 8, width: labelWidth, height: labelHeight)
      let leading = rtl == stack ? width - groupWidth - 12 : 12
      let center = stack ? labelHeight + 14 + groupHeight / 2 : body / 2 + 8
      companion?.frame = CGRect(
        origin: CGPoint(
          x: rtl ? leading + groupWidth - companionSize.width : leading,
          y: center - companionSize.height / 2), size: companionSize)
      control.frame = CGRect(
        origin: CGPoint(
          x: rtl ? leading : leading + groupWidth - controlSize.width,
          y: center - controlSize.height / 2), size: controlSize)
    }
    return ceil(body + 16)
  }
}
