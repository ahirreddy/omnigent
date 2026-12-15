import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension TaskDetailLine {
  struct Words {
    var lead: String?
    var tint: ThemeColor?
    let rest: String
  }

  func words(at date: Date) -> Words {
    switch self {
    case .text(let text): Words(rest: text)
    case .cantStart(let failed): Words(lead: "Can't start", rest: " · \(failed) failed")
    case .ready(let goal):
      Words(lead: "Ready", tint: .controlTint, rest: goal.map { " · \($0)" } ?? "")
    case .waitingForYou(let text):
      Words(lead: TaskTimes.waitingForYou, tint: Theme.brandAccent, rest: " · \(text)")
    case .started(let since, let text):
      Words(rest: TaskTimes.started(since, now: date) + (text.map { " · \($0)" } ?? ""))
    }
  }
}

/// A workflow step's whole description as Markdown (web `StepDescription`): what it reads, does
/// and produces, then the details a run needs, at about the size of the history around it.
struct StepDescription {
  let text: String

  private func compact(_ context: NativeViewContext) -> NativeViewContext {
    var reading = context
    #if os(macOS)
      reading.typeRamp = TypeRamp(body: 11)
    #else
      let traits = UITraitCollection(preferredContentSizeCategory: context.dynamicTypeSize.category)
      let size = UIFontMetrics(forTextStyle: .body).scaledValue(for: 13, compatibleWith: traits)
      reading.typeRamp = TypeRamp(body: size, usesCompactLeading: context.hasDeviceHinge)
    #endif
    reading.markdownOutputRendering = .rich
    return reading
  }

  func makeView(in context: NativeViewContext) -> NativeLayoutView {
    let slot = NativeSlot(content: MarkdownView(text).makeView(in: compact(context)))
    return slot.named("tasks-step-description")
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    guard let content = (view as? NativeSlot)?.content else { return }
    MarkdownView(text).update(content, in: compact(context))
  }
}

struct TaskGlyph {
  let state: TaskState
  let number: Int

  func makeView(in context: NativeViewContext) -> NativeView {
    if state == .running { return inspectorSpinner(compact: true) }
    let style = state.glyph(number: number)
    let tint = style.tint.resolve(in: context)
    if let symbol = style.symbol { return contentIcon(symbol, size: 18, color: tint) }
    let text = String(number)
    let size = max(5, min(10, 21 / CGFloat(text.count)))
    let label = contentLabel(
      text,
      font: .monospacedDigitSystemFont(ofSize: size, weight: .medium), color: tint, lines: 1)
    let center = NativeStack(alignment: .center)
    center.appendSpace()
    center.append(label)
    center.appendSpace()
    #if os(macOS)
      center.wantsLayer = true
      center.layer?.cornerRadius = 9
      center.layer?.borderWidth = 1
      center.layer?.borderColor = tint.cgColor
    #else
      center.layer.cornerRadius = 9
      center.layer.borderWidth = 1
      center.layer.borderColor = tint.cgColor
    #endif
    return SizedContent(center, width: 18, height: 18)
  }
}

/// The tab's colors and symbols, by state, as the web's `SEGMENT_COLORS` sets them; running and
/// ready take the window's accent.
nonisolated enum TaskStyle {
  static func segment(_ state: TaskState) -> ThemeColor {
    switch state {
    case .waiting: .primary.opacity(0.1)
    case .ready: ThemeColor.controlTint.opacity(0.25)
    case .running: .controlTint
    case .stopped: .system(.systemGray)
    case .needsInput: .system(.systemPink)
    case .done: .system(.systemGreen)
    case .failed: .system(.systemRed)
    }
  }

  static func tint(_ state: TaskState) -> ThemeColor {
    switch state {
    case .needsInput: .system(.systemPink)
    case .running, .ready: .controlTint
    case .failed: .system(.systemRed)
    default: .secondary
    }
  }

  static func symbol(_ action: TaskMenuAction) -> String {
    switch action {
    case .stop: "stop.fill"
    case .retry: "arrow.counterclockwise"
    case .run, .resume, .proceed: "play.fill"
    }
  }
}

/// How the tab writes times, as the web's `relativeTime`, `formatDuration` and
/// `formatMessageTimestamp` do.
nonisolated enum TaskTimes {
  /// What a task waiting for the user says.
  static let waitingForYou = "Waiting for you"

  /// "just now", "3m ago".
  static func ago(_ date: Date, now: Date) -> String {
    let short = RelativeTime.short(date, now: now)
    return short == "now" ? "just now" : "\(short) ago"
  }

  /// "Started just now", "Started 3m ago".
  static func started(_ date: Date, now: Date) -> String {
    let short = RelativeTime.short(date, now: now)
    return short == "now" ? "Started just now" : "Started \(short) ago"
  }

  /// "8s", "1m 46s", "1h 2m".
  static func duration(_ seconds: TimeInterval) -> String {
    let whole = max(1, Int(seconds.rounded()))
    if whole < 60 { return "\(whole)s" }
    let minutes = whole / 60
    let rest = whole % 60
    if minutes < 60 { return rest > 0 ? "\(minutes)m \(rest)s" : "\(minutes)m" }
    let hours = minutes / 60
    let leftover = minutes % 60
    return leftover > 0 ? "\(hours)h \(leftover)m" : "\(hours)h"
  }

  /// "8:56 PM" today, "Nov 11, 8:56 PM" earlier this year, else with the year.
  static func stamp(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
    let time = date.formatted(date: .omitted, time: .shortened)
    if calendar.isDate(date, inSameDayAs: now) { return time }
    let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
    let day =
      sameYear
      ? date.formatted(.dateTime.month(.abbreviated).day())
      : date.formatted(.dateTime.month(.abbreviated).day().year())
    return "\(day), \(time)"
  }

  /// "A", "A and B", "A, B and C".
  static func names(_ names: [String]) -> String {
    guard let last = names.last else { return "" }
    return names.count == 1 ? last : "\(names.dropLast().joined(separator: ", ")) and \(last)"
  }
}
