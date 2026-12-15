import CoreGraphics
import OmnigentPlatform

#if os(macOS)
  private typealias TaskStrip = MacTaskProgressStrip
#else
  private typealias TaskStrip = MobileTaskProgressStrip
#endif

struct TaskProgressSegment: Identifiable, Equatable {
  let id: String
  let number: Int
  let name: String
  let state: TaskState
  let stateLabel: String?
  let action: TaskMenuItem?

  init(_ task: TaskRowState) {
    id = task.id
    number = task.number
    name = task.name
    state = task.state
    stateLabel = task.stateLabel
    action = nil
  }

  init(_ step: WorkflowStepState) {
    id = step.id
    number = step.number
    name = step.name
    state = step.state ?? .waiting
    stateLabel = nil
    action = step.action
  }

  var label: String { "Task \(number), \(name)" + (stateLabel.map { ": \($0)" } ?? "") }

  func help(count: Int) -> String {
    "Task \(number) of \(count): \(name)" + (stateLabel.map { " · \($0)" } ?? "")
  }
}

struct TaskProgressStrip {
  let segments: [TaskProgressSegment]
  let prefix: String
  let open: (String) -> Void
  var perform: ((String, TaskMenuAction) -> Void)?

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let strip = TaskStrip(source: self).makeView(in: context)
    return SizedContent(strip, height: 14)
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    let strip = (view as? SizedContent)?.content as? BoundControl<TaskStrip>
    strip?.apply(TaskStrip(source: self), in: context)
  }

  var gap: CGFloat { segments.count > 16 ? 1 : 3 }

  func frame(at index: Int, in bounds: CGRect, rightToLeft: Bool) -> CGRect {
    let count = CGFloat(segments.count)
    guard count > 0 else { return .zero }
    let gap = min(gap, bounds.width / (2 * count))
    let width = (bounds.width - (count - 1) * gap) / count
    let offset = CGFloat(index) * (width + gap)
    return CGRect(
      x: rightToLeft ? bounds.maxX - offset - width : bounds.minX + offset, y: bounds.minY,
      width: width, height: bounds.height)
  }
}
