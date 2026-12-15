public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A negative selection means that the user has not answered yet.
@MainActor public final class ContentSegments: NativeSlot {
  private let selection: NativeValue<Int>
  private let observation = NativeObservation()
  #if os(macOS)
    private let picker: NSSegmentedControl
  #else
    private let picker: UISegmentedControl
  #endif

  /// Binds a row of labeled segments to the index of the selected option.
  public init(
    _ title: String, labels: [String], selection: NativeValue<Int>, in context: NativeViewContext
  ) {
    self.selection = selection
    #if os(macOS)
      picker = NSSegmentedControl(
        labels: labels, trackingMode: .selectOne, target: nil, action: nil)
    #else
      picker = UISegmentedControl(items: labels)
    #endif
    super.init(frame: .zero)
    picker.isEnabled = context.isEnabled
    picker.describeContent(title)
    #if os(macOS)
      picker.target = self
      picker.action = #selector(changed)
    #else
      picker.addTarget(self, action: #selector(changed), for: .valueChanged)
    #endif
    content = picker
    observation.bind {
      selection.value
    } update: { [weak picker] index in
      let value = labels.indices.contains(index) ? index : -1
      #if os(macOS)
        picker?.selectedSegment = value
      #else
        picker?.selectedSegmentIndex = value
      #endif
    }
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  @objc private func changed() {
    #if os(macOS)
      selection.value = picker.selectedSegment
    #else
      selection.value = picker.selectedSegmentIndex
    #endif
  }
}
