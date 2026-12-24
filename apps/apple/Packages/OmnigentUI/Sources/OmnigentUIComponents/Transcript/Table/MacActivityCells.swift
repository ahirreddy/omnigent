#if os(macOS)
  import AppKit
  import Observation
  import OmnigentCoreFFI
  import OmnigentPlatform

  nonisolated enum MacActivityDisclosureKind: Hashable {
    case terminal, reasoning, details, error, sideQuestion

    init?(_ row: Row) {
      switch row.activity?.kind {
      case .terminal: self = .terminal
      case .error: self = .error
      case .sidechat: self = .sideQuestion
      case .reasoning: self = .reasoning
      case nil, .unknown, .compaction, .routing, .command, .resource, .file, .policy, .clientTask,
        .browser,
        .toolCall, .toolResult, .nativeTool:
        self = .details
      default: return nil
      }
    }

    @MainActor func make(
      keeping prior: NSView? = nil, style: TranscriptTableTextStyle,
      disclosures: TranscriptDisclosures
    ) -> any MacActivityDisclosure {
      switch self {
      case .sideQuestion:
        prior as? MacSideQuestionActivity ?? MacSideQuestionActivity(style: style)
      case .error:
        prior as? MacErrorActivity ?? MacErrorActivity(style: style, disclosures: disclosures)
      case .details:
        prior as? MacDetailedActivity ?? MacDetailedActivity(style: style, disclosures: disclosures)
      case .terminal:
        prior as? MacTerminalActivity ?? MacTerminalActivity(style: style, disclosures: disclosures)
      case .reasoning:
        prior as? MacWorkedReasoning ?? MacWorkedReasoning(style: style, disclosures: disclosures)
      }
    }
  }

  extension TranscriptTableRow {
    var activityRow: Row? {
      guard case .segment(let entry) = content, case .item(.activity(let row)) = entry.segment
      else { return nil }
      return row
    }

    func disclosureKind(style: TranscriptTableTextStyle) -> MacActivityDisclosureKind? {
      guard let row = activityRow, let kind = MacActivityDisclosureKind(row) else { return nil }
      return kind == .reasoning && !style.usesNativeTableGrid ? nil : kind
    }
  }

  @MainActor
  protocol MacActivityDisclosure: NSView {
    var height: CGFloat { get }
    var changed: (() -> Void)? { get set }
    func show(_ row: Row, width: CGFloat)
  }

  extension MacWorkedReasoning: MacActivityDisclosure {}

  /// Standalone activities use the same content and disclosure keys as their steps inside Worked.
  final class MacActivityDisclosureCell: NSView, TranscriptTableFlashCell {
    let style: TranscriptTableTextStyle
    let content: any MacActivityDisclosure
    let kind: TranscriptTableCellKind?
    private(set) var shown: TranscriptTableShown?
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
    var idealHeight: CGFloat { content.height + Theme.Spacing.row }
    var flashView: NSView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    var flashFrame: CGRect { content.frame }
    override var isFlipped: Bool { true }

    init(
      _ type: MacActivityDisclosureKind, style: TranscriptTableTextStyle,
      folds: TranscriptTableFolds
    ) {
      self.style = style
      kind = .disclosure(type)
      content = type.make(style: style, disclosures: folds.disclosures)
      super.init(frame: .zero)
      addSubview(content)
      content.changed = { [weak self] in
        guard let self else { return }
        self.content.frame.size.height = self.content.height
        self.flashView?.frame = self.flashFrame
        self.idealSizeChanged?(self)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      guard let activity = row.activityRow else { return }
      shown = TranscriptTableShown(id: row.id, version: version, width: width)
      let column = style.metrics(width: width)
      content.show(activity, width: column.columnWidth)
      content.frame = CGRect(
        x: column.columnX, y: 0, width: column.columnWidth, height: content.height)
      flashView?.frame = flashFrame
      showFlash(style.environment.values?.transcriptFocus?.flashedRowID)
    }

    func settle() {}
  }

  final class MacRecordedActivityNote: NSView {
    private let note = NSTextField(wrappingLabelWithString: "")
    private let icon = NSImageView()
    override var isFlipped: Bool { true }

    override init(frame: CGRect) {
      super.init(frame: frame)
      icon.image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)
      icon.contentTintColor = .secondaryLabelColor
      icon.setAccessibilityElement(false)
      note.textColor = .secondaryLabelColor
      addSubview(icon)
      addSubview(note)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ text: String, font: NSFont.TextStyle, width: CGFloat, values: NativeViewContext)
      -> CGFloat
    {
      let rtl = values.layoutDirection == .rightToLeft
      note.stringValue = text
      note.font = values.font(font)
      note.alignment = rtl ? .right : .left
      let side = min(width / 3, note.font?.pointSize ?? 0)
      let available = max(0, width - side - Theme.Spacing.extraSmall)
      icon.frame = CGRect(x: rtl ? width - side : 0, y: 0, width: side, height: side)
      note.frame = CGRect(
        x: rtl ? 0 : width - available, y: 0, width: available,
        height: RoutingText.height(note, width: available))
      return max(note.frame.maxY, icon.frame.maxY)
    }
  }

  // MARK: - MacActivityMarkerCell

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

  // MARK: - MacAnsweredDecisionCell

  /// A settled question or plan in the ordinary chat transcript.
  final class MacAnsweredDecisionCell: NSView, TranscriptTableFlashCell {
    let style: TranscriptTableTextStyle
    private let folds: TranscriptTableFolds
    private let card = FlippedView()
    private var header: NativeStack?
    private var details: [MacAnsweredDecisionDetail] = []
    private var serial = -1
    private(set) var shown: TranscriptTableShown?
    private(set) var idealHeight: CGFloat = 0
    var kind: TranscriptTableCellKind? { .native(.activity) }
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
    var flashView: NSView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    var flashFrame: CGRect { card.frame }
    override var isFlipped: Bool { true }

    init(style: TranscriptTableTextStyle, folds: TranscriptTableFolds) {
      self.style = style
      self.folds = folds
      super.init(frame: .zero)
      addSubview(card)
      card.wantsLayer = true
      card.layer?.cornerRadius = Theme.Radius.medium
      card.layer?.cornerCurve = .continuous
      card.setAccessibilityElement(true)
      card.setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      guard let entry = row.answeredDecision, let activity = entry.activity,
        let values = style.environment.values
      else { return }
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      let restyle = serial != style.serial
      guard shown != next || restyle else { return }
      if shown?.id != next.id || shown?.version != version || restyle {
        let reuse = shown?.id == next.id
        header?.removeFromSuperview()
        let line = AnsweredDecisionRow(row: entry, activity: activity).makeHeader(in: values)
        header = line
        card.addSubview(line, positioned: .below, relativeTo: nil)
        card.layer?.backgroundColor = ThemeColor.surface.resolve(in: values).cgColor
        card.layer?.borderColor = ThemeColor.border.resolve(in: values).cgColor
        card.layer?.borderWidth = values.colorSchemeContrast == .increased ? 1.5 : 0.5
        card.setAccessibilityIdentifier("answered-decision-\(entry.id)")
        while details.count > activity.details.count { details.removeLast().removeFromSuperview() }
        for (index, detail) in activity.details.enumerated() {
          if index == details.count {
            let view = MacAnsweredDecisionDetail(environment: style.environment, folds: folds)
            details.append(view)
            card.addSubview(view)
            view.sizeChanged = { [weak self] in self?.detailChanged() }
          }
          details[index].show(detail, rowID: entry.id, reusing: reuse, restyle: restyle)
        }
      }
      serial = style.serial
      shown = next
      place()
      showFlash(values.transcriptFocus?.flashedRowID)
    }

    private func detailChanged() {
      let old = idealHeight
      place()
      if old != idealHeight { idealSizeChanged?(self) }
    }

    private func place() {
      guard let shown, let header else { return }
      let metrics = style.metrics(width: shown.width)
      let inset = Theme.Spacing.medium
      let gap = Theme.Spacing.small
      let inner = max(0, metrics.columnWidth - 2 * inset)
      let height = header.contentSizeThatFits(width: inner).height
      header.place(in: CGRect(x: inset, y: inset, width: inner, height: height))
      var bottom = header.frame.maxY
      for detail in details {
        bottom += gap
        let height = detail.fit(width: inner)
        detail.frame = CGRect(x: inset, y: bottom, width: inner, height: height)
        bottom += height
      }
      card.frame = CGRect(
        x: metrics.columnX, y: 0, width: metrics.columnWidth, height: ceil(bottom + inset))
      idealHeight = card.frame.height + Theme.Spacing.row
    }

    func settle() {}
    private final class FlippedView: NSView { override var isFlipped: Bool { true } }
  }

  extension TranscriptTableRow {
    var answeredDecision: Row? {
      guard case .segment(let entry) = content, case .item(.activity(let row)) = entry.segment,
        !row.isStreaming, row.activity?.kind == .answeredDecision
      else { return nil }
      return row
    }
  }

  // MARK: - MacAnsweredDecisionDetail

  /// Literal answers use selectable AppKit fields. Only an opened plan or tagged answer needs rich content.
  final class MacAnsweredDecisionDetail: NSView {
    private let environment: TranscriptTableEnvironment
    private let folds: TranscriptTableFolds
    private let label = RoutingText.paragraph()
    private let value = RoutingText.paragraph()
    private var disclosure: MacPressButton?
    private var rich: TranscriptTablePieceView<RichDetail>?
    private var detail: DetailSection?
    private var rowID = ""
    private var tagged = false
    private var presentedWidth: CGFloat?
    private var isOpen: Bool { folds.isExpanded(disclosureKey, isLive: false) }
    private var disclosureKey: String { "answered-plan-\(rowID)" }
    var sizeChanged: (() -> Void)?
    override var isFlipped: Bool { true }

    init(environment: TranscriptTableEnvironment, folds: TranscriptTableFolds) {
      self.environment = environment
      self.folds = folds
      super.init(frame: .zero)
      addSubview(label)
      addSubview(value)
      label.font = .preferredFont(forTextStyle: .caption1)
      value.font = .preferredFont(forTextStyle: .callout)
      value.textColor = .labelColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ detail: DetailSection, rowID: String, reusing: Bool, restyle: Bool) {
      guard self.detail != detail || self.rowID != rowID || !reusing || restyle else { return }
      if self.rowID != rowID || self.detail?.id != detail.id {
        label.abortEditing()
        value.abortEditing()
      }
      if !reusing || self.detail != detail {
        rich?.removeFromSuperview()
        rich = nil
      }
      presentedWidth = nil
      self.rowID = rowID
      self.detail = detail
      let plan = detail.id == "plan"
      tagged =
        detail.id.hasPrefix("question-")
        && AnswerSessionTag.splitSubmitted(detail.text).contains { part in
          if case .session = part { return true }
          return false
        }
      if plan {
        let button = disclosure ?? makeDisclosure()
        disclosure = button
        button.title = detail.title
        button.isEnabled = environment.values?.isEnabled ?? true
        button.setAccessibilityLabel(detail.title)
        button.setAccessibilityIdentifier(disclosureKey)
        updateDisclosure()
        if unsafe button.superview == nil { addSubview(button) }
      } else {
        disclosure?.removeFromSuperview()
        disclosure = nil
      }
      label.isHidden = plan
      value.isHidden = plan || tagged
      if !plan, label.stringValue != detail.title { label.stringValue = detail.title }
      if !value.isHidden, value.stringValue != detail.text { value.stringValue = detail.text }
    }

    private func makeDisclosure() -> MacPressButton {
      let button = MacPressButton(frame: .zero)
      button.cell = MacPressButton.AccessibleCell(textCell: "")
      button.isBordered = false
      button.imagePosition = .imageLeading
      button.alignment = .left
      button.font = NSFont.preferredFont(forTextStyle: .body)
      button.setAccessibilityRole(.disclosureTriangle)
      button.target = self
      button.action = #selector(toggle)
      return button
    }

    private func updateDisclosure() {
      guard let button = disclosure else { return }
      button.image = NSImage(
        systemSymbolName: isOpen ? "chevron.down" : "chevron.right", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
      button.setAccessibilityExpanded(isOpen)
      button.cell?.setAccessibilityExpanded(isOpen)
    }

    @objc private func toggle() {
      folds.setExpanded(!isOpen, for: disclosureKey)
      updateDisclosure()
      presentedWidth = nil
      if !isOpen {
        rich?.removeFromSuperview()
        rich = nil
      }
      sizeChanged?()
    }

    func fit(width: CGFloat) -> CGFloat {
      guard let detail else { return 0 }
      if let disclosure {
        let padding = Theme.Spacing.extraSmall
        let height = ceil(disclosure.intrinsicContentSize.height)
        disclosure.frame = CGRect(
          x: 0, y: padding, width: min(width, disclosure.intrinsicContentSize.width), height: height
        )
        let bottom = height + 2 * padding
        guard isOpen else { return bottom }
        let indent = min(width, Theme.Spacing.medium)
        return richBottom(
          detail, leading: indent, top: bottom + Theme.Spacing.tiny, width: width - indent)
      }
      let height = label.contentSizeThatFits(width: width).height
      label.place(in: CGRect(x: 0, y: 0, width: width, height: height))
      let top = height + Theme.Spacing.small
      if tagged { return richBottom(detail, leading: 0, top: top, width: width) }
      let answerHeight = value.contentSizeThatFits(width: width).height
      value.place(in: CGRect(x: 0, y: top, width: width, height: answerHeight))
      return top + answerHeight
    }

    private func richBottom(_ detail: DetailSection, leading: CGFloat, top: CGFloat, width: CGFloat)
      -> CGFloat
    {
      let root = RichDetail(detail: detail, width: width, environment: environment)
      let piece: TranscriptTablePieceView<RichDetail>
      if let rich {
        piece = rich
      } else {
        piece = TranscriptTablePieceView(rootView: root)
        rich = piece
        addSubview(piece)
        piece.sizeChanged = { [weak self] in self?.sizeChanged?() }
      }
      if presentedWidth != width { piece.present(root) }
      presentedWidth = width
      let height = ceil(piece.idealSize.height)
      piece.frame = CGRect(x: leading, y: top, width: width, height: height)
      return top + height
    }

    private struct RichDetail: TranscriptTablePieceContent {
      let detail: DetailSection
      let width: CGFloat
      let environment: TranscriptTableEnvironment
      func makeView(reusing previous: NativeView?) -> NativeView {
        let context = environment.values ?? NativeViewContext()
        if detail.id == "plan" { return MarkdownView(detail.text).reusing(previous, in: context) }
        return SubmittedAnswerText(values: [detail.text]).makeView(in: context)
      }
    }
  }

  // MARK: - MacSystemNoticeCell

  /// A runtime notice keeps its header while the selectable details open or close.
  final class MacSystemNoticeCell: NSView, TranscriptTableFlashCell {
    let style: TranscriptTableTextStyle
    private let folds: TranscriptTableFolds
    private let icon = NSImageView()
    private let title = NSTextField(wrappingLabelWithString: "")
    private let chevron = NSImageView()
    private let toggle = TranscriptMessageActionButton()
    private var detail: NSTextField?
    private var body: String?
    private var expanded = false
    private var serial = -1
    private(set) var shown: TranscriptTableShown?
    var kind: TranscriptTableCellKind? { .systemNotice }
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
    var idealHeight: CGFloat { flashFrame.height + Theme.Spacing.row }
    var flashView: NSView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    private(set) var flashFrame = CGRect.zero
    override var isFlipped: Bool { true }

    init(style: TranscriptTableTextStyle, folds: TranscriptTableFolds) {
      self.style = style
      self.folds = folds
      super.init(frame: .zero)
      setAccessibilityElement(true)
      title.isSelectable = false
      for image in [icon, chevron] {
        image.imageScaling = .scaleProportionallyDown
        image.contentTintColor = .secondaryLabelColor
      }
      for view in [icon, title, chevron] as [NSView] {
        view.setAccessibilityElement(false)
        addSubview(view)
      }
      toggle.title = ""
      toggle.isBordered = false
      toggle.setAccessibilityElement(true)
      toggle.setAccessibilityRole(.button)
      toggle.target = self
      toggle.action = #selector(disclose)
      addSubview(toggle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      let open = folds.isExpanded(TranscriptMarker.noticeKey(row.id), isLive: false)
      guard shown != next || serial != style.serial || expanded != (body != nil && open),
        let notice = row.systemNotice, let values = style.environment.values
      else { return }
      let changed = shown?.id != row.id || shown?.version != version || serial != style.serial
      if changed {
        if shown?.id != row.id { removeDetail() }
        body = TranscriptMarker.noticeBody(notice)
        configure(notice, id: row.id, values: values)
      }
      serial = style.serial
      shown = next
      if changed || expanded != (body != nil && open) {
        expanded = body != nil && open
        updateDisclosure(values)
      }
      place(values)
      showFlash(values.transcriptFocus?.flashedRowID)
    }

    private func configure(_ notice: Activity, id: String, values: NativeViewContext) {
      let context = values
      let font = context.font(.callout)
      let bold = context.font(.callout, weight: .semibold)
      let prefix = String(localized: "System:", locale: values.locale)
      let label = NSMutableAttributedString(
        attributedString: RoutingText.fragment(prefix, font: bold, secondary: true))
      label.append(RoutingText.fragment(" " + notice.title, font: font, secondary: true))
      title.attributedStringValue = label
      title.alignment = values.layoutDirection == .rightToLeft ? .right : .left
      icon.image = NSImage(
        systemSymbolName: TranscriptMarker.noticeSymbol(notice.status),
        accessibilityDescription: nil
      )?.withSymbolConfiguration(.init(pointSize: font.pointSize, weight: .regular))
      setAccessibilityIdentifier("system-notice-\(id)")
      setAccessibilityRole(body == nil ? .staticText : .group)
      setAccessibilityLabel(body == nil ? label.string : nil)
      chevron.isHidden = body == nil
      toggle.isHidden = body == nil
      toggle.isEnabled = body != nil && values.isEnabled
      toggle.hoverColor = style.palette?.hover
      toggle.setAccessibilityLabel(label.string)
      toggle.setAccessibilityIdentifier(body == nil ? "" : "system-notice-toggle-\(id)")
      toggle.setAccessibilityHelp(String(localized: "Shows details", locale: values.locale))
    }

    @objc private func disclose() {
      guard let shown, toggle.isEnabled, let values = style.environment.values else { return }
      expanded.toggle()
      folds.setExpanded(expanded, for: TranscriptMarker.noticeKey(shown.id))
      updateDisclosure(values)
      place(values)
      idealSizeChanged?(self)
    }

    private func updateDisclosure(_ values: NativeViewContext) {
      let rtl = values.layoutDirection == .rightToLeft
      if body != nil {
        var state: LocalizedStringResource = expanded ? "Expanded" : "Collapsed"
        state.locale = values.locale
        toggle.setAccessibilityValue(String(localized: state))
        toggle.setAccessibilityExpanded(expanded)
        let font = values.font(.caption1)
        chevron.image = NSImage(
          systemSymbolName: expanded ? "chevron.down" : (rtl ? "chevron.left" : "chevron.right"),
          accessibilityDescription: nil
        )?.withSymbolConfiguration(.init(pointSize: font.pointSize, weight: .semibold))
      }
    }

    private func place(_ values: NativeViewContext) {
      guard let shown else { return }
      let column = style.metrics(width: shown.width)
      let rtl = values.layoutDirection == .rightToLeft
      placeHeader(column, rtl: rtl)
      var bottom = toggle.frame.maxY
      if expanded, let body {
        let field = detail ?? makeDetail()
        detail = field
        let font = values.font(.callout)
        if field.font != font { field.font = font }
        if field.stringValue != body { field.stringValue = body }
        let alignment: NSTextAlignment = rtl ? .right : .left
        if field.alignment != alignment { field.alignment = alignment }
        let inset = Theme.Spacing.medium - TranscriptTableFoldButton.labelInset
        let width = max(0, column.columnWidth - 2 * inset)
        let height = RoutingText.height(field, width: width)
        bottom += Theme.Spacing.extraSmall + Theme.Spacing.small
        field.frame = CGRect(x: column.columnX + inset, y: bottom, width: width, height: height)
        bottom = field.frame.maxY + Theme.Spacing.small
      } else {
        removeDetail()
      }
      flashFrame = CGRect(x: column.columnX, y: 0, width: column.columnWidth, height: bottom)
      flashView?.frame = flashFrame
      needsDisplay = true
    }

    private func placeHeader(_ column: TranscriptTableTextMetrics, rtl: Bool) {
      let width = column.columnWidth
      let gap = min(Theme.Spacing.small, width / 8)
      let iconWidth = min(width / 5, icon.image?.size.width ?? 0)
      let arrowWidth = chevron.isHidden ? 0 : min(width / 5, chevron.image?.size.width ?? 0)
      let leading = 2 * gap + iconWidth
      let trailing = gap + (chevron.isHidden ? 0 : arrowWidth + gap)
      let available = max(0, width - leading - trailing)
      let textWidth = min(available, ceil(title.attributedStringValue.size().width))
      let inset = TranscriptTableFoldButton.labelInset
      let labelHeight = RoutingText.height(title, width: textWidth + 2 * inset)
      let height = ceil(max(labelHeight, icon.image?.size.height ?? 0) + 2 * Theme.Spacing.tiny)
      let total = leading + textWidth + trailing
      let left = column.columnX + (width - total) / 2
      func frame(_ start: CGFloat, _ length: CGFloat) -> CGRect {
        let offset = rtl ? total - start - length : start
        return CGRect(x: left + offset, y: 0, width: length, height: height)
      }
      icon.frame = frame(gap, iconWidth)
      chevron.frame = frame(total - gap - arrowWidth, arrowWidth)
      title.frame = frame(leading, textWidth).insetBy(dx: -inset, dy: (height - labelHeight) / 2)
      toggle.frame = frame(0, total)
    }

    private func makeDetail() -> NSTextField {
      let field = RoutingText.paragraph()
      field.maximumNumberOfLines = TranscriptMarker.noticeLineLimit
      field.cell?.truncatesLastVisibleLine = true
      addSubview(field)
      return field
    }

    private func removeDetail() {
      detail?.abortEditing()
      detail?.removeFromSuperview()
      detail = nil
    }

    override func draw(_ dirtyRect: NSRect) {
      guard let detail else { return }
      let frame = CGRect(
        x: flashFrame.minX, y: detail.frame.minY - Theme.Spacing.small,
        width: flashFrame.width, height: detail.frame.height + 2 * Theme.Spacing.small)
      NSColor.quinaryLabelColor.setFill()
      NSBezierPath(roundedRect: frame, xRadius: Theme.Radius.medium, yRadius: Theme.Radius.medium)
        .fill()
    }

    func settle() {}
  }
#endif
