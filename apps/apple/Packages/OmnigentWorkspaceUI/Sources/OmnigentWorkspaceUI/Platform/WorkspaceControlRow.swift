import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Measures controls at their intrinsic sizes and wraps whole controls in a narrow pane.
final class WorkspaceControlRow: WorkspaceSurface {
  private var controls: [NativeView] = []
  var gap: CGFloat = 6
  var trailing = false

  func show(_ controls: [NativeView]) {
    for old in self.controls where !controls.contains(where: { $0 === old }) {
      old.removeFromSuperview()
    }
    self.controls = controls
    for child in controls { display(child, when: true) }
    requestLayout()
  }

  private func size(_ child: NativeView) -> CGSize {
    let size = child.intrinsicContentSize
    #if os(macOS)
      let lower: CGFloat = child is NSButton ? 22 : 0
    #else
      let lower: CGFloat = child is UIControl ? 38 : 0
    #endif
    return CGSize(width: max(lower, ceil(size.width)), height: max(lower, ceil(size.height)))
  }

  var preferredWidth: CGFloat {
    controls.reduce(CGFloat(0)) { $0 + size($1).width + gap } - (controls.isEmpty ? 0 : gap)
  }

  func height(for width: CGFloat) -> CGFloat { arrange(width, place: false) }

  override func placeContents() { _ = arrange(bounds.width, place: true) }

  private func arrange(_ width: CGFloat, place: Bool) -> CGFloat {
    guard width > 0 else { return 0 }
    var top: CGFloat = 0
    var row: [(NativeView, CGSize)] = []
    var high: CGFloat = 0
    var occupied: CGFloat = 0
    func finishRow() {
      var leading = trailing ? width - occupied : 0
      if place {
        for (child, size) in row {
          position(
            child, leading: leading, top: top + floor((high - size.height) / 2),
            width: size.width, height: size.height)
          leading += size.width + gap
        }
      }
      top += high + gap
      high = 0
      occupied = 0
      row.removeAll(keepingCapacity: true)
    }
    for child in controls {
      var metrics = size(child)
      metrics.width = min(width, metrics.width)
      if !row.isEmpty && occupied + gap + metrics.width > width { finishRow() }
      occupied += (row.isEmpty ? 0 : gap) + metrics.width
      high = max(high, metrics.height)
      row.append((child, metrics))
    }
    if !row.isEmpty { finishRow() }
    return max(0, top - gap)
  }
}
