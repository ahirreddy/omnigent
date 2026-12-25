#if os(iOS)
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
    private(set) lazy var collectionView: UICollectionView = makeCollectionView()
    let environment = TranscriptTableEnvironment()
    let disclosures = TranscriptDisclosures()
    lazy var layout = TranscriptCollectionLayout()
    lazy var cellRegistration = UICollectionView.CellRegistration<TranscriptCollectionCell, Int>(
      handler: { [weak self] cell, _, index in self?.configure(cell, at: index) })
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
    var pendingHosts: [ObjectIdentifier: any TranscriptCollectionRowView] = [:]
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
      view.owner = self
      view.backgroundColor = .clear
      view.contentInsetAdjustmentBehavior = .never
      view.automaticallyAdjustsScrollIndicatorInsets = false
      view.alwaysBounceVertical = true
      view.showsHorizontalScrollIndicator = false
      view.keyboardDismissMode = .interactive
      view.isPrefetchingEnabled = false
      view.allowsSelection = false
      view.selfSizingInvalidation = .disabled
      view.dataSource = self
      view.delegate = self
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
      if sessionID != state.header.id {
        disclosures.reset()
        textStyle.cliMessages = BoundedCache(limit: 256)
      }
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
        let isNewOutput = previous?.revision != state.revision
        if isNewOutput ? follow.contentChanged() : follow.layoutGrew() {
          pinBottom()
        } else {
          restore(change.inserted.lowerBound == 1 && !change.inserted.isEmpty ? pageAnchor : anchor)
        }
      }
      if previous?.header.id == state.header.id, previous?.rows.first?.id != state.rows.first?.id {
        firstRowChanged()
      }
      if let pendingShow, model.index(of: pendingShow.id) != nil {
        show(pendingShow.id, at: pendingShow.placement)
      }
      checkOlderHistory()
      reportVisibleRows(force: change.orderChanged)
      if !change.inserted.isEmpty || !change.removed.isEmpty { schedulePrefetch() }
    }
    func take(_ state: ConversationViewState) {
      self.state = state
      if state.header.id != sessionID {
        dismissQuote()
        sessionID = state.header.id
        follow.reset()
        (needsFraming, pendingShow) = (true, nil)
        cancelSeekingTop()
        position.reset()
        historyPrefetch = TranscriptHistoryPrefetch()
      }
    }
    func environmentChanged(_ values: NativeViewContext, wrapsCode: Bool = true) {
      environment.values = quoteEnvironment(values, session: sessionID, isCLI: isCLI)
      syncTextStyle(values, wrapsCode: wrapsCode)
      let next = TranscriptTableMetrics(values)
      guard next != metrics else { return }
      metrics = next
      guard !awaitsMetrics else { return }
      awaitsMetrics = true
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated { self?.remeasureForMetrics() }
      }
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
      let isStructural = !change.removed.isEmpty || !change.inserted.isEmpty
      if isStructural {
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
    func collectionView(
      _ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath
    ) -> UICollectionViewCell {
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
  }

  extension TranscriptCollectionController {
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
    @discardableResult
    func measure(_ index: Int, with host: any TranscriptCollectionRowView) -> Bool {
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
        let measuredWidth = model.heights.measurement(of: id)?.width
        if let measuredWidth, abs(measuredWidth - model.width) >= 0.5,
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
      guard let block = textStyle.cliMessage(model.rows[index], version: model.version(at: index)),
        let layout = textStyle.cliLayout(for: block, width: model.width)
      else { return nil }
      return layout.height
    }
    private func record(_ height: CGFloat, at index: Int) -> Bool {
      measurements += 1
      return model.record(height, at: index)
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
    func noteHeights(_ indexes: IndexSet, proportionally: Bool = false) {
      guard !indexes.isEmpty else { return }
      let anchor = readingAnchor()
      noteHeightsInPlace(indexes)
      if follow.layoutGrew() {
        pinBottom()
      } else {
        restore(anchor, proportionally: proportionally)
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
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.awaitsNotes = false
          let noted = IndexSet(self.pendingNotes.compactMap { self.model.index(of: $0) })
          self.pendingNotes = []
          self.noteHeights(noted)
        }
      }
    }
    static let remeasureLimit = 2
    func hostLaidOut(_ host: TranscriptCollectionRowHost, height: CGFloat) {
      guard let shown = host.shown, let index = model.index(of: shown.id),
        shown.version == model.version(at: index), abs(shown.width - model.width) < 0.5,
        model.heights.isCurrent(shown.id, version: shown.version, width: model.width),
        let measured = model.heights.measurement(of: shown.id),
        abs(height.rounded(.up) - measured.height) >= 1,
        host.remeasures < Self.remeasureLimit
      else { return }
      host.remeasures += 1
      scheduleRemeasure(host)
    }
    func scheduleRemeasure(_ host: any TranscriptCollectionRowView) {
      pendingHosts[ObjectIdentifier(host)] = host
      guard !awaitsRemeasure else { return }
      awaitsRemeasure = true
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated { self?.remeasurePending() }
      }
    }
    func remeasurePending() {
      awaitsRemeasure = false
      let hosts = pendingHosts.values
      pendingHosts = [:]
      var noted = IndexSet()
      for host in hosts {
        guard let shown = host.shown, let index = model.index(of: shown.id),
          shown.version == model.version(at: index), abs(shown.width - model.width) < 0.5
        else { continue }
        measurements += 1
        let before = model.height(at: index)
        let height = host.idealHeight(at: model.width)
        if model.record(height, at: index) { noted.insert(index) }
        remeasured.append("\(shown.id): \(before) -> \(height)")
        if remeasured.count > 16 { remeasured.removeFirst() }
      }
      noteHeights(noted)
    }
    func drawingLanded(_ view: TranscriptCollectionTextView) {
      guard let shown = view.shown, let index = model.index(of: shown.id),
        shown.version == model.version(at: index), abs(shown.width - model.width) < 0.5
      else { return }
      measurements += 1
      if model.record(view.idealHeight(at: model.width), at: index) {
        noteHeights([index], proportionally: true)
      }
    }
    func rowsNeedingMeasure(from minY: CGFloat, to maxY: CGFloat, upward: Bool = false) -> [Int] {
      let rows = offsets.rows(from: minY, to: maxY).filter {
        model.rows.indices.contains($0) && model.needsMeasure(at: $0)
      }
      return upward ? rows.reversed() : rows
    }
    func reportVisibleRows(force: Bool = false) {
      guard !offsets.isEmpty, offsets.count == model.rows.count else { return }
      let top = collectionView.contentOffset.y + insets.top
      publishVisibleRange(offsets.rows(from: top, to: top + visibleHeight), force: force)
    }
    func schedulePrefetch() {
      prefetchGeneration += 1
      prewarmDeferred = [:]
      let generation = prefetchGeneration
      let offset = collectionView.contentOffset.y
      MainRunLoop.perform(after: Self.prefetchDelay) { [weak self] in
        MainActor.assumeIsolated { self?.prefetch(generation, from: offset) }
      }
    }
    func prefetch(_ generation: Int, from offset: CGFloat) {
      guard generation == prefetchGeneration, isShown, !follow.isUserScrolling,
        model.width > 0, offsets.count == model.rows.count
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
      let next: @Sendable () -> Void = { [weak self] in
        MainActor.assumeIsolated { self?.prefetch(generation, from: settled) }
      }
      if isDone {
        MainRunLoop.perform(after: Self.prewarmWait, next)
      } else {
        MainRunLoop.perform(next)
      }
    }
    func waitsForStillness(_ generation: Int, since offset: CGFloat) -> Bool {
      let now = collectionView.contentOffset.y
      guard abs(now - offset) >= 0.5 else { return false }
      MainRunLoop.perform(after: Self.prefetchDelay) { [weak self] in
        MainActor.assumeIsolated { self?.prefetch(generation, from: now) }
      }
      return true
    }
  }

  extension TranscriptCollectionController {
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
    func moveToTop() {
      if let first = model.rows.first { show(first.id, at: .top) }
    }
    func step(_ direction: TranscriptNavigation.Direction) {
      cancelSeekingTop()
      let target = model.rows.userMessage(direction, from: visibleRange)
      guard let target else {
        if direction == .previous { requestOlder() } else { jumpToLatest() }
        return
      }
      show(target, at: .top)
    }
  }
#endif
