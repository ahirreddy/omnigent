import SwiftUI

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

struct TaskProgressStrip: View {
  let segments: [TaskProgressSegment]
  let prefix: String
  let open: (String) -> Void
  var perform: ((String, TaskMenuAction) -> Void)?

  var body: some View {
    #if os(macOS)
      if !segments.isEmpty { MacTaskProgressStrip(source: self).frame(height: 14) }
    #else
      if !segments.isEmpty { MobileTaskProgressStrip(source: self).frame(height: 14) }
    #endif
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
