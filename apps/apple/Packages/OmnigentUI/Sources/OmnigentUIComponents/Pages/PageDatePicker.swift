import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A bounded calendar date or a wall-clock time using the system's keyboard and date controls.
final class PageDatePicker: NativeSlot {
  enum Component { case date, time }
  private let selection: NativeValue<Date>
  private let observation = NativeObservation()
  #if os(macOS)
    private let picker = NSDatePicker()
  #else
    private let picker = UIDatePicker()
  #endif

  init(
    _ title: String, selection: NativeValue<Date>, component: Component = .date,
    identifier: String? = nil, showsTitle: Bool = true,
    bounds: @escaping @MainActor () -> ClosedRange<Date> = { .distantPast ... .distantFuture },
    in context: NativeViewContext
  ) {
    self.selection = selection
    super.init(frame: .zero)
    picker.describeContent(title)
    picker.identify(identifier)
    picker.isEnabled = context.isEnabled
    picker.locale = context.locale
    #if os(macOS)
      picker.datePickerElements = component == .date ? .yearMonthDay : .hourMinute
      picker.datePickerStyle = .textFieldAndStepper
      picker.target = self
      picker.action = #selector(picked)
    #else
      picker.datePickerMode = component == .date ? .date : .time
      picker.preferredDatePickerStyle = .compact
      picker.addTarget(self, action: #selector(picked), for: .valueChanged)
    #endif
    if showsTitle {
      content = NativeStack(
        .horizontal, spacing: Theme.Spacing.small, alignment: .center,
        views: [contentLabel(title, font: context.font(.body)), picker])
    } else {
      content = picker
    }
    observation.observe { [weak self] in
      guard let self else { return }
      let range = bounds()
      let date = min(range.upperBound, max(selection.value, range.lowerBound))
      #if os(macOS)
        self.picker.minDate = range.lowerBound
        self.picker.maxDate = range.upperBound
        if self.picker.dateValue != date { self.picker.dateValue = date }
      #else
        self.picker.minimumDate = range.lowerBound
        self.picker.maximumDate = range.upperBound
        if self.picker.date != date { self.picker.date = date }
      #endif
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  @objc private func picked() {
    #if os(macOS)
      let value = picker.dateValue
    #else
      let value = picker.date
    #endif
    if selection.value != value { selection.value = value }
  }
}
