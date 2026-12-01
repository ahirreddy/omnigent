#if os(macOS)
  import AppKit
  import SwiftUI

  /// The text and timestamps in a task row. Its enclosing button owns the jump to chat.
  struct MacTaskRowText: NSViewRepresentable, Equatable {
    let row: TaskRowState
    let emphasized: Bool

    func makeNSView(context: Context) -> MacTaskRowTextView { MacTaskRowTextView() }

    func updateNSView(_ view: MacTaskRowTextView, context: Context) {
      view.show(row, emphasized: emphasized, environment: context.environment, now: .now)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MacTaskRowTextView, context: Context)
      -> CGSize?
    {
      guard let width = proposal.width, width.isFinite else { return nil }
      return CGSize(width: width, height: nsView.textHeight(width: width))
    }
  }

  final class MacTaskRowTextView: NSView {
    private let title = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let timestamp = NSTextField(wrappingLabelWithString: "")
    private let caption = NSFont.preferredFont(forTextStyle: .caption1)
    private var detailLine: TaskDetailLine?
    private var runningSince: Date?
    private var lastDetailRefresh: Date?
    private var timestampWidth: CGFloat = 0
    var cadence: TaskRowClock.Cadence? {
      if runningSince != nil { return .elapsed }
      if case .started = detailLine { return .relative }
      return nil
    }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      detail.maximumNumberOfLines = 3
      detail.cell?.truncatesLastVisibleLine = true
      detail.font = caption
      timestamp.font = .monospacedDigitSystemFont(ofSize: caption.pointSize, weight: .regular)
      timestamp.alignment = .natural
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
      for field in [title, detail, timestamp] {
        field.isSelectable = false
        addSubview(field)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func accessibilityLabel() -> String? {
      [title, detail, timestamp].filter { !$0.isHidden }.map(\.stringValue).joined(separator: ", ")
    }

    func show(_ row: TaskRowState, emphasized: Bool, environment: EnvironmentValues, now: Date) {
      title.stringValue = row.name
      title.font = .systemFont(
        ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize,
        weight: emphasized ? .medium : .regular)
      title.textColor = NSColor(
        (row.state == .waiting ? Theme.secondary : ThemeColor.primary).resolve(in: environment))
      let secondary = NSColor(Theme.secondary.resolve(in: environment))
      detail.textColor = secondary
      timestamp.textColor =
        row.state == .running ? NSColor(ThemeColor.controlTint.resolve(in: environment)) : secondary
      showDetail(row.detail, secondary: secondary, environment: environment, now: now)
      showTimestamp(row, now: now)
      needsLayout = true
      updateClockSubscription()
    }

    private func showDetail(
      _ line: TaskDetailLine?, secondary: NSColor, environment: EnvironmentValues, now: Date
    ) {
      detailLine = line
      detail.isHidden = line == nil
      if let words = line?.words(at: now) {
        let text = NSMutableAttributedString(string: "", attributes: nil)
        if let lead = words.lead {
          text.append(
            NSAttributedString(
              string: lead,
              attributes: [
                .font: NSFont.systemFont(ofSize: caption.pointSize, weight: .medium),
                .foregroundColor: words.tint.map { NSColor($0.resolve(in: environment)) }
                  ?? secondary,
              ]))
        }
        text.append(
          NSAttributedString(
            string: words.rest, attributes: [.font: caption, .foregroundColor: secondary]))
        if detail.attributedStringValue != text { detail.attributedStringValue = text }
      }
      lastDetailRefresh = now
    }

    private func showTimestamp(_ row: TaskRowState, now: Date) {
      runningSince = row.endedAt == nil ? row.runningSince : nil
      if let ended = row.endedAt {
        timestamp.stringValue = TaskTimes.stamp(ended, now: now)
        timestamp.toolTip = ended.formatted(date: .abbreviated, time: .shortened)
      } else if let runningSince {
        timestamp.stringValue = TaskTimes.duration(now.timeIntervalSince(runningSince))
        timestamp.toolTip =
          "Started \(runningSince.formatted(date: .abbreviated, time: .shortened))"
      } else {
        timestamp.stringValue = ""
        timestamp.toolTip = nil
      }
      timestamp.isHidden = timestamp.stringValue.isEmpty
      timestampWidth = timestamp.isHidden ? 0 : ceil(timestamp.intrinsicContentSize.width)
      if runningSince != nil, let font = timestamp.font {
        let reserve = NSAttributedString(string: "59m 59s", attributes: [.font: font]).size().width
        timestampWidth = max(timestampWidth, ceil(reserve) + 4)
      }
    }

    /// Only the elapsed label and relative start time can change between model updates.
    func refresh(at now: Date) {
      if let runningSince {
        let value = TaskTimes.duration(now.timeIntervalSince(runningSince))
        if timestamp.stringValue != value {
          timestamp.stringValue = value
          let width = ceil(timestamp.intrinsicContentSize.width)
          if width > timestampWidth {
            timestampWidth = width
            invalidateIntrinsicContentSize()
            needsLayout = true
          }
        }
      }
      if case .started = detailLine, abs(lastDetailRefresh?.timeIntervalSince(now) ?? 30) >= 30 {
        let next = detailLine?.words(at: now).rest ?? ""
        lastDetailRefresh = now
        if detail.stringValue != next {
          detail.stringValue = next
          invalidateIntrinsicContentSize()
          needsLayout = true
        }
      }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      updateClockSubscription()
    }

    private func updateClockSubscription() {
      let attached = unsafe window != nil
      TaskRowClock.shared.set(self, active: attached && cadence != nil)
    }

    func textHeight(width: CGFloat) -> CGFloat {
      let metrics = geometry(width: width)
      return max(
        metrics.title + (detail.isHidden ? 0 : 1 + metrics.detail),
        timestamp.isHidden ? 0 : 2 + metrics.time)
    }

    private struct Metrics {
      let labelWidth: CGFloat
      let timeWidth: CGFloat
      let title: CGFloat
      let detail: CGFloat
      let time: CGFloat
    }

    private func geometry(width: CGFloat) -> Metrics {
      let timeWidth = min(timestampWidth, max(0, width * 0.45))
      let labelWidth = max(1, width - timeWidth - (timeWidth > 0 ? Theme.Spacing.medium : 0))
      func height(_ field: NSTextField, width: CGFloat) -> CGFloat {
        let area = NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)
        return ceil(
          field.cell?.cellSize(forBounds: area).height ?? field.intrinsicContentSize.height)
      }
      return Metrics(
        labelWidth: labelWidth, timeWidth: timeWidth, title: height(title, width: labelWidth),
        detail: detail.isHidden ? 0 : height(detail, width: labelWidth),
        time: timestamp.isHidden ? 0 : height(timestamp, width: max(1, timeWidth)))

    }

    override func layout() {
      super.layout()
      let metrics = geometry(width: bounds.width)
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      let leading = rtl ? bounds.width - metrics.labelWidth : 0
      title.frame = NSRect(x: leading, y: 0, width: metrics.labelWidth, height: metrics.title)
      detail.frame = NSRect(
        x: leading, y: metrics.title + 1, width: metrics.labelWidth, height: metrics.detail)
      timestamp.frame = NSRect(
        x: rtl ? 0 : bounds.width - metrics.timeWidth, y: 2,
        width: metrics.timeWidth, height: metrics.time)
    }
  }
#endif
