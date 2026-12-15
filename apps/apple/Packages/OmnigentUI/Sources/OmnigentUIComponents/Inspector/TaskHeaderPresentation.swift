import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct TaskHeaderPresentation: Equatable {
  enum Run: Equatable { case none, stop, stopping, resume }

  let planName: String?
  let updatedAt: Date?
  let run: Run
  let showsGraph: Bool
  let showsSave: Bool
  let saveDisabledReason: String?
  private let title: String
  private let counts: [TaskCountLine]
  private let paused: String?

  init(_ source: InspectorTaskList) {
    let list = source.list
    planName = list.planName
    updatedAt = list.updatedAt
    title = list.summary
    counts = list.counts
    paused = list.paused
    let showsControls = planName != nil || updatedAt != nil
    showsGraph = showsControls && source.content.graph != nil
    showsSave = showsControls && source.content.saveAsWorkflow != nil
    saveDisabledReason = source.content.saveAsWorkflow?.disabledReason
    if !showsControls {
      run = .none
    } else if list.isStopping {
      run = .stopping
    } else if list.canStop {
      run = .stop
    } else if list.canContinue {
      run = .resume
    } else {
      run = .none
    }
  }

  func summary(in environment: NativeViewContext) -> NSAttributedString {
    let context = environment
    let regular = context.font(.callout)
    let medium = context.font(.callout, weight: .medium)
    func part(_ text: String, _ tint: ThemeColor, font: PlatformFont) -> NSAttributedString {
      NSAttributedString(
        string: text,
        attributes: [
          .font: font, .foregroundColor: tint.resolve(in: environment),
        ])
    }
    let result = NSMutableAttributedString(attributedString: part(title, .primary, font: medium))
    let separator = part(" · ", Theme.secondary, font: regular)
    for count in counts {
      result.append(separator)
      result.append(part(count.text, TaskStyle.tint(count.state), font: medium))
    }
    if let paused {
      result.append(separator)
      result.append(part(paused, Theme.secondary, font: regular))
    }
    return result
  }
}

extension InspectorTaskList {
  var header: TaskHeaderPresentation { TaskHeaderPresentation(self) }

  var progress: TaskProgressStrip {
    TaskProgressStrip(
      segments: list.rows.map(TaskProgressSegment.init), prefix: "tasks-segment", open: select)
  }

  func performRun(_ action: TaskHeaderPresentation.Run) {
    guard header.run == action else { return }
    switch action {
    case .stop: content.stop()
    case .resume: content.continuePlan()
    case .none, .stopping: break
    }
  }
}

final class TaskHeaderClock {
  var changed: (String?) -> Void = { _ in }
  private var timer: Timer?
  private var date: Date?
  private var label: String?

  isolated deinit { timer?.invalidate() }

  func update(_ updatedAt: Date?, visible: Bool) {
    let scheduled = visible && updatedAt != nil
    guard updatedAt != date || scheduled != (timer != nil) else { return }
    date = updatedAt
    refresh()
    if !scheduled {
      timer?.invalidate()
      timer = nil
    } else if timer == nil {
      let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.refresh() }
      }
      timer.tolerance = 3
      RunLoop.main.add(timer, forMode: .common)
      self.timer = timer
    }
  }

  private func refresh() {
    let next = date.map { String(localized: "Updated \(TaskTimes.ago($0, now: .now))") }
    guard label != next else { return }
    label = next
    changed(next)
  }
}
