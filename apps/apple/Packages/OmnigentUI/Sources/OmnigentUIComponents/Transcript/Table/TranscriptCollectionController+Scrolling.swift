#if os(iOS)
  import Observation
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  extension TranscriptCollectionController {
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
    func measureAhead() {
      guard itemCount > 0, itemCount == model.rows.count, model.width > 0 else { return }
      isAdjusting = true
      defer { isAdjusting = false }
      let height = collectionView.bounds.height
      var top = collectionView.contentOffset.y
      let upward = top < laidOutOffset
      let deadline = CACurrentMediaTime() + Self.lookaheadBudget
      let keepsEnd = follow.layoutGrew() && isNearBottom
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
      if moved, !isJumpingToEnd, abs(top - collectionView.contentOffset.y) >= 0.5 {
        collectionView.contentOffset.y = top
      }
      laidOutOffset = top
    }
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
    func viewportResized() {
      let anchor = readingAnchor(atOffset: laidOutOffset)
      guard syncWidth() else {
        if !frameIfReady(), follow.layoutGrew() { pinBottom() }
        return
      }
      widthChanged(keeping: anchor)
    }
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
    @discardableResult
    func syncWidth() -> Bool {
      let width = collectionView.bounds.width - insets.left - insets.right
      guard width > 0, model.setWidth(width) else { return false }
      prefetchCursor = nil
      prewarmed = TranscriptPrewarmWindow()
      textStyle.notePrewarms(width: width)
      return true
    }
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
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
      isJumpingToEnd = false
      landAtEnd()
    }
    static let jumpLanding: TimeInterval = 0.6
    func landAtEnd() {
      guard follow.layoutGrew(), !collectionView.isDragging, !collectionView.isDecelerating,
        maximumOffset - collectionView.contentOffset.y >= 0.5
      else { return }
      pinBottom()
    }
    func scrollPhaseChanged(isScrolling: Bool) {
      guard isScrolling != isUserScrolling else { return }
      isUserScrolling = isScrolling
      if isScrolling {
        cancelSeekingTop()
        scrollFeed.moved(to: collectionView.contentOffset.y + insets.top)
      }
      scrollFeed.phaseChanged(isScrolling)
      if isScrolling { isJumpingToEnd = false }
      if follow.scrollPhaseChanged(isUserScrolling: isScrolling) { pinBottom() }
      if isScrolling {
        prefetchGeneration += 1
        prefetchCursor = nil
      } else {
        schedulePrefetch()
      }
    }
    var maximumOffset: CGFloat {
      max(minimumOffset, offsets.contentHeight + insets.bottom - collectionView.bounds.height)
    }
    func move(to offset: CGFloat, animated: Bool = false) {
      let target = min(max(offset, minimumOffset), maximumOffset)
      let point = CGPoint(x: collectionView.contentOffset.x, y: target)
      if animated {
        collectionView.setContentOffset(point, animated: true)
      } else if collectionView.isDragging || collectionView.isDecelerating {
        collectionView.contentOffset = point
        laidOutOffset = target
      } else {
        collectionView.setContentOffset(point, animated: false)
        isJumpingToEnd = false
        laidOutOffset = target
      }
      follow.geometryChanged(isNearBottom: isNearBottom)
    }
    func readingAnchor() -> ReadingAnchor? {
      readingAnchor(atOffset: collectionView.contentOffset.y)
    }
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
    func restore(_ anchor: ReadingAnchor?, proportionally: Bool = false) {
      guard let anchor, let index = model.index(of: anchor.id), index < offsets.count else {
        return
      }
      let into = proportionally ? anchor.fraction * offsets.height(of: index) : anchor.offset
      let offset = offsets.top(of: index) + into - insets.top
      guard abs(offset - collectionView.contentOffset.y) >= 0.5 else { return }
      move(to: offset)
    }
    func pinBottom(animated: Bool = false) {
      guard !model.rows.isEmpty, offsets.count == model.rows.count else { return }
      noteHeightsInPlace(
        measureSpan(
          from: model.rows.count - 1, step: -1, distance: collectionView.bounds.height * 1.5)
      )
      if animated { isJumpingToEnd = true }
      move(to: maximumOffset, animated: animated)
    }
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
    func show(_ id: String, at placement: Placement) {
      cancelSeekingTop()
      needsFraming = false
      guard let index = model.index(of: id), offsets.count == model.rows.count else {
        pendingShow = (id, placement)
        return
      }
      pendingShow = nil
      follow.readEarlier()
      noteHeightsInPlace(
        measureSpan(from: max(0, index - 1), step: 1, distance: visibleHeight * 1.5))
      let rect = frame(ofRow: index)
      switch placement {
      case .top: move(to: rect.minY - insets.top)
      case .center: move(to: rect.midY - insets.top - visibleHeight / 2)
      }
      reportVisibleRows()
    }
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
          self.pinBottom()
        } else {
          self.restore(anchor)
        }
      }
    }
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

  extension TranscriptCollectionTextStyle {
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
    func canPrewarm(_ message: TranscriptTableTextMessage, width: CGFloat) -> Bool {
      guard message.canPrewarmDrawing else { return false }
      guard message.avatar != nil else { return true }
      let metrics = metrics(width: width)
      return metrics.promptWidth(layoutWidth)
        == message.textWidth(metrics, layoutWidth: layoutWidth)
    }
  }

  extension TranscriptCollectionController {
    func textMessage(at index: Int) -> TranscriptTableTextMessage? {
      guard model.rows.indices.contains(index) else { return nil }
      return textStyle.message(for: model.rows[index], version: model.version(at: index))
    }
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
    func redrawPosition(ofRow id: String) -> Double? {
      guard let index = model.index(of: id), index < offsets.count else { return nil }
      prewarmed[id] = model.version(at: index)
      return Double(frame(ofRow: index).midY)
    }
    func focusRedraws() {
      guard textStyle.isEnabled else { return }
      let middle = collectionView.contentOffset.y + insets.top + visibleHeight / 2
      textStyle.redraws.focus(at: Double(middle))
    }
    func textHeight(_ index: Int, _ message: TranscriptTableTextMessage, draws: Bool) -> CGFloat? {
      guard
        let height = textStyle.measuredHeight(of: message, width: model.width, draws: draws)
      else {
        textStyle.keepHosted(model.rows[index].id, version: model.version(at: index))
        return nil
      }
      return height
    }
    func textCannotDraw(rowID: String) {
      guard !isConfiguring, let index = model.index(of: rowID) else { return }
      reconfigureRealized(index)
    }
    func reconfigureRealized(_ index: Int) {
      guard index < itemCount,
        let cell = collectionView.cellForItem(at: IndexPath(item: index, section: 0))
          as? TranscriptCollectionCell
      else { return }
      configure(cell, at: index)
      noteNextPass(index)
    }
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
    func leavesToPrewarm(_ index: Int) -> Bool {
      guard let message = textMessage(at: index), textStyle.hasPrewarms,
        textStyle.canPrewarm(message, width: model.width),
        message.split.cited.isEmpty, !textStyle.readyToMeasure(message, width: model.width)
      else { return false }
      let rect = frame(ofRow: index)
      prewarmTexts(from: rect.minY, to: rect.maxY)
      return true
    }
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
        if follow.layoutGrew() { pinBottom() } else { restore(anchor, proportionally: true) }
        return
      }
      noteHeights(noted)
    }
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
    func prepareParkedTables(in area: CGRect, until deadline: CFTimeInterval) -> Bool {
      for index in offsets.rows(from: area.minY, to: area.maxY) {
        guard let figures = pendingTable(at: index) else { continue }
        guard CACurrentMediaTime() < deadline else { return false }
        figures.layoutIfNeeded()
      }
      return true
    }
    func prewarmAroundViewport() {
      guard textStyle.isEnabled else { return }
      let shown = collectionView.bounds
      let kept = shown.insetBy(dx: 0, dy: -shown.height * Self.keptReach)
      focusPrewarms(at: shown.midY, direction: 0)
      prewarmTexts(from: kept.minY, to: kept.maxY)
    }
    func focusPrewarms(at position: CGFloat, direction: Int) {
      guard textStyle.isEnabled else { return }
      for prewarm in [MessageTextRunPrewarm.answers, .prompts] {
        prewarm.focus(at: Double(position), direction: direction)
      }
    }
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
