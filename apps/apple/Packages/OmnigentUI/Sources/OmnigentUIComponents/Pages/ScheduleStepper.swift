import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Retain the native stepper during repeat presses. Only its spoken value and label change.
final class ScheduleStepper: NativeSlot {
  #if os(macOS)
    private let stepper = NSStepper()
  #else
    private let stepper = UIStepper()
  #endif
  private let selection: NativeValue<Int>
  private let observation = NativeObservation()

  init(
    _ value: NativeValue<Int>, range: ClosedRange<Int>, identifier: String,
    in context: NativeViewContext, label: @escaping @MainActor (Int) -> String
  ) {
    selection = value
    super.init(frame: .zero)
    stepper.identify(identifier)
    stepper.isEnabled = context.isEnabled
    #if os(macOS)
      stepper.minValue = Double(range.lowerBound)
      stepper.maxValue = Double(range.upperBound)
      stepper.valueWraps = false
      stepper.target = self
      stepper.action = #selector(picked)
    #else
      stepper.minimumValue = Double(range.lowerBound)
      stepper.maximumValue = Double(range.upperBound)
      stepper.addTarget(self, action: #selector(picked), for: .valueChanged)
    #endif
    let caption = contentLabel("", font: context.font(.body))
    content = ContentPair(caption, stepper, minimumLeading: 100, spacing: Theme.Spacing.small)
    observation.bind {
      value.value
    } update: { [weak self] next in
      guard let self else { return }
      let title = label(next)
      caption.setContent(title)
      self.stepper.describeContent(title)
      #if os(macOS)
        self.stepper.integerValue = next
      #else
        self.stepper.value = Double(next)
      #endif
      self.invalidateMeasurement()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  @objc private func picked() {
    #if os(macOS)
      selection.value = stepper.integerValue
    #else
      selection.value = Int(stepper.value)
    #endif
  }
}
