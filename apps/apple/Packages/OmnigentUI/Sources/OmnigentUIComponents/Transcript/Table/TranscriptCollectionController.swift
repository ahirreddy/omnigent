#if os(iOS)
  import Observation
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  @MainActor
  final class TranscriptCollectionController: NSObject, UICollectionViewDataSource,
    UICollectionViewDelegate
  {
    struct ReadingAnchor: Equatable {
      var id: String
      var offset: CGFloat
      var fraction: CGFloat
    }
    static let animatedJumpReach: CGFloat = 1.5
    static let remeasureLimit = 2
    static let jumpLanding: TimeInterval = 0.6
    private(set) lazy var collectionView: UICollectionView = makeCollectionView()
    let environment = TranscriptTableEnvironment()
    let disclosures = TranscriptDisclosures()
    lazy var layout = TranscriptCollectionLayout()
    lazy var cellRegistration = UICollectionView.CellRegistration<TranscriptCollectionCell, Int> {
      [weak self] cell, _, index in self?.configure(cell, at: index)
    }
    var model = TranscriptTableModel()
    var offsets = TranscriptRowOffsets()
    var itemCount = 0
    var hasLoadedItems = false
    var pool = TranscriptTableCellPool<any TranscriptCollectionRowView>(
      shownID: { host in
        if case .cliText? = host.kind { return nil }
        return host.shownID
      }, kind: { $0.kind })
    var measuringHosts: [TranscriptTableCellKind: any TranscriptCollectionRowView] = [:]
    lazy var textStyle = TranscriptCollectionTextStyle(
      environment: environment, disclosures: disclosures)
    var prewarmed = TranscriptPrewarmWindow()
    var isConfiguring = false
    var prewarmDeferred: [String: CFTimeInterval] = [:]
    var awaitsTextStyle = false
    var textKindsChanged = false
    var awaitsFlash = false
    var follow = TranscriptFollow() {
      didSet { if follow.pill != oldValue.pill { schedulePill() } }
    }
    var showPill: (TranscriptFollow.Pill) -> Void = { _ in }
    var visibleRowsChanged: (TranscriptRowIndex, Range<Int>) -> Void = { _, _ in }
    var awaitsPill = false
    var awaitsVisibleReport = false
    var state: ConversationViewState?
    var actions = ConversationActions()
    var isCLI = false
    var insets = UIEdgeInsets.zero
    var metrics: TranscriptTableMetrics?
    var sessionID: String?
    weak var quoteSheet: UINavigationController?
    var needsFraming = false
    var pendingShow: (id: String, placement: Placement)?
    var historyPrefetch = TranscriptHistoryPrefetch()
    let position = TranscriptReadingPosition()
    let scrollFeed = TranscriptScrollFeed()
    var sourceTopRow: () -> String? = { nil }
    var holdRows: () -> Void = {}
    var releaseRows: () -> Void = {}
    var linkedMessageID: () -> String? = { nil }
    var locateMessage: (String) -> String? = { _ in nil }
    var readingPlace: TranscriptReadingPlace?
    var isShown = true
    var isAdjusting = false
    var isUserScrolling = false
    var isJumpingToEnd = false
    var laidOutSize = CGSize.zero
    var laidOutOffset: CGFloat = 0
    var visibleRange = 0..<0
    var pendingRows: [ObjectIdentifier: any TranscriptCollectionRowView] = [:]
    var awaitsRemeasure = false
    var pendingNotes: Set<String> = []
    var awaitsNotes = false
    var awaitsMetrics = false
    var prefetchGeneration = 0
    var prefetchCursor: (above: Int, below: Int)?
    var keyboardAnimation: (curve: UInt, ends: CFTimeInterval)?
    var measurements = 0
    var hostsMade = 0
    var textViewsMade = 0
    var remeasured: [String] = []
    func makeCollectionView() -> UICollectionView {
      layout.owner = self
      let view = TranscriptCollectionView(frame: .zero, collectionViewLayout: layout)
      (view.owner, view.backgroundColor, view.contentInsetAdjustmentBehavior) = (
        self, .clear, .never
      )
      (
        view.automaticallyAdjustsScrollIndicatorInsets, view.alwaysBounceVertical,
        view.showsHorizontalScrollIndicator, view.keyboardDismissMode
      ) = (false, true, false, .interactive)
      (
        view.isPrefetchingEnabled, view.allowsSelection, view.selfSizingInvalidation,
        view.dataSource, view.delegate
      ) = (false, false, .disabled, self, self)
      _ = cellRegistration
      NotificationCenter.default.addObserver(
        self, selector: #selector(keyboardWillChangeFrame),
        name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
      return view
    }
    func update(
      rows: TranscriptTableRows, state: ConversationViewState, actions: ConversationActions,
      isCLI: Bool, environment values: NativeViewContext
    ) {
      _ = collectionView
      if sessionID != state.header.id { textStyle.cliMessages = BoundedCache(limit: 256) }
      if environment.values == nil || sessionID != state.header.id || self.isCLI != isCLI {
        environment.values = quoteEnvironment(
          environment.values ?? values, session: state.header.id, isCLI: isCLI)
        metrics = TranscriptTableMetrics(values)
        syncTextStyle(values, wrapsCode: textStyle.wrapsCode)
      }
      (self.actions, self.isCLI) = (actions, isCLI)
      let previous = self.state
      take(state)
      watchFlash()
      let widthAnchor = readingAnchor(atOffset: laidOutOffset)
      if syncWidth() { widthChanged(keeping: widthAnchor) }
      let anchor = readingAnchor()
      let pageAnchor = readingAnchor(atOffset: collectionView.contentOffset.y, belowHeader: true)
      let change = model.replaceRows(rows)
      if !change.isEmpty { apply(change) }
      if frameIfReady() {
      } else if !change.isEmpty {
        keepReader(
          change.inserted.lowerBound == 1 && !change.inserted.isEmpty ? pageAnchor : anchor,
          isNewOutput: previous?.revision != state.revision)
      }
      finishUpdate(previous: previous, state: state, change: change)
    }
    func take(_ state: ConversationViewState) {
      self.state = state
      guard state.header.id != sessionID else { return }
      dismissQuote()
      cancelSeekingTop()
      resetSession(state.header.id)
    }
    func environmentChanged(_ values: NativeViewContext, wrapsCode: Bool = true) {
      environment.values = quoteEnvironment(values, session: sessionID, isCLI: isCLI)
      syncTextStyle(values, wrapsCode: wrapsCode)
      let next = TranscriptTableMetrics(values)
      guard next != metrics else { return }
      metrics = next
      guard !awaitsMetrics else { return }
      awaitsMetrics = true
      MainRunLoop.onMain { [weak self] in self?.remeasureForMetrics() }
    }
    func remeasureForMetrics() {
      awaitsMetrics = false
      guard hasRows, offsets.count == model.rows.count else { return }
      let anchor = readingAnchor()
      model.invalidateHeights()
      measureShownRows()
      rebuildOffsets()
      schedulePrefetch()
      if follow.layoutGrew() { pinBottom() } else { restore(anchor, proportionally: true) }
    }
    func apply(_ change: TranscriptTableChange) {
      textStyle.streaming.removeFinished(in: model)
      if !change.removed.isEmpty || !change.inserted.isEmpty {
        if !hasLoadedItems || change.removed.count + change.inserted.count > 200 {
          for case let cell as TranscriptCollectionCell in collectionView.visibleCells {
            if let host = cell.detach() { pool.park(host) }
          }
          applyRowOrder(change)
          hasLoadedItems = false
          collectionView.reloadData()
        } else {
          let removed = change.removed.map { IndexPath(item: $0, section: 0) }
          let inserted = change.inserted.map { IndexPath(item: $0, section: 0) }
          UIView.performWithoutAnimation {
            collectionView.performBatchUpdates(
              { [self] in
                applyRowOrder(change)
                collectionView.deleteItems(at: removed)
                collectionView.insertItems(at: inserted)
              }, completion: nil)
          }
        }
        if !change.removed.isEmpty { pool.keep { model.index(of: $0) != nil } }
        prefetchCursor = nil
      }
      var noted = IndexSet()
      for index in change.changed {
        guard let host = realizedHost(at: index) else { continue }
        if host.kind != cellKind(at: index) {
          reconfigureRealized(index)
        } else if measure(index, with: host) {
          noted.insert(index)
        }
      }
      noteHeights(noted)
    }
    private func applyRowOrder(_ change: TranscriptTableChange) {
      itemCount = model.rows.count
      offsets.replace(change.removed, with: change.inserted) { model.givenHeight(at: $0) }
      layout.invalidateLayout()
    }
    func rebuildOffsets() {
      offsets.rebuild(count: itemCount) { model.provideHeight(at: $0) }
      layout.invalidateLayout()
    }
    func frame(ofRow index: Int) -> CGRect {
      CGRect(
        x: insets.left, y: offsets.top(of: index), width: model.width,
        height: max(1, offsets.height(of: index)))
    }
  }

  extension TranscriptCollectionController {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int)
      -> Int
    {
      hasLoadedItems = true
      return itemCount
    }
    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath)
      -> UICollectionViewCell
    {
      collectionView.dequeueConfiguredReusableCell(
        using: cellRegistration, for: indexPath, item: indexPath.item)
    }
    func configure(_ cell: TranscriptCollectionCell, at index: Int) {
      guard model.rows.indices.contains(index) else { return }
      isConfiguring = true
      defer { isConfiguring = false }
      let row = model.rows[index]
      if let held = cell.host, held.shownID != row.id || held.kind != cellKind(at: index),
        let host = cell.detach()
      {
        pool.park(host)
      }
      var host = cell.host ?? keptView(at: index)
      present(index, in: host)
      if host.shownID != row.id {
        pool.park(host)
        host = keptView(at: index)
        present(index, in: host)
      }
      cell.attach(host)
    }
    func collectionView(
      _ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell,
      forItemAt indexPath: IndexPath
    ) {
      guard let cell = cell as? TranscriptCollectionCell, let host = cell.detach() else { return }
      host.didLeaveScreen()
      pool.park(host)
    }
    func collectionView(_ collectionView: UICollectionView, canFocusItemAt indexPath: IndexPath)
      -> Bool
    { false }
    func keptView(at index: Int) -> any TranscriptCollectionRowView {
      let kind = cellKind(at: index)
      return pool.take(id: model.rows[index].id, kind: kind) ?? makeRowView(kind)
    }
    private func makeRowView(_ kind: TranscriptTableCellKind) -> any TranscriptCollectionRowView {
      let view: TranscriptNativeCellView & TranscriptCollectionRowView
      switch kind {
      case .cliText: return TranscriptCollectionCLIMessage(style: textStyle)
      case .native(.cliFooter): return TranscriptCollectionCLIFooter(style: textStyle)
      case .smartRouting, .sentMessage, .toolSummary, .native(.tools): return makeToolHost(kind)
      case .text(let row): return makeTextRow(row)
      case .native(.header):
        view = TranscriptCollectionHistoryView(style: textStyle) { [weak self] in
          self?.requestOlder()
        }
      case .native(.footer): view = TranscriptWorkingFooterView(style: textStyle)
      case .native(.activity):
        view = TranscriptCollectionNoticeView(style: textStyle, disclosures: disclosures)
      case .native(.worked):
        view = TranscriptCollectionFoldView(style: textStyle, disclosures: disclosures)
      case .native(.answer): view = TranscriptCollectionImageCell(style: textStyle)
      default: return makeHost()
      }
      view.sizeChanged = { [weak self] in self?.scheduleRemeasure($0) }
      return view
    }
    func makeHost() -> TranscriptCollectionRowHost {
      hostsMade += 1
      let host = TranscriptCollectionRowHost(environment: environment)
      host.heightChanged = { [weak self] host, height in self?.hostLaidOut(host, height: height) }
      return host
    }
    func present(_ index: Int, in host: any TranscriptCollectionRowView) {
      if model.needsMeasure(at: index) {
        if measure(index, with: host) { noteNextPass(index) }
      } else {
        host.show(model.rows[index], version: model.version(at: index), width: model.width)
      }
    }
    func realizedHost(at index: Int) -> (any TranscriptCollectionRowView)? {
      guard model.rows.indices.contains(index), index < itemCount else { return nil }
      let cell = collectionView.cellForItem(at: IndexPath(item: index, section: 0))
      guard let host = (cell as? TranscriptCollectionCell)?.host,
        host.shownID == model.rows[index].id
      else { return nil }
      return host
    }
    @discardableResult func measure(_ index: Int, with host: any TranscriptCollectionRowView)
      -> Bool
    {
      guard model.width > 0 else { return false }
      let row = model.rows[index]
      host.show(row, version: model.version(at: index), width: model.width)
      guard host.shownID == row.id else {
        if !isConfiguring { reconfigureRealized(index) }
        return measureAway(index)
      }
      return record(host.idealHeight(at: model.width), at: index)
    }
    func measureKeeping(_ index: Int) -> Bool {
      if let host = realizedHost(at: index), host.kind == cellKind(at: index) {
        return measure(index, with: host)
      }
      if let height = cliMessageHeight(at: index) { return record(height, at: index) }
      if let message = textMessage(at: index), message.usesDrawingHeight {
        let id = model.rows[index].id
        if let measuredWidth = model.heights.measurement(of: id)?.width,
          abs(measuredWidth - model.width) >= 0.5,
          !textStyle.readyToMeasure(message, width: model.width),
          let view = pool.take(id: id, kind: cellKind(at: index))
        {
          defer { pool.park(view) }
          if view.shownID == id { return measure(index, with: view) }
        }
        if let height = textHeight(index, message, draws: true) { return record(height, at: index) }
      }
      let host = keptView(at: index)
      let changed = measure(index, with: host)
      pool.park(host)
      return changed
    }
    func measureAway(_ index: Int) -> Bool {
      if let height = cliMessageHeight(at: index) { return record(height, at: index) }
      if let message = textMessage(at: index), message.usesDrawingHeight,
        let height = textHeight(index, message, draws: false)
      {
        return record(height, at: index)
      }
      let kind = cellKind(at: index)
      let host = measuringHosts[kind] ?? makeRowView(kind)
      measuringHosts[kind] = host
      return measure(index, with: host)
    }
    private func cliMessageHeight(at index: Int) -> CGFloat? {
      textStyle.cliMessage(model.rows[index], version: model.version(at: index)).flatMap {
        textStyle.cliLayout(for: $0, width: model.width)?.height
      }
    }
    func measureShownRows() {
      for case let cell as TranscriptCollectionCell in collectionView.visibleCells {
        guard let host = cell.host, let id = host.shownID, let index = model.index(of: id),
          model.needsMeasure(at: index)
        else { continue }
        if host.kind == cellKind(at: index) {
          measure(index, with: host)
        } else {
          reconfigureRealized(index)
        }
      }
    }
    func noteHeightsInPlace(_ indexes: IndexSet) {
      guard !indexes.isEmpty, offsets.count == model.rows.count else { return }
      offsets.update(indexes) { model.provideHeight(at: $0) }
      layout.invalidateLayout()
    }
    func noteNextPass(_ index: Int) {
      pendingNotes.insert(model.rows[index].id)
      guard !awaitsNotes else { return }
      awaitsNotes = true
      MainRunLoop.onMain { [weak self] in
        guard let self else { return }
        awaitsNotes = false
        let noted = IndexSet(pendingNotes.compactMap { model.index(of: $0) })
        pendingNotes = []
        noteHeights(noted)
      }
    }
    func hostLaidOut(_ host: TranscriptCollectionRowHost, height: CGFloat) {
      guard let shown = host.shown, let index = model.index(of: shown.id),
        shown.version == model.version(at: index), abs(shown.width - model.width) < 0.5,
        model.heights.isCurrent(shown.id, version: shown.version, width: model.width),
        let measured = model.heights.measurement(of: shown.id),
        abs(height.rounded(.up) - measured.height) >= 1, host.remeasures < Self.remeasureLimit
      else { return }
      host.remeasures += 1
      scheduleRemeasure(host)
    }
    func drawingLanded(_ view: TranscriptCollectionTextView) {
      guard let shown = view.shown, let index = model.index(of: shown.id),
        shown.version == model.version(at: index), abs(shown.width - model.width) < 0.5
      else { return }
      if record(view.idealHeight(at: model.width), at: index) {
        noteHeights([index], proportionally: true)
      }
    }
    func rowsNeedingMeasure(from minY: CGFloat, to maxY: CGFloat, upward: Bool = false) -> [Int] {
      rowsNeedingMeasure(in: offsets.rows(from: minY, to: maxY), upward: upward)
    }
    func reportVisibleRows(force: Bool = false) {
      guard !offsets.isEmpty, offsets.count == model.rows.count else { return }
      let top = collectionView.contentOffset.y + insets.top
      publishVisibleRange(offsets.rows(from: top, to: top + visibleHeight), force: force)
    }
    func schedulePrefetch() {
      prefetchGeneration += 1
      prewarmDeferred = [:]
      let (generation, offset) = (prefetchGeneration, collectionView.contentOffset.y)
      MainRunLoop.onMain(after: Self.prefetchDelay) { [weak self] in
        self?.prefetch(generation, from: offset)
      }
    }
    func prefetch(_ generation: Int, from offset: CGFloat) {
      guard generation == prefetchGeneration, isShown, !follow.isUserScrolling, model.width > 0,
        offsets.count == model.rows.count
      else { return }
      if waitsForStillness(generation, since: offset) { return }
      var cursor = prefetchCursor ?? startingCursor()
      let shown = collectionView.bounds
      let reach = shown.insetBy(dx: 0, dy: -shown.height * Self.prefetchReach)
      let kept = shown.insetBy(dx: 0, dy: -shown.height * Self.keptReach)
      let deadline = CACurrentMediaTime() + Self.prefetchBudget
      var noted = IndexSet()
      let count = model.rows.count
      if cursor.above >= 0 || cursor.below < count || !prewarmDeferred.isEmpty {
        prewarmAroundViewport()
      }
      func visit(_ index: Int) -> Bool {
        let rect = frame(ofRow: index)
        guard rect.maxY >= reach.minY, rect.minY <= reach.maxY else { return false }
        guard model.needsMeasure(at: index) else { return true }
        let isNear = rect.maxY >= kept.minY && rect.minY <= kept.maxY
        if awaitsPrewarm(index, near: isNear) { return true }
        prewarmDeferred[model.rows[index].id] = nil
        if isNear ? measureKeeping(index) : measureAway(index) { noted.insert(index) }
        return true
      }
      while CACurrentMediaTime() < deadline, cursor.above >= 0 || cursor.below < count {
        if cursor.below < count { cursor.below = visit(cursor.below) ? cursor.below + 1 : count }
        if cursor.above >= 0 { cursor.above = visit(cursor.above) ? cursor.above - 1 : -1 }
      }
      prefetchCursor = cursor
      for id in Array(prewarmDeferred.keys) where CACurrentMediaTime() < deadline {
        guard let index = model.index(of: id), model.needsMeasure(at: index), visit(index) else {
          prewarmDeferred[id] = nil
          continue
        }
      }
      noteHeights(noted)
      let isDone = cursor.above < 0 && cursor.below >= model.rows.count
      if isDone, prewarmDeferred.isEmpty, prepareParkedTables(in: kept, until: deadline) { return }
      let settled = collectionView.contentOffset.y
      if isDone {
        MainRunLoop.onMain(after: Self.prewarmWait) { [weak self] in
          self?.prefetch(generation, from: settled)
        }
      } else {
        MainRunLoop.onMain { [weak self] in self?.prefetch(generation, from: settled) }
      }
    }
    func waitsForStillness(_ generation: Int, since offset: CGFloat) -> Bool {
      let now = collectionView.contentOffset.y
      guard abs(now - offset) >= 0.5 else { return false }
      MainRunLoop.onMain(after: Self.prefetchDelay) { [weak self] in
        self?.prefetch(generation, from: now)
      }
      return true
    }
    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
      follow.readEarlier()
      return true
    }
    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) { checkOlderHistory() }
    func cancelSeekingTop() {
      guard position.seeksTop else { return }
      position.endSeekingTop()
      releaseRows()
    }
    func moveToTop() { if let first = model.rows.first { show(first.id, at: .top) } }
  }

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
        if !leavesToPrewarm(index), measureKeeping(index) { noted.insert(index) }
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
    @discardableResult func syncWidth() -> Bool {
      let width = collectionView.bounds.width - insets.left - insets.right
      guard width > 0, model.setWidth(width) else { return false }
      prefetchCursor = nil
      prewarmed = TranscriptPrewarmWindow()
      textStyle.notePrewarms(width: width)
      return true
    }
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
      guard !isAdjusting else { return }
      didScrollViewport()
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
        isJumpingToEnd = false
      }
      finishScrollPhase(isScrolling)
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
        (isJumpingToEnd, laidOutOffset) = (false, target)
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
      let (into, height) = (top - offsets.top(of: row), offsets.height(of: row))
      return ReadingAnchor(
        id: model.rows[row].id, offset: into, fraction: height > 0 ? into / height : 0)
    }
    func restore(_ anchor: ReadingAnchor?, proportionally: Bool = false) {
      guard let anchor, let index = model.index(of: anchor.id), index < offsets.count else {
        return
      }
      let into = proportionally ? anchor.fraction * offsets.height(of: index) : anchor.offset
      let offset = offsets.top(of: index) + into - insets.top
      if abs(offset - collectionView.contentOffset.y) >= 0.5 { move(to: offset) }
    }
    func pinBottom(animated: Bool = false) {
      guard !model.rows.isEmpty, offsets.count == model.rows.count else { return }
      measureEnd()
      if animated { isJumpingToEnd = true }
      move(to: maximumOffset, animated: animated)
    }
    func jumpToLatest() {
      cancelSeekingTop()
      follow.jumpToLatest()
      let isNear =
        maximumOffset - collectionView.contentOffset.y < visibleHeight * Self.animatedJumpReach
      let animated = isNear && !(environment.values?.accessibilityReduceMotion ?? false)
      pinBottom(animated: animated)
      guard animated else { return }
      MainRunLoop.onMain(after: Self.jumpLanding) { [weak self] in self?.landAtEnd() }
    }
    func setInsets(_ edges: ContentInsets) {
      let isRightToLeft = collectionView.effectiveUserInterfaceLayoutDirection == .rightToLeft
      let next = UIEdgeInsets(
        top: edges.top, left: isRightToLeft ? edges.trailing : edges.leading, bottom: edges.bottom,
        right: isRightToLeft ? edges.leading : edges.trailing)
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
      guard let duration = info?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double,
        duration > 0, let curve = info?[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt
      else {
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
      guard MessageTextSizes.shared.size(document: document.serial, width: textWidth) != nil else {
        return false
      }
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
      model.rows.indices.contains(index)
        ? textStyle.message(for: model.rows[index], version: model.version(at: index)) : nil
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
      textStyle.redraws.focus(
        at: Double(collectionView.contentOffset.y + insets.top + visibleHeight / 2))
    }
    func textHeight(_ index: Int, _ message: TranscriptTableTextMessage, draws: Bool) -> CGFloat? {
      guard let height = textStyle.measuredHeight(of: message, width: model.width, draws: draws)
      else {
        textStyle.keepHosted(model.rows[index].id, version: model.version(at: index))
        return nil
      }
      return height
    }
    func textCannotDraw(rowID: String) {
      if !isConfiguring, let index = model.index(of: rowID) { reconfigureRealized(index) }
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
        textStyle.canPrewarm(message, width: model.width), message.split.cited.isEmpty
      else { return false }
      let requestsDrawing = near || !message.usesDrawingHeight
      let ready =
        requestsDrawing
        ? textStyle.readyToMeasure(message, width: model.width) : textStyle.isBuilt(message)
      if ready { return false }
      let (id, now) = (model.rows[index].id, CACurrentMediaTime())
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
        textStyle.canPrewarm(message, width: model.width), message.split.cited.isEmpty,
        !textStyle.readyToMeasure(message, width: model.width)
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
      MainRunLoop.onMain { [weak self] in self?.textStyleChanged() }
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
      let (answers, prompts) = prewarmBuckets(
        in: offsets.rows(from: minY, to: maxY), upward: upward, scrolling: scrolling,
        message: { index in
          let (id, version) = (model.rows[index].id, model.version(at: index))
          guard prewarmed[id] != version, let message = textMessage(at: index),
            textStyle.canPrewarm(message, width: model.width)
          else { return nil }
          prewarmed[id] = version
          return message
        }, position: { Double(frame(ofRow: $0).midY) })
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
          !frame(ofRow: index).intersects(shown), let message = textMessage(at: index),
          message.split.separatesTable, message.tableForLookahead != nil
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
      guard let view = pool.parkedCell(for: model.rows[index].id) as? TranscriptCollectionTextView,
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
      if let controller, controller.sessionID == session {
        controller.selectAcrossMessages(rowID, selection: anchor)
      }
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
        collectionView.window != nil,
        let start = selection.map({ TranscriptQuotePicker.Message(id: rowID, text: $0.text) })
          ?? quoteMessage(at: index)
      else { return }
      let picker = TranscriptQuotePicker(start: start, selection: selection?.selection)
      picker.neighbor = { [weak self] id, earlier in
        guard let self, self.sessionID == sessionID, var index = model.index(of: id) else {
          return nil
        }
        let step = earlier ? -1 : 1
        index += step
        while model.rows.indices.contains(index) {
          if let row = quoteMessage(at: index) { return row }
          index += step
        }
        return nil
      }
      if actions.replyWithSelection != nil {
        picker.reply = { [weak self] in
          if let self, self.sessionID == sessionID { actions.replyWithSelection?($0) }
        }
      }
      if actions.askInSideChat != nil {
        picker.ask = { [weak self] in
          if let self, self.sessionID == sessionID { actions.askInSideChat?($0) }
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
