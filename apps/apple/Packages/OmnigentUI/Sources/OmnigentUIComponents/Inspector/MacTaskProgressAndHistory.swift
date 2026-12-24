#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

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

    @objc var drawnText: String { accessibilityLabel() ?? "" }

    override func accessibilityLabel() -> String? {
      [title, detail, timestamp].filter { !$0.isHidden }.map(\.stringValue).joined(separator: ", ")
    }

    func show(_ row: TaskRowState, emphasized: Bool, environment: NativeViewContext, now: Date) {
      title.stringValue = row.name
      title.font = .systemFont(
        ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize,
        weight: emphasized ? .medium : .regular)
      title.textColor = (row.state == .waiting ? Theme.secondary : ThemeColor.primary).resolve(
        in: environment)
      let secondary = Theme.secondary.resolve(in: environment)
      detail.textColor = secondary
      timestamp.textColor =
        row.state == .running ? ThemeColor.controlTint.resolve(in: environment) : secondary
      showDetail(row.detail, secondary: secondary, environment: environment, now: now)
      showTimestamp(row, now: now)
      needsLayout = true
      updateClockSubscription()
    }

    private func showDetail(
      _ line: TaskDetailLine?, secondary: NSColor, environment: NativeViewContext, now: Date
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
                .foregroundColor: words.tint.map { $0.resolve(in: environment) }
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
      runningSince = row.endedDate == nil ? row.runningSince : nil
      if let ended = row.endedDate {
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

  // MARK: - MacTaskRowClock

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

  // MARK: - MacTaskProgressStrip

  struct MacTaskProgressStrip: NativeControlConfiguration {
    let source: TaskProgressStrip

    typealias Coordinator = Void
    typealias Control = MacTaskProgressView
    func makeControl(context: Context) -> MacTaskProgressView { MacTaskProgressView() }
    func refresh(_ view: MacTaskProgressView, context: Context) {
      view.show(source, environment: context.environment)
    }
  }

  final class MacTaskProgressView: NSView {
    private(set) var buttons: [MacTaskProgressButton] = []
    private var source: TaskProgressStrip?
    private var rtl = false

    func show(_ next: TaskProgressStrip, environment: NativeViewContext) {
      source = next
      let direction = environment.layoutDirection == .rightToLeft
      if direction != rtl {
        rtl = direction
        needsLayout = true
      }
      let segments = next.segments
      if !buttons.elementsEqual(segments, by: { $0.segment?.id == $1.id }) {
        var available: [String: MacTaskProgressButton] = [:]
        for button in buttons {
          if let id = button.segment?.id {
            available.updateValue(button, forKey: id)?.removeFromSuperview()
          }
        }
        buttons = segments.map { segment in
          if let button = available.removeValue(forKey: segment.id) { return button }
          let button = MacTaskProgressButton()
          button.strip = self
          addSubview(button)
          return button
        }
        for button in available.values { button.removeFromSuperview() }
        setAccessibilityChildren(buttons)
        needsLayout = true
      }
      var colors: [TaskState: NSColor] = [:]
      for (index, segment) in segments.enumerated() {
        let color =
          colors[segment.state]
          ?? TaskStyle.segment(segment.state).resolve(in: environment)
        colors[segment.state] = color
        let button = buttons[index]
        button.show(segment, prefix: next.prefix, count: segments.count, color: color)
        if button.isEnabled != environment.isEnabled { button.isEnabled = environment.isEnabled }
      }
    }

    override func layout() {
      super.layout()
      guard let source else { return }
      for (index, button) in buttons.enumerated() {
        let frame = source.frame(at: index, in: bounds, rightToLeft: rtl)
        if button.frame != frame { button.frame = frame }
      }
    }

    fileprivate func open(_ id: String) { source?.open(id) }

    fileprivate var canPerform: Bool { source?.perform != nil }

    fileprivate func perform(_ action: TaskMenuAction, for id: String) {
      source?.perform?(id, action)
    }
  }

  final class MacTaskProgressButton: MacPressButton {
    fileprivate weak var strip: MacTaskProgressView?
    private(set) var segment: TaskProgressSegment?
    private var color = NSColor.clear
    private var prefix = ""
    private var count = 0

    override init(frame: NSRect) {
      super.init(frame: frame)
      title = ""
      isBordered = false
      target = self
      action = #selector(open)
      setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ segment: TaskProgressSegment, prefix: String, count: Int, color: NSColor) {
      if self.segment != segment || self.prefix != prefix || self.count != count {
        self.segment = segment
        self.prefix = prefix
        self.count = count
        setAccessibilityIdentifier("\(prefix)-\(segment.id)")
        setAccessibilityLabel(segment.label)
        toolTip = segment.help(count: count)
        setAccessibilityHelp(toolTip)
      }
      if self.color != color {
        self.color = color
        needsDisplay = true
      }
    }

    override func draw(_ dirtyRect: NSRect) {
      let rect = NSRect(x: 0, y: (bounds.height - 6) / 2, width: bounds.width, height: 6)
      let capsule = NSBezierPath(roundedRect: rect, xRadius: min(3, rect.width / 2), yRadius: 3)
      color.setFill()
      capsule.fill()
      if isHighlighted {
        NSColor.labelColor.withAlphaComponent(0.12).setFill()
        capsule.fill()
      }
    }

    @objc private func open() {
      if let segment { strip?.open(segment.id) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      guard isEnabled, strip?.canPerform == true, let segment, let action = segment.action else {
        return nil
      }
      return action.menu(
        for: accessibilityIdentifier(), target: self, selector: #selector(choose(_:)))
    }

    @objc private func choose(_ sender: NSMenuItem) {
      guard isEnabled, let segment, let action = segment.action,
        sender.representedObject as? String == accessibilityIdentifier(),
        sender.identifier?.rawValue == action.kind.rawValue
      else { return }
      strip?.perform(action.kind, for: segment.id)
    }
  }

  // MARK: - MacTaskHistoryEvents

  final class MacTaskHistoryDocument: NSView {
    private let content = TaskHistoryEventLayout()
    private var rtl = false
    private var gap: CGFloat { Theme.Spacing.small }
    private var restart: NSAttributedString { content.restart }
    override var isFlipped: Bool { true }

    func show(_ entries: [TaskHistoryLine], environment: NativeViewContext) {
      let direction = environment.layoutDirection == .rightToLeft
      guard content.update(entries, environment: environment) || rtl != direction else { return }
      rtl = direction
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      needsDisplay = true
    }

    func layoutLines(width: CGFloat) -> TaskHistoryEventLayout.Geometry {
      content.geometry(width: width)
    }

    override func draw(_ dirtyRect: NSRect) {
      let geometry = layoutLines(width: bounds.width)
      let separatorSize = restart.size()
      for index in geometry.firstVisible(at: dirtyRect.minY)..<content.lines.count {
        let line = content.lines[index]
        let frame = geometry.frames[index]
        if line.entry.restarted {
          let separator = CGRect(
            x: 0, y: frame.minY - gap - ceil(separatorSize.height),
            width: bounds.width, height: ceil(separatorSize.height))
          if separator.intersects(dirtyRect) {
            drawRestart(in: separator, width: separatorSize.width)
          }
        }
        if frame.maxY <= dirtyRect.minY { continue }
        if frame.minY >= dirtyRect.maxY { break }
        let columns = content.columns(for: line, in: frame, rtl: rtl)
        line.tint.setFill()
        NSBezierPath(ovalIn: columns.dot).fill()
        line.text.draw(with: columns.label, options: [.usesLineFragmentOrigin, .usesFontLeading])
        line.time.draw(in: columns.time)
      }
    }

    private func drawRestart(in rect: CGRect, width: CGFloat) {
      let title = CGRect(
        x: max(0, (rect.width - width) / 2), y: rect.minY,
        width: min(rect.width, ceil(width)), height: rect.height)
      NSColor.separatorColor.setFill()
      NSRect(x: 0, y: floor(rect.midY), width: max(0, title.minX - gap), height: 1).fill()
      NSRect(
        x: title.maxX + gap, y: floor(rect.midY), width: max(0, bounds.width - title.maxX - gap),
        height: 1
      ).fill()
      restart.draw(in: title)
    }

    override func accessibilityChildren() -> [Any] {
      let geometry = layoutLines(width: bounds.width)
      return zip(content.lines, geometry.frames).map { line, frame in
        let item = NSAccessibilityElement()
        item.setAccessibilityRole(.staticText)
        item.setAccessibilityParent(self)
        let text = (line.entry.restarted ? restart.string + ", " : "") + line.text.string
        item.setAccessibilityLabel(text + ", " + line.time.string)
        item.setAccessibilityFrameInParentSpace(
          CGRect(
            x: frame.minX, y: bounds.height - frame.maxY, width: frame.width, height: frame.height))
        return item
      }
    }
  }
#endif
