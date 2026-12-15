import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A stable column whose controls follow observable values and changes from other windows.
final class SettingsColumn: NativeSlot {
  let stack = NativeStack(spacing: Theme.Spacing.extraLarge)
  private let observation = NativeObservation()
  private let defaults = SettingsDefaultsMonitor()
  private var context: NativeViewContext
  private var updates: [(NativeViewContext) -> Void] = []

  init(in context: NativeViewContext) {
    self.context = context
    super.init(frame: .zero)
    content = stack
  }

  func onUpdate(_ update: @escaping (NativeViewContext) -> Void) { updates.append(update) }

  func apply(_ context: NativeViewContext) {
    self.context = context
    defaults.watch(context.settingsDefaults) { [weak self] in self?.refresh() }
    refresh()
  }

  private func refresh() {
    observation.observe { [weak self] in
      guard let self else { return }
      for update in updates { update(context) }
      stack.invalidateMeasurement()
    }
  }

  func toggle(
    _ label: LocalizedStringResource, detail: LocalizedStringResource = "",
    identifier: String, isOn: NativeValue<Bool>
  ) -> NativeView {
    let row = SettingsSwitchRow(title: label, detail: detail, identifier: identifier, isOn: isOn)
    let view = row.makeView(in: context)
    onUpdate { rowContext in view.apply(row, in: rowContext) }
    return view
  }

  func choice<Value: Equatable>(
    _ label: String, detail: String? = nil, identifier: String, selection: NativeValue<Value>,
    segmented: Bool = false, showsLabel: Bool = true, choices: [Value], title: (Value) -> String
  ) -> NativeView {
    let choice = SettingsChoice(choices.map(title), segmented: segmented) { index in
      if choices.indices.contains(index) { selection.value = choices[index] }
    }
    choice.control.identify(identifier)
    choice.control.describeContent(label)
    choice.control.explain(detail)
    onUpdate { context in
      choice.control.isEnabled = context.isEnabled
      if let index = choices.firstIndex(of: selection.value) { choice.show(index) }
    }
    if !showsLabel { return choice }
    return ContentPair(context.settingsCaption(label, detail: detail), choice)
  }

  func pointSize(
    _ label: String, identifier: String, value: NativeValue<Double>,
    range: ClosedRange<Double>, showsLabel: Bool = true
  ) -> NativeView {
    let size = SettingsPointSize(value: value, range: range, in: context)
    size.stepper.identify(identifier)
    size.stepper.describeContent(label)
    onUpdate { context in size.update(in: context) }
    if !showsLabel { return size }
    return ContentPair(context.settingsCaption(label), size)
  }
}

extension NativeViewContext {
  func settingsCaption(_ title: String, detail: String? = nil) -> NativeView {
    let label = contentLabel(title, font: font(.body))
    guard let detail else { return label }
    return NativeStack(spacing: 2, views: [label, formDetail(detail)])
  }
}

private final class SettingsChoice: NativeSlot {
  private let select: (Int) -> Void
  #if os(macOS)
    let control: NSControl
  #else
    let control: UIControl
    private let titles: [String]
    private var selected: Int?
  #endif

  init(_ titles: [String], segmented: Bool, select: @escaping (Int) -> Void) {
    self.select = select
    #if os(macOS)
      if segmented {
        control = NSSegmentedControl(
          labels: titles, trackingMode: .selectOne, target: nil, action: nil)
      } else {
        let popUp = NSPopUpButton(frame: .zero, pullsDown: false)
        popUp.addItems(withTitles: titles)
        control = popUp
      }
      super.init(frame: .zero)
      control.target = self
      control.action = #selector(changed)
      if let popUp = control as? NSPopUpButton {
        for (index, item) in popUp.itemArray.enumerated() {
          item.tag = index
          item.target = self
          item.action = #selector(pick(_:))
        }
      }
    #else
      self.titles = titles
      control = segmented ? UISegmentedControl(items: titles) : UIButton(configuration: .plain())
      super.init(frame: .zero)
      control.addTarget(self, action: #selector(changed), for: .valueChanged)
      (control as? UIButton)?.showsMenuAsPrimaryAction = true
    #endif
    content = control
  }

  #if os(macOS)
    @objc private func pick(_ item: NSMenuItem) {
      guard control.isEnabled, let popup = control as? NSPopUpButton else { return }
      popup.selectItem(at: item.tag)
      select(item.tag)
    }
  #endif

  @objc private func changed() {
    #if os(macOS)
      if let segment = control as? NSSegmentedControl { select(segment.selectedSegment) }
      if let popup = control as? NSPopUpButton { select(popup.indexOfSelectedItem) }
    #else
      if let segment = control as? UISegmentedControl { select(segment.selectedSegmentIndex) }
    #endif
  }

  func show(_ index: Int) {
    #if os(macOS)
      if let segment = control as? NSSegmentedControl, segment.selectedSegment != index {
        segment.selectedSegment = index
      } else if let popup = control as? NSPopUpButton, popup.indexOfSelectedItem != index {
        popup.selectItem(at: index)
      }
    #else
      if let segment = control as? UISegmentedControl {
        segment.selectedSegmentIndex = index
      } else if let button = control as? UIButton, selected != index {
        selected = index
        button.configuration?.title = titles[index]
        button.configuration?.image = UIImage(systemName: "chevron.up.chevron.down")
        button.configuration?.imagePlacement = .trailing
        button.configuration?.imagePadding = 6
        button.menu = UIMenu(
          children: titles.enumerated().map { position, title in
            UIAction(title: title, state: position == index ? .on : .off) { [weak self] _ in
              self?.select(position)
            }
          })
      }
    #endif
  }
}

private final class SettingsPointSize: NativeSlot {
  private let value: NativeValue<Double>
  private let label: ContentLabel
  #if os(macOS)
    let stepper = NSStepper()
  #else
    let stepper = UIStepper()
  #endif

  init(value: NativeValue<Double>, range: ClosedRange<Double>, in context: NativeViewContext) {
    self.value = value
    label = contentLabel(
      "",
      font: .monospacedDigitSystemFont(
        ofSize: context.font(.body).pointSize,
        weight: .regular), lines: 1)
    super.init(frame: .zero)
    content = NativeStack(.horizontal, spacing: 6, views: [label, stepper])
    #if os(macOS)
      stepper.minValue = range.lowerBound
      stepper.maxValue = range.upperBound
      stepper.increment = 1
      stepper.target = self
      stepper.action = #selector(changed)
    #else
      stepper.minimumValue = range.lowerBound
      stepper.maximumValue = range.upperBound
      stepper.stepValue = 1
      stepper.addTarget(self, action: #selector(changed), for: .valueChanged)
    #endif
  }

  @objc private func changed() {
    #if os(macOS)
      value.value = stepper.doubleValue
    #else
      value.value = stepper.value
    #endif
    label.setContent("\(Int(value.value)) pt")
  }

  func update(in context: NativeViewContext) {
    stepper.isEnabled = context.isEnabled
    #if os(macOS)
      stepper.doubleValue = value.value
    #else
      stepper.value = value.value
    #endif
    label.setContent("\(Int(value.value)) pt")
  }
}
