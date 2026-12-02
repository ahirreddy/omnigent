import SwiftUI

struct InspectorTaskRows {
  nonisolated enum ID: Hashable, Sendable {
    case header, workflows
    case task(String)
    case history(String)
  }

  let ids: [ID]
  let tasks: [String: TaskRowState]

  func task(_ id: String, offering action: TaskMenuAction) -> TaskRowState? {
    guard let row = tasks[id], row.action?.kind == action else { return nil }
    return row
  }

  init(_ rows: [TaskRowState], expanded: Set<String>, showsWorkflows: Bool) {
    var ids: [ID] = [.header]
    var tasks: [String: TaskRowState] = [:]
    for row in rows where tasks[row.id] == nil {
      tasks[row.id] = row
      ids.append(.task(row.id))
      if !row.isNative && expanded.contains(row.id) { ids.append(.history(row.id)) }
    }
    if showsWorkflows { ids.append(.workflows) }
    self.ids = ids
    self.tasks = tasks
  }
}

struct TaskListJump: Equatable {
  let id: String
  let token = UUID()
}

extension TaskRowState {
  var emphasized: Bool { [.running, .needsInput, .failed].contains(state) }

  func tint(flashed: Bool) -> ThemeColor {
    if flashed { return ThemeColor.controlTint.opacity(0.14) }
    switch state {
    case .running: return ThemeColor.controlTint.opacity(0.06)
    case .needsInput: return ThemeColor.system(.pink).opacity(0.06)
    default: return .system(.clear)
    }
  }

  var glyph: (symbol: String?, tint: ThemeColor) {
    switch state {
    case .running: (nil, .controlTint)
    case .needsInput: ("questionmark.bubble.fill", Theme.brandAccent)
    case .done: ("checkmark.circle.fill", Theme.success)
    case .failed: ("xmark.circle.fill", Theme.failure)
    case .stopped: ("circle.dashed", Theme.secondary)
    case .ready, .waiting:
      (
        (0...50).contains(number) ? "\(number).circle" : nil,
        state == .ready ? .controlTint : Theme.secondary
      )
    }
  }

  func timestamp(at date: Date) -> String? {
    if let endedAt { return TaskTimes.stamp(endedAt, now: date) }
    if let runningSince { return TaskTimes.duration(date.timeIntervalSince(runningSince)) }
    return nil
  }
}

struct InspectorTaskAppearance: Equatable {
  let theme: OmnigentTheme
  let scheme: ColorScheme
  let contrast: ColorSchemeContrast
  let typeSize: DynamicTypeSize
  let expanded: Bool
  let flashed: Bool

  init(_ environment: EnvironmentValues, expanded: Bool, flashed: Bool) {
    theme = environment.omnigentTheme
    scheme = environment.colorScheme
    contrast = environment.colorSchemeContrast
    typeSize = environment.dynamicTypeSize
    self.expanded = expanded
    self.flashed = flashed
  }
}

extension TaskHistoryLine {
  var detailSuffix: String { text.map { " · \($0)" } ?? "" }
  var timeText: String { date.formatted(date: .omitted, time: .shortened) }
}
