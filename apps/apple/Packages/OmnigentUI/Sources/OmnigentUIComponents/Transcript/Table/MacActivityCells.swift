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

  final class MacActivityDisclosureCell: TranscriptNativeCellView, TranscriptTableFlashCell {
    let style: TranscriptTableTextStyle
    let content: any MacActivityDisclosure
    let kind: TranscriptTableCellKind?
    private(set) var shown: TranscriptTableShown?
    override var idealHeight: CGFloat {
      get { content.height + Theme.Spacing.row }
      set {}
    }
    var flashView: NSView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    var flashFrame: CGRect { content.frame }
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
        self.notifyRowSizeChanged()
      }
    }
    required init?(coder: NSCoder) { nil }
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
  }

  final class MacRecordedActivityNote: TranscriptFlippedView {
    private let note = NativeLabel("", secondary: true)
    private let icon = NativeIcon(symbol: "info.circle", tintColor: .secondaryLabel)
    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(icon)
      addSubview(note)
    }
    required init?(coder: NSCoder) { nil }
    func show(_ text: String, font: NSFont.TextStyle, width: CGFloat, values: NativeViewContext)
      -> CGFloat
    {
      let rtl = values.layoutDirection == .rightToLeft
      note.value = text
      note.font = values.font(font)
      note.align(rtl ? .right : .left)
      let side = min(width / 3, note.font?.pointSize ?? 0)
      let available = max(0, width - side - Theme.Spacing.extraSmall)
      icon.frame = CGRect(x: rtl ? width - side : 0, y: 0, width: side, height: side)
      note.frame = CGRect(
        x: rtl ? 0 : width - available, y: 0, width: available,
        height: RoutingText.height(note, width: available))
      return max(note.frame.maxY, icon.frame.maxY)
    }
  }

  extension TranscriptTableRow {
    var activityMarker: Row? {
      guard case .segment(let entry) = content, case .item(let item) = entry.segment,
        item.isActivityMarker, case .activity(let row) = item
      else { return nil }
      return row
    }
  }

  final class MacActivityMarkerCell: TranscriptNativeCellView, TranscriptTableFlashCell {
    let style: TranscriptTableTextStyle
    private let grouped: Bool
    private let leading = NativeRule(.horizontal)
    private let trailing = NativeRule(.horizontal)
    private let icon = NativeIcon(tintColor: .secondaryLabel)
    private let caption = NativeLabel("")
    private let subject = NativeLabel("")
    private let link = TranscriptLinkButton()
    private var row: Row?
    private var destination = Destination.plain
    private var observing = false
    private var observation = 0
    private var serial = -1
    private(set) var shown: TranscriptTableShown?
    var kind: TranscriptTableCellKind? { .activityMarker }
    override var idealHeight: CGFloat {
      get { flashFrame.height + (grouped ? 0 : Theme.Spacing.row) }
      set {}
    }
    var flashView: NSView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    private(set) var flashFrame = CGRect.zero
    init(style: TranscriptTableTextStyle, grouped: Bool = false) {
      (self.style, self.grouped) = (style, grouped)
      super.init(frame: .zero)
      configureAccessibility(isElement: true)
      for label in [caption, subject] {
        label.isSelectable = false
        label.align(.center)
      }
      icon.imageScaling = .scaleProportionallyDown
      for view in [leading, trailing, icon, caption, subject] as [NSView] {
        view.configureAccessibility(isElement: false)
        addSubview(view)
      }
      link.title = ""
      link.isBordered = false
      link.setPrimaryAction(target: self, action: #selector(open))
      link.configureAccessibility(isElement: true)
      link.cell?.setAccessibilityElement(false)
      addSubview(link)
    }
    required init?(coder: NSCoder) { nil }
    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      guard let marker = row.activityMarker else { return }
      let changed = shown?.id != next.id || shown?.version != version
      if changed {
        link.cancelPress()
        (self.row, observing) = (marker, false)
      }
      let resized = shown?.width != width
      shown = next
      refresh(changed: changed, resized: resized)
      if !grouped { showFlash(style.environment.values?.transcriptFocus?.flashedRowID) }
    }
    override func attachmentChanged() {
      observing = false
      observation += 1
      if isAttachedToWindow { refresh() }
    }

    private enum Destination: Equatable {
      case plain
      case dropped
      case plan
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
    private func currentDestination(_ activity: Activity) -> Destination {
      func read() -> Destination {
        guard let values = style.environment.values else { return .plain }
        return .current(activity, in: values)
      }
      guard !observing, isAttachedToWindow else { return read() }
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
            if self.idealHeight != previous { self.notifyRowSizeChanged() }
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
      caption.attributedText = text
      caption.isHidden = destination == .plan
      subject.font = font
      subject.value = destination == .plan ? activity.title : activity.summary
      subject.isHidden = destination == .plain
      let droppedTip = destination == .dropped ? TranscriptMarker.droppedNote(activity) : nil
      subject.setToolTip(droppedTip)
      let linked = destination != .plain && destination != .dropped
      subject.textColor = linked ? Theme.link.resolve(in: values) : primary
      icon.showSymbol(activity.kind.systemImage, pointSize: font.pointSize)
      let prefix = activity.kind == .taskMarker ? "task-marker" : "subagent-marker"
      configureAccessibility(
        id: "\(prefix)-\(row.id)", label: row.text, role: linked ? .group : .staticText)
      setAccessibilityHelpOptional(droppedTip)
      link.isHidden = !linked
      link.isEnabled = linked && values.isEnabled
      link.identify(linked ? "\(prefix)-open-\(row.id)" : nil)
      link.setAccessibilityLabelOptional(linked ? subject.value : nil)
      let linkTip: String? =
        switch destination {
        case .plan: String(localized: "Show the tasks", locale: values.locale)
        case .task: String(localized: "Show \(activity.summary) in Tasks", locale: values.locale)
        case .child: String(localized: "Open \(activity.summary)", locale: values.locale)
        case .dropped, .plain: nil
        }
      link.setToolTip(linkTip)
      link.setAccessibilityHelpOptional(linkTip)
    }
    @objc private func open() {
      guard link.isEnabled, let activity = row?.activity, let values = style.environment.values,
        values.isEnabled, destination == .current(activity, in: values)
      else { return }
      switch destination {
      case .plan: values.taskMarkerLinks?.open(nil)
      case .task(let id): values.taskMarkerLinks?.open(id)
      case .child(let id):
        (values.conversationActions.openChild ?? values.conversationActions.openSession)?(id)
      case .plain, .dropped: break
      }
    }
    private func place(_ values: NativeViewContext) {
      guard let shown else { return }
      let column = style.toolCardMetrics(width: shown.width, grouped: grouped)
      let width = column.columnWidth
      let gap = min(Theme.Spacing.small, width / 10)
      let margin = min(Theme.Spacing.medium, width / 10) + gap
      let iconWidth = min(icon.symbolSize.width, width / 6)
      let available = max(0, width - iconWidth - gap)
      let titleWidth = caption.isHidden ? 0 : caption.contentSizeThatFits().width
      let nameWidth = subject.isHidden ? 0 : subject.contentSizeThatFits().width
      let textWidth = min(available, titleWidth + nameWidth)
      let first = min(titleWidth, max(textWidth * 2 / 3, textWidth - nameWidth))
      let second = textWidth - first
      let firstHeight = caption.isHidden ? 0 : RoutingText.height(caption, width: first)
      let secondHeight = subject.isHidden ? 0 : RoutingText.height(subject, width: second)
      let top = Theme.Spacing.extraSmall + Theme.Spacing.tiny
      let height = ceil(max(icon.symbolSize.height, firstHeight, secondHeight) + 2 * top)
      let content = iconWidth + gap + textWidth
      let start = column.columnX + (width - content) / 2
      let rtl = values.layoutDirection == .rightToLeft
      func frame(_ offset: CGFloat, _ span: CGFloat, _ length: CGFloat) -> CGRect {
        let position = rtl ? content - offset - span : offset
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

  final class MacAnsweredDecisionCell: TranscriptNativeCellView, TranscriptTableFlashCell {
    let style: TranscriptTableTextStyle
    private let folds: TranscriptTableFolds
    private let card = TranscriptFlippedView()
    private var header: NativeStack?
    private var details: [MacAnsweredDecisionDetail] = []
    private var serial = -1
    private(set) var shown: TranscriptTableShown?
    var kind: TranscriptTableCellKind? { .native(.activity) }
    var flashView: NSView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    var flashFrame: CGRect { card.frame }
    init(style: TranscriptTableTextStyle, folds: TranscriptTableFolds) {
      (self.style, self.folds) = (style, folds)
      super.init(frame: .zero)
      addSubview(card)
      card.configureAccessibility(role: .group, isElement: true)
    }
    required init?(coder: NSCoder) { nil }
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
        card.insertAtBack(line)
        card.applyCardSurface(in: values)
        card.identify("answered-decision-\(entry.id)")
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
      if old != idealHeight { notifyRowSizeChanged() }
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
  }

  extension TranscriptTableRow {
    var answeredDecision: Row? {
      guard case .segment(let entry) = content, case .item(.activity(let row)) = entry.segment,
        !row.isStreaming, row.activity?.kind == .answeredDecision
      else { return nil }
      return row
    }
  }

  final class MacAnsweredDecisionDetail: TranscriptFlippedView {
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
    init(environment: TranscriptTableEnvironment, folds: TranscriptTableFolds) {
      (self.environment, self.folds) = (environment, folds)
      super.init(frame: .zero)
      addSubview(label)
      addSubview(value)
      label.font = .preferredFont(forTextStyle: .caption1)
      value.font = .preferredFont(forTextStyle: .callout)
      value.textColor = .primaryLabel
    }
    required init?(coder: NSCoder) { nil }
    func show(_ detail: DetailSection, rowID: String, reusing: Bool, restyle: Bool) {
      guard self.detail != detail || self.rowID != rowID || !reusing || restyle else { return }
      if self.rowID != rowID || self.detail?.id != detail.id {
        label.abortEditing()
        value.abortEditing()
      }
      if !reusing || self.detail != detail { detachView(&rich) }
      (presentedWidth, self.rowID, self.detail) = (nil, rowID, detail)
      let plan = detail.id == "plan"
      tagged =
        detail.id.hasPrefix("question-")
        && AnswerSessionTag.splitSubmitted(detail.text).contains { part in
          if case .session = part { return true }
          return false
        }
      if plan {
        let button = mount(&disclosure) { makeDisclosure() }
        button.title = detail.title
        button.isEnabled = environment.values?.isEnabled ?? true
        button.configureAccessibility(id: disclosureKey, label: detail.title)
        updateDisclosure()
      } else {
        detachView(&disclosure)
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
      button.setPrimaryAction(target: self, action: #selector(toggle))
      return button
    }
    private func updateDisclosure() {
      guard let button = disclosure else { return }
      button.image = NativeImage.symbol(
        isOpen ? "chevron.down" : "chevron.right", pointSize: 10, weight: .semibold)
      button.setAccessibilityExpandedState(isOpen)
    }
    @objc private func toggle() {
      folds.setExpanded(!isOpen, for: disclosureKey)
      updateDisclosure()
      presentedWidth = nil
      if !isOpen { detachView(&rich) }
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
      let piece = mount(&rich) {
        let view = TranscriptTablePieceView(rootView: root)
        view.sizeChanged = { [weak self] in self?.sizeChanged?() }
        return view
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
#endif
