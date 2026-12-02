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
      HStack(spacing: gap) {
        ForEach(segments) { segment in
          let button = Button {
            open(segment.id)
          } label: {
            Capsule().fill(TaskStyle.segment(segment.state))
              .frame(height: 6).frame(maxWidth: .infinity)
              .padding(.vertical, 4).contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .help(segment.help(count: segments.count))
          .accessibilityLabel(segment.label)
          .accessibilityIdentifier("\(prefix)-\(segment.id)")
          if let action = segment.action, let perform {
            button.contextMenu {
              Button(action.title, systemImage: TaskStyle.symbol(action.kind)) {
                perform(segment.id, action.kind)
              }
            }
          } else {
            button
          }
        }
      }
    #endif
  }

  var gap: CGFloat { segments.count > 16 ? 1 : 3 }
}
