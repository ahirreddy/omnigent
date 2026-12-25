#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

  final class TranscriptTableCLICell: TranscriptNativeCellView, TranscriptTableCell {
    private(set) var shown: TranscriptTableShown?
    private(set) var kind: TranscriptTableCellKind?
    let style: TranscriptTableCLIStyle
    let expansions: CLIWorkExpansions
    private var styleSerial = -1
    private var contentSerial = -1
    private(set) var shownRow: TranscriptTableRow?
    private(set) var block: TranscriptTableCLIText?
    private(set) var document: CLITextDocument?
    private(set) var run: TranscriptTableTextRun?
    let band = TranscriptTableCLIFillView()
    let decorations = TranscriptTableCLIDecorationsView()
    private let marker = TranscriptTableCLIDecorationsView()
    var cluster: TranscriptTableCLIClusterView?
    var overflowViews: [MessageTextOverflowView] = []
    weak var overflowsDocument: CLITextDocument?
    var workElements: (document: CLITextDocument?, elements: [TranscriptTableCLIRegionElement]) =
      (nil, [])
    private(set) var textFrame = CGRect.zero
    private(set) var actionsTrailing: CGFloat = 0
    var isHovered = false
    var hoverArea: NSTrackingArea?
    init(style: TranscriptTableCLIStyle, expansions: CLIWorkExpansions = CLIWorkExpansions()) {
      (self.style, self.expansions) = (style, expansions)
      super.init(frame: .zero)
      band.isHidden = true
      addSubview(band)
      addSubview(decorations)
      addSubview(marker)
      configureAccessibility(role: .group, isElement: true)
    }
    required init?(coder: NSCoder) { nil }
    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      guard next != shown || styleSerial != style.serial || awaitsRaster else { return }
      if next == shown, styleSerial == style.serial, takeBitmapBack() { return }
      let isRestyle = next == shown
      let column = style.column(width: width)
      guard let palette = style.text?.palette,
        let block = TranscriptTableCLIText.make(
          row, rendering: style.rendering, palette: palette, expansions: expansions),
        let document = document(for: block, shown: next, width: column.width)
      else {
        releaseContent()
        return
      }
      (shown, shownRow, kind, styleSerial, contentSerial, self.block, self.document) = (
        next, row, .cliText(row.kind), style.serial, style.contentSerial, block, document
      )
      if let context = style.prewarmContext(width: column.width) {
        CLITextPrewarm.shared.note(context)
      }
      adopt(document)
      let openURL: (@MainActor (URL) -> Void)?
      if let open = style.environment.values?.openURL {
        openURL = { url in open(url) }
      } else {
        openURL = nil
      }
      run?.setOpenURL(openURL)
      let previous = idealHeight
      idealHeight = layOut(block, document: document, column: column, width: width)
      identify(block)
      refreshActions()
      if isRestyle, abs(previous - idealHeight) >= 0.5 { notifyRowSizeChanged() }
    }
    private func document(
      for block: TranscriptTableCLIText, shown next: TranscriptTableShown, width: CGFloat
    ) -> CLITextDocument? {
      if next.id == shown?.id, next.version == shown?.version, contentSerial == style.contentSerial,
        block.spec == self.block?.spec, let document, let minimum = document.unwrappedWidth,
        width >= minimum
      {
        return document
      }
      return style.document(for: block.spec, width: width)
    }
    private func adopt(_ document: CLITextDocument) {
      let raster = style.raster(for: document)
      if let run, run.document === document.text {
        if run.keeps(raster, width: document.width, style: style.textStyle) { return }
      }
      run?.release()
      run = makeRun(document, raster: raster)
    }
    private func makeRun(_ document: CLITextDocument, raster: MessageTextRaster?)
      -> TranscriptTableTextRun
    {
      var raster = raster
      let scale = style.textStyle.scale
      if raster == nil, style.drawsAhead, let rasterStyle = style.rasterStyle,
        document.text.text.length < TranscriptTableTextCell.drawsNowBelow
      {
        let drawn = MessageTextRaster.make(
          document.text.run, width: document.width, scale: scale, style: rasterStyle)
        MessageTextRasters.shared.store(
          drawn,
          for: MessageTextRasterKey(
            document: document.text.serial, width: document.width, scale: scale))
        raster = drawn
      }
      if let raster {
        let view = MessageTextRasterView(document: document.text, raster: raster)
        insert(view, below: decorations)
        return .raster(view)
      }
      if style.drawsAhead, let rasterStyle = style.rasterStyle {
        MessageTextPrewarm.shared.draw(
          document.text, width: document.width, scale: scale, style: rasterStyle)
      }
      let view = MessageTextViews.shared.checkOut(document.text)
      insert(view, below: decorations)
      return .live(view)
    }
    private var awaitsRaster: Bool {
      guard style.drawsAhead, let run else { return false }
      switch run {
      case .live: return true
      case .raster(let view): return view.isReleased
      case .block: return false
      }
    }
    func releaseContent() {
      run?.release()
      run = nil
      removeOverflows()
      (shown, shownRow, block, document) = (nil, nil, nil, nil)
      cluster?.isHidden = true
    }
    private func layOut(
      _ block: TranscriptTableCLIText, document: CLITextDocument,
      column: TranscriptTableCLIColumn, width: CGFloat
    ) -> CGFloat {
      let cli = style.text?.palette ?? .fallback
      let lineHeight = style.text?.metrics.lineHeight ?? 16
      let top: CGFloat = block.kind == .prompt ? CLIMetrics.bandPadding : 0
      textFrame = CGRect(x: column.leading, y: top, width: column.width, height: document.height)
      run?.view.frame = textFrame
      decorations.frame = textFrame
      decorations.show(document.decorations, style: style)
      placeOverflows(document)
      actionsTrailing = column.leading + column.width
      let character = (style.text?.points ?? 13) * CLIFontSize.characterRatio
      let markerWidth = character * CGFloat(CLIMetrics.markerColumns)
      marker.frame = CGRect(
        x: column.leading - markerWidth, y: top, width: markerWidth, height: document.height)
      switch block.kind {
      case .answer:
        band.isHidden = true
        marker.show(
          [
            .markers(
              CLIBullet.glyph, CGRect(x: 0, y: 0, width: markerWidth, height: lineHeight),
              cli.bullet)
          ],
          style: style)
        return (document.height + CLIMetrics.blockGap).rounded(.up)
      case .prompt:
        let bandHeight = document.height + 2 * CLIMetrics.bandPadding
        band.frame = CGRect(x: 0, y: 0, width: width, height: bandHeight)
        band.color = cli.band.platformColor
        band.isHidden = false
        marker.show(
          [
            .markers(
              "\u{203A}", CGRect(x: 0, y: 0, width: markerWidth, height: lineHeight), cli.prompt)
          ],
          style: style)
        return (bandHeight + CLIMetrics.blockGap).rounded(.up)
      case .footer, .work:
        band.isHidden = true
        marker.show([], style: style)
        return (document.height + CLIMetrics.blockGap).rounded(.up)
      }
    }
    private func identify(_ block: TranscriptTableCLIText) {
      guard let message = block.message else {
        configureAccessibility(isElement: false)
        identify(nil)
        setAccessibilityLabelOptional(nil)
        return
      }
      configureAccessibility(id: "message-\(message.id)", isElement: true)
      switch block.kind {
      case .prompt:
        setAccessibilityLabelOptional(
          block.decoration.showsAvatar ? "\(message.author ?? "Someone") said" : "You said")
      case .answer:
        setAccessibilityLabelOptional(nil)
        run?.view.identify("message-text-\(message.id)")
      case .footer, .work: setAccessibilityLabelOptional(nil)
      }
    }
    func toggle(_ id: String, collapsing: Bool = false) {
      guard let row = shownRow, let shown else { return }
      if collapsing { expansions.toggleCollapsed(id) } else { expansions.toggle(id) }
      let previous = idealHeight
      self.shown = nil
      show(row, version: shown.version, width: shown.width)
      if abs(previous - idealHeight) >= 0.5 { notifyRowSizeChanged() }
    }
    func releaseBitmaps() {
      if case .raster(let view)? = run { view.releaseBitmap() }
    }
    private func takeBitmapBack() -> Bool {
      guard case .raster(let view)? = run else { return false }
      guard view.isReleased else { return true }
      guard let raster = MessageTextRasters.shared.raster(for: view.key) else { return false }
      view.show(raster)
      return true
    }
    static func measuredHeight(
      of block: TranscriptTableCLIText, style: TranscriptTableCLIStyle, width: CGFloat
    ) -> CGFloat? {
      let column = style.column(width: width)
      guard let document = style.document(for: block.spec, width: column.width) else {
        return nil
      }
      let bandPadding = block.kind == .prompt ? 2 * CLIMetrics.bandPadding : 0
      return (document.height + bandPadding + CLIMetrics.blockGap).rounded(.up)
    }
  }

  extension TranscriptTableCLICell {
    func refreshActions() {
      guard isHovered, let block, let message = block.message,
        let values = style.environment.values
      else {
        cluster?.isHidden = true
        return
      }
      let view = cluster ?? makeCluster()
      let items = MessageActionItem.items(
        for: message, actions: values.conversationActions, copy: values.copyWithConfirmation)
      let palette = style.text?.palette ?? .fallback
      view.show(
        items, timestamp: block.decoration.timestamp, fill: palette.composerBand.platformColor,
        border: palette.rule.platformColor)
      let size = view.frame.size
      view.frame = CGRect(
        x: actionsTrailing - size.width, y: -(size.height / 2).rounded(), width: size.width,
        height: size.height)
      view.isHidden = false
    }
    private func makeCluster() -> TranscriptTableCLIClusterView {
      let view = TranscriptTableCLIClusterView()
      addSubview(view)
      cluster = view
      return view
    }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      guard hoverArea == nil else { return }
      let area = NSTrackingArea(
        rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
        owner: self)
      addTrackingArea(area)
      hoverArea = area
    }
    override func mouseEntered(with event: NSEvent) {
      isHovered = true
      refreshActions()
    }
    override func mouseExited(with event: NSEvent) {
      isHovered = false
      refreshActions()
    }
    override func menu(for event: NSEvent) -> NSMenu? {
      if block?.kind == .work { return workMenu(at: convert(event.locationInWindow, from: nil)) }
      guard let message = block?.message, let values = style.environment.values else { return nil }
      let copy = values.copyWithConfirmation
      let id = message.id
      let items = MessageActionItem.items(
        for: message, actions: values.conversationActions, copy: copy
      ).map {
        NativeMenuItem(
          title: $0.menuTitle, isEnabled: $0.unavailableReason == nil, perform: $0.perform)
      }
      return NativeMenu.makeNSMenu(
        items + [
          NativeMenuItem(title: "Copy Message ID", separatorBefore: true) {
            copy(id, confirmation: "Message ID copied")
          }
        ])
    }
    func workRegion(at point: CGPoint) -> String? {
      guard block?.kind == .work, let document else { return nil }
      let local = CGPoint(x: point.x - textFrame.minX, y: point.y - textFrame.minY)
      for case .region(let rect, let id) in document.decorations where rect.contains(local) {
        return id
      }
      return nil
    }
    private func moreAction(at point: CGPoint) -> String? {
      guard let id = workRegion(at: point), id.hasPrefix(CLITextDecoration.morePrefix) else {
        return nil
      }
      return String(id.dropFirst(CLITextDecoration.morePrefix.count))
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
      let local = convert(point, from: unsafe superview)
      if bounds.contains(local), moreAction(at: local) != nil { return self }
      return super.hitTest(point)
    }
    override func mouseDown(with event: NSEvent) {
      guard let action = moreAction(at: convert(event.locationInWindow, from: nil)) else {
        super.mouseDown(with: event)
        return
      }
      toggle(action)
    }
    private func workMenu(at point: CGPoint) -> NSMenu? {
      guard let block else { return nil }
      var actions: [CLIAction] = []
      if let id = workRegion(at: point), let target = block.work?.targets[id] {
        let isOpen = expansions.isOpen(id)
        switch target {
        case .steps(let steps):
          actions = CLIToolStep.actions(for: steps, isExpanded: isOpen) { [weak self] in
            self?.toggle(id)
          }
        case .activity(let row): actions = activityActions(row, isOpen: isOpen)
        }
      } else if let group = block.group {
        let isCollapsed = expansions.isCollapsed(group)
        actions = [
          CLIAction(
            title: isCollapsed ? "Expand work" : "Collapse work",
            systemImage: isCollapsed ? "chevron.down" : "chevron.up",
            identifier: "worked-fold-\(group)",
            perform: { [weak self] in self?.toggle(group, collapsing: true) })
        ]
      }
      guard !actions.isEmpty else { return nil }
      return NativeMenu.makeNSMenu(
        actions.map { NativeMenuItem(title: $0.title, perform: $0.perform) })
    }
    private func activityActions(_ row: Row, isOpen: Bool) -> [CLIAction] {
      guard let activity = row.activity else { return [] }
      var actions: [CLIAction] = []
      if CLIWork.detailText(of: activity) != nil {
        let id = row.id
        actions.append(
          CLIAction(
            title: isOpen ? "Hide details" : "Show details",
            systemImage: isOpen ? "chevron.up" : "chevron.down",
            identifier: activity.kind == .reasoning
              ? "reasoning-toggle-\(row.id)" : "system-notice-toggle-\(row.id)",
            perform: { [weak self] in self?.toggle(id) }))
      }
      let routes = style.environment.values?.conversationActions
      if let session = TranscriptMarker.childSession(activity),
        let open = routes?.openChild ?? routes?.openSession
      {
        actions.append(
          CLIAction(
            title: "Open \(activity.summary)", systemImage: "arrow.up.forward.square",
            identifier: "subagent-marker-open-\(row.id)", perform: { open(session) }))
      }
      let links = style.environment.values?.taskMarkerLinks
      if let tasks = TranscriptMarker.tasksAction(activity, rowID: row.id, links: links) {
        actions.append(tasks)
      }
      let copyText = row.text.isEmpty ? activity.summary : row.text
      if !copyText.isEmpty {
        actions.append(
          CLIAction(
            title: "Copy", systemImage: "doc.on.doc", identifier: "activity-copy-\(row.id)",
            perform: { Pasteboard.copy(copyText) }))
      }
      return actions
    }
  }

  final class TranscriptTableCLIClusterView: TranscriptFlippedView {
    let actions = TranscriptMessageActionsView()
    private var fill = NSColor.clear
    private var border = NSColor.clear
    static let padding = Theme.Spacing.extraSmall
    static let radius: CGFloat = 6
    init() {
      super.init(frame: .zero)
      addSubview(actions)
    }
    required init?(coder: NSCoder) { nil }
    func show(
      _ items: [MessageActionItem], timestamp: Date?, fill: NSColor, border: NSColor
    ) {
      actions.show(items, timestamp: timestamp)
      actions.frame.origin = CGPoint(x: Self.padding, y: 0)
      setFrameSize(
        NSSize(width: actions.frame.width + 2 * Self.padding, height: actions.frame.height))
      if fill != self.fill || border != self.border {
        (self.fill, self.border) = (fill, border)
        setSurface(background: fill, border: border, borderWidth: 1, cornerRadius: Self.radius)
      }
    }
  }

  extension TranscriptTableCLICell {
    func placeOverflows(_ document: CLITextDocument) {
      if overflowsDocument !== document {
        removeOverflows()
        overflowViews = document.overflows.map { makeOverflow($0, palette: document.text.palette) }
        overflowsDocument = document
      }
      for (view, overflow) in zip(overflowViews, document.overflows) {
        view.frame = overflow.frame.offsetBy(dx: textFrame.minX, dy: textFrame.minY)
        view.fit()
      }
    }
    private func makeOverflow(_ overflow: CLITextOverflow, palette: MessageTextPalette)
      -> MessageTextOverflowView
    {
      let view = MessageTextOverflowView(
        text: overflow.text, palette: palette, trailingPadding: 0,
        minimumWidth: overflow.contentWidth)
      let rules = TranscriptTableCLIDecorationsView()
      rules.frame = CGRect(x: 0, y: 0, width: view.contentWidth, height: overflow.frame.height)
      rules.show(overflow.rules, style: style)
      view.textView.addSubview(rules)
      addSubview(view, positioned: .above, relativeTo: run?.view)
      return view
    }
    func removeOverflows() {
      for view in overflowViews { view.removeFromSuperview() }
      overflowViews = []
      overflowsDocument = nil
    }
  }
#endif
