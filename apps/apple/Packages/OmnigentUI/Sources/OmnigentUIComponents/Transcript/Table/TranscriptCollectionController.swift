#if os(iOS)
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  /// One collection item per row. Cells reuse native views by row ID or display text laid out
  /// by TextKit in the background. Height estimates are replaced as rows approach the screen.
  @MainActor
  final class TranscriptCollectionController: NSObject, UICollectionViewDataSource,
    UICollectionViewDelegate
  {
    /// Where a shown row lands.
    enum Placement {
      case top
      case center
    }

    /// The row under the viewport's top and how far into it the top is.
    struct ReadingAnchor: Equatable {
      var id: String
      var offset: CGFloat
      /// The same as a share of the row's height, for a row a new width made taller or shorter.
      var fraction: CGFloat
    }

    /// How close to the end counts as at the bottom.
    static let bottomReach: CGFloat = Theme.Spacing.extraLarge + 16
    /// Of a viewport, how far ahead of a scroll rows are measured before they show.
    static let lookahead: CGFloat = 0.75
    /// The main thread time one layout pass may spend measuring rows not yet in view.
    static let lookaheadBudget: CFTimeInterval = 0.003
    /// The main thread time one idle pass may spend measuring rows away from the viewport.
    static let prefetchBudget: CFTimeInterval = 0.004
    /// How many viewports above and below idle measuring reaches.
    static let prefetchReach: CGFloat = 5
    /// How many viewports away idle measuring keeps the hosts it measured in.
    static let keptReach: CGFloat = 1.5
    /// How long after the last move idle measuring starts.
    static let prefetchDelay: TimeInterval = 0.3
    /// Of a viewport, how far Jump to latest scrolls with animation; farther, it jumps.
    static let animatedJumpReach: CGFloat = 1.5

    /// Created lazily when the transcript first appears.
    private(set) lazy var collectionView: UICollectionView = makeCollectionView()
    let environment = TranscriptTableEnvironment()
    let disclosures = TranscriptDisclosures()
    lazy var layout = TranscriptCollectionLayout()
    lazy var cellRegistration = UICollectionView.CellRegistration<TranscriptCollectionCell, Int>(
      handler: { [weak self] cell, _, index in self?.configure(cell, at: index) })
    var model = TranscriptTableModel()
    /// The rows' tops, for the rows the collection view has been told about.
    var offsets = TranscriptRowOffsets()
    /// How many items the collection view has been told about.
    var itemCount = 0
    /// Whether the collection view has asked for its items since it was last reloaded.
    var hasLoadedItems = false
    // CLI documents retain their layout independently, so another message can reuse the text
    // view as soon as it leaves the screen.
    var pool = TranscriptTableCellPool<any TranscriptCollectionRowView>(
      shownID: { host in
        if case .cliText? = host.kind { return nil }
        return host.shownID
      }, kind: { $0.kind })
    /// One host per kind measures rows away from the viewport, whose hosts are not kept.
    var measuringHosts: [TranscriptTableCellKind: any TranscriptCollectionRowView] = [:]
    /// The style the text rows draw in.
    lazy var textStyle = TranscriptCollectionTextStyle(
      environment: environment, disclosures: disclosures)
    var prewarmed = TranscriptPrewarmWindow()
    /// A cell is being given its row's view.
    var isConfiguring = false
    /// The rows idle measuring passed for the prewarm to build or draw, by id, and since when.
    var prewarmDeferred: [String: CFTimeInterval] = [:]
    /// The text style changed and the rows on screen show again in it next pass, picking their
    /// kinds again first when text rows turned on or off.
    var awaitsTextStyle = false
    var textKindsChanged = false
    var awaitsFlash = false

    /// The follow rules (``TranscriptFollow``).
    var follow = TranscriptFollow() {
      didSet { if follow.pill != oldValue.pill { schedulePill() } }
    }
    /// Delivers follow status to the jump button on the next run loop turn.
    var showPill: (TranscriptFollow.Pill) -> Void = { _ in }
    /// The row ids in order and those on screen, when the rows on screen change; called back
    /// at the run loop.
    var visibleRowsChanged: (TranscriptRowIndex, Range<Int>) -> Void = { _, _ in }
    var awaitsPill = false
    var awaitsVisibleReport = false

    var state: ConversationViewState?
    var actions = ConversationActions()
    var isCLI = false
    /// The bars and the keyboard over the rows, and the screen's edges beside them.
    var insets = UIEdgeInsets.zero
    /// What the rows' heights were measured for besides their width.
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
    /// Jump to latest is scrolling to the end with an animation.
    var isJumpingToEnd = false
    /// The viewport's size at the last layout pass.
    var laidOutSize = CGSize.zero
    /// The content offset at the last layout pass, for the direction of the scroll.
    var laidOutOffset: CGFloat = 0
    var visibleRange = 0..<0
    var pendingHosts: [ObjectIdentifier: any TranscriptCollectionRowView] = [:]
    var awaitsRemeasure = false
    /// Rows measured while a cell was being made, whose heights the layout takes next pass.
    var pendingNotes: Set<String> = []
    var awaitsNotes = false
    var awaitsMetrics = false
    var prefetchGeneration = 0
    var prefetchCursor: (above: Int, below: Int)?
    /// The keyboard's animation under way, so the insets it changes move with it.
    var keyboardAnimation: (curve: UInt, ends: CFTimeInterval)?

    /// Counts for tests and the performance log.
    var measurements = 0
    var hostsMade = 0
    var textViewsMade = 0
    /// Recent height corrections after a row was mounted.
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
      // Rows are rendered ahead in kept hosts; a cell made early has nothing to add.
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

    // MARK: Updates

    /// Refresh the rows, actions and initial rendering context.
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
      self.actions = actions
      self.isCLI = isCLI
      let previous = self.state
      take(state)
      watchFlash()
      // A width that came with this update, before a layout pass took it.
      let widthAnchor = readingAnchor(atOffset: laidOutOffset)
      if syncWidth() { widthChanged(keeping: widthAnchor) }
      let anchor = readingAnchor()
      let pageAnchor = readingAnchor(atOffset: collectionView.contentOffset.y, belowHeader: true)
      let change = model.replaceRows(rows)
      if !change.isEmpty { apply(change) }
      if frameIfReady() {
        // Opened: framed at its latest turn.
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

    /// Takes the conversation: another session starts over, and a page of history that ended
    /// lets the next one be asked for.
    func take(_ state: ConversationViewState) {
      self.state = state
      if state.header.id != sessionID {
        dismissQuote()
        sessionID = state.header.id
        follow.reset()
        needsFraming = true
        pendingShow = nil
        cancelSeekingTop()
        position.reset()
        historyPrefetch = TranscriptHistoryPrefetch()
      }
    }

    /// The transcript's environment changed: the cells take it, and a new text size measures
    /// every row again, keeping the reader on the row they read.
    func environmentChanged(_ values: NativeViewContext, wrapsCode: Bool = true) {
      environment.values = quoteEnvironment(values, session: sessionID, isCLI: isCLI)
      syncTextStyle(values, wrapsCode: wrapsCode)
      let next = TranscriptTableMetrics(values)
      guard next != metrics else { return }
      metrics = next
      // Measured once the cells have rendered in the new environment.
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

    func schedulePill() {
      guard !awaitsPill else { return }
      awaitsPill = true
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.awaitsPill = false
          self.showPill(self.follow.pill)
        }
      }
    }

    /// Whether the transcript has rows besides its header and footer.
    var hasRows: Bool { model.rows.count > 2 }

    /// Puts a change into the collection view without animation; kept rows on screen show their
    /// new content and are measured now, in this pass.
    func apply(_ change: TranscriptTableChange) {
      textStyle.streaming.removeFinished(in: model)
      let isStructural = !change.removed.isEmpty || !change.inserted.isEmpty
      if isStructural {
        // A session's whole history replaced, or a list not loaded yet, reloads.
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
                // The layout answers for the old rows until the collection view takes the new.
                applyRowOrder(change)
                collectionView.deleteItems(at: removed)
                collectionView.insertItems(at: inserted)
              }, completion: nil)
          }
        }
        if !change.removed.isEmpty { pool.keep { model.index(of: $0) != nil } }
        // Rows above moved the indices the idle measuring had reached.
        prefetchCursor = nil
      }
      var noted = IndexSet()
      for index in change.changed {
        guard let host = realizedHost(at: index) else { continue }
        // A row that settled, or stopped being the latest answer, may change kind.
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

    /// Row `index`'s frame in the content.
    func frame(ofRow index: Int) -> CGRect {
      CGRect(
        x: insets.left, y: offsets.top(of: index), width: model.width,
        height: max(1, offsets.height(of: index)))
    }
  }

  extension TranscriptCollectionController {
    // MARK: Data source and delegate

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

    /// Reuse the current or cached view, falling back to a native block for oversized text.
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
    {
      false
    }
  }

  // MARK: - Measuring

  extension TranscriptCollectionController {
    // MARK: Measuring

    /// A view for row `index` that a cell can show, of the row's kind: from the pool, else a
    /// new one.
    func keptView(at index: Int) -> any TranscriptCollectionRowView {
      let kind = cellKind(at: index)
      return pool.take(id: model.rows[index].id, kind: kind) ?? makeRowView(kind)
    }

    private func makeRowView(_ kind: TranscriptTableCellKind) -> any TranscriptCollectionRowView {
      switch kind {
      case .cliText: return TranscriptCollectionCLIMessage(style: textStyle)
      case .native(.cliFooter): return TranscriptCollectionCLIFooter(style: textStyle)
      case .native(.header):
        let view = TranscriptCollectionHistoryView(style: textStyle) { [weak self] in
          self?.requestOlder()
        }
        view.sizeChanged = { [weak self] in self?.scheduleRemeasure($0) }
        return view
      case .native(.footer):
        let view = TranscriptWorkingFooterView(style: textStyle)
        view.sizeChanged = { [weak self] in self?.scheduleRemeasure($0) }
        return view
      case .native(.activity):
        let view = TranscriptCollectionNoticeView(style: textStyle, disclosures: disclosures)
        view.sizeChanged = { [weak self] in self?.scheduleRemeasure($0) }
        return view
      case .native(.worked):
        let view = TranscriptCollectionFoldView(style: textStyle, disclosures: disclosures)
        view.sizeChanged = { [weak self] in self?.scheduleRemeasure($0) }
        return view
      case .smartRouting, .sentMessage, .toolSummary, .native(.tools): return makeToolHost(kind)
      case .native(.answer):
        let cell = TranscriptCollectionImageCell(style: textStyle)
        cell.sizeChanged = { [weak self] in self?.scheduleRemeasure($0) }
        return cell
      case .text(let row): return makeTextRow(row)
      default: return makeHost()
      }
    }

    func makeHost() -> TranscriptCollectionRowHost {
      hostsMade += 1
      let host = TranscriptCollectionRowHost(environment: environment)
      host.heightChanged = { [weak self] host, height in self?.hostLaidOut(host, height: height) }
      return host
    }

    /// Shows row `index` in `host`, measured now if it has to be, its height laid out next pass.
    func present(_ index: Int, in host: any TranscriptCollectionRowView) {
      if model.needsMeasure(at: index) {
        if measure(index, with: host) { noteNextPass(index) }
      } else {
        host.show(model.rows[index], version: model.version(at: index), width: model.width)
      }
    }

    /// The view showing row `index` in a cell on screen.
    func realizedHost(at index: Int) -> (any TranscriptCollectionRowView)? {
      guard model.rows.indices.contains(index), index < itemCount else { return nil }
      let cell = collectionView.cellForItem(at: IndexPath(item: index, section: 0))
      guard let host = (cell as? TranscriptCollectionCell)?.host,
        host.shownID == model.rows[index].id
      else { return nil }
      return host
    }

    /// Measure the row and switch to a block view if a drawing would exceed the layer limits.
    /// - Returns: Whether the layout has another height for it.
    @discardableResult
    func measure(_ index: Int, with host: any TranscriptCollectionRowView) -> Bool {
      // Before the viewport has a width there is nothing to measure at.
      guard model.width > 0 else { return false }
      let row = model.rows[index]
      host.show(row, version: model.version(at: index), width: model.width)
      guard host.shownID == row.id else {
        if !isConfiguring { reconfigureRealized(index) }
        return measureAway(index)
      }
      return record(host.idealHeight(at: model.width), at: index)
    }

    /// Keep the measured view for display. A settled drawing can supply just its height.
    /// During a resize a parked drawing can stand in until the new one arrives.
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

    /// Measures row `index`, far from view: a settled message drawn as text from its run's
    /// size, another row in its kind's measuring host.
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

    /// A CLI message can take its document’s height without installing a text view or menus.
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

    /// Measures the rows whose cells are on screen, at the current width and metrics.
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

    /// Tells the layout rows' heights changed, keeping the reader in place: at the bottom while
    /// following, else on the row under the viewport's top.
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

    /// A row measured while its cell was made: the layout takes its height on the next pass.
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

    /// How many times a host is measured again for one content before its reports are let go,
    /// so a layout that disagrees with its own measurement does not measure it again and again.
    static let remeasureLimit = 2

    /// Remeasure expanded folds and newly loaded images on the next pass.
    func hostLaidOut(_ host: TranscriptCollectionRowHost, height: CGFloat) {
      // Only a row measured for what the host shows; one not measured yet is measured anyway.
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

    /// A text row's drawing at a new width landed at another height: the row takes it, and the
    /// reader keeps their share of the row they read, as the width change kept it.
    func drawingLanded(_ view: TranscriptCollectionTextView) {
      guard let shown = view.shown, let index = model.index(of: shown.id),
        shown.version == model.version(at: index), abs(shown.width - model.width) < 0.5
      else { return }
      measurements += 1
      if model.record(view.idealHeight(at: model.width), at: index) {
        noteHeights([index], proportionally: true)
      }
    }

    /// The rows from `minY` to `maxY` that need measuring, top to bottom, or bottom to top for
    /// `upward`.
    func rowsNeedingMeasure(from minY: CGFloat, to maxY: CGFloat, upward: Bool = false) -> [Int] {
      let rows = offsets.rows(from: minY, to: maxY).filter {
        model.rows.indices.contains($0) && model.needsMeasure(at: $0)
      }
      return upward ? rows.reversed() : rows
    }

    // MARK: Older history

    func checkOlderHistory() {
      guard let state, state.hasMoreHistory else {
        historyPrefetch.requestedTop = nil
        return
      }
      guard isShown, !needsFraming, linkedMessageID() == nil, !position.seeksTop,
        !state.isHydrating,
        !state.isLoadingHistory,
        actions.loadOlder != nil
      else { return }
      let near = TranscriptHistoryPrefetch.needsPage(
        distanceToStart: collectionView.contentOffset.y + insets.top,
        viewportHeight: collectionView.bounds.height)
      if historyPrefetch.shouldRead(nearStart: near, firstRow: state.rows.first?.id) {
        actions.loadOlder?()
      }
    }

    /// Explicit navigation can retry the same page after a failed read.
    func requestOlder() {
      guard let state, state.hasMoreHistory, !state.isLoadingHistory else { return }
      historyPrefetch.requestedTop = state.rows.first?.id
      actions.loadOlder?()
    }

    // MARK: Rows on screen

    func reportVisibleRows(force: Bool = false) {
      guard !offsets.isEmpty, offsets.count == model.rows.count else { return }
      let top = collectionView.contentOffset.y + insets.top
      let range = offsets.rows(from: top, to: top + visibleHeight)
      guard force || range != visibleRange else { return }
      visibleRange = range
      guard !awaitsVisibleReport else { return }
      awaitsVisibleReport = true
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.awaitsVisibleReport = false
          self.visibleRowsChanged(self.model.rowIndex, self.visibleRange)
        }
      }
    }

    /// The ids of the rows on screen, top to bottom.
    var visibleRowIDs: [String] {
      visibleRange.filter { model.ids.indices.contains($0) }.map { model.ids[$0] }
    }

    // MARK: Idle measuring

    /// After scrolling settles, measure nearby rows in short passes and keep the nearest views.
    func schedulePrefetch() {
      prefetchGeneration += 1
      prewarmDeferred = [:]
      let generation = prefetchGeneration
      let offset = collectionView.contentOffset.y
      MainRunLoop.perform(after: Self.prefetchDelay) { [weak self] in
        MainActor.assumeIsolated { self?.prefetch(generation, from: offset) }
      }
    }

    /// One pass of idle measuring, the list at content offset `offset` when the last ended.
    /// While the list moves (a scroll of its own, a follower kept at the end) it waits.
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
      // Measures row `index` if it needs it, unless the prewarm is still building or drawing
      // it: idle measuring goes on past it, to the block views beyond, and comes back to it.
      // `false` once rows are out of reach.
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
      // The rows passed for the prewarm, once it has them or patience runs out.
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
      // Give pending drawings and grids another idle pass.
      if isDone {
        MainRunLoop.perform(after: Self.prewarmWait, next)
      } else {
        MainRunLoop.perform(next)
      }
    }

    /// Whether the list moved since idle measuring's last pass left it at `offset`: it looks
    /// again a while later.
    func waitsForStillness(_ generation: Int, since offset: CGFloat) -> Bool {
      let now = collectionView.contentOffset.y
      guard abs(now - offset) >= 0.5 else { return false }
      MainRunLoop.perform(after: Self.prefetchDelay) { [weak self] in
        MainActor.assumeIsolated { self?.prefetch(generation, from: now) }
      }
      return true
    }

    func startingCursor() -> (above: Int, below: Int) {
      let range = visibleRange.isEmpty ? (model.rows.count..<model.rows.count) : visibleRange
      return (range.lowerBound - 1, range.upperBound)
    }
  }

  // MARK: - Steps

  extension TranscriptCollectionController {
    /// A tap on the status bar scrolls to the top: the reader asked for earlier rows.
    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
      follow.readEarlier()
      return true
    }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
      checkOlderHistory()
    }

    func cancelSeekingTop() {
      guard position.seeksTop else { return }
      position.endSeekingTop()
      releaseRows()
    }

    func moveToTop() {
      if let first = model.rows.first { show(first.id, at: .top) }
    }

    /// Frames a session's latest turn once its rows are there and the viewport has its size.
    /// - Returns: Whether it framed now.
    func frameIfReady() -> Bool {
      guard needsFraming, hasRows, state?.isHydrating == false, model.width > 0,
        collectionView.bounds.height > 0, offsets.count == model.rows.count
      else { return false }
      needsFraming = false
      frameOpening()
      checkOlderHistory()
      return true
    }

    /// Moves to the previous or next user message from the rows on screen, as the Mac's list
    /// does; with none above, older history loads, and with none below, the newest row shows.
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
