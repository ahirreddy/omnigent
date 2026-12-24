#if os(iOS)
  import Observation
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  extension TranscriptCollectionController {
    // MARK: Layout passes

    /// Returns whether UIKit needs to settle a changed viewport.
    func willLayout() -> Bool {
      guard !isAdjusting, isShown else { return false }
      let size = collectionView.bounds.size
      let resized = size != laidOutSize
      if resized {
        laidOutSize = size
        viewportResized()
      }
      measureAhead()
      return resized
    }

    /// Preserve the visible row or the trailing edge when measured heights replace estimates.
    func measureAhead() {
      guard itemCount > 0, itemCount == model.rows.count, model.width > 0 else { return }
      isAdjusting = true
      defer { isAdjusting = false }
      let height = collectionView.bounds.height
      var top = collectionView.contentOffset.y
      let upward = top < laidOutOffset
      let deadline = CACurrentMediaTime() + Self.lookaheadBudget
      let keepsEnd = follow.layoutGrew() && isNearBottom
      // Messages past what this pass measures build and draw off the main thread meanwhile.
      if top != laidOutOffset { prewarmAhead(top: top, height: height, upward: upward) }
      var moved = false
      for _ in 0..<3 {
        let anchor = readingAnchor(atOffset: top)
        let noted = measureRows(at: top, height: height, upward: upward, deadline: deadline)
        guard !noted.isEmpty else { break }
        noteHeightsInPlace(noted)
        moved = true
        if keepsEnd {
          top = maximumOffset
        } else if let anchor, let index = model.index(of: anchor.id) {
          top = offsets.top(of: index) + anchor.offset - insets.top
        } else {
          break
        }
      }
      // Jump to latest's scroll animation would stop at a new offset; it is pinned when it ends.
      if moved, !isJumpingToEnd, abs(top - collectionView.contentOffset.y) >= 0.5 {
        collectionView.contentOffset.y = top
      }
      laidOutOffset = top
    }

    /// Visible rows take priority. All passes share the deadline for offscreen work.
    func measureRows(at top: CGFloat, height: CGFloat, upward: Bool, deadline: CFTimeInterval)
      -> IndexSet
    {
      var noted = IndexSet()
      for index in rowsNeedingMeasure(from: top, to: top + height) where measureKeeping(index) {
        noted.insert(index)
      }
      guard CACurrentMediaTime() < deadline else { return noted }
      let reach = height * Self.lookahead
      let ahead =
        upward
        ? rowsNeedingMeasure(from: top - reach, to: top, upward: true)
        : rowsNeedingMeasure(from: top + height, to: top + height + reach)
      for index in ahead {
        guard CACurrentMediaTime() < deadline else { break }
        if leavesToPrewarm(index) { continue }
        if measureKeeping(index) { noted.insert(index) }
      }
      return noted
    }

    /// The viewport changed size: rows take a new width, and a follower stays at the end. The
    /// reader is where the last layout pass left them, whatever offset the new size came with.
    func viewportResized() {
      let anchor = readingAnchor(atOffset: laidOutOffset)
      guard syncWidth() else {
        if !frameIfReady(), follow.layoutGrew() { pinBottom() }
        return
      }
      widthChanged(keeping: anchor)
    }

    /// Refit visible rows and preserve the reader's relative position within their row.
    func widthChanged(keeping anchor: ReadingAnchor?) {
      guard itemCount == model.rows.count else { return }
      focusRedraws()
      measureShownRows()
      rebuildOffsets()
      schedulePrefetch()
      defer { prewarmAroundViewport() }
      if frameIfReady() { return }
      if follow.layoutGrew() { pinBottom() } else { restore(anchor, proportionally: true) }
    }

    /// Lays rows out at the viewport's width, less the screen's edges beside them.
    /// - Returns: Whether the width changed.
    @discardableResult
    func syncWidth() -> Bool {
      let width = collectionView.bounds.width - insets.left - insets.right
      guard width > 0, model.setWidth(width) else { return false }
      prefetchCursor = nil
      prewarmed = TranscriptPrewarmWindow()
      textStyle.notePrewarms(width: width)
      return true
    }

    // MARK: Scroll view delegate

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
      guard !isAdjusting else { return }
      scrollFeed.moved(to: scrollView.contentOffset.y + insets.top)
      follow.geometryChanged(isNearBottom: isNearBottom)
      checkOlderHistory()
      reportVisibleRows()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
      scrollPhaseChanged(isScrolling: true)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
      if !decelerate { scrollPhaseChanged(isScrolling: false) }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
      scrollPhaseChanged(isScrolling: false)
    }

    /// Jump to latest's scroll ended: rows that grew at the end meanwhile moved the end past it.
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
      isJumpingToEnd = false
      landAtEnd()
    }

    /// How long after Jump to latest starts its scroll a follower short of the end is put there:
    /// the scroll may be cut short, or still under way on a main thread held up elsewhere.
    static let jumpLanding: TimeInterval = 0.6

    /// Puts a follower short of the end there, unless the reader's finger moves the list.
    func landAtEnd() {
      guard follow.layoutGrew(), !collectionView.isDragging, !collectionView.isDecelerating,
        maximumOffset - collectionView.contentOffset.y >= 0.5
      else { return }
      pinBottom()
    }

    /// The reader started or stopped dragging or flinging: idle measuring waits until they stop.
    func scrollPhaseChanged(isScrolling: Bool) {
      guard isScrolling != isUserScrolling else { return }
      isUserScrolling = isScrolling
      if isScrolling {
        cancelSeekingTop()
        scrollFeed.moved(to: collectionView.contentOffset.y + insets.top)
      }
      scrollFeed.phaseChanged(isScrolling)
      // A reader's drag ends a scroll animation.
      if isScrolling { isJumpingToEnd = false }
      if follow.scrollPhaseChanged(isUserScrolling: isScrolling) { pinBottom() }
      if isScrolling {
        prefetchGeneration += 1
        prefetchCursor = nil
      } else {
        schedulePrefetch()
      }
    }

    // MARK: Geometry

    /// The viewport's height that the bars over it leave the rows.
    var visibleHeight: CGFloat {
      max(0, collectionView.bounds.height - insets.top - insets.bottom)
    }

    var minimumOffset: CGFloat { -insets.top }

    var maximumOffset: CGFloat {
      max(minimumOffset, offsets.contentHeight + insets.bottom - collectionView.bounds.height)
    }

    var isNearBottom: Bool {
      maximumOffset - collectionView.contentOffset.y <= Self.bottomReach
    }

    /// Moves the content offset to `offset`, as the transcript's own move.
    /// - Parameters:
    ///   - offset: The content offset.
    ///   - animated: Scrolls there over a few frames instead of at once.
    func move(to offset: CGFloat, animated: Bool = false) {
      let target = min(max(offset, minimumOffset), maximumOffset)
      let point = CGPoint(x: collectionView.contentOffset.x, y: target)
      if animated {
        collectionView.setContentOffset(point, animated: true)
      } else if collectionView.isDragging || collectionView.isDecelerating {
        // Setting the offset this way leaves the reader's drag or fling going.
        collectionView.contentOffset = point
        laidOutOffset = target
      } else {
        // This way also stops a scroll animation that would land on its own, older target.
        collectionView.setContentOffset(point, animated: false)
        isJumpingToEnd = false
        laidOutOffset = target
      }
      follow.geometryChanged(isNearBottom: isNearBottom)
    }

    /// The row under the viewport's top, and how far into it the top is.
    func readingAnchor() -> ReadingAnchor? {
      readingAnchor(atOffset: collectionView.contentOffset.y)
    }

    /// The anchor the viewport would have at content offset `offset`.
    func readingAnchor(atOffset offset: CGFloat, belowHeader: Bool = false) -> ReadingAnchor? {
      let top = offset + insets.top
      guard !offsets.isEmpty, offsets.count == model.rows.count,
        let topRow = offsets.row(at: max(0, top))
      else { return nil }
      let row = belowHeader && topRow == 0 && model.rows.count > 1 ? 1 : topRow
      let into = top - offsets.top(of: row)
      let height = offsets.height(of: row)
      return ReadingAnchor(
        id: model.rows[row].id, offset: into, fraction: height > 0 ? into / height : 0)
    }

    /// Puts `anchor`'s row back under the viewport's top.
    /// - Parameters:
    ///   - anchor: The row and the point of it the reader was at.
    ///   - proportionally: Keeps the same share of the row above the top, not the same distance,
    ///     for a row that changed height.
    func restore(_ anchor: ReadingAnchor?, proportionally: Bool = false) {
      guard let anchor, let index = model.index(of: anchor.id), index < offsets.count else {
        return
      }
      let into = proportionally ? anchor.fraction * offsets.height(of: index) : anchor.offset
      let offset = offsets.top(of: index) + into - insets.top
      guard abs(offset - collectionView.contentOffset.y) >= 0.5 else { return }
      move(to: offset)
    }

    /// Measures the rows from the end up through a viewport and a half, then goes to the end.
    /// - Parameter animated: Scrolls there over a few frames, when the end is near.
    func pinBottom(animated: Bool = false) {
      guard !model.rows.isEmpty, offsets.count == model.rows.count else { return }
      var covered: CGFloat = 0
      var noted = IndexSet()
      var index = model.rows.count - 1
      while index >= 0, covered < collectionView.bounds.height * 1.5 {
        if model.needsMeasure(at: index), measureKeeping(index) { noted.insert(index) }
        covered += model.height(at: index)
        index -= 1
      }
      noteHeightsInPlace(noted)
      if animated { isJumpingToEnd = true }
      move(to: maximumOffset, animated: animated)
    }

    /// Opening frames the latest user message at the top, as the stack does, so a long answer
    /// reads from its start; a turn that fits keeps following the end.
    func frameLatestTurn() {
      guard let latest = model.rows.openingPrompt(isCLI: isCLI) else {
        pinBottom()
        return
      }
      var noted = IndexSet()
      for index in latest..<model.rows.count where model.needsMeasure(at: index) {
        if measureKeeping(index) { noted.insert(index) }
        if model.height(at: index) + offsets.top(of: index) - offsets.top(of: latest)
          > visibleHeight * 2
        {
          break
        }
      }
      noteHeightsInPlace(noted)
      let top = offsets.top(of: latest)
      if offsets.contentHeight - top <= visibleHeight {
        pinBottom()
      } else {
        follow.frameLatest()
        move(to: top - insets.top)
        follow.frameLandingWaitEnded()
      }
    }

    /// Follows the newest row again from the end; a short way scrolls there, a long one jumps.
    func jumpToLatest() {
      cancelSeekingTop()
      follow.jumpToLatest()
      let isNear =
        maximumOffset - collectionView.contentOffset.y < visibleHeight * Self.animatedJumpReach
      let reducesMotion = environment.values?.accessibilityReduceMotion ?? false
      let animated = isNear && !reducesMotion
      pinBottom(animated: animated)
      guard animated else { return }
      MainRunLoop.perform(after: Self.jumpLanding) { [weak self] in
        MainActor.assumeIsolated { self?.landAtEnd() }
      }
    }

    /// Scrolls row `id` into view; a row the list does not have yet is shown once it does.
    func show(_ id: String, at placement: Placement) {
      cancelSeekingTop()
      // A reader sent to a row is not then framed at the latest turn.
      needsFraming = false
      guard let index = model.index(of: id), offsets.count == model.rows.count else {
        pendingShow = (id, placement)
        return
      }
      pendingShow = nil
      follow.readEarlier()
      var noted = IndexSet()
      var covered: CGFloat = 0
      var row = max(0, index - 1)
      while row < model.rows.count, covered < visibleHeight * 1.5 {
        if model.needsMeasure(at: row), measureKeeping(row) { noted.insert(row) }
        covered += model.height(at: row)
        row += 1
      }
      noteHeightsInPlace(noted)
      let rect = frame(ofRow: index)
      switch placement {
      case .top: move(to: rect.minY - insets.top)
      case .center: move(to: rect.midY - insets.top - visibleHeight / 2)
      }
      reportVisibleRows()
    }

    // MARK: Insets and the keyboard

    /// The bars over the transcript (a toolbar or plan above, the composer and keyboard below)
    /// and the screen's edges beside it. The keyboard's change moves with the keyboard.
    func setInsets(_ edges: ContentInsets) {
      let isRightToLeft = collectionView.effectiveUserInterfaceLayoutDirection == .rightToLeft
      let next = UIEdgeInsets(
        top: edges.top, left: isRightToLeft ? edges.trailing : edges.leading,
        bottom: edges.bottom, right: isRightToLeft ? edges.leading : edges.trailing)
      guard next != insets else { return }
      let anchor = readingAnchor()
      let sidesChanged = next.left != insets.left || next.right != insets.right
      alongsideKeyboard {
        self.insets = next
        self.collectionView.contentInset = UIEdgeInsets(
          top: next.top, left: 0, bottom: next.bottom, right: 0)
        self.collectionView.verticalScrollIndicatorInsets = UIEdgeInsets(
          top: next.top, left: 0, bottom: next.bottom, right: next.right)
        if sidesChanged, self.syncWidth() {
          self.widthChanged(keeping: anchor)
        } else if self.follow.layoutGrew() {
          // A follower stays at the end, mid-jump too: the row read before the jump would
          // stop its scroll there.
          self.pinBottom()
        } else {
          self.restore(anchor)
        }
      }
    }

    /// Runs `changes` in the keyboard's animation while it moves, else at once.
    func alongsideKeyboard(_ changes: @escaping () -> Void) {
      let now = CACurrentMediaTime()
      guard let keyboard = keyboardAnimation, now < keyboard.ends else {
        changes()
        return
      }
      let curve = UIView.AnimationOptions(rawValue: keyboard.curve << 16)
      UIView.animate(
        withDuration: keyboard.ends - now, delay: 0,
        options: [curve, .beginFromCurrentState, .allowUserInteraction], animations: changes)
    }

    @objc func keyboardWillChangeFrame(_ note: Notification) {
      let info = note.userInfo
      let duration = info?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double
      let curve = info?[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt
      guard let duration, duration > 0, let curve else {
        keyboardAnimation = nil
        return
      }
      keyboardAnimation = (curve, CACurrentMediaTime() + duration)
    }

    func setShown(_ isShown: Bool) {
      guard isShown != self.isShown else { return }
      if !isShown { saveReadingPlace() }
      self.isShown = isShown
      guard isShown else { return }
      collectionView.setNeedsLayout()
      if !needsFraming { frameLinkedMessage() }
      checkOlderHistory()
      schedulePrefetch()
    }
  }

  // MARK: - Text

  extension TranscriptCollectionTextStyle {
    /// A row with native controls mounts its text during measurement, so a size alone
    /// would still make it draw on the main thread. Hosted rows never need a bitmap.
    func readyToMeasure(_ message: TranscriptTableTextMessage, width: CGFloat) -> Bool {
      guard let key = documentKey(for: message),
        let document = MessageTextDocuments.shared.cached(key)
      else { return false }
      let textWidth = textWidth(of: message, width: width)
      guard MessageTextSizes.shared.size(document: document.serial, width: textWidth) != nil
      else { return false }
      if message.usesDrawingHeight || !canDraw(document, width: textWidth) { return true }
      return MessageTextRasters.shared.contains(rasterKey(for: document, width: textWidth))
    }

    /// Prompts prewarm at a single width. An avatar can narrow the bubble on smaller screens.
    func canPrewarm(_ message: TranscriptTableTextMessage, width: CGFloat) -> Bool {
      guard message.canPrewarmDrawing else { return false }
      guard message.avatar != nil else { return true }
      let metrics = metrics(width: width)
      return metrics.promptWidth(layoutWidth)
        == message.textWidth(metrics, layoutWidth: layoutWidth)
    }
  }

  extension TranscriptCollectionController {
    // MARK: Text rows

    /// The message for a text cell, or nil for a row composed from native views.
    func textMessage(at index: Int) -> TranscriptTableTextMessage? {
      guard model.rows.indices.contains(index) else { return nil }
      return textStyle.message(for: model.rows[index], version: model.version(at: index))
    }

    /// The kind of view row `index` shows in.
    func cellKind(at index: Int) -> TranscriptTableCellKind {
      let row = model.rows[index]
      if textStyle.cliMessage(row, version: model.version(at: index)) != nil {
        return .cliText(row.kind)
      }
      if row.kind == .cliFooter, textStyle.cli != nil { return .native(.cliFooter) }
      if case .header(let header) = row.content, header.usesNativeCollectionHeader {
        return .native(.header)
      }
      if case .footer(let footer) = row.content, footer.usesNativeWorkingLine {
        return .native(.footer)
      }
      if case .segment(let entry) = row.content, case .worked = entry.segment {
        return .native(.worked)
      }
      if row.systemNotice != nil { return .native(.activity) }
      if row.sideQuestion != nil { return .text(.activity) }
      if let kind = row.nativeToolKind { return kind }
      guard let message = textMessage(at: index) else { return .hosted(row.kind) }
      return message.collectionImage == nil ? .text(row.kind) : .native(.answer)
    }

    func makeTextRow(_ kind: TranscriptTableRowKind) -> any TranscriptCollectionRowView {
      guard kind == .activity else { return makeTextView() }
      let view = TranscriptCollectionSideQuestion(style: textStyle)
      view.sizeChanged = { [weak self] in self?.scheduleRemeasure($0) }
      return view
    }

    func makeTextView() -> TranscriptCollectionTextView {
      textViewsMade += 1
      let view = TranscriptCollectionTextView(style: textStyle)
      view.sizeChanged = { [weak self] in self?.scheduleRemeasure($0) }
      view.drawingLanded = { [weak self] in self?.drawingLanded($0) }
      view.cannotDraw = { [weak self] in self?.textCannotDraw(rowID: $0) }
      view.redrawPosition = { [weak self] in self?.redrawPosition(ofRow: $0) }
      return view
    }

    /// Where row `id`'s middle is in the content, for a drawing of its run at a new width,
    /// which the prewarm then leaves to that drawing.
    func redrawPosition(ofRow id: String) -> Double? {
      guard let index = model.index(of: id), index < offsets.count else { return nil }
      prewarmed[id] = model.version(at: index)
      return Double(frame(ofRow: index).midY)
    }

    /// Tells the drawing of runs at a new width where the reader is: the nearest go first.
    func focusRedraws() {
      guard textStyle.isEnabled else { return }
      let middle = collectionView.contentOffset.y + insets.top + visibleHeight / 2
      textStyle.redraws.focus(at: Double(middle))
    }

    /// Measure from a text run without creating a view. Oversized rows use the block layout.
    /// - Parameters:
    ///   - index: The row.
    ///   - message: The message it shows.
    ///   - draws: The row is about to show: a run not laid out yet is drawn now.
    /// - Returns: The height, or nil to measure in the caller's block view.
    func textHeight(_ index: Int, _ message: TranscriptTableTextMessage, draws: Bool) -> CGFloat? {
      guard
        let height = textStyle.measuredHeight(of: message, width: model.width, draws: draws)
      else {
        textStyle.keepHosted(model.rows[index].id, version: model.version(at: index))
        return nil
      }
      return height
    }

    /// A text row found it can't draw row `rowID`'s text: the row's cell shows it hosted.
    func textCannotDraw(rowID: String) {
      guard !isConfiguring, let index = model.index(of: rowID) else { return }
      reconfigureRealized(index)
    }

    /// Gives the cell showing row `index`, if one does, the view for the row's kind now, and
    /// lays out its height.
    func reconfigureRealized(_ index: Int) {
      guard index < itemCount,
        let cell = collectionView.cellForItem(at: IndexPath(item: index, section: 0))
          as? TranscriptCollectionCell
      else { return }
      configure(cell, at: index)
      noteNextPass(index)
    }

    /// How often idle measuring looks again for messages the prewarm is building, once only
    /// they are left, and how long it leaves one to the prewarm before building it itself.
    static let prewarmWait: TimeInterval = 0.03
    static let prewarmPatience: CFTimeInterval = 0.5

    /// Let background work finish before measuring. Rows with controls need their drawing
    /// even outside the viewport because they mount the run to measure the rest.
    func awaitsPrewarm(_ index: Int, near: Bool = false) -> Bool {
      guard let message = textMessage(at: index), textStyle.hasPrewarms,
        textStyle.canPrewarm(message, width: model.width),
        message.split.cited.isEmpty
      else { return false }
      let requestsDrawing = near || !message.usesDrawingHeight
      let ready =
        requestsDrawing
        ? textStyle.readyToMeasure(message, width: model.width) : textStyle.isBuilt(message)
      if ready { return false }
      let id = model.rows[index].id
      let now = CACurrentMediaTime()
      if let since = prewarmDeferred[id] { return now - since < Self.prewarmPatience }
      prewarmDeferred[id] = now
      if requestsDrawing {
        let rect = frame(ofRow: index)
        prewarmTexts(from: rect.minY, to: rect.maxY)
      }
      return true
    }

    /// Whether the lookahead leaves row `index` to the prewarm: a message drawn as text that
    /// the prewarm builds and draws off the main thread and hasn't laid out at the width yet.
    /// It is asked for, if it wasn't, and measured once it scrolls into view, by when its
    /// drawing has likely landed, rather than drawn on the main thread before it shows.
    func leavesToPrewarm(_ index: Int) -> Bool {
      guard let message = textMessage(at: index), textStyle.hasPrewarms,
        textStyle.canPrewarm(message, width: model.width),
        message.split.cited.isEmpty, !textStyle.readyToMeasure(message, width: model.width)
      else { return false }
      let rect = frame(ofRow: index)
      prewarmTexts(from: rect.minY, to: rect.maxY)
      return true
    }

    // MARK: Text style

    /// When styles change, reselect each row’s renderer and refresh the visible cells.
    func syncTextStyle(_ values: NativeViewContext, wrapsCode: Bool) {
      let previousCLI = textStyle.cli
      let wasEnabled = textStyle.isEnabled
      let imageGeneration = textStyle.images.generation
      let previews = textStyle.images.previews
      let wasWrapped = textStyle.wrapsCode
      guard textStyle.refresh(from: values, wrapsCode: wrapsCode) else { return }
      prewarmed = TranscriptPrewarmWindow()
      textStyle.notePrewarms(width: model.width)
      if textStyle.isEnabled != wasEnabled || textStyle.wrapsCode != wasWrapped
        || previousCLI != textStyle.cli || imageGeneration != textStyle.images.generation
        || previews !== textStyle.images.previews
      {
        textKindsChanged = true
      }
      guard !awaitsTextStyle else { return }
      awaitsTextStyle = true
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated { self?.textStyleChanged() }
      }
    }

    func textStyleChanged() {
      awaitsTextStyle = false
      let kindsChanged = textKindsChanged
      textKindsChanged = false
      guard itemCount == model.rows.count, model.width > 0 else { return }
      let anchor = readingAnchor()
      // Rows that change kind may take another height; those on screen are measured now.
      if kindsChanged { model.invalidateHeights() }
      var noted = IndexSet()
      for case let cell as TranscriptCollectionCell in collectionView.visibleCells {
        guard let index = collectionView.indexPath(for: cell)?.item,
          model.rows.indices.contains(index)
        else { continue }
        if cell.host?.kind != cellKind(at: index) {
          configure(cell, at: index)
          noted.insert(index)
        } else if let host = cell.host, host.kind?.isHosted == false, measure(index, with: host) {
          noted.insert(index)
        }
      }
      if kindsChanged {
        measureShownRows()
        rebuildOffsets()
        schedulePrefetch()
        // Every row took its kind's height: a follower stays at the end, a reader on their row.
        if follow.layoutGrew() { pinBottom() } else { restore(anchor, proportionally: true) }
        return
      }
      noteHeights(noted)
    }

    // MARK: Prewarm

    /// How many viewports past the measured lookahead a scroll builds and draws messages ahead.
    static let prewarmReach: CGFloat = 2

    /// Hands the settled messages from `minY` to `maxY` that text rows draw to the prewarms,
    /// nearest the reader first. When a row comes back, its drawing may have been evicted.
    func prewarmTexts(
      from minY: CGFloat, to maxY: CGFloat, upward: Bool = false, scrolling: Bool = false
    ) {
      guard textStyle.isEnabled, offsets.count == model.rows.count, minY < maxY else { return }
      let range = offsets.rows(from: minY, to: maxY)
      if scrolling { prewarmed.move(to: range, in: model) }
      var indexes = Array(range)
      if upward { indexes.reverse() }
      var answers: (texts: [String], positions: [Double]) = ([], [])
      var prompts: (texts: [String], positions: [Double]) = ([], [])
      for index in indexes where model.rows.indices.contains(index) {
        let id = model.rows[index].id
        let version = model.version(at: index)
        guard prewarmed[id] != version, let message = textMessage(at: index),
          textStyle.canPrewarm(message, width: model.width)
        else { continue }
        prewarmed[id] = version
        let position = Double(frame(ofRow: index).midY)
        switch message.role {
        case .answer:
          answers.texts.append(message.markdown)
          answers.positions.append(position)
        case .user:
          prompts.texts.append(message.markdown)
          prompts.positions.append(position)
        }
      }
      MessageTextRunPrewarm.answers.prioritize(answers.texts, at: answers.positions)
      MessageTextRunPrewarm.prompts.prioritize(prompts.texts, at: prompts.positions)
    }

    /// Use a light scroll pass to recover a recycled row or lay out its grid, never both.
    func prepareNextTable(above: Bool, until deadline: CFTimeInterval) {
      guard !isAdjusting, isShown, textStyle.isEnabled, itemCount == model.rows.count,
        offsets.count == itemCount, CACurrentMediaTime() < deadline
      else { return }
      let shown = collectionView.bounds
      let reach = shown.height * Self.lookahead
      let start = above ? shown.minY - reach : shown.maxY
      let rows = offsets.rows(from: start, to: start + reach)
      for distance in 0..<rows.count {
        let index = above ? rows.upperBound - 1 - distance : rows.lowerBound + distance
        guard CACurrentMediaTime() < deadline else { return }
        guard model.rows[index].kind == .answer, !model.needsMeasure(at: index),
          !frame(ofRow: index).intersects(shown),
          let message = textMessage(at: index), message.split.separatesTable,
          message.tableForLookahead != nil
        else { continue }
        let row = model.rows[index]
        if pool.parkedCell(for: row.id) != nil {
          guard let grid = pendingTable(at: index) else { continue }
          grid.layoutIfNeeded()
        } else {
          guard message.split.cited.isEmpty, realizedHost(at: index) == nil,
            textStyle.readyToMeasure(message, width: model.width),
            cellKind(at: index) == .text(.answer), CACurrentMediaTime() < deadline
          else { continue }
          let host = keptView(at: index)
          host.show(row, version: model.version(at: index), width: model.width)
          pool.park(host)
        }
        return
      }
    }

    private func pendingTable(at index: Int) -> TranscriptCollectionFigures? {
      guard
        let view = pool.parkedCell(for: model.rows[index].id) as? TranscriptCollectionTextView,
        view.message?.split.separatesTable == true, let figures = view.figures,
        figures.height <= collectionView.bounds.height, figures.layer.needsLayout()
      else { return nil }
      return figures
    }

    /// Once nearby heights have settled, mount small grids in the remaining idle time.
    func prepareParkedTables(in area: CGRect, until deadline: CFTimeInterval) -> Bool {
      for index in offsets.rows(from: area.minY, to: area.maxY) {
        guard let figures = pendingTable(at: index) else { continue }
        guard CACurrentMediaTime() < deadline else { return false }
        figures.layoutIfNeeded()
      }
      return true
    }

    /// The reader is still: the messages within ``keptReach`` viewports either way build and
    /// draw first, nearest the viewport first.
    func prewarmAroundViewport() {
      guard textStyle.isEnabled else { return }
      let shown = collectionView.bounds
      let kept = shown.insetBy(dx: 0, dy: -shown.height * Self.keptReach)
      focusPrewarms(at: shown.midY, direction: 0)
      prewarmTexts(from: kept.minY, to: kept.maxY)
    }

    /// Tells the prewarms where the reader is and which way they scroll.
    func focusPrewarms(at position: CGFloat, direction: Int) {
      guard textStyle.isEnabled else { return }
      for prewarm in [MessageTextRunPrewarm.answers, .prompts] {
        prewarm.focus(at: Double(position), direction: direction)
      }
    }

    /// Asks for the messages a scroll reaches next: past the viewport's edge it moves toward,
    /// through the lookahead and ``prewarmReach`` viewports more.
    func prewarmAhead(top: CGFloat, height: CGFloat, upward: Bool) {
      guard textStyle.isEnabled else { return }
      let reach = height * (Self.lookahead + Self.prewarmReach)
      focusPrewarms(at: upward ? top : top + height, direction: upward ? -1 : 1)
      if upward {
        prewarmTexts(from: top - reach, to: top, upward: true, scrolling: true)
      } else {
        prewarmTexts(from: top + height, to: top + height + reach, scrolling: true)
      }
    }

    // MARK: Flash

    /// Tint a visible text row while a linked message is highlighted.
    func watchFlash() {
      guard !awaitsFlash, let focus = environment.values?.transcriptFocus else { return }
      awaitsFlash = true
      let flashed = withObservationTracking {
        focus.flashedRowID
      } onChange: { [weak self] in
        MainRunLoop.perform {
          MainActor.assumeIsolated {
            self?.awaitsFlash = false
            self?.watchFlash()
          }
        }
      }
      for case let cell as TranscriptCollectionCell in collectionView.visibleCells {
        (cell.host as? any TranscriptCollectionFlashRow)?.showFlash(flashed)
      }
    }
  }

  // MARK: - TranscriptCollectionQuote

  struct TranscriptQuoteAnchor {
    let text: String
    let selection: NSRange

    init(document: NSAttributedString, range: NSRange) {
      let prefix = document.messageCopyText(in: NSRange(location: 0, length: range.location))
      let picked = document.messageCopyText(in: range)
      text = document.messageCopyText(in: NSRange(location: 0, length: document.length))
      selection = NSRange(location: prefix.utf16.count, length: picked.utf16.count)
    }
  }

  struct SelectTranscriptMessages: Equatable {
    weak var controller: TranscriptCollectionController?
    let session: String

    func callAsFunction(_ rowID: String, _ anchor: TranscriptQuoteAnchor?) {
      guard let controller, controller.sessionID == session else { return }
      controller.selectAcrossMessages(rowID, selection: anchor)
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
      lhs.controller === rhs.controller && lhs.session == rhs.session
    }
  }

  extension NativeViewContext {
    var selectAcrossMessages: SelectTranscriptMessages? {
      get { self[SelectAcrossMessagesOption.self] }
      set { self[SelectAcrossMessagesOption.self] = newValue }
    }

    private enum SelectAcrossMessagesOption: NativeContextKey {
      static let defaultValue: SelectTranscriptMessages? = nil
    }
  }

  extension TranscriptCollectionController {
    func quoteEnvironment(_ original: NativeViewContext, session: String?, isCLI: Bool)
      -> NativeViewContext
    {
      var values = original
      values.selectAcrossMessages =
        isCLI ? nil : session.map { SelectTranscriptMessages(controller: self, session: $0) }
      return values
    }

    func selectAcrossMessages(_ rowID: String, selection: TranscriptQuoteAnchor?) {
      guard let index = model.index(of: rowID), let sessionID, quoteSheet == nil,
        collectionView.window != nil
      else { return }
      let start =
        selection.map { TranscriptQuotePicker.Message(id: rowID, text: $0.text) }
        ?? quoteMessage(at: index)
      guard let start else { return }
      let picker = TranscriptQuotePicker(start: start, selection: selection?.selection)
      picker.neighbor = { [weak self] id, earlier in
        guard let self, self.sessionID == sessionID, var index = self.model.index(of: id) else {
          return nil
        }
        let step = earlier ? -1 : 1
        index += step
        while self.model.rows.indices.contains(index) {
          if let row = self.quoteMessage(at: index) { return row }
          index += step
        }
        return nil
      }
      if actions.replyWithSelection != nil {
        picker.reply = { [weak self] in
          guard let self, self.sessionID == sessionID else { return }
          self.actions.replyWithSelection?($0)
        }
      }
      if actions.askInSideChat != nil {
        picker.ask = { [weak self] in
          guard let self, self.sessionID == sessionID else { return }
          self.actions.askInSideChat?($0)
        }
      }
      let navigation = UINavigationController(rootViewController: picker)
      navigation.setToolbarHidden(false, animated: false)
      quoteSheet = navigation
      collectionView.presentFromFront(navigation)
    }

    /// The text the message presents, with folded prompts, list markers and code chrome handled as in Copy.
    private func quoteMessage(at index: Int) -> TranscriptQuotePicker.Message? {
      let row = model.rows[index]
      guard let palette = textStyle.palette,
        let message = TranscriptTableTextMessage.make(
          row, ramp: textStyle.ramp, commands: textStyle.promptCommands)
      else { return nil }
      let parts = message.entries.compactMap { entry -> String? in
        switch entry {
        case .accessory(.collapsedOrigin(_, let preview)): return preview
        case .piece(let piece):
          switch piece.content {
          case .text(let blocks):
            var builder = MessageTextBuilder(palette: palette)
            let text = builder.document(blocks).text
            return text.messageCopyText(in: NSRange(location: 0, length: text.length))
          case .block(.table(let table)): return String(MarkdownTableText.tsv(table).dropLast())
          case .block: return nil
          }
        default: return nil
        }
      }
      let text = parts.filter { !$0.isEmpty }.joined(separator: "\n")
      return text.isEmpty ? nil : TranscriptQuotePicker.Message(id: row.id, text: text)
    }

    func dismissQuote() {
      quoteSheet?.dismiss(animated: false)
      quoteSheet = nil
    }
  }
#endif
