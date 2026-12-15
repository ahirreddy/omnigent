import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias WorkspaceSegmentsBase = NSSegmentedControl
#else
  import UIKit
  typealias WorkspaceSegmentsBase = UISegmentedControl
#endif

final class WorkspaceSegments: WorkspaceSegmentsBase {
  private var names: [String] = []
  var choose: ((Int) -> Void)?

  init(label: String, id: String) {
    super.init(frame: .zero)
    identify(id, label: label)
    #if os(macOS)
      trackingMode = .selectOne
      target = self
      action = #selector(activated)
    #else
      addTarget(self, action: #selector(activated), for: .valueChanged)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ names: [String], selected: Int) {
    if self.names != names {
      self.names = names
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
      selectedSegment = selected
    #else
      selectedSegmentIndex = selected
    #endif
  }

  @objc private func activated() {
    #if os(macOS)
      let index = selectedSegment
    #else
      let index = selectedSegmentIndex
    #endif
    if names.indices.contains(index) { choose?(index) }
  }
}
