#if os(macOS)
  import AppKit
  import Observation
  import OmnigentCoreFFI
  import OmnigentPlatform

  nonisolated enum MacActivityDisclosureKind: Hashable {
    case terminal
    case reasoning
    case details
    case error
    case sideQuestion
    init?(_ row: Row) {
      switch row.activity?.kind {
      case .terminal: self = .terminal
      case .error: self = .error
      case .sidechat: self = .sideQuestion
      case .reasoning: self = .reasoning
      case nil, .unknown, .compaction, .routing, .command, .resource, .file, .policy, .clientTask,
        .browser, .toolCall, .toolResult, .nativeTool:
        self = .details
      default: return nil
      }
    }
    @MainActor func make(
      keeping prior: NSView? = nil, style: TranscriptTableTextStyle,
      disclosures: TranscriptDisclosures
    ) -> any MacActivityDisclosure {
      switch self {
      case .sideQuestion: prior as? MacSideQuestionActivity ?? MacSideQuestionActivity(style: style)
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
      if case .segment(let entry) = content, case .item(.activity(let row)) = entry.segment {
        row
      } else {
        nil
      }
    }
    func disclosureKind(style: TranscriptTableTextStyle) -> MacActivityDisclosureKind? {
      guard let row = activityRow, let kind = MacActivityDisclosureKind(row) else { return nil }
      return kind == .reasoning && !style.usesNativeTableGrid ? nil : kind
    }
    var activityMarker: Row? {
      guard case .segment(let entry) = content, case .item(let item) = entry.segment,
        item.isActivityMarker, case .activity(let row) = item
      else { return nil }
      return row
    }
    var answeredDecision: Row? {
      guard case .segment(let entry) = content, case .item(.activity(let row)) = entry.segment,
        !row.isStreaming, row.activity?.kind == .answeredDecision
      else { return nil }
      return row
    }
  }

  @MainActor protocol MacActivityDisclosure: NSView {
    var height: CGFloat { get }
    var changed: (() -> Void)? { get set }
    func show(_ row: Row, width: CGFloat)
  }

  extension MacWorkedReasoning: MacActivityDisclosure {}
  final class MacActivityDisclosureCell: TranscriptNativeCellView, TranscriptTableFlashCell {
    let style: TranscriptTableTextStyle
    let content: any MacActivityDisclosure
    let kind: TranscriptTableCellKind?
    override var idealHeight: CGFloat {
      get { content.height + Theme.Spacing.row }
      set {}
    }
    var flashFrame: CGRect { content.frame }
    init(
      _ type: MacActivityDisclosureKind, style: TranscriptTableTextStyle,
      folds: TranscriptTableFolds
    ) {
      (self.style, kind, content) = (
        style, .disclosure(type), type.make(style: style, disclosures: folds.disclosures)
      )
      super.init(frame: .zero)
      addSubview(content)
      content.changed = { [weak self] in
        guard let self else { return }
        content.frame.size.height = content.height
        flashView?.frame = flashFrame
        notifyRowSizeChanged()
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
      addSubviews([icon, note])
    }
    required init?(coder: NSCoder) { nil }
    func show(_ text: String, font: NSFont.TextStyle, width: CGFloat, values: NativeViewContext)
      -> CGFloat
    {
      let rtl = values.layoutDirection == .rightToLeft
      (note.value, note.font) = (text, values.font(font))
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
    var kind: TranscriptTableCellKind? { .activityMarker }
    override var idealHeight: CGFloat {
      get { flashFrame.height + (grouped ? 0 : Theme.Spacing.row) }
      set {}
    }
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
      (link.title, link.isBordered) = ("", false)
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
        style.environment.values.map { .current(activity, in: $0) } ?? .plain
      }
      guard !observing, isAttachedToWindow else { return read() }
      observing = true
      observation += 1
      let token = observation
      return withObservationTracking {
        read()
      } onChange: { [weak self] in
        MainRunLoop.onMain {
          guard let self, self.observation == token else { return }
          self.observing = false
          let previous = self.idealHeight
          self.refresh()
          if self.idealHeight != previous { self.notifyRowSizeChanged() }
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
        (destination, serial) = (next, style.serial)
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
            string: " " + activity.summary, attributes: [.font: font, .foregroundColor: primary]))
      }
      (caption.attributedText, caption.isHidden) = (text, destination == .plan)
      (subject.font, subject.value, subject.isHidden) = (
        font, destination == .plan ? activity.title : activity.summary, destination == .plain
      )
      let droppedTip = destination == .dropped ? TranscriptMarker.droppedNote(activity) : nil
      subject.setToolTip(droppedTip)
      let linked = destination != .plain && destination != .dropped
      subject.textColor = linked ? Theme.link.resolve(in: values) : primary
      icon.showSymbol(activity.kind.systemImage, pointSize: font.pointSize)
      let prefix = activity.kind == .taskMarker ? "task-marker" : "subagent-marker"
      configureAccessibility(
        id: "\(prefix)-\(row.id)", label: row.text, role: linked ? .group : .staticText)
      setAccessibilityHelpOptional(droppedTip)
      (link.isHidden, link.isEnabled) = (!linked, linked && values.isEnabled)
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
      let titleWidth = caption.isHidden ? 0 : caption.contentSizeThatFits().width
      let nameWidth = subject.isHidden ? 0 : subject.contentSizeThatFits().width
      let textWidth = min(max(0, width - iconWidth - gap), titleWidth + nameWidth)
      let first = min(titleWidth, max(textWidth * 2 / 3, textWidth - nameWidth))
      let second = textWidth - first
      let firstHeight = caption.isHidden ? 0 : RoutingText.height(caption, width: first)
      let secondHeight = subject.isHidden ? 0 : RoutingText.height(subject, width: second)
      let height = ceil(
        max(icon.symbolSize.height, firstHeight, secondHeight) + 2
          * (Theme.Spacing.extraSmall + Theme.Spacing.tiny))
      let content = iconWidth + gap + textWidth
      let start = column.columnX + (width - content) / 2
      let rtl = values.layoutDirection == .rightToLeft
      func frame(_ offset: CGFloat, _ span: CGFloat, _ length: CGFloat) -> CGRect {
        CGRect(
          x: start + (rtl ? content - offset - span : offset), y: floor((height - length) / 2),
          width: span, height: length)
      }
      icon.frame = frame(0, iconWidth, height)
      caption.frame = frame(iconWidth + gap, first, firstHeight)
      link.frame = frame(content - second, second, secondHeight)
      subject.frame = link.frame
      let scale = max(1, values.displayScale)
      let ruleWidth = max(0, (width - content) / 2 - margin)
      leading.frame = CGRect(
        x: column.columnX, y: floor(height * scale / 2) / scale, width: ruleWidth, height: 1 / scale
      )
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
    var kind: TranscriptTableCellKind? { .native(.activity) }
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
      (serial, shown) = (style.serial, next)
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
      let inner = max(0, metrics.columnWidth - 2 * inset)
      header.place(
        in: CGRect(
          x: inset, y: inset, width: inner, height: header.contentSizeThatFits(width: inner).height)
      )
      var bottom = header.frame.maxY
      for detail in details {
        bottom += Theme.Spacing.small
        let height = detail.fit(width: inner)
        detail.frame = CGRect(x: inset, y: bottom, width: inner, height: height)
        bottom += height
      }
      card.frame = CGRect(
        x: metrics.columnX, y: 0, width: metrics.columnWidth, height: ceil(bottom + inset))
      idealHeight = card.frame.height + Theme.Spacing.row
    }
  }

  final class MacAnsweredDecisionDetail: TranscriptFlippedView {
    private let environment: TranscriptTableEnvironment
    private let folds: TranscriptTableFolds
    private let label = RoutingText.paragraph()
    private let value = RoutingText.paragraph()
    private var disclosure: MacPressButton?
    private let rich = TranscriptHostedContent()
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
      addSubviews([label, value])
      (label.font, value.font, value.textColor) = (
        .preferredFont(forTextStyle: .caption1), .preferredFont(forTextStyle: .callout),
        .primaryLabel
      )
    }
    required init?(coder: NSCoder) { nil }
    func show(_ detail: DetailSection, rowID: String, reusing: Bool, restyle: Bool) {
      guard self.detail != detail || self.rowID != rowID || !reusing || restyle else { return }
      if self.rowID != rowID || self.detail?.id != detail.id {
        label.abortEditing()
        value.abortEditing()
      }
      if !reusing || self.detail != detail { rich.close() }
      (presentedWidth, self.rowID, self.detail) = (nil, rowID, detail)
      let plan = detail.id == "plan"
      tagged =
        detail.id.hasPrefix("question-")
        && AnswerSessionTag.splitSubmitted(detail.text).contains {
          if case .session = $0 { true } else { false }
        }
      if plan {
        let button = mount(&disclosure) {
          let button = MacPressButton(frame: .zero)
          button.cell = MacPressButton.AccessibleCell(textCell: "")
          (button.isBordered, button.imagePosition, button.alignment) = (
            false, .imageLeading, .left
          )
          button.font = .preferredFont(forTextStyle: .body)
          button.setAccessibilityRole(.disclosureTriangle)
          button.setPrimaryAction(target: self, action: #selector(toggle))
          return button
        }
        (button.title, button.isEnabled) = (detail.title, environment.values?.isEnabled ?? true)
        button.configureAccessibility(id: disclosureKey, label: detail.title)
        updateDisclosure()
      } else {
        detachView(&disclosure)
      }
      (label.isHidden, value.isHidden) = (plan, plan || tagged)
      if !plan, label.stringValue != detail.title { label.stringValue = detail.title }
      if !value.isHidden, value.stringValue != detail.text { value.stringValue = detail.text }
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
      if !isOpen { rich.close() }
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
      if presentedWidth != width || rich.view == nil {
        rich.show(RichDetail(detail: detail, width: width, environment: environment), in: self) {
          [weak self] in self?.sizeChanged?()
        }
        presentedWidth = width
      }
      rich.place(at: CGPoint(x: leading, y: top), width: width)
      return top + ceil(rich.height)
    }
    private struct RichDetail: TranscriptTablePieceContent {
      let detail: DetailSection
      let width: CGFloat
      let environment: TranscriptTableEnvironment
      func makeView(reusing previous: NativeView?) -> NativeView {
        let context = environment.values ?? NativeViewContext()
        return detail.id == "plan"
          ? MarkdownView(detail.text).reusing(previous, in: context)
          : SubmittedAnswerText(values: [detail.text]).makeView(in: context)
      }
    }
  }

  final class MacDetailedActivity: TranscriptFlippedView, MacActivityDisclosure {
    private let style: TranscriptTableTextStyle
    private let disclosures: TranscriptDisclosures
    private let wrapWatcher = TranscriptCodeWrapWatcher()
    private let title = NativeLabel("", secondary: true, lines: 2)
    private let subtitle = NativeLabel("", secondary: true, lines: 1)
    private let status = NativeLabel("", secondary: true, lines: 1)
    private let icon = NativeIcon()
    private let progress = NativeIcon()
    private let chevron = NativeIcon(tintColor: .tertiaryLabel)
    let toggle = TranscriptOverlayToggle.makeOverlayToggle()
    private var row: Row?
    private var key = ""
    private var width: CGFloat = 0
    private var serial = -1
    private var body: Body?
    private(set) var height: CGFloat = 0
    var changed: (() -> Void)?
    init(style: TranscriptTableTextStyle, disclosures: TranscriptDisclosures) {
      (self.style, self.disclosures) = (style, disclosures)
      super.init(frame: .zero)
      configureAccessibility(isElement: true)
      title.cell?.truncatesLastVisibleLine = true
      (chevron.image, chevron.wantsLayer) = (TranscriptTableFoldButton.chevronImage, true)
      for view in [title, subtitle, status, progress, icon, chevron] as [NSView] {
        view.configureAccessibility(isElement: false)
        addSubview(view)
      }
      toggle.setPrimaryAction(target: self, action: #selector(disclose))
      addSubview(toggle)
    }
    required init?(coder: NSCoder) { nil }
    private var unsupported: Bool { row?.activity?.kind == .unknown }
    func show(_ source: Row, width: CGFloat) {
      guard let values = style.environment.values else { return }
      let row = supportedPresentation(source)
      guard let activity = row.activity else { return }
      let compaction = activity.kind == .compaction
      let prefix = compaction ? "compaction" : (activity.kind == .unknown ? "unknown" : "activity")
      let key = "\(prefix)-\(row.id)"
      let enabled = compaction || !activity.details.isEmpty
      let expanded = enabled && disclosures.madeChoice(key) == true
      let refresh = self.row != row || serial != style.serial || expanded != (body != nil)
      guard refresh || self.width != width else { return }
      if self.row?.id != row.id || !expanded { detachView(&body) }
      (self.row, self.key, self.width, serial) = (row, key, width, style.serial)
      if refresh {
        configure(activity, row: row, values: values, expanded: expanded)
        identify(key)
        (toggle.isHidden, toggle.isEnabled, toggle.hoverColor) = (
          !enabled, enabled && values.isEnabled, compaction ? nil : style.palette?.hover
        )
        toggle.configureAccessibility(
          id: enabled ? "\(prefix)-toggle-\(row.id)" : "", label: activity.title,
          value: expanded ? "Expanded" : "Collapsed",
          help: String(localized: "Shows details", locale: values.locale))
        toggle.setAccessibilityExpanded(expanded)
        if expanded { showBody(row, activity: activity, values: values) }
      }
      place()
    }
    private func supportedPresentation(_ row: Row) -> Row {
      if let activity = row.activity, activity.kind != .unknown { return row }
      var presented = row
      let raw = row.activity ?? Activity(kind: .unknown, title: "Activity", summary: row.text)
      presented.activity = Activity(
        kind: .unknown, title: raw.title.isEmpty ? "Unsupported item" : raw.title,
        summary: raw.summary.isEmpty
          ? "This item type is not supported in the app yet." : raw.summary, status: "Unsupported",
        details: raw.details)
      return presented
    }
    private func configure(
      _ activity: Activity, row: Row, values: NativeViewContext, expanded: Bool
    ) {
      let compact = activity.kind == .compaction
      let rtl = values.layoutDirection == .rightToLeft
      (title.font, title.value) = (
        compact ? Theme.Typography.section : Theme.Typography.label, activity.title
      )
      subtitle.value = expanded || activity.details.isEmpty ? activity.summary : ""
      (subtitle.isHidden, subtitle.font) = (
        compact || subtitle.value.isEmpty,
        activity.kind == .command ? Theme.codeFont : values.font(.caption1)
      )
      (status.font, status.value) = (
        values.font(.caption1, weight: unsupported ? .medium : nil),
        activity.status?.replacingOccurrences(of: "_", with: " ").capitalized ?? ""
      )
      status.isHidden = compact || activity.isFailure || status.value.isEmpty
      for label in [title, subtitle, status] { label.align(rtl ? .right : .left) }
      (icon.image, icon.contentTintColor) = (
        NativeImage.symbol(activity.kind.systemImage), tint(activity, values: values)
      )
      let state = ActivityStatusView(isRunning: row.isStreaming, isFailure: activity.isFailure)
        .state
      (progress.isHidden, progress.image, progress.contentTintColor) = (
        compact || unsupported || !(row.isStreaming || activity.isFailure),
        NativeImage.symbol(state.symbol),
        state == .failed ? Theme.failure.resolve(in: values) : .secondaryLabel
      )
      (chevron.isHidden, chevron.frameCenterRotation) = (
        compact || activity.details.isEmpty, expanded ? -90 : (rtl ? 180 : 0)
      )
      let isGroup = compact || !activity.details.isEmpty
      configureAccessibility(role: isGroup ? .group : .staticText)
      var spoken = [title, subtitle, status].filter { !$0.isHidden }.map(\.value)
      if !progress.isHidden {
        var label = state.label
        label.locale = values.locale
        spoken.append(String(localized: label))
      }
      setAccessibilityLabelOptional(isGroup ? nil : spoken.joined(separator: ", "))
    }
    private func tint(_ activity: Activity, values: NativeViewContext) -> NSColor {
      if activity.kind == .compaction { return .secondaryLabel }
      if activity.isFailure { return Theme.failure.resolve(in: values) }
      return switch activity.kind {
      case .policy: Theme.warning.resolve(in: values)
      case .routing: .systemPurple
      default: .secondaryLabel
      }
    }
    @objc private func disclose() {
      guard toggle.isEnabled, let row else { return }
      disclosures.choice(key).isExpanded = body == nil
      show(row, width: width)
      changed?()
    }
    private func showBody(_ row: Row, activity: Activity, values: NativeViewContext) {
      let content = mount(&body) {
        let view = Body()
        view.changed = { [weak self] in self?.refresh() }
        return view
      }
      content.show(row, activity: activity, style: style, values: values)
      wrapWatcher.watch(details: activity.details, in: style.environment) { [weak self] in
        guard let self, body != nil, let current = self.row, let next = current.activity,
          let values = style.environment.values
        else { return }
        showBody(current, activity: next, values: values)
        refresh()
      }
    }
    private func refresh() {
      let previous = height
      place()
      if previous != height { changed?() }
    }
    private func place() {
      let rtl = style.environment.values?.layoutDirection == .rightToLeft
      let compact = row?.activity?.kind == .compaction
      height = compact ? compactionHeader(rtl: rtl) : header(rtl: rtl)
      toggle.frame = CGRect(x: 0, y: 0, width: width, height: height)
      if let body, let row {
        if compact { height += Theme.Spacing.small }
        let size = body.place(row: row, width: width, style: style)
        body.frame = CGRect(x: 0, y: height, width: width, height: size)
        height += size
      }
      setNeedsRedraw()
    }
    private func header(rtl: Bool) -> CGFloat {
      let (gap, side, top) = (
        min(Theme.Spacing.small, width / 15), min(Theme.Control.icon, width / 9),
        Theme.Spacing.small
      )
      let line = max(side, ceil(title.cell?.cellSize.height ?? 0))
      func place(
        _ view: NSView, _ start: CGFloat, _ length: CGFloat, _ offset: CGFloat, _ size: CGFloat
      ) {
        view.frame = CGRect.rtl(
          leading: start, top: offset, width: length, height: size, in: width, rtl: rtl)
      }
      place(icon, gap, side, top + (line - side) / 2, side)
      var trailing = width - gap
      for view in [chevron, progress, status] as [NSView] where !view.isHidden {
        let natural = view.intrinsicContentSize
        let padding = unsupported && view === status ? min(7, width / 30) : 0
        let length = min(view === status ? width / 4 : side, ceil(natural.width))
        trailing -= length + padding
        place(view, trailing, length, top + (line - natural.height) / 2, natural.height)
        trailing -= gap + padding
      }
      let leading = 2 * gap + side
      let available = max(0, trailing - leading)
      let titleHeight = RoutingText.height(title, width: available)
      place(title, leading, available, top, titleHeight)
      if subtitle.isHidden { return top * 2 + max(line, titleHeight) }
      place(
        subtitle, leading, available, title.frame.maxY + Theme.Spacing.tiny,
        ceil(subtitle.intrinsicContentSize.height))
      return subtitle.frame.maxY + top
    }
    private func compactionHeader(rtl: Bool) -> CGFloat {
      let (side, gap) = (min(Theme.Control.icon, width / 3), min(Theme.Spacing.small, width / 6))
      let label = min(width - side - gap, ceil(title.cell?.cellSize.width ?? 0))
      let height = max(side, RoutingText.height(title, width: label))
      let left = (width - side - gap - label) / 2
      icon.frame = CGRect.rtl(
        leading: left, top: 0, width: side, height: height, in: width, rtl: rtl)
      title.frame = CGRect.rtl(
        leading: left + side + gap, top: 0, width: label, height: height, in: width, rtl: rtl)
      return height
    }
    private func drawUnsupported() {
      let badge = status.frame.insetBy(dx: -min(7, width / 30), dy: -2.5)
      NSColor.secondaryLabelColor.withAlphaComponent(0.12).setFill()
      NSBezierPath(roundedRect: badge, xRadius: badge.height / 2, yRadius: badge.height / 2).fill()
      guard let context = NSGraphicsContext.current?.cgContext else { return }
      context.saveGState()
      context.setLineDash(phase: 0, lengths: [4, 3])
      context.setStrokeColor(NSColor.tertiaryLabelColor.cgColor)
      context.addPath(
        NSBezierPath(
          roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Theme.Radius.medium,
          yRadius: Theme.Radius.medium
        ).cgPath)
      context.strokePath()
      context.restoreGState()
    }
    override func draw(_ dirtyRect: NSRect) {
      if unsupported { drawUnsupported() }
      guard row?.activity?.kind == .compaction else { return }
      let length = min(icon.frame.minX, title.frame.minX) - Theme.Spacing.medium
      guard length > 0 else { return }
      NSColor.separatorColor.setFill()
      for start in [0, width - length] {
        CGRect(x: start, y: floor(toggle.frame.midY), width: length, height: 0.5).fill()
      }
    }
    private final class Body: TranscriptFlippedView {
      private let sections = MacToolRawSections()
      private var note: MacRecordedActivityNote?
      private var files: (any TranscriptTableAccessorySurface)?
      private var placing = false
      var changed: (() -> Void)?
      override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(sections)
      }
      required init?(coder: NSCoder) { nil }
      func show(
        _ row: Row, activity: Activity, style: TranscriptTableTextStyle, values: NativeViewContext
      ) {
        if activity.kind == .compaction { applyCardSurface(in: values) } else { wantsLayer = false }
        if activity.kind == .browser || activity.kind == .clientTask {
          if note == nil {
            let message = MacRecordedActivityNote()
            insert(message, below: sections)
            note = message
          }
        } else {
          detachView(&note)
        }
        sections.show(activity.details, row: row.id, style: MacToolDetailStyle(style: style))
      }
      func place(row: Row, width: CGFloat, style: TranscriptTableTextStyle) -> CGFloat {
        placing = true
        defer { placing = false }
        let inset = min(Theme.Spacing.medium, width / 4)
        let available = width - 2 * inset
        var top = row.activity?.kind == .compaction ? Theme.Spacing.medium : 0
        if let note, let values = style.environment.values {
          let size = note.show(
            String(
              localized: "Recorded activity only. Nothing runs on this device.",
              locale: values.locale), font: .caption1, width: available, values: values)
          note.frame = CGRect(x: inset, y: top, width: available, height: size)
          top += size + Theme.Spacing.small
        }
        let height = sections.place(width: available)
        sections.frame = CGRect(x: inset, y: top, width: available, height: height)
        top += height
        if row.activity?.kind == .compaction || row.activity?.kind == .unknown
          || row.attachments.isEmpty
        {
          files?.removeFromSuperview()
          files = nil
        } else {
          let attachments = TranscriptTableAccessory.attachments(row.attachments)
          let cards = TranscriptTableAccessoryRenderer(attachments, style: style, width: available)
            .surface(keeping: files, in: self, style: style) { [weak self] in
              if let self, !placing { changed?() }
            }
          files = cards
          cards.show(attachments, rowID: row.id, width: available)
          cards.frame = CGRect(
            origin: CGPoint(x: inset, y: top + Theme.Spacing.small), size: cards.idealSize)
          top = cards.frame.maxY
        }
        return top + Theme.Spacing.medium
      }
    }
  }

  final class MacWorkedProse: TranscriptFlippedView, MacMarkdownLinkOwner {
    let source: String
    let style: MessageTextStyle
    let openURL: ((URL) -> Void)?
    private var paragraphs: [(field: MacMarkdownLinkField, gap: CGFloat)] = []
    private var lastWidth: CGFloat?
    private var height: CGFloat = 0
    init?(_ source: String, palette: MessageTextPalette, environment: TranscriptTableEnvironment) {
      let ramp = palette.style.ramp
      let split = MessageTextSplits.shared.split(source, ramp: ramp)
      guard split.cited.isEmpty, split.pieces.count == 1, let piece = split.pieces.first,
        piece.inlineMath.isEmpty, case .text(let blocks) = piece.content
      else { return nil }
      let texts = blocks.compactMap { block -> AttributedString? in
        guard case .paragraph(let text) = block, !text.isQuestionReplyQuote else { return nil }
        return text
      }
      guard texts.count == blocks.count else { return nil }
      (self.source, style) = (source, palette.style)
      openURL = { [weak environment] in environment?.openLink($0) }
      super.init(frame: .zero)
      let builder = MessageTextBuilder(palette: palette)
      let paragraph = NSMutableParagraphStyle()
      (paragraph.lineBreakMode, paragraph.minimumLineHeight, paragraph.maximumLineHeight) = (
        .byWordWrapping, ramp.bodyLineHeight, ramp.bodyLineHeight
      )
      for (index, text) in texts.enumerated() {
        let content = NSMutableAttributedString(
          attributedString: builder.inline(text, size: ramp.body, color: palette.secondary))
        content.addAttribute(
          .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: content.length))
        for link in MessageTextDocument.links(in: content) {
          content.addAttributes(
            [.foregroundColor: palette.link, .underlineStyle: NSUnderlineStyle.single.rawValue],
            range: link.range)
        }
        let field = MacMarkdownLinkField(wrappingLabelWithString: "")
        (field.linkOwner, field.isSelectable, field.allowsEditingTextAttributes) = (
          self, true, true
        )
        (field.lineBreakMode, field.maximumNumberOfLines, field.attributedStringValue) = (
          .byWordWrapping, 0, content
        )
        addSubview(field)
        paragraphs.append(
          (field, ramp.spacing(above: blocks[index], after: index > 0 ? blocks[index - 1] : nil)))
      }
    }
    required init?(coder: NSCoder) { nil }
    func place(width: CGFloat, top: CGFloat) -> CGFloat {
      if lastWidth != width {
        (lastWidth, height) = (width, 0)
        for (field, gap) in paragraphs {
          height += gap
          let insets = field.alignmentRectInsets
          let fieldWidth = width + insets.left + insets.right
          let row =
            field.cell?.cellSize(
              forBounds: NSRect(x: 0, y: 0, width: fieldWidth, height: .greatestFiniteMagnitude)
            ).height ?? 0
          field.frame = NSRect(x: -insets.left, y: height, width: fieldWidth, height: row)
          height += row
        }
        height = ceil(height)
      }
      frame = CGRect(x: Theme.Spacing.section, y: top, width: width, height: height)
      return height
    }
  }

  final class MacMessageAnnotation: TranscriptFlippedView, TranscriptTableAccessorySurface {
    private let style: TranscriptTableTextStyle
    private let wrapWatcher = TranscriptCodeWrapWatcher()
    private let icon = NativeIcon(tintColor: .secondaryLabel)
    private let title = NativeLabel("", secondary: true)
    private let note = NativeLabel("", secondary: true)
    private let arrow = NativeIcon(tintColor: .secondaryLabel)
    private let toggle = TranscriptLinkButton()
    private var details: MacToolRawSections?
    private var rightToLeft = false
    private var symbol: TranscriptTableCaptionLabel?
    private var key: String?
    private var rowID = ""
    private var offeredWidth: CGFloat = 0
    private var serial = -1
    private(set) var accessory: TranscriptTableAccessory?
    private(set) var idealSize = CGSize.zero
    override var intrinsicContentSize: CGSize { idealSize }
    var onToggle: (@MainActor () -> Void)?
    var sizeChanged: (() -> Void)?
    init(style: TranscriptTableTextStyle) {
      self.style = style
      super.init(frame: .zero)
      configureAccessibility(isElement: true)
      (icon.imageScaling, arrow.imageScaling) = (.scaleProportionallyDown, .scaleProportionallyDown)
      for view in [icon, title, arrow, note] as [NSView] {
        view.configureAccessibility(isElement: false)
        addSubview(view)
      }
      (toggle.title, toggle.isBordered) = ("", false)
      toggle.configureAccessibility(isElement: true)
      toggle.cell?.setAccessibilityElement(false)
      toggle.setPrimaryAction(target: self, action: #selector(disclose))
      addSubview(toggle)
    }
    required init?(coder: NSCoder) { nil }
    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      let changed = self.accessory != accessory || self.rowID != rowID || serial != style.serial
      let previousKey = key
      let values = style.environment.values ?? NativeViewContext()
      let expanded: Bool
      switch accessory {
      case .designSubject: (key, expanded) = (nil, false)
      case .unsupported(let activity):
        let next = "unsupported-\(rowID)-\(activity.title)"
        key = next
        let open =
          values.transcriptDisclosures.map { $0.madeChoice(next) == true }
          ?? (previousKey == next && details != nil)
        expanded = open && !activity.details.isEmpty
      default: return
      }
      if previousKey != key {
        toggle.cancelPress()
        detachView(&details)
      }
      (self.accessory, self.rowID, serial, offeredWidth) = (
        accessory, rowID, style.serial, max(0, width)
      )
      if changed || expanded != (details != nil) { configure(values, expanded: expanded) }
      place()
    }
    private func configure(_ values: NativeViewContext, expanded: Bool) {
      rightToLeft = values.layoutDirection == .rightToLeft
      for field in [title, note] { field.align(rightToLeft ? .right : .left) }
      toggle.isHidden = key == nil
      let image: String
      let font: NSFont
      switch accessory {
      case .designSubject(let request):
        (toggle.isEnabled, arrow.isHidden) = (false, true)
        toggle.identify(nil)
        (image, font, title.value) = (
          request.kind == .element ? "cursorarrow.click.2" : "pencil.and.scribble",
          values.font(.callout), request.subject
        )
        (note.isHidden, note.font, note.value) = (
          !request.noScreenshot, values.font(.caption1),
          request.noScreenshot ? DesignRequest.noScreenshotNote : ""
        )
        configureAccessibility(
          id: "design-request-subject",
          label: [title.value, note.value].filter { !$0.isEmpty }.joined(separator: ", "),
          role: .staticText)
      case .unsupported(let activity):
        (note.isHidden, note.value, image, font, title.value) = (
          true, "", "eye.slash", values.font(.footnote),
          UnsupportedContentView.title(activity.title)
        )
        configureAccessibility(role: .group)
        identify(nil)
        setAccessibilityLabelOptional(nil)
        configureDisclosure(activity, values: values, expanded: expanded)
      default: return
      }
      title.font = font
      symbol = TranscriptTableCaptionLabel(symbol: image, font: font)
      icon.image = symbol?.image
    }
    private func configureDisclosure(
      _ activity: Activity, values: NativeViewContext, expanded: Bool
    ) {
      let canExpand = !activity.details.isEmpty
      toggle.isEnabled = values.isEnabled && canExpand
      var state: LocalizedStringResource = expanded ? "Expanded" : "Collapsed"
      state.locale = values.locale
      toggle.configureAccessibility(
        id: "unsupported-content-\(rowID)", label: title.value,
        value: canExpand ? String(localized: state) : "")
      toggle.setAccessibilityExpanded(expanded)
      arrow.isHidden = !canExpand
      arrow.showSymbol(
        TranscriptChevron.symbol(expanded: expanded, rtl: rightToLeft),
        pointSize: values.font(.caption2).pointSize, weight: .semibold)
      guard expanded else {
        detachView(&details)
        return
      }
      let body = mount(&details) { MacToolRawSections() }
      body.show(activity.details, row: rowID, style: MacToolDetailStyle(style: style))
      wrapWatcher.watch(details: activity.details, in: style.environment) { [weak self] in
        if let self, details != nil { refresh(expanded: true) }
      }
    }
    @objc private func disclose() {
      guard toggle.isEnabled, let key else { return }
      let expanded = details == nil
      let store = style.environment.values?.transcriptDisclosures
      store?.choice(key).isExpanded = expanded
      refresh(expanded: expanded)
      store?.changed()
    }
    private func refresh(expanded: Bool) {
      guard let values = style.environment.values else { return }
      let previous = idealSize
      configure(values, expanded: expanded)
      place()
      if previous != idealSize { sizeChanged?() }
    }
    private func place() {
      guard let symbol else { return }
      let gap = min(key == nil ? Theme.Spacing.small : Theme.Spacing.extraSmall, offeredWidth / 8)
      let iconWidth = min(symbol.imageFrame.width, offeredWidth / 4)
      let arrowWidth = arrow.isHidden ? 0 : min(arrow.symbolSize.width, offeredWidth / 5)
      let leading = iconWidth + gap
      let trailing = arrow.isHidden ? 0 : arrowWidth + gap
      let titleWidth = min(
        ceil(title.attributedStringValue.size().width), offeredWidth - leading - trailing)
      let headerWidth = leading + titleWidth + trailing
      let noteWidth =
        note.isHidden ? 0 : min(offeredWidth, ceil(note.attributedStringValue.size().width))
      let width = details == nil ? max(headerWidth, noteWidth) : offeredWidth
      let inset = TranscriptTableFoldButton.labelInset
      let textHeight = RoutingText.height(title, width: titleWidth + 2 * inset)
      let height =
        key == nil
        ? ceil(max(symbol.height, symbol.textTop + textHeight))
        : max(textHeight, symbol.imageFrame.height)
      func frame(_ offset: CGFloat, _ span: CGFloat, _ top: CGFloat, _ length: CGFloat) -> CGRect {
        CGRect.rtl(
          leading: offset, top: top, width: span, height: length, in: width, rtl: rightToLeft)
      }
      title.frame = frame(
        leading, titleWidth, key == nil ? symbol.textTop : (height - textHeight) / 2, textHeight
      ).insetBy(dx: -inset, dy: 0)
      icon.frame =
        key == nil
        ? frame(0, iconWidth, symbol.imageFrame.minY, symbol.imageFrame.height)
        : frame(0, iconWidth, 0, height)
      arrow.frame = frame(headerWidth - arrowWidth, arrowWidth, 0, height)
      toggle.frame = frame(0, width, 0, height)
      var bottom = height
      if !note.isHidden {
        note.frame = frame(
          0, noteWidth, height + Theme.Spacing.tiny,
          RoutingText.height(note, width: noteWidth + 2 * inset)
        ).insetBy(dx: -inset, dy: 0)
        bottom = note.frame.maxY
      }
      if let details {
        details.frame = frame(0, width, height + Theme.Spacing.small, details.place(width: width))
        bottom = details.frame.maxY
      }
      idealSize = CGSize(width: width, height: bottom)
      requestLayout()
    }
    override func layout() {
      super.layout()
      toggle.frame = CGRect(x: 0, y: 0, width: bounds.width, height: toggle.frame.height)
      guard rightToLeft, bounds.width > 0 else { return }
      let offset = bounds.width - icon.frame.maxX
      if offset != 0 {
        for view in [icon, title, arrow, note] as [NSView] {
          view.frame = view.frame.offsetBy(dx: offset, dy: 0)
        }
      }
    }
  }
#endif
