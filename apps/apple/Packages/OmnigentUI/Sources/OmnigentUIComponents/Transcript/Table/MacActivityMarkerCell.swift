#if os(macOS)
  import AppKit
  import Observation
  import OmnigentPlatform

  extension TranscriptTableRow {
    var activityMarker: Row? {
      guard case .segment(let entry) = content, case .item(let item) = entry.segment,
        item.isActivityMarker, case .activity(let row) = item
      else { return nil }
      return row
    }
  }

  /// A task or subagent event in the transcript, including events inside a Worked fold.
  final class MacActivityMarkerCell: NSView, TranscriptTableFlashCell {
    let style: TranscriptTableTextStyle
    private let grouped: Bool
    private let leading = TranscriptTableRuleView()
    private let trailing = TranscriptTableRuleView()
    private let icon = NSImageView()
    private let caption = NSTextField(wrappingLabelWithString: "")
    private let subject = NSTextField(wrappingLabelWithString: "")
    private let link = TranscriptLinkButton()
    private var row: Row?
    private var destination = Destination.plain
    private var observing = false
    private var observation = 0
    private var serial = -1
    private(set) var shown: TranscriptTableShown?
    var kind: TranscriptTableCellKind? { .activityMarker }
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
    var idealHeight: CGFloat { flashFrame.height + (grouped ? 0 : Theme.Spacing.row) }
    var flashView: NSView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    private(set) var flashFrame = CGRect.zero
    override var isFlipped: Bool { true }

    init(style: TranscriptTableTextStyle, grouped: Bool = false) {
      self.style = style
      self.grouped = grouped
      super.init(frame: .zero)
      setAccessibilityElement(true)
      for label in [caption, subject] {
        label.isSelectable = false
        label.alignment = .center
      }
      icon.contentTintColor = .secondaryLabelColor
      icon.imageScaling = .scaleProportionallyDown
      for view in [leading, trailing, icon, caption, subject] as [NSView] {
        view.setAccessibilityElement(false)
        addSubview(view)
      }
      link.title = ""
      link.isBordered = false
      link.target = self
      link.action = #selector(open)
      link.setAccessibilityElement(true)
      link.cell?.setAccessibilityElement(false)
      addSubview(link)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      guard let marker = row.activityMarker else { return }
      let changed = shown?.id != next.id || shown?.version != version
      if changed {
        link.cancelPress()
        self.row = marker
        observing = false
      }
      let resized = shown?.width != width
      shown = next
      refresh(changed: changed, resized: resized)
      if !grouped { showFlash(style.environment.values?.transcriptFocus?.flashedRowID) }
    }

    func settle() {}

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      observing = false
      observation += 1
      if unsafe window != nil { refresh() }
    }

    private enum Destination: Equatable {
      case plain, dropped, plan
      case task(String)
      case child(String)

      static func current(_ activity: Activity, in values: NativeViewContext) -> Self {
        if activity.kind == .taskMarker {
          guard let listed = values.taskMarkerLinks?.listed(), listed.isShown else { return .plain }
          if TranscriptMarker.isPlanLine(activity) { return .plan }
          guard let task = TranscriptMarker.task(activity) else { return .plain }
          return listed.contains(task) ? .task(task) : .dropped
        }
        let actions = values.conversationActions
        guard !activity.summary.isEmpty, let session = TranscriptMarker.childSession(activity),
          actions.openChild != nil || actions.openSession != nil
        else { return .plain }
        return .child(session)
      }
    }

    // The inspector can drop a task without changing the transcript row or its content version.
    private func currentDestination(_ activity: Activity) -> Destination {
      func read() -> Destination {
        guard let values = style.environment.values else { return .plain }
        return .current(activity, in: values)
      }
      guard !observing, unsafe window != nil else { return read() }
      observing = true
      observation += 1
      let token = observation
      return withObservationTracking {
        read()
      } onChange: { [weak self] in
        MainRunLoop.perform {
          MainActor.assumeIsolated {
            guard let self, self.observation == token else { return }
            self.observing = false
            let previous = self.idealHeight
            self.refresh()
            if self.idealHeight != previous { self.idealSizeChanged?(self) }
          }
        }
      }
    }

    private func refresh(changed: Bool = false, resized: Bool = false) {
      guard let row, let activity = row.activity, let values = style.environment.values else {
        return
      }
      let next = currentDestination(activity)
      if changed || serial != style.serial || destination != next {
        if destination != next { link.cancelPress() }
        destination = next
        serial = style.serial
        render(activity, row: row, values: values)
      } else if !resized {
        return
      }
      place(values)
    }

    private func render(_ activity: Activity, row: Row, values: NativeViewContext) {
      let font = values.font(.callout)
      let tint = TranscriptMarker.waitsForReader(activity) ? Theme.brandAccent : Theme.secondary
      let primary = ThemeColor.primary.resolve(in: values)
      let text = NSMutableAttributedString(
        string: activity.title,
        attributes: [.font: font, .foregroundColor: tint.resolve(in: values)])
      if destination == .plain && !activity.summary.isEmpty {
        text.append(
          NSAttributedString(
            string: " " + activity.summary,
            attributes: [.font: font, .foregroundColor: primary]))
      }
      caption.attributedStringValue = text
      caption.isHidden = destination == .plan
      subject.font = font
      subject.stringValue = destination == .plan ? activity.title : activity.summary
      subject.isHidden = destination == .plain
      subject.toolTip = destination == .dropped ? TranscriptMarker.droppedNote(activity) : nil
      let linked = destination != .plain && destination != .dropped
      subject.textColor = linked ? Theme.link.resolve(in: values) : primary
      icon.image = NSImage(
        systemSymbolName: activity.kind.systemImage, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: font.pointSize, weight: .regular))
      let prefix = activity.kind == .taskMarker ? "task-marker" : "subagent-marker"
      setAccessibilityIdentifier("\(prefix)-\(row.id)")
      setAccessibilityRole(linked ? .group : .staticText)
      setAccessibilityLabel(row.text)
      setAccessibilityHelp(subject.toolTip)
      link.isHidden = !linked
      link.isEnabled = linked && values.isEnabled
      link.setAccessibilityIdentifier(linked ? "\(prefix)-open-\(row.id)" : nil)
      link.setAccessibilityLabel(linked ? subject.stringValue : nil)
      link.toolTip =
        switch destination {
        case .plan: String(localized: "Show the tasks", locale: values.locale)
        case .task: String(localized: "Show \(activity.summary) in Tasks", locale: values.locale)
        case .child: String(localized: "Open \(activity.summary)", locale: values.locale)
        case .dropped, .plain: nil
        }
      link.setAccessibilityHelp(link.toolTip)
    }

    @objc private func open() {
      guard link.isEnabled, let activity = row?.activity, let values = style.environment.values,
        values.isEnabled, destination == .current(activity, in: values)
      else { return }
      switch destination {
      case .plan: values.taskMarkerLinks?.open(nil)
      case .task(let id): values.taskMarkerLinks?.open(id)
      case .child(let id):
        let actions = values.conversationActions
        (actions.openChild ?? actions.openSession)?(id)
      case .plain, .dropped: break
      }
    }
  }

  extension MacActivityMarkerCell {
    private func place(_ values: NativeViewContext) {
      guard let shown else { return }
      let column = style.toolCardMetrics(width: shown.width, grouped: grouped)
      let width = column.columnWidth
      let gap = min(Theme.Spacing.small, width / 10)
      let margin = min(Theme.Spacing.medium, width / 10) + gap
      let iconWidth = min(icon.image?.size.width ?? 0, width / 6)
      // Keep AppKit's text insets in both frames. The rules only take leftover space.
      let available = max(0, width - iconWidth - gap)
      let titleWidth = caption.isHidden ? 0 : caption.contentSizeThatFits().width
      let nameWidth = subject.isHidden ? 0 : subject.contentSizeThatFits().width
      let textWidth = min(available, titleWidth + nameWidth)
      let first = min(titleWidth, max(textWidth * 2 / 3, textWidth - nameWidth))
      let second = textWidth - first
      let firstHeight = caption.isHidden ? 0 : RoutingText.height(caption, width: first)
      let secondHeight = subject.isHidden ? 0 : RoutingText.height(subject, width: second)
      let top = Theme.Spacing.extraSmall + Theme.Spacing.tiny
      let height = ceil(max(icon.image?.size.height ?? 0, firstHeight, secondHeight) + 2 * top)
      let content = iconWidth + gap + textWidth
      let start = column.columnX + (width - content) / 2
      func frame(_ offset: CGFloat, _ span: CGFloat, _ length: CGFloat) -> CGRect {
        let position = values.layoutDirection == .rightToLeft ? content - offset - span : offset
        return CGRect(
          x: start + position, y: floor((height - length) / 2), width: span, height: length)
      }
      icon.frame = frame(0, iconWidth, height)
      caption.frame = frame(iconWidth + gap, first, firstHeight)
      link.frame = frame(content - second, second, secondHeight)
      subject.frame = link.frame
      let scale = max(1, values.displayScale)
      let ruleWidth = max(0, (width - content) / 2 - margin)
      leading.frame = CGRect(
        x: column.columnX, y: floor(height * scale / 2) / scale,
        width: ruleWidth, height: 1 / scale)
      trailing.frame = leading.frame.offsetBy(dx: width - ruleWidth, dy: 0)
      flashFrame = CGRect(x: column.columnX, y: 0, width: width, height: height)
      flashView?.frame = flashFrame
    }
  }
#endif
