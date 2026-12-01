#if os(macOS)
  import AppKit

  /// Visible tasks share one clock. Relative-only rows need a coarser tick than elapsed durations.
  final class TaskRowClock: NSObject {
    enum Cadence: TimeInterval {
      case elapsed = 1
      case relative = 30
    }

    static let shared = TaskRowClock()
    private let elapsed = NSHashTable<MacTaskRowTextView>.weakObjects()
    private let relative = NSHashTable<MacTaskRowTextView>.weakObjects()
    private var timer: Timer?
    private(set) var cadence: Cadence?

    func set(_ row: MacTaskRowTextView, active: Bool) {
      let wanted = active ? row.cadence : nil
      if wanted == .elapsed { elapsed.add(row) } else { elapsed.remove(row) }
      if wanted == .relative { relative.add(row) } else { relative.remove(row) }
      schedule()
    }

    private func schedule() {
      let next: Cadence? =
        elapsed.anyObject != nil ? .elapsed : (relative.anyObject != nil ? .relative : nil)
      guard next != cadence else { return }
      timer?.invalidate()
      timer = nil
      cadence = next
      guard let next else { return }
      let timer = Timer(
        timeInterval: next.rawValue, target: self, selector: #selector(tick),
        userInfo: nil, repeats: true)
      timer.tolerance = next.rawValue * 0.1
      RunLoop.main.add(timer, forMode: .common)
      self.timer = timer
    }

    @objc private func tick() {
      let now = Date.now
      for group in [elapsed, relative] {
        for row in group.allObjects
        where !row.isHiddenOrHasHiddenAncestor && !row.visibleRect.isEmpty {
          row.refresh(at: now)
        }
      }
      schedule()
    }
  }
#endif
