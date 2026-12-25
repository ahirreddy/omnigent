#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

  extension TranscriptTableController {
    func clipWillMove(to proposed: NSPoint) -> NSPoint {
      guard !isAdjusting, resizeAnchor == nil, !model.rows.isEmpty, model.width > 0,
        !tableView.isSettingFrameSize
      else { return proposed }
      isAdjusting = true
      defer { isAdjusting = false }
      let deadline = textStyle.isLiveResizing ? 0 : CACurrentMediaTime() + Self.lookaheadBudget
      let height = clipView.bounds.height
      let upward = proposed.y < clipView.bounds.minY
      var origin = proposed
      for _ in 0..<3 {
        let visible = NSRect(x: 0, y: origin.y, width: model.width, height: height)
        let reach = height * Self.lookahead
        let ahead =
          upward
          ? NSRect(x: 0, y: origin.y - reach, width: model.width, height: reach)
          : NSRect(x: 0, y: origin.y + height, width: model.width, height: reach)
        let shown = rowsNeedingMeasure(in: visible)
        let next =
          CACurrentMediaTime() < deadline ? rowsNeedingMeasure(in: ahead, upward: upward) : []
        guard !shown.isEmpty || !next.isEmpty else { break }
        let anchorRow = tableView.row(at: NSPoint(x: 1, y: max(0, origin.y + insets.top)))
        let anchorOffset = anchorRow >= 0 ? origin.y - tableView.rect(ofRow: anchorRow).minY : 0
        var noted = IndexSet()
        for index in shown where measureKeeping(index) { noted.insert(index) }
        for index in next {
          guard CACurrentMediaTime() < deadline else { break }
          if measureAhead(index) { noted.insert(index) }
        }
        guard !noted.isEmpty else { break }
        noteHeightsInPlace(noted)
        guard anchorRow >= 0 else { break }
        origin.y = tableView.rect(ofRow: anchorRow).minY + anchorOffset
      }
      return origin
    }
    @objc func clipBoundsChanged(_ note: Notification) { clipDidMove() }
    func clipDidMove() {
      guard !isAdjusting else { return }
      if parkedHistoryHeight > 0, clipView.bounds.minY + insets.top >= parkedHistoryHeight,
        let header = model.rows.header
      {
        parkedHistoryHeight = 0
        model.markStale([header.id])
      }
      prewarmFromViewport()
      scrollFeed.moved(to: clipView.bounds.minY + insets.top)
      follow.geometryChanged(isNearBottom: isNearBottom)
      checkOlderHistory()
      reportVisibleRows()
      reportFooterViewport()
    }
    func foldChanged() {
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.tableView.enumerateAvailableRowViews { _, row in
            if let cell = self.realizedCell(at: row) { self.scheduleRemeasure(cell) }
          }
        }
      }
    }
    func reportFooterViewport() {
      guard let last = model.rows.indices.last, last < tableView.numberOfRows else {
        tableViewport.setFooter(nil)
        return
      }
      let row = tableView.rect(ofRow: last)
      let visible = NSRect(
        x: 0, y: clipView.bounds.minY + insets.top, width: row.width, height: visibleHeight)
      tableViewport.setFooter(visible.offsetBy(dx: 0, dy: -row.minY))
    }
    func withoutAnimation(_ body: () -> Void) {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0
        context.allowsImplicitAnimation = false
        body()
      }
    }
    @objc func liveScrollStarted(_ note: Notification) {
      cancelJump()
      isLiveScrolling = true
      scrollPhaseChanged()
    }
    @objc func liveScrollEnded(_ note: Notification) {
      isLiveScrolling = false
      scrollPhaseChanged()
    }
    func readerScrolled() {
      cancelJump()
      guard !isLiveScrolling else { return }
      wheelSteps += 1
      let step = wheelSteps
      if !isWheeling {
        isWheeling = true
        scrollPhaseChanged()
      }
      MainRunLoop.perform(after: Self.wheelEnd) { [weak self] in
        MainActor.assumeIsolated {
          guard let self, self.wheelSteps == step, self.isWheeling else { return }
          self.isWheeling = false
          self.scrollPhaseChanged()
        }
      }
    }
    func scrollPhaseChanged() {
      let isScrolling = isLiveScrolling || isWheeling
      textStyle.defersTableFields =
        isScrolling && !isReadByAssistiveClient && !NSWorkspace.shared.isVoiceOverEnabled
      checkGridAtScrollStart = textStyle.defersTableFields
      pauseCursorRects(isScrolling)
      scrollFeed.phaseChanged(isScrolling)
      if follow.scrollPhaseChanged(isUserScrolling: isScrolling) { pinBottom() }
      if isScrolling {
        prefetchGeneration += 1
        prefetchCursor = nil
      } else {
        tableView.enumerateAvailableRowViews { row, _ in
          guard row.numberOfColumns > 0 else { return }
          (row.view(atColumn: 0) as? TranscriptTableTextCell)?.settle()
        }
        schedulePrefetch()
      }
    }
    var contentHeight: CGFloat {
      guard let last = model.rows.indices.last, last < tableView.numberOfRows else { return 0 }
      return tableView.rect(ofRow: last).maxY
    }
    var maximumOffset: CGFloat {
      max(minimumOffset, contentHeight + insets.bottom - clipView.bounds.height)
    }
    func move(to offset: CGFloat, keeping anchor: ReadingAnchor? = nil) {
      if !isAdjusting, abs(offset - clipView.bounds.minY) > clipView.bounds.height {
        let landing = NSRect(
          x: 0, y: offset, width: model.width, height: clipView.bounds.height * 1.5)
        var noted = IndexSet()
        for index in rowsNeedingMeasure(in: landing) where measureKeeping(index) {
          noted.insert(index)
        }
        noteHeightsInPlace(noted)
      }
      let landed =
        anchor.flatMap { anchor in
          model.index(of: anchor.id).map {
            tableView.rect(ofRow: $0).minY + anchor.offset - insets.top
          }
        } ?? offset
      let target = min(max(landed, minimumOffset), maximumOffset)
      clipView.scroll(to: NSPoint(x: clipView.bounds.minX, y: target))
      scrollView.reflectScrolledClipView(clipView)
      follow.geometryChanged(isNearBottom: isNearBottom)
    }
    func readingAnchor(belowHeader: Bool = false) -> ReadingAnchor? {
      guard !model.rows.isEmpty, tableView.numberOfRows == model.rows.count else { return nil }
      let top = clipView.bounds.minY + insets.top
      var row = tableView.row(at: NSPoint(x: 1, y: max(0, top)))
      if belowHeader, row == 0, model.rows.count > 1 { row = 1 }
      guard model.rows.indices.contains(row) else { return nil }
      return ReadingAnchor(id: model.rows[row].id, offset: top - tableView.rect(ofRow: row).minY)
    }
    func restore(_ anchor: ReadingAnchor?, keepsViewport: Bool = false) {
      guard let anchor, let index = model.index(of: anchor.id) else { return }
      let offset = tableView.rect(ofRow: index).minY + anchor.offset - insets.top
      guard abs(offset - clipView.bounds.minY) >= 0.5 else { return }
      probe(
        "transcript top row kept", "\(anchor.id) \(Int(clipView.bounds.minY)) -> \(Int(offset))")
      let wasAdjusting = isAdjusting
      let skipsJumpMeasure =
        follow.isUserScrolling || (keepsViewport && isMeasuredViewport(at: offset))
      if skipsJumpMeasure { isAdjusting = true }
      move(to: offset, keeping: anchor)
      isAdjusting = wasAdjusting
      if skipsJumpMeasure { clipDidMove() }
    }
    private func isMeasuredViewport(at offset: CGFloat) -> Bool {
      let bounds = clipView.bounds
      guard bounds.height > 0 else { return false }
      let rect = NSRect(x: bounds.minX, y: offset, width: model.width, height: bounds.height)
      let shown = tableView.rows(in: rect)
      guard shown.length > 0 else { return false }
      return (shown.location..<NSMaxRange(shown)).allSatisfy {
        model.rows.indices.contains($0) && !model.needsMeasure(at: $0)
      }
    }
    func pinBottom() {
      guard !model.rows.isEmpty else { return }
      cancelJump()
      measureEnd()
      guard abs(clipView.bounds.minY - maximumOffset) >= 0.5 else { return }
      probe("transcript layout scroll", "end, \(follow)")
      move(to: maximumOffset)
    }
    func moveToTop() {
      noteHeightsInPlace(measureSpan(from: 0, step: 1, distance: clipView.bounds.height * 1.5))
      for _ in 0..<3 where clipView.bounds.minY > minimumOffset + 0.5 { move(to: minimumOffset) }
    }
    func measureEnd() {
      noteHeightsInPlace(
        measureSpan(from: model.rows.count - 1, step: -1, distance: clipView.bounds.height * 1.5))
    }
    func jumpToLatest(animated: Bool = false) {
      follow.jumpToLatest()
      guard animated, !model.rows.isEmpty else {
        pinBottom()
        return
      }
      measureEnd()
      jump(
        to: { [weak self] in self?.maximumOffset ?? 0 },
        arrived: { [weak self] in self?.pinBottom() })
    }
    func show(_ id: String, at placement: Placement, animated: Bool = false) {
      needsFraming = false
      guard let index = model.index(of: id) else {
        pendingShow = (id, placement)
        return
      }
      pendingShow = nil
      follow.readEarlier()
      noteHeightsInPlace(
        measureSpan(from: max(0, index - 1), step: 1, distance: visibleHeight * 1.5))
      let target: @MainActor () -> CGFloat = { [weak self] in
        guard let self else { return 0 }
        let rect = tableView.rect(ofRow: model.index(of: id) ?? index)
        return switch placement {
        case .top: rect.minY - insets.top
        case .center: rect.midY - insets.top - visibleHeight / 2
        }
      }
      if animated {
        jump(to: target)
      } else {
        cancelJump()
        move(to: target())
      }
      reportVisibleRows()
    }
    func setInsets(_ edges: ContentInsets) {
      let next = NSEdgeInsets(top: edges.top, left: 0, bottom: edges.bottom, right: 0)
      guard next.top != insets.top || next.bottom != insets.bottom else { return }
      probe("transcript dock inset", "\(insets.bottom) -> \(next.bottom)")
      let grew = next.bottom > insets.bottom
      let anchor = readingAnchor()
      insets = next
      scrollView.contentInsets = next
      if grew, follow.layoutGrew() { pinBottom() } else { restore(anchor) }
      reportFooterViewport()
    }
  }

  extension TranscriptTableController {
    static let keyLine: CGFloat = 40
    func scrolls(for event: NSEvent) -> Bool {
      let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
      guard let key = event.charactersIgnoringModifiers?.utf16.first.map(Int.init) else {
        return false
      }
      let offset = clipView.bounds.minY
      let page = max(Self.keyLine, visibleHeight - Self.keyLine)
      let target: CGFloat
      switch (key, modifiers) {
      case (NSUpArrowFunctionKey, []): target = offset - Self.keyLine
      case (NSDownArrowFunctionKey, []): target = offset + Self.keyLine
      case (NSPageUpFunctionKey, []), (0x20, .shift): target = offset - page
      case (NSPageDownFunctionKey, []), (0x20, []): target = offset + page
      case (NSHomeFunctionKey, []):
        readerScrolled()
        moveToTop()
        return true
      case (NSEndFunctionKey, []):
        measureEnd()
        target = maximumOffset
      default: return typesIntoComposer(event)
      }
      readerScrolled()
      move(to: target)
      return true
    }
    func typesIntoComposer(_ event: NSEvent) -> Bool {
      guard let type = actions.typeIntoComposer,
        event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
        let characters = event.characters, characters.count == 1, characters != " ",
        let scalar = characters.unicodeScalars.first, scalar.value < 0xF700,
        !CharacterSet.controlCharacters.contains(scalar)
      else { return false }
      type(characters)
      return true
    }
    func accessibilityRows() -> [Any] {
      if !isReadByAssistiveClient { setReadByAssistiveClient(true) }
      var mounted: [Int: [Any]] = [:]
      tableView.enumerateAvailableRowViews { row, index in
        guard let cell = row.view(atColumn: 0) as? any TranscriptTableCell else { return }
        mounted[index] = unsafe NSAccessibility.unignoredChildren(from: [cell])
      }
      return accessibleHistory.children(ids: model.ids, mounted: mounted) { id in
        TranscriptRowElement(controller: self, table: tableView, rowID: id)
      }
    }
    func replaceRows(_ rows: TranscriptTableRows) -> TranscriptTableChange {
      let previousRows = model.rows
      let change = model.replaceRows(rows)
      if isReadByAssistiveClient {
        for row in previousRows[change.removed] { accessibleHistory.removed(row.id) }
      }
      return change
    }
    func accessibilityLabel(for id: String) -> String? {
      guard let index = model.index(of: id) else { return nil }
      return accessibleHistory.label(for: id, version: model.version(at: index)) {
        model.rows[index].accessibilityText
      }
    }
    func screenFrame(of id: String) -> NSRect {
      guard let index = model.index(of: id), index < tableView.numberOfRows,
        let window = unsafe tableView.window
      else { return .zero }
      let rect = tableView.convert(tableView.rect(ofRow: index), to: nil)
      return window.convertToScreen(rect)
    }
    func setReadByAssistiveClient(_ isRead: Bool) {
      guard isRead != isReadByAssistiveClient else { return }
      isReadByAssistiveClient = isRead
      probe("transcript assistive client", "\(isRead)")
      if isRead {
        textStyle.defersTableFields = false
        AssistiveClientNotice.write(usesTable: true)
        let shown = tableView.rows(in: tableView.visibleRect)
        if shown.length > 0 {
          tableView.reloadData(
            forRowIndexes: IndexSet(integersIn: shown.location..<(shown.location + shown.length)),
            columnIndexes: [0])
        }
      } else {
        accessibleHistory = .init()
      }
      rowsChangedForAssistiveClient()
    }
    func rowsChangedForAssistiveClient() {
      unsafe NSAccessibility.post(element: tableView, notification: .layoutChanged)
    }
  }

  nonisolated final class TranscriptRowElement: NSAccessibilityElement {
    weak var controller: TranscriptTableController?
    weak var table: NSView?
    let rowID: String
    let sessionID: String?
    @MainActor init(controller: TranscriptTableController, table: NSView, rowID: String) {
      self.controller = controller
      self.table = table
      self.rowID = rowID
      self.sessionID = controller.sessionID
      super.init()
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? {
      let owner = controller
      let session = sessionID
      let id = rowID
      return MainActor.assumeIsolated {
        guard let owner, session == owner.sessionID else { return nil }
        return owner.accessibilityLabel(for: id)
      }
    }
    override func accessibilityIdentifier() -> String { "transcript-row-\(rowID)" }
    override func accessibilityParent() -> Any? { table }
    override func accessibilityFrame() -> NSRect {
      let controller = controller
      let id = rowID
      return MainActor.assumeIsolated { controller?.screenFrame(of: id) ?? .zero }
    }
  }

  extension TranscriptTableRow {
    var accessibilityText: String? {
      switch content {
      case .header, .footer: nil
      case .segment(let entry): Self.text(of: entry.segment)
      case .block(let entry):
        switch entry.block {
        case .segment(let segment): Self.text(of: segment)
        case .footer(_, let text): text
        }
      }
    }
    private static func text(of segment: TurnSegment) -> String {
      switch segment {
      case .item(let item): text(of: item)
      case .worked(_, _, let items, _): items.map(text(of:)).joined(separator: "\n")
      }
    }
    private static func text(of item: TranscriptItem) -> String {
      switch item {
      case .message(let row): row.text
      case .activity(let row):
        [row.activity?.title, row.activity?.summary, row.text].compactMap(\.self)
          .filter { !$0.isEmpty }.joined(separator: ", ")
      case .toolFragment(let fragment):
        fragment.entries.compactMap { $0.primary?.activity?.displayTitle }.joined(separator: "\n")
      case .tools(_, let entries):
        entries.compactMap { $0.primary?.activity.map { "\($0.title) \($0.summary)" } }
          .joined(separator: "\n")
      }
    }
  }
  @MainActor
  final class TranscriptTableCLIState {
    let style: TranscriptTableCLIStyle
    let expansions = CLIWorkExpansions()
    var texts: [String: Known] = [:]

    struct Known {
      var version: Int
      var opened: Int
      var text: TranscriptTableCLIText?
    }
    var prewarmed: [String: Int] = [:]
    var offered: [String: Int] = [:]
    var awaited: (id: String, since: CFTimeInterval)?
    var awaitedSpecs: [String: CLITextSpec] = [:]
    init(environment: TranscriptTableEnvironment, textStyle: TranscriptTableTextStyle) {
      style = TranscriptTableCLIStyle(environment: environment, textStyle: textStyle)
    }
    func forget() {
      (texts, prewarmed, offered) = ([:], [:], [:])
    }
  }

  extension TranscriptTableController {
    func cliText(at index: Int) -> TranscriptTableCLIText? {
      guard isCLI, cli.style.isEnabled else { return nil }
      let row = model.rows[index]
      let version = model.version(at: index)
      let opened = cli.expansions.serial
      if let known = cli.texts[row.id], known.version == version, known.opened == opened {
        return known.text
      }
      let text = cli.style.text.flatMap {
        TranscriptTableCLIText.make(
          row, rendering: cli.style.rendering, palette: $0.palette, expansions: cli.expansions)
      }
      cli.texts[row.id] = TranscriptTableCLIState.Known(
        version: version, opened: opened, text: text)
      return text
    }
    func cliMeasuredHeight(at index: Int) -> CGFloat? {
      guard let text = cliText(at: index) else { return nil }
      return TranscriptTableCLICell.measuredHeight(of: text, style: cli.style, width: model.width)
    }
    func prewarmCLI(in rect: NSRect, upward: Bool) {
      guard cli.style.isEnabled, tableView.numberOfRows > 0 else { return }
      let range = tableView.rows(in: rect)
      guard range.length > 0 else { return }
      var indexes = Array(range.location..<(range.location + range.length))
      if upward { indexes.reverse() }
      var specs: [CLITextSpec] = []
      var positions: [Double] = []
      for index in indexes where model.rows.indices.contains(index) {
        let id = model.rows[index].id
        let version = model.version(at: index)
        guard cli.prewarmed[id] != version, let text = cliText(at: index) else { continue }
        cli.prewarmed[id] = version
        specs.append(text.spec)
        positions.append(Double(tableView.rect(ofRow: index).midY))
      }
      CLITextPrewarm.shared.prioritize(specs, at: positions)
    }
    func offerCLI(in rect: NSRect, around position: CGFloat) {
      guard isCLI, cli.style.isEnabled, CLITextPrewarm.shared.context != nil,
        tableView.numberOfRows > 0
      else { return }
      let range = tableView.rows(in: rect)
      guard range.length > 0 else { return }
      let center = max(range.location, tableView.row(at: NSPoint(x: 1, y: position)))
      let indexes = (range.location..<(range.location + range.length)).sorted {
        abs($0 - center) < abs($1 - center)
      }
      let width = cli.style.column(width: model.width).width
      let deadline = CACurrentMediaTime() + Self.offerBudget
      var specs: [CLITextSpec] = []
      for index in indexes where model.rows.indices.contains(index) {
        guard CACurrentMediaTime() < deadline else { break }
        let id = model.rows[index].id
        let version = model.version(at: index)
        guard cli.offered[id] != version else { continue }
        cli.offered[id] = version
        guard let text = cliText(at: index),
          cli.style.builtDocument(for: text.spec, width: width) == nil
        else { continue }
        specs.append(text.spec)
      }
      CLITextPrewarm.shared.offer(specs)
    }
    static let offerBudget: CFTimeInterval = 0.002
    func cliLaidOutAhead(at index: Int) -> String? {
      guard let context = CLITextPrewarm.shared.context, let text = cliText(at: index) else {
        return nil
      }
      let column = cli.style.column(width: model.width)
      guard context.width == column.width,
        cli.style.builtDocument(for: text.spec, width: column.width) == nil
      else {
        cli.awaited = nil
        return nil
      }
      let id = model.rows[index].id
      let now = CACurrentMediaTime()
      if let awaited = cli.awaited, awaited.id == id {
        guard now - awaited.since < Self.prewarmPatience else { return nil }
      } else {
        cli.awaited = (id, now)
      }
      let key = text.spec.key
      cli.awaitedSpecs[key] = text.spec
      return key
    }
    func focusPrewarms(at position: Double, direction: Int) {
      for prewarm in [MessageTextPrewarm.shared, .prompts] {
        prewarm.focus(at: position, direction: direction)
      }
      CLITextPrewarm.shared.focus(at: position, direction: direction)
    }
    func prioritizeAwaited(_ texts: [String], at positions: [Double]) {
      guard isCLI else {
        MessageTextPrewarm.shared.prioritize(texts, at: positions)
        return
      }
      var specs: [CLITextSpec] = []
      var places: [Double] = []
      for (key, position) in zip(texts, positions) {
        guard let spec = cli.awaitedSpecs[key] else { continue }
        specs.append(spec)
        places.append(position)
      }
      cli.awaitedSpecs = [:]
      CLITextPrewarm.shared.prioritize(specs, at: places)
    }
  }
#endif
