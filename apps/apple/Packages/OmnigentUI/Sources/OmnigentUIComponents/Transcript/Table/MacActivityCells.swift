#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

  private typealias TextStyle = TranscriptTableTextStyle
  private typealias Disclosures = TranscriptDisclosures
  private typealias Shown = TranscriptTableShown

  extension CGRect {
    func fillRounded(radius: CGFloat, color: NSColor) {
      color.setFill()
      NSBezierPath(roundedRect: self, xRadius: radius, yRadius: radius).fill()
    }
  }
  func makeMacPressButton(
    bordered: Bool = true, imagePosition: NSControl.ImagePosition = .imageLeading,
    target: AnyObject, action: Selector
  ) -> MacPressButton {
    let btn = MacPressButton(frame: .zero)
    (btn.cell, btn.isBordered, btn.imagePosition) = (
      MacPressButton.AccessibleCell(), bordered, imagePosition)
    if bordered { btn.bezelStyle = .rounded }
    btn.setPrimaryAction(target: target, action: action)
    return btn
  }
  nonisolated enum MacActivityDisclosureKind: Hashable {
    case terminal, reasoning, details, error, sideQuestion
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
      keeping prior: NSView? = nil, style: TranscriptTableTextStyle, disclosures: TranscriptDisclosures
    ) -> any MacActivityDisclosure {
      switch self {
      case .sideQuestion: prior as? MacSideQuestionActivity ?? .init(style: style)
      case .error: prior as? MacErrorActivity ?? .init(style: style, disclosures: disclosures)
      case .details, .terminal: prior as? MacActivityRowHost ?? .init(style: style, disclosures: disclosures)
      case .reasoning: prior as? MacWorkedReasoning ?? .init(style: style, disclosures: disclosures)
      }
    }
  }
  extension TranscriptTableRow {
    var activityRow: Row? {
      if case .segment(let seg) = content, case .item(.activity(let row)) = seg.segment { row } else { nil }
    }
    func disclosureKind(style: TranscriptTableTextStyle) -> MacActivityDisclosureKind? {
      guard let row = activityRow, let kind = MacActivityDisclosureKind(row) else { return nil }
      return kind == .reasoning && !style.usesNativeTableGrid ? nil : kind
    }
    var activityMarker: Row? {
      guard case .segment(let seg) = content, case .item(let item) = seg.segment,
        item.isActivityMarker, case .activity(let row) = item
      else { return nil }
      return row
    }
    var answeredDecision: Row? {
      activityRow.flatMap { !$0.isStreaming && $0.activity?.kind == .answeredDecision ? $0 : nil }
    }
  }
  @MainActor protocol MacActivityDisclosure: NSView {
    var height: CGFloat { get }
    var changed: (() -> Void)? { get set }
    func show(_ row: Row, width: CGFloat)
  }
  extension MacWorkedReasoning: MacActivityDisclosure {}
  final class MacActivityRowHost: NativeSlot, MacActivityDisclosure {
    private let (style, disclosures): (TextStyle, Disclosures)
    private var (row, width, serial, updating) = (nil as Row?, CGFloat(0), -1, false)
    private(set) var height: CGFloat = 0
    var changed: (() -> Void)?
    init(style: TranscriptTableTextStyle, disclosures: TranscriptDisclosures) {
      (self.style, self.disclosures) = (style, disclosures)
      super.init(frame: .zero)
      sizeDidChange = { [weak self] in
        guard let self, !updating, width > 0 else { return }
        let next = ceil(contentSizeThatFits(width: width).height)
        guard next != height else { return }
        height = next
        changed?()
      }
    }
    func show(_ row: Row, width: CGFloat) {
      guard let ctx = style.environment.values else { return }
      updating = true
      defer { updating = false }
      if self.row != row || serial != style.serial {
        (self.row, serial) = (row, style.serial)
        content = ActivityRowView(row: row).makeView(in: ctx.setting(\.transcriptDisclosures, disclosures))
      }
      (self.width, height) = (width, ceil(contentSizeThatFits(width: width).height))
    }
  }
  final class MacActivityDisclosureCell: TranscriptNativeCellView, TranscriptFlashRow {
    let style: TranscriptTableTextStyle
    let content: any MacActivityDisclosure
    let kind: TranscriptTableCellKind?
    override var idealHeight: CGFloat {
      get { content.height + Gap.row }
      set {}
    }
    var flashFrame: CGRect { content.frame }
    init(_ type: MacActivityDisclosureKind, style: TranscriptTableTextStyle, folds: TranscriptTableFolds) {
      (self.style, kind, content) = (style, .disclosure(type), type.make(style: style, disclosures: folds.disclosures))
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
      guard let act = row.activityRow else { return }
      shown = Shown(id: row.id, version: version, width: width)
      let col = style.metrics(width: width)
      content.show(act, width: col.columnWidth)
      content.frame = cgRect(col.columnX, 0, col.columnWidth, content.height)
      flashView?.frame = flashFrame
      showCurrentFlash()
    }
  }
  final class MacActivityMarkerCell: TranscriptNativeCellView, TranscriptFlashRow {
    let style: TranscriptTableTextStyle
    private let grouped: Bool
    private let (leading, trailing) = (NativeRule(.horizontal), NativeRule(.horizontal))
    private let (icon, caption, subject) = (NativeIcon(tintColor: .secondaryLabel), NativeLabel(""), NativeLabel(""))
    private let centerRow = NativeStack(
      .horizontal, spacing: Gap.small, insets: .edges(0, Gap.extraSmall + Gap.tiny), alignment: .center)
    private let (link, observer) = (TranscriptLinkButton(), TranscriptObservation())
    private var (row, destination, serial) = (nil as Row?, Destination.plain, -1)
    var kind: TranscriptTableCellKind? { .activityMarker }
    override var idealHeight: CGFloat {
      get { flashFrame.height + (grouped ? 0 : Gap.row) }
      set {}
    }
    private(set) var flashFrame = CGRect.zero
    init(style: TranscriptTableTextStyle, grouped: Bool = false) {
      (self.style, self.grouped) = (style, grouped)
      super.init(frame: .zero)
      configureAccessibility(isElement: true)
      for lbl in [caption, subject] {
        lbl.isSelectable = false
        lbl.align(.center)
        lbl.configureAccessibility(isElement: false)
      }
      icon.imageScaling = .scaleProportionallyDown
      icon.configureAccessibility(isElement: false)
      centerRow.append(icon)
      centerRow.append(caption, share: 2, hugs: true)
      centerRow.append(subject, share: 1, hugs: true)
      addDecorative([leading, trailing, centerRow])
      (link.title, link.isBordered) = ("", false)
      link.configureAccessibility(isElement: true)
      link.cell?.setAccessibilityElement(false)
      link.setPrimaryAction(target: self, action: #selector(open))
      addSubview(link)
    }
    required init?(coder: NSCoder) { nil }
    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      let next = Shown(id: row.id, version: version, width: width)
      guard let marker = row.activityMarker else { return }
      let changed = shown?.id != next.id || shown?.version != version
      if changed {
        link.cancelPress()
        self.row = marker
        observer.reset()
      }
      let resized = shown?.width != width
      shown = next
      refresh(changed: changed, resized: resized)
      showCurrentFlash(grouped: grouped)
    }
    override func attachmentChanged() {
      observer.reset()
      if isAttachedToWindow { refresh() }
    }
    private enum Destination: Equatable {
      case plain, dropped, plan, task(String), child(String)
      static func current(_ act: Activity, in ctx: TabCtx) -> Self {
        if act.kind == .taskMarker {
          guard let listed = ctx.taskMarkerLinks?.listed(), listed.isShown else { return .plain }
          if TranscriptMarker.isPlanLine(act) { return .plan }
          return TranscriptMarker.task(act).map { listed.contains($0) ? .task($0) : .dropped } ?? .plain
        }
        let acts = ctx.conversationActions
        guard !act.summary.isEmpty, let session = TranscriptMarker.childSession(act),
          acts.openChild != nil || acts.openSession != nil
        else { return .plain }
        return .child(session)
      }
    }
    private func refresh(changed: Bool = false, resized: Bool = false) {
      guard let row, let act = row.activity, let ctx = style.environment.values else { return }
      let next = observer.track(
        when: isAttachedToWindow, { style.environment.values.map { Destination.current(act, in: $0) } ?? .plain },
        onChange: { [weak self] in self?.resizeIfHeightChanged { self?.refresh() } })
      if changed || serial != style.serial || destination != next {
        if destination != next { link.cancelPress() }
        (destination, serial) = (next, style.serial)
        render(act, row: row, ctx: ctx)
      } else if !resized { return }
      place(ctx)
    }
    private func render(_ act: Activity, row: Row, ctx: TabCtx) {
      let (font, primary) = (ctx.font(.callout), ThemeColor.primary.resolve(in: ctx))
      let tint = TranscriptMarker.waitsForReader(act) ? Theme.brandAccent : Theme.secondary
      let text = MutAttrStr(attributedString: .styled(act.title, font: font, color: tint.resolve(in: ctx)))
      if destination == .plain && !act.summary.isEmpty { text.add(" " + act.summary, font: font, color: primary) }
      (caption.attributedText, caption.isHidden, subject.font) = (text, destination == .plan, font)
      (subject.value, subject.isHidden) = (destination == .plan ? act.title : act.summary, destination == .plain)
      let (droppedTip, linked) = (
        destination == .dropped ? TranscriptMarker.droppedNote(act) : nil,
        destination != .plain && destination != .dropped)
      subject.setToolTip(droppedTip)
      subject.textColor = linked ? Theme.link.resolve(in: ctx) : primary
      icon.showSymbol(act.kind.systemImage, pointSize: font.pointSize)
      let prefix = act.kind == .taskMarker ? "task-marker" : "subagent-marker"
      configureAccessibility(id: "\(prefix)-\(row.id)", label: row.text, role: linked ? .group : .staticText)
      setAccessibilityHelpOptional(droppedTip)
      (link.isHidden, link.isEnabled) = (!linked, linked && ctx.isEnabled)
      link.identify(linked ? "\(prefix)-open-\(row.id)" : nil)
      link.setAccessibilityLabelOptional(linked ? subject.value : nil)
      let tip: String? = switch destination {
      case .plan: ctx.localized("Show the tasks")
      case .task: ctx.localized("Show \(act.summary) in Tasks")
      case .child: ctx.localized("Open \(act.summary)")
      case .dropped, .plain: nil
      }
      link.setToolTip(tip)
      link.setAccessibilityHelpOptional(tip)
    }
    @objc private func open() {
      guard link.isEnabled, let act = row?.activity, let ctx = style.environment.values,
        ctx.isEnabled, destination == .current(act, in: ctx)
      else { return }
      switch destination {
      case .plan: ctx.taskMarkerLinks?.open(nil)
      case .task(let id): ctx.taskMarkerLinks?.open(id)
      case .child(let id): (ctx.conversationActions.openChild ?? ctx.conversationActions.openSession)?(id)
      case .plain, .dropped: break
      }
    }
    private func place(_ ctx: TabCtx) {
      guard let shown else { return }
      let col = style.toolCardMetrics(width: shown.width, grouped: grouped)
      let (width, scale) = (col.columnWidth, max(1, ctx.displayScale))
      centerRow.applyLayoutDirection(ctx.layoutDirection)
      let fit = centerRow.preferredSize(in: .init(width: width))
      let (span, height) = (min(width, ceil(fit.width)), ceil(fit.height))
      centerRow.frame = cgRect(col.columnX + (width - span) / 2, 0, span, height)
      centerRow.layoutNow()
      link.frame = centerRow.convert(subject.frame, to: self)
      let ruleW = max(0, (width - span) / 2 - (min(Gap.medium, width / 10) + min(Gap.small, width / 10)))
      let ruleY = floor(height * scale / 2) / scale
      leading.frame = cgRect(col.columnX, ruleY, ruleW, 1 / scale)
      trailing.frame = leading.frame.offsetBy(dx: width - ruleW, dy: 0)
      flashFrame = cgRect(col.columnX, 0, width, height)
      flashView?.frame = flashFrame
    }
  }
  final class MacAnsweredDecisionCell: TranscriptNativeCellView, TranscriptFlashRow {
    let style: TranscriptTableTextStyle
    private let folds: TranscriptTableFolds
    private let card = NativeStack(.vertical, spacing: Gap.small, insets: .init(Gap.medium))
    private let planSlot = NativeSlot()
    private lazy var planButton: MacPressButton = {
      let btn = makeMacPressButton(bordered: false, target: self, action: #selector(togglePlan))
      (btn.alignment, btn.imageHugsTitle, btn.font) = (.left, true, .preferredFont(forTextStyle: .body))
      btn.setAccessibilityRole(.disclosureTriangle)
      return btn
    }()
    private var (planKey, planText, planOpen, serial) = ("", nil as String?, false, -1)
    var kind: TranscriptTableCellKind? { .native(.activity) }
    var flashFrame: CGRect { card.frame }
    init(style: TranscriptTableTextStyle, folds: TranscriptTableFolds) {
      (self.style, self.folds) = (style, folds)
      super.init(frame: .zero)
      addSubview(card)
      card.configureAccessibility(role: .group, isElement: true)
      planSlot.sizeDidChange = { [weak self] in self?.resizeIfHeightChanged { self?.place() } }
    }
    required init?(coder: NSCoder) { nil }
    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      guard let entry = row.answeredDecision, let act = entry.activity, let ctx = style.environment.values else { return }
      let next = Shown(id: row.id, version: version, width: width)
      let (restyle, nextKey) = (serial != style.serial, "answered-plan-\(entry.id)")
      let wantOpen = folds.isExpanded(nextKey, isLive: false)
      guard shown != next || restyle || (planText != nil && planOpen != wantOpen) else { return }
      if shown?.id != next.id || shown?.version != version || restyle {
        card.applyCardSurface(in: ctx)
        card.identify("answered-decision-\(entry.id)")
        var views: [NativeView] = [AnsweredDecisionRow(row: entry, activity: act).makeHeader(in: ctx)]
        (planKey, planText) = (nextKey, nil)
        for detail in act.details {
          if detail.id == "plan" {
            planText = detail.text
            (planButton.title, planButton.isEnabled) = (detail.title, ctx.isEnabled)
            planButton.configureAccessibility(id: planKey, label: detail.title)
            syncPlan(ctx)
            views.append(contentsOf: [planButton, planSlot])
          } else {
            views.append(contentLabel(detail.title, font: ctx.font(.caption1), color: .secondaryText))
            let tagged = detail.id.hasPrefix("question-") && AnswerSessionTag.splitSubmitted(detail.text).contains {
              if case .session = $0 { true } else { false }
            }
            views.append(
              tagged
                ? SubmittedAnswerText(values: [detail.text]).makeView(in: ctx)
                : contentLabel(detail.text, font: ctx.font(.callout), selectable: true))
          }
        }
        card.setViews(views)
      } else if planText != nil && planOpen != wantOpen { syncPlan(ctx) }
      (serial, shown) = (style.serial, next)
      place()
      showFlash(ctx.transcriptFocus?.flashedRowID)
    }
    private func syncPlan(_ ctx: TabCtx) {
      planOpen = folds.isExpanded(planKey, isLive: false)
      planButton.image = NativeImage.symbol(planOpen ? "chevron.down" : "chevron.right", pointSize: 10, weight: .semibold)
      planButton.setAccessibilityExpandedState(planOpen)
      planSlot.isHidden = !planOpen
      planSlot.content = planOpen ? planText.map { MarkdownView($0).makeView(in: ctx) } : nil
    }
    @objc private func togglePlan() {
      guard let ctx = style.environment.values else { return }
      folds.setExpanded(!folds.isExpanded(planKey, isLive: false), for: planKey)
      syncPlan(ctx)
      resizeIfHeightChanged { place() }
    }
    private func place() {
      guard let shown else { return }
      let col = style.metrics(width: shown.width)
      idealHeight = card.fitAndLayout(x: col.columnX, width: col.columnWidth) + Gap.row
    }
  }
  final class MacWorkedProse: TranscriptFlippedView, MacMarkdownLinkOwner {
    let source: String
    let style: MessageTextStyle
    let openURL: ((URL) -> Void)?
    private var (paragraphs, lastWidth, height) = (
      [] as [(field: MacMarkdownLinkField, gap: CGFloat)], nil as CGFloat?, CGFloat(0))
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
      (self.source, style, openURL) = (source, palette.style, { [weak environment] in environment?.openLink($0) })
      super.init(frame: .zero)
      let (builder, para) = (MessageTextBuilder(palette: palette), NSMutableParagraphStyle())
      (para.lineBreakMode, para.minimumLineHeight, para.maximumLineHeight) = (
        .byWordWrapping, ramp.bodyLineHeight, ramp.bodyLineHeight)
      for (idx, text) in texts.enumerated() {
        let attr = MutAttrStr(attributedString: builder.inline(text, size: ramp.body, color: palette.secondary))
        attr.addAttribute(.paragraphStyle, value: para, range: nsRange(0, attr.length))
        for link in MessageTextDocument.links(in: attr) {
          attr.addAttributes([.foregroundColor: palette.link, .underlineStyle: singleUnderline], range: link.range)
        }
        let field = MacMarkdownLinkField(wrappingLabelWithString: "")
        (field.linkOwner, field.isSelectable, field.allowsEditingTextAttributes) = (self, true, true)
        (field.lineBreakMode, field.maximumNumberOfLines, field.attributedStringValue) = (.byWordWrapping, 0, attr)
        addSubview(field)
        paragraphs.append((field, ramp.spacing(above: blocks[idx], after: idx > 0 ? blocks[idx - 1] : nil)))
      }
    }
    required init?(coder: NSCoder) { nil }
    func place(width: CGFloat, top: CGFloat) -> CGFloat {
      if lastWidth != width {
        (lastWidth, height) = (width, 0)
        for (field, gap) in paragraphs {
          let ins = field.alignmentRectInsets
          let span = width + ins.left + ins.right
          height = field.stackFrame(-ins.left, height + gap, span, RoutingText.height(field, width: span))
        }
        height = ceil(height)
      }
      frame = cgRect(Gap.section, top, width, height)
      return height
    }
  }
  final class MacMessageAnnotation: TranscriptFlippedView, TranscriptTableAccessorySurface {
    private let style: TextStyle
    private let (wrapWatcher, root, detailsSlot) = (TranscriptCodeWrapWatcher(), NativeSlot(), NativeSlot())
    private lazy var toggle: MacPressButton = {
      let btn = makeMacPressButton(bordered: false, target: self, action: #selector(disclose))
      (btn.alignment, btn.imageHugsTitle) = (.left, true)
      return btn
    }()
    private var (details, key, rowID, offeredWidth, serial, rtl) = (
      nil as MacToolRawSections?, nil as String?, "", CGFloat(0), -1, false)
    private(set) var accessory: TranscriptTableAccessory?
    private(set) var idealSize = CGSize.zero
    override var intrinsicContentSize: CGSize { idealSize }
    var (onToggle, sizeChanged) = (nil as (@MainActor () -> Void)?, nil as (() -> Void)?)
    init(style: TranscriptTableTextStyle) {
      self.style = style
      super.init(frame: .zero)
      addSubview(root)
    }
    required init?(coder: NSCoder) { nil }
    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      let changed = self.accessory != accessory || self.rowID != rowID || serial != style.serial
      let (prevKey, ctx) = (key, style.environment.values ?? TabCtx())
      let open: Bool
      switch accessory {
      case .designSubject: (key, open) = (nil, false)
      case .unsupported(let act):
        let next = "unsupported-\(rowID)-\(act.title)"
        key = next
        let choice = ctx.transcriptDisclosures.map { $0.isOpen(next) } ?? (prevKey == next && details != nil)
        open = choice && !act.details.isEmpty
      default: return
      }
      if prevKey != key {
        toggle.cancelPress()
        (details, detailsSlot.content, detailsSlot.isHidden) = (nil, nil, true)
      }
      (self.accessory, self.rowID, serial, offeredWidth, rtl) = (
        accessory, rowID, style.serial, max(0, width), ctx.isRightToLeft)
      if changed || open != (details != nil) { configure(ctx, expanded: open) }
      place(direction: ctx.layoutDirection)
    }
    private func configure(_ ctx: TabCtx, expanded: Bool) {
      switch accessory {
      case .designSubject(let req): root.content = DesignRequestSubject(request: req).makeView(in: ctx)
      case .unsupported(let act):
        let canExpand = !act.details.isEmpty
        let sym = canExpand ? TranscriptChevron.symbol(expanded: expanded, rtl: rtl) : "eye.slash"
        (toggle.title, toggle.font, toggle.contentTintColor, toggle.isEnabled) = (
          UnsupportedContentView.title(act.title), ctx.font(.footnote), .secondaryLabel, ctx.isEnabled && canExpand)
        toggle.image = NativeImage.symbol(sym, pointSize: ctx.font(.caption2).pointSize, weight: .semibold)
        toggle.configureAccessibility(
          id: "unsupported-content-\(rowID)", label: toggle.title,
          value: canExpand ? ctx.localized(expanded ? "Expanded" : "Collapsed") : "")
        toggle.setAccessibilityExpanded(expanded)
        if expanded {
          let view = details ?? MacToolRawSections()
          details = view
          view.show(act.details, row: rowID, style: MacToolDetailStyle(style: style))
          (detailsSlot.content, detailsSlot.isHidden) = (view, false)
          wrapWatcher.watch(details: act.details, in: style.environment) { [weak self] in
            if let self, details != nil { refresh(expanded: true) }
          }
        } else { (details, detailsSlot.content, detailsSlot.isHidden) = (nil, nil, true) }
        root.content = NativeStack(.vertical, spacing: Gap.small, views: [toggle, detailsSlot])
      default: return
      }
    }
    @objc private func disclose() {
      guard toggle.isEnabled, let key else { return }
      let (open, store) = (details == nil, style.environment.values?.transcriptDisclosures)
      store?.setOpen(open, for: key)
      refresh(expanded: open)
      store?.changed()
    }
    private func refresh(expanded: Bool) {
      guard let ctx = style.environment.values else { return }
      let prev = idealSize
      configure(ctx, expanded: expanded)
      place(direction: ctx.layoutDirection)
      if prev != idealSize { sizeChanged?() }
    }
    private func place(direction: InterfaceDirection) {
      root.applyLayoutDirection(direction)
      let fit = root.preferredSize(in: .init(width: offeredWidth))
      idealSize = cgSize(details == nil ? min(offeredWidth, ceil(fit.width)) : offeredWidth, ceil(fit.height))
      root.frame = CGRect(origin: .zero, size: idealSize)
      root.layoutNow()
      requestLayout()
    }
    override func layout() {
      super.layout()
      root.frame = cgRect(rtl ? max(0, bounds.width - idealSize.width) : 0, 0, idealSize.width, idealSize.height)
    }
  }
#endif
