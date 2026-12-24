#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

  /// Displays a TextKit drawing or live text alongside the gutter, prompt band and hover actions.
  /// ``CLITextDocument`` supplies the settled block’s height after one layout per width.
  final class TranscriptTableCLICell: NSView, TranscriptTableCell {
    private(set) var shown: TranscriptTableShown?
    private(set) var kind: TranscriptTableCellKind?
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?

    let style: TranscriptTableCLIStyle
    /// The tool work the reader opened, shared by the table's cells.
    let expansions: CLIWorkExpansions
    private var styleSerial = -1
    private var contentSerial = -1
    /// The row shown, to show again once the reader opens or closes its work.
    private(set) var shownRow: TranscriptTableRow?
    private(set) var block: TranscriptTableCLIText?
    private(set) var document: CLITextDocument?
    /// The text, drawn or live.
    private(set) var run: TranscriptTableTextRun?
    let band = TranscriptTableCLIFillView()
    let decorations = TranscriptTableCLIDecorationsView()
    private let marker = TranscriptTableCLIDecorationsView()
    var cluster: TranscriptTableCLIClusterView?
    /// The tables wider than the text, each in a copy that scrolls sideways over its rows, and
    /// the document they were made for.
    var overflowViews: [MessageTextOverflowView] = []
    weak var overflowsDocument: CLITextDocument?
    /// Tool work's region elements, and the document they were made for.
    var workElements: (document: CLITextDocument?, elements: [TranscriptTableCLIRegionElement]) =
      (nil, [])
    /// The text's frame and the column's trailing edge, where the actions sit.
    private(set) var textFrame = CGRect.zero
    private(set) var actionsTrailing: CGFloat = 0
    private var height: CGFloat = 0
    var isHovered = false
    var hoverArea: NSTrackingArea?

    init(style: TranscriptTableCLIStyle, expansions: CLIWorkExpansions = CLIWorkExpansions()) {
      self.style = style
      self.expansions = expansions
      super.init(frame: .zero)
      band.isHidden = true
      addSubview(band)
      addSubview(decorations)
      addSubview(marker)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    // MARK: Showing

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
      shown = next
      shownRow = row
      kind = .cliText(row.kind)
      styleSerial = style.serial
      contentSerial = style.contentSerial
      self.block = block
      self.document = document
      if let context = style.prewarmContext(width: column.width) {
        // The texts after this one lay out (and draw) ahead at this width.
        CLITextPrewarm.shared.note(context)
      }
      adopt(document)
      let openURL = (style.environment.values?.openURL).map { open in
        { @MainActor (url: URL) in open(url) }
      }
      run?.setOpenURL(openURL)
      let previous = height
      height = layOut(block, document: document, column: column, width: width)
      identify(block)
      refreshActions()
      if isRestyle, abs(previous - height) >= 0.5 { idealSizeChanged?(self) }
    }

    /// Keeps the same glyphs, hit regions and live selection while unwrapped text still fits.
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

    /// Shows `document` as its drawing when one is kept or it is short enough to draw now, else
    /// as a live view while the prewarm draws it. A run already showing it stays.
    private func adopt(_ document: CLITextDocument) {
      let raster = style.raster(for: document)
      if let run, run.document === document.text {
        if run.keeps(raster, width: document.width, style: style.textStyle) { return }
      }
      run?.release()
      run = makeRun(document, raster: raster)
    }

    /// A new run for `document`: its raster (drawn now when the text is short), else a live
    /// view, drawn ahead for next time.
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
        addSubview(view, positioned: .below, relativeTo: decorations)
        return .raster(view)
      }
      if style.drawsAhead, let rasterStyle = style.rasterStyle {
        MessageTextPrewarm.shared.draw(
          document.text, width: document.width, scale: scale, style: rasterStyle)
      }
      let view = MessageTextViews.shared.checkOut(document.text)
      addSubview(view, positioned: .below, relativeTo: decorations)
      return .live(view)
    }

    /// Whether the text shows live while texts draw ahead, or let its bitmap go: its drawing
    /// may have arrived since.
    private var awaitsRaster: Bool {
      guard style.drawsAhead, let run else { return false }
      switch run {
      case .live: return true
      case .raster(let view): return view.isReleased
      case .block: return false
      }
    }

    /// Hands the text view back for the next cell that shows its document.
    func releaseContent() {
      run?.release()
      run = nil
      removeOverflows()
      shown = nil
      shownRow = nil
      block = nil
      document = nil
      cluster?.isHidden = true
    }

    var idealHeight: CGFloat { height }

    /// Its height is the text's, known at show: nothing reports later.
    func settle() {}

    // MARK: Layout

    /// Places the text, its marker, decorations and band; returns the row's height.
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

    /// The identifiers and labels the CLI views give the block.
    private func identify(_ block: TranscriptTableCLIText) {
      guard let message = block.message else {
        setAccessibilityElement(false)
        setAccessibilityIdentifier(nil)
        setAccessibilityLabel(nil)
        return
      }
      setAccessibilityElement(true)
      setAccessibilityIdentifier("message-\(message.id)")
      switch block.kind {
      case .prompt:
        setAccessibilityLabel(
          block.decoration.showsAvatar ? "\(message.author ?? "Someone") said" : "You said")
      case .answer:
        setAccessibilityLabel(nil)
        run?.view.setAccessibilityIdentifier("message-text-\(message.id)")
      case .footer, .work:
        setAccessibilityLabel(nil)
      }
    }

    /// The reader opened or closed `id`'s work, or collapsed its group: shown again, at its
    /// new height.
    func toggle(_ id: String, collapsing: Bool = false) {
      guard let row = shownRow, let shown else { return }
      if collapsing { expansions.toggleCollapsed(id) } else { expansions.toggle(id) }
      let previous = height
      self.shown = nil
      show(row, version: shown.version, width: shown.width)
      if abs(previous - height) >= 0.5 { idealSizeChanged?(self) }
    }

    // MARK: Drawings

    /// Lets the drawn text's bitmap go once the cell leaves the table: the rasters' cache keeps
    /// it under its memory budget, and showing the cell again takes it back.
    func releaseBitmaps() {
      if case .raster(let view)? = run { view.releaseBitmap() }
    }

    /// Takes the drawn text's bitmap back from the rasters' cache.
    /// - Returns: Whether the text shows its drawing again.
    private func takeBitmapBack() -> Bool {
      guard case .raster(let view)? = run else { return false }
      guard view.isReleased else { return true }
      guard let raster = MessageTextRasters.shared.raster(for: view.key) else { return false }
      view.show(raster)
      return true
    }

    /// `block`'s height at `width`, as a cell shows it, from its built document: a row far from
    /// view is measured with no views. `nil` before the style is known.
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

  // MARK: - TranscriptTableCLICellChrome

  /// A CLI text cell's chrome: the message's actions that hover reveals in the CLI's floating
  /// cluster (``CLIActionCluster``), and its context menu.
  extension TranscriptTableCLICell {
    /// Builds the cluster once it first shows, and places or hides it: centered on the block's
    /// top edge at the column's trailing side, so it never moves the text.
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
      // One area that follows the visible rect, so scrolling rebuilds nothing.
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

    /// The message's actions, then Copy Message ID; in tool work, the actions of the line under
    /// the pointer, else the group's.
    override func menu(for event: NSEvent) -> NSMenu? {
      if block?.kind == .work { return workMenu(at: convert(event.locationInWindow, from: nil)) }
      guard let message = block?.message, let values = style.environment.values else {
        return nil
      }
      let menu = NSMenu()
      menu.autoenablesItems = false
      let items = MessageActionItem.items(
        for: message, actions: values.conversationActions, copy: values.copyWithConfirmation)
      for item in items {
        menu.addItem(
          menuItem(item.menuTitle, enabled: item.unavailableReason == nil, perform: item.perform))
      }
      menu.addItem(.separator())
      let id = message.id
      let copy = values.copyWithConfirmation
      menu.addItem(
        menuItem("Copy Message ID", enabled: true) { copy(id, confirmation: "Message ID copied") })
      return menu
    }

    private func menuItem(
      _ title: String, enabled: Bool, perform: @escaping @MainActor () -> Void
    ) -> NSMenuItem {
      let item = NSMenuItem(title: title, action: #selector(runMenuItem(_:)), keyEquivalent: "")
      item.target = self
      item.isEnabled = enabled
      item.representedObject = TranscriptMenuAction(perform)
      return item
    }

    @objc private func runMenuItem(_ item: NSMenuItem) {
      (item.representedObject as? TranscriptMenuAction)?.perform()
    }

    // MARK: Tool work

    /// The id of the innermost region of tool work under `point`, in the cell's coordinates.
    func workRegion(at point: CGPoint) -> String? {
      guard block?.kind == .work, let document else { return nil }
      let local = CGPoint(x: point.x - textFrame.minX, y: point.y - textFrame.minY)
      // Inner regions come first: a line before its cell.
      for case .region(let rect, let id) in document.decorations where rect.contains(local) {
        return id
      }
      return nil
    }

    /// What "… +N lines" under `point` opens, if one is there.
    private func moreAction(at point: CGPoint) -> String? {
      guard let id = workRegion(at: point), id.hasPrefix(CLITextDecoration.morePrefix) else {
        return nil
      }
      return String(id.dropFirst(CLITextDecoration.morePrefix.count))
    }

    /// "… +N lines" takes the click, not the text under it.
    override func hitTest(_ point: NSPoint) -> NSView? {
      // AppKit declares `superview` unowned(unsafe); it is only read here.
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

    /// A tool line's Show output, Copy input and Copy output, an activity's Show details and
    /// Copy, or the group's Collapse work.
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
        case .activity(let row):
          actions = activityActions(row, isOpen: isOpen)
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
      let menu = NSMenu()
      menu.autoenablesItems = false
      for action in actions {
        menu.addItem(menuItem(action.title, enabled: true, perform: action.perform))
      }
      return menu
    }

    /// Show details, a sub-agent's Open and Copy, as ``CLIActivityLine`` offers them.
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

  /// The CLI's floating action cluster in AppKit: a message's buttons and timestamp
  /// (``TranscriptMessageActionsView``) on a small rounded surface with a hairline border.
  final class TranscriptTableCLIClusterView: NSView {
    let actions = TranscriptMessageActionsView()
    private var fill = NSColor.clear
    private var border = NSColor.clear

    /// The space beside the buttons, as the cluster pads them.
    static let padding = Theme.Spacing.extraSmall
    static let radius: CGFloat = 6

    init() {
      super.init(frame: .zero)
      wantsLayer = true
      addSubview(actions)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override var wantsUpdateLayer: Bool { true }

    func show(
      _ items: [MessageActionItem], timestamp: Date?, fill: NSColor, border: NSColor
    ) {
      actions.show(items, timestamp: timestamp)
      actions.frame.origin = CGPoint(x: Self.padding, y: 0)
      setFrameSize(
        NSSize(width: actions.frame.width + 2 * Self.padding, height: actions.frame.height))
      if fill != self.fill || border != self.border {
        self.fill = fill
        self.border = border
        needsDisplay = true
      }
    }

    override func updateLayer() {
      guard let layer else { return }
      layer.backgroundColor = fill.cgColor
      layer.borderColor = border.cgColor
      layer.borderWidth = 1
      layer.cornerRadius = Self.radius
    }
  }

  // MARK: - TranscriptTableCLIOverflow

  extension TranscriptTableCLICell {
    /// Gives each wide table in `document` a horizontal scroller and removes stale copies.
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

    /// A copy of a wide table's rows and their rules, over the text's unseen rows.
    private func makeOverflow(_ overflow: CLITextOverflow, palette: MessageTextPalette)
      -> MessageTextOverflowView
    {
      let view = MessageTextOverflowView(
        text: overflow.text, palette: palette, trailingPadding: 0,
        minimumWidth: overflow.contentWidth)
      let rules = TranscriptTableCLIDecorationsView()
      rules.frame = CGRect(
        x: 0, y: 0, width: view.contentWidth, height: overflow.frame.height)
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
