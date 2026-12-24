import Foundation
import Observation

#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

/// Where previous and next user message go, from the rows on screen (web `UserMessageNav`).
nonisolated enum TranscriptNavigation {
  /// A direction to move.
  enum Direction {
    /// The user message above the top of the screen.
    case previous
    /// The user message below the top of the screen.
    case next
  }

  /// Walk out from the first visible row, stopping at the nearest user message.
  static func target<Rows: BidirectionalCollection>(
    _ direction: Direction, in rows: Rows, from top: Rows.Index?,
    isUserMessage: (Rows.Element) -> Bool
  ) -> Rows.Element? {
    switch direction {
    case .previous:
      return rows[..<(top ?? rows.endIndex)].last(where: isUserMessage)
    case .next:
      guard let top else { return nil }
      return rows[rows.index(after: top)...].first(where: isUserMessage)
    }
  }

  /// The segment ids that are user messages.
  static func userMessages(_ entries: [SegmentEntry]) -> Set<String> {
    Set(entries.lazy.filter(\.isUserMessage).map(\.id))
  }
}

nonisolated extension SegmentEntry {
  var isUserMessage: Bool {
    if case .item(let item) = segment { return item.isUserMessage }
    return false
  }
}

/// Refill the history above a viewport once for each new first row. A failed read leaves the
/// same frontier, so scrolling in place cannot start a retry loop.
struct TranscriptHistoryPrefetch {
  var requestedTop: String?

  static func needsPage(distanceToStart: CGFloat, viewportHeight: CGFloat) -> Bool {
    viewportHeight > 0 && distanceToStart < viewportHeight * 8
  }

  mutating func shouldRead(nearStart: Bool, firstRow: String?) -> Bool {
    guard nearStart else {
      requestedTop = nil
      return false
    }
    guard let firstRow, firstRow != requestedTop else { return false }
    requestedTop = firstRow
    return true
  }
}

/// Where the reads of older history stand, for the transcript to act when one ends.
struct HistoryRead: Equatable {
  var isLoading: Bool
  /// How many reads ended so far.
  var ended: Int
}

/// Scroll facts the transcript acts on but never renders, so updating them on every scroll does
/// not re-render the rows.
@MainActor
final class TranscriptReadingPosition {
  var historyPrefetch = TranscriptHistoryPrefetch()
  var nearHistoryStart = false
  /// The segment ids on screen.
  var visible: Set<String> = []
  /// The top segment when older history was requested; it is put back at the top once the
  /// older rows land above it.
  var prependAnchor: String?
  /// Older history was requested and its rows have not landed yet.
  var awaitsPage = false
  /// Jump to top is paging in the rest of the history first.
  var seeksTop = false
  /// The first loaded row when older history was requested, to tell whether the page added any.
  var topBeforePage: String?
  /// Jump to top has read all it can, and goes to the top once the list shows those rows.
  var arrivesAtTop = false

  /// Another session opened.
  func reset() {
    visible = []
    historyPrefetch = TranscriptHistoryPrefetch()
    topBeforePage = nil
    endSeekingTop()
  }

  /// What a finished read of older history asks for.
  enum PageOutcome {
    /// Nothing more: no jump is under way.
    case settled
    /// Jump to top reads the next page.
    case readNext
    /// Jump to top has read all it can and goes to the top.
    case arrive
  }

  /// A read of older history ended, before or after its rows reach the list. Jump to top keeps
  /// reading while pages add rows and more remain; a failed or empty page ends it where it is.
  /// - Parameters:
  ///   - sourceTop: The first loaded row now.
  ///   - hasMore: Older history remains and can be read.
  /// - Returns: What to do next.
  func pageEnded(sourceTop: String?, hasMore: Bool) -> PageOutcome {
    let added = sourceTop != topBeforePage
    if !added {
      // Nothing lands above, so no row waits to be put back.
      awaitsPage = false
      prependAnchor = nil
    }
    guard seeksTop else { return .settled }
    if added, hasMore { return .readNext }
    arrivesAtTop = true
    return .arrive
  }

  /// Jump to top arrived, or was given up.
  func endSeekingTop() {
    prependAnchor = nil
    awaitsPage = false
    seeksTop = false
    arrivesAtTop = false
  }
}

/// The reader's own scrolling and pointer position control the transient jump-to-top button.
@MainActor
@Observable
final class ScrollTopTracker {
  @ObservationIgnored private var lastOffset: CGFloat = 0
  @ObservationIgnored private var isScrolling = false
  @ObservationIgnored private var lastRevealAt = ContinuousClock.now
  @ObservationIgnored private var hideTask: Task<Void, Never>?
  private var isHovering = false
  private var scrolledUp = false
  private var isAtTop = true

  func isShown(hasMoreHistory: Bool) -> Bool {
    (isHovering || scrolledUp) && (hasMoreHistory || !isAtTop)
  }

  func hover(_ hovering: Bool) {
    guard hovering != isHovering else { return }
    if hovering { updateIsAtTop() }
    isHovering = hovering
  }

  func phaseChanged(_ scrolling: Bool) {
    isScrolling = scrolling
    if !scrolling { updateIsAtTop() }
  }

  /// Reveals the pill while the reader scrolls up, and hides it once they stop or turn back.
  func scrolled(to offset: CGFloat) {
    let delta = offset - lastOffset
    lastOffset = offset
    // A layout pass moved the offset, not the reader: no state, so no further pass.
    guard isScrolling else { return }
    let atTop = updateIsAtTop()
    switch ScrollTopReveal.change(delta: delta, isAtTop: atTop, isRevealed: scrolledUp) {
    case .reveal:
      if !scrolledUp { scrolledUp = true }
      lastRevealAt = .now
      if hideTask == nil { hideTask = Task { await hideOnceStill() } }
    case .hide:
      hideTask?.cancel()
      hideTask = nil
      scrolledUp = false
    case .unchanged:
      break
    }
  }

  /// Hides the pill ``scrollReveal`` after the latest scroll up, waiting on while scrolls up
  /// during the wait move its end.
  private func hideOnceStill() async {
    var since = lastRevealAt
    var end = since + Theme.Timing.pause(ScrollTopReveal.scrollReveal)
    while end > .now {
      do {
        try await Task.sleep(until: end, clock: .continuous)
      } catch {
        return  // The reader turned back down, which hid the pill already.
      }
      guard lastRevealAt != since else { break }
      since = lastRevealAt
      end = since + Theme.Timing.pause(ScrollTopReveal.scrollReveal)
    }
    hideTask = nil
    scrolledUp = false
  }

  /// Reads the last offset into ``isAtTop``: while scrolling, when a scroll ends, and when the
  /// pointer reaches the top band.
  /// - Returns: Whether the transcript is at its top.
  @discardableResult
  private func updateIsAtTop() -> Bool {
    let atTop = ScrollTopReveal.isAtTop(lastOffset, wasAtTop: isAtTop)
    if atTop != isAtTop { isAtTop = atTop }
    return atTop
  }
}

/// What a scroll does to the "Jump to top" pill. Only the reader's own scrolling (or a jump)
/// should reach it: a layout pass also moves the offset (rows measured, history paged in), and
/// state written from those schedules another pass, which can move it again without end.
enum ScrollTopReveal: Equatable {
  case reveal, hide, unchanged

  static let band: CGFloat = 140
  static let scrollReveal: Duration = .seconds(2)

  /// Whether `offset` (points below the top) is at the top. Once there, a few points of
  /// re-measured rows do not leave it.
  static func isAtTop(_ offset: CGFloat, wasAtTop: Bool) -> Bool {
    offset <= (wasAtTop ? 8 : 1)
  }

  /// The pill's change for a scroll of `delta` points (negative is up).
  static func change(delta: CGFloat, isAtTop: Bool, isRevealed: Bool) -> Self {
    if delta < -1, !isAtTop { return .reveal }
    if delta > 1, isRevealed { return .hide }
    return .unchanged
  }
}

// MARK: - TranscriptFollow

/// The transcript's reading position rules.
///
/// - It opens following the newest output, then frames the latest question: a turn too long to
///   fit stops following there, where the reader starts its answer.
/// - Incoming output scrolls only while following, and never while the user's finger (or
///   trackpad) is moving the transcript; the catch-up waits until the scroll ends.
/// - A user scroll that ends away from the bottom stops following. From then on incoming output
///   never moves the reading position; it marks that there is something new, and "Jump to
///   latest" shows until the user jumps or scrolls back to the bottom.
/// - A message the user sends is such a jump: it follows again from the newest row, until a
///   scroll of theirs ends away from the bottom.
nonisolated struct TranscriptFollow: Equatable {
  /// Incoming output scrolls to the newest row.
  private(set) var follows = true
  /// The user is dragging or a fling is decelerating.
  private(set) var isUserScrolling = false
  /// Output arrived while the user was reading earlier rows.
  private(set) var hasUnseenOutput = false
  /// The visible bottom is within reach of the content's end.
  private(set) var isNearBottom = true
  /// Output arrived mid-scroll while following; scroll once the user lets go.
  private var owesCatchUp = false
  /// Opening scrolled to the latest question and hasn't heard where that landed.
  private var awaitsFrameLanding = false

  /// Waits as long as a framing scroll may take to report leaving the end. It lands in the next
  /// layout, which a busy main thread holds back; each step needs that thread free, so a stall
  /// pauses this wait instead of using it up.
  @MainActor
  static func waitForFrameLanding() async throws {
    for _ in 0..<10 {
      try await Task.sleep(for: Theme.Timing.pause(.milliseconds(50)))
    }
  }

  /// "Jump to latest" shows while not following, except while framing is still at the end.
  var showsJumpToLatest: Bool { !follows && !(awaitsFrameLanding && isNearBottom) }

  /// The pill's title.
  var jumpTitle: String { pill.title }

  /// What the "Jump to latest" pill shows. The transcript re-renders only when this changes,
  /// not for every change of the rules' other state.
  struct Pill: Equatable {
    var isShown = false
    var hasUnseenOutput = false

    var title: String { hasUnseenOutput ? "New output" : "Jump to latest" }
  }

  /// The pill's look now.
  var pill: Pill { Pill(isShown: showsJumpToLatest, hasUnseenOutput: hasUnseenOutput) }

  /// The scroll phase changed.
  /// - Parameter isUserScrolling: The user is dragging, interacting or decelerating.
  /// - Returns: Whether to scroll to the newest row now.
  mutating func scrollPhaseChanged(isUserScrolling: Bool) -> Bool {
    let ended = self.isUserScrolling && !isUserScrolling
    self.isUserScrolling = isUserScrolling
    guard ended else { return false }
    let catchUp = owesCatchUp
    owesCatchUp = false
    if isNearBottom { follow() }
    return follows && catchUp
  }

  /// The scroll geometry changed, from a user scroll or from content growing.
  /// - Parameter isNearBottom: The visible bottom is near the content's end.
  mutating func geometryChanged(isNearBottom: Bool) {
    self.isNearBottom = isNearBottom
    // Growth below a still reader is not the reader moving: only a user scroll changes the mode.
    guard isUserScrolling else { return }
    if isNearBottom {
      // Back at the bottom with output the reader has not seen: catch up when they let go.
      if hasUnseenOutput { owesCatchUp = true }
      follow()
    } else {
      follows = false
    }
  }

  /// New output arrived.
  /// - Returns: Whether to scroll to the newest row now.
  mutating func contentChanged() -> Bool {
    guard follows else {
      hasUnseenOutput = true
      return false
    }
    if isUserScrolling {
      owesCatchUp = true
      return false
    }
    return true
  }

  /// The user asked for the newest row (the pill or Jump to Latest).
  /// Rows that resize after layout (a diff preview, an image) keep a following, still reader at
  /// the bottom; they are not new output.
  func layoutGrew() -> Bool {
    follows && !isUserScrolling
  }

  mutating func jumpToLatest() {
    follow()
  }

  /// The user navigated to an earlier message: stop following, as a scroll up would.
  mutating func readEarlier() {
    follows = false
    owesCatchUp = false
    awaitsFrameLanding = false
  }

  /// Opening a session scrolls to its latest question: nothing follows until that lands.
  mutating func frameLatest() {
    readEarlier()
    awaitsFrameLanding = true
  }

  /// No word that framing left the end, so the turn fits and the reader keeps following.
  mutating func frameLandingWaitEnded() {
    guard awaitsFrameLanding else { return }
    awaitsFrameLanding = false
    if isNearBottom { follow() }
  }

  /// Another session opened: start again at its newest row.
  mutating func reset() {
    self = Self()
  }

  private mutating func follow() {
    follows = true
    hasUnseenOutput = false
    awaitsFrameLanding = false
  }
}

// MARK: - FollowedHeights

/// Content heights a following transcript recently grew between. After a scroll to the bottom
/// the lazy rows above the viewport are estimated again, and in a short viewport the content can
/// fall back to where it was and grow to a height already reached, or to a new estimate from the
/// same start; following that would repeat every frame. New output grows on from where the last
/// growth ended, so only a repeat is let go.
nonisolated struct FollowedHeights {
  /// How long a height counts as recent after it last came back.
  static let memory: TimeInterval = 2

  private var reached: [Recent] = []
  private var starts: [Recent] = []

  private struct Recent {
    var height: CGFloat
    var seen: Date
  }

  /// Whether growth from `start` to `height` should be followed: not when the content reached
  /// `height`, or grew from `start`, within ``memory`` seconds. Remembers both either way.
  mutating func follows(_ height: CGFloat, from start: CGFloat, at now: Date = Date()) -> Bool {
    let wasReached = Self.remember(height, in: &reached, at: now)
    let wasStart = Self.remember(start, in: &starts, at: now)
    return !wasReached && !wasStart
  }

  /// Keeps `height` in `list`, dropping expired entries.
  /// - Returns: Whether it was there already.
  private static func remember(_ height: CGFloat, in list: inout [Recent], at now: Date) -> Bool {
    list.removeAll { now.timeIntervalSince($0.seen) > memory }
    if let index = list.firstIndex(where: { abs($0.height - height) < 1 }) {
      list[index].seen = now
      return true
    }
    list.append(Recent(height: height, seen: now))
    return false
  }
}

// MARK: - LayoutScrollBudget

/// How many scrolls layout alone may ask of a transcript. A scroll to the bottom has the lazy
/// rows above estimated again, which can change the very geometry that asked for it; unchecked,
/// that repeats without the main thread returning to its run loop. Something happening pays for
/// a few scrolls: new content, the reader moving, a viewport size it has not just had, layout
/// having been still a while. Layout answering its own scrolls uses them up and is refused
/// until something happens again; a reader at the bottom is put back there once layout rests.
nonisolated struct LayoutScrollBudget: Equatable, CustomStringConvertible {
  /// How many scrolls are paid for.
  struct Limits: Equatable {
    /// Scrolls one cause pays for.
    var perCause = 24
    /// Scrolls before the main thread is next back at its run loop.
    var perTurn = 4
    /// How long layout must be still before its next change pays for scrolls: a loop changes
    /// every frame, a reader opening a card now and then does not.
    var quiet: TimeInterval = 1

    /// No limit, to watch what layout does unchecked.
    static let none = Self(perCause: .max, perTurn: .max)
  }

  /// A part of the viewport that layout or the user resizes.
  enum Side: Equatable {
    case width
    case dock
  }

  /// How many times a size may be reached within ``memory`` and still pay for scrolls: a resize
  /// passes a size a few times, a loop keeps returning to the same ones.
  static let repeats = 3
  /// How long a size counts as recent after it last came back.
  static let memory: TimeInterval = 2

  private struct Seen: Equatable {
    var side: Side
    var size: CGFloat
    var seenAt: Date
    var count = 1
  }

  let limits: Limits
  private var remaining: Int
  private var spentThisTurn = 0
  private var owesBottom = false
  /// A scroll to the bottom was refused with the budget spent, and waits for layout to rest.
  private(set) var awaitsRest = false
  private var seen: [Seen] = []
  private var lastChange: Date?

  init(_ limits: Limits = Limits()) {
    self.limits = limits
    remaining = limits.perCause
  }

  var description: String {
    "\(remaining) left, \(spentThisTurn) this turn\(owesBottom ? ", owes the bottom" : "")"
      + (awaitsRest ? ", awaits rest" : "")
  }

  /// New output arrived or rows changed.
  mutating func contentChanged() {
    remaining = limits.perCause
  }

  /// The reader scrolled, jumped or opened another session: what layout owed them is void.
  mutating func readerMoved() {
    remaining = limits.perCause
    owesBottom = false
    awaitsRest = false
  }

  /// A side of the viewport changed size, which pays for scrolls unless the size keeps
  /// coming back.
  mutating func viewportChanged(_ side: Side, to size: CGFloat, at now: Date = Date()) {
    layoutChanged(at: now)
    seen.removeAll { now.timeIntervalSince($0.seenAt) > Self.memory }
    if let index = seen.firstIndex(where: { $0.side == side && abs($0.size - size) < 1 }) {
      seen[index].seenAt = now
      seen[index].count += 1
      if seen[index].count > Self.repeats { return }
    } else {
      seen.append(Seen(side: side, size: size, seenAt: now))
    }
    remaining = limits.perCause
  }

  /// The content's height changed, or layout asked for a scroll. The first change after the
  /// quiet time without one pays for scrolls.
  mutating func layoutChanged(at now: Date = Date()) {
    if let lastChange, now.timeIntervalSince(lastChange) > limits.quiet {
      remaining = limits.perCause
    }
    lastChange = now
  }

  /// Takes one scroll from the budget.
  /// - Parameters:
  ///   - keepsBottom: The scroll keeps a reader at the bottom, so one refused only for this
  ///     turn is owed when the turn ends, and one refused with the budget spent when layout rests.
  ///   - now: The time of the scroll.
  /// - Returns: Whether to scroll.
  mutating func spend(keepsBottom: Bool, at now: Date = Date()) -> Bool {
    layoutChanged(at: now)
    guard remaining > 0 else {
      if keepsBottom { awaitsRest = true }
      return false
    }
    guard spentThisTurn < limits.perTurn else {
      if keepsBottom { owesBottom = true }
      return false
    }
    remaining -= 1
    spentThisTurn += 1
    if keepsBottom { awaitsRest = false }
    return true
  }

  /// Whether the scroll to the bottom that waits for layout to rest is due: nothing changed
  /// for the quiet time, which a loop never allows.
  mutating func rested(at now: Date = Date()) -> Bool {
    guard awaitsRest, let lastChange, now.timeIntervalSince(lastChange) > limits.quiet
    else { return false }
    awaitsRest = false
    return true
  }

  /// How long until layout will have rested, if nothing changes meanwhile.
  func untilRest(at now: Date = Date()) -> TimeInterval {
    guard let lastChange else { return 0 }
    return max(0, limits.quiet - now.timeIntervalSince(lastChange))
  }

  /// The main thread got back to its run loop.
  /// - Returns: Whether a scroll to the bottom is owed from the turn that ended.
  mutating func turnEnded() -> Bool {
    spentThisTurn = 0
    let owed = owesBottom
    owesBottom = false
    return owed
  }
}

// MARK: - TranscriptQuoteHistory

#if os(macOS)
  /// Plain text from the rows a drag passes, kept independently of AppKit's reusable row views.
  @MainActor
  final class TranscriptQuoteHistory {
    typealias Piece = TranscriptDragSelection.Piece

    struct End {
      let pieces: [Piece]
      let index: Int
      var piece: Piece { pieces[index] }
      let point: CGPoint
      let down: Bool
      let shown: TranscriptTableShown
      let part: Int
    }

    private struct Target {
      let index: Int
      let down: Bool
      let shown: TranscriptTableShown
      let part: Int
    }

    private struct Position {
      let row: String
      let version: Int
      let part: Int
      let prefix: String
      let suffix: String
    }

    private weak var controller: TranscriptTableController?
    private let session: String?
    private let start: Position
    private var rows: [String: (version: Int, parts: [String])] = [:]

    init?(controller: TranscriptTableController, origin: MessageTextKitView, anchor: Int) {
      let table = controller.tableView
      let index = table.row(for: origin)
      guard let cell = controller.realizedCell(at: index), let shown = cell.shown,
        let part = Self.parts(of: cell).firstIndex(where: { $0.contains(origin) })
      else { return nil }
      start = Self.position(shown, part: part, in: origin, offset: anchor)
      self.controller = controller
      session = controller.sessionID
    }

    private static func parts(of cell: any TranscriptTableCell) -> [Piece] {
      TranscriptDragSelection.pieces(in: cell).filter {
        $0.document != nil || $0.displayedText != nil
      }
    }

    private static func position(
      _ shown: TranscriptTableShown, part: Int, in editor: MessageTextKitView, offset: Int
    ) -> Position {
      let length = editor.string.utf16.count
      let offset = min(max(0, offset), length)
      return Position(
        row: shown.id, version: shown.version, part: part,
        prefix: editor.copiedText(in: NSRange(location: 0, length: offset)),
        suffix: editor.copiedText(in: NSRange(location: offset, length: length - offset)))
    }

    func rememberViewport() {
      guard let controller, controller.sessionID == session else { return }
      let table = controller.tableView
      let range = table.rows(in: table.visibleRect)
      guard range.location != NSNotFound else { return }
      for index in range.location..<NSMaxRange(range) {
        guard let cell = controller.realizedCell(at: index), let shown = cell.shown,
          rows[shown.id]?.version != shown.version
        else { continue }
        rows[shown.id] = (shown.version, Self.parts(of: cell).compactMap(\.plainText))
      }
    }

    var needsVisibleOwner: Bool {
      guard let controller, controller.sessionID == session,
        let index = controller.model.index(of: start.row),
        controller.model.version(at: index) == start.version
      else { return true }
      guard let cell = controller.realizedCell(at: index) else { return true }
      let pieces = Self.parts(of: cell)
      guard pieces.indices.contains(start.part) else { return true }
      let clip = controller.clipView
      return !pieces[start.part].frame.intersects(clip.convert(clip.bounds, to: nil))
    }

    func text(through end: End, editor: MessageTextKitView?) -> String? {
      guard let controller, controller.sessionID == session,
        let first = controller.model.index(of: start.row),
        controller.model.version(at: first) == start.version,
        let last = controller.model.index(of: end.shown.id)
      else { return nil }
      let position: Position
      if let editor {
        let offset = editor.characterIndexForInsertion(at: editor.convert(end.point, from: nil))
        position = Self.position(end.shown, part: end.part, in: editor, offset: offset)
      } else if let text = end.piece.displayedText {
        position = Position(
          row: end.shown.id, version: end.shown.version, part: end.part,
          prefix: text, suffix: text)
      } else {
        return nil
      }
      let lower = end.down ? start : position
      let upper = end.down ? position : start
      var fragments: [String] = []
      for index in min(first, last)...max(first, last) {
        let id = controller.model.ids[index]
        guard let row = rows[id], row.version == controller.model.version(at: index) else {
          return nil
        }
        for (part, text) in row.parts.enumerated() {
          if id == lower.row, part < lower.part { continue }
          if id == upper.row, part > upper.part { break }
          let fragment =
            id == lower.row && part == lower.part
            ? lower.suffix : id == upper.row && part == upper.part ? upper.prefix : text
          if !fragment.isEmpty { fragments.append(fragment) }
        }
      }
      guard !fragments.isEmpty else { return nil }
      return fragments.joined(separator: "\n")
    }

    func visibleEnd(at point: CGPoint) -> End? {
      guard let controller, controller.sessionID == session,
        let startIndex = controller.model.index(of: start.row),
        controller.model.version(at: startIndex) == start.version
      else { return nil }
      let clip = controller.clipView
      let table = controller.tableView
      let viewport = clip.convert(clip.bounds, to: nil)
      guard point.x >= viewport.minX, point.x < viewport.maxX, needsVisibleOwner else { return nil }
      let point = CGPoint(x: point.x, y: min(max(viewport.minY + 1, point.y), viewport.maxY - 1))
      let visible = table.rows(in: table.visibleRect)
      guard visible.location != NSNotFound else { return nil }
      var pieces: [Piece] = []
      var closest: Target?
      var closestDistance = CGFloat.infinity
      for row in visible.location..<NSMaxRange(visible) {
        guard let cell = controller.realizedCell(at: row), let shown = cell.shown else { continue }
        for (part, piece) in Self.parts(of: cell).enumerated() {
          let frame = piece.frame
          guard frame.intersects(viewport) else { continue }
          pieces.append(piece)
          let distance = max(frame.minY - point.y, point.y - frame.maxY, 0)
          if distance < closestDistance {
            closestDistance = distance
            closest = Target(
              index: pieces.count - 1,
              down: row == startIndex ? part > start.part : row > startIndex, shown: shown,
              part: part)
          }
        }
      }
      guard let closest else { return nil }
      return End(
        pieces: pieces, index: closest.index, point: point,
        down: closest.down, shown: closest.shown, part: closest.part)
    }
  }
#endif

// MARK: - TranscriptQuotePicker

#if os(iOS)
  /// One native text selection spanning neighboring messages, independent of collection cell reuse.
  @MainActor
  final class TranscriptQuotePicker: UIViewController, UITextViewDelegate {
    static let actionTitle = "Select Across Messages\u{2026}"

    struct Message {
      let id: String
      let text: String
    }

    let textView = UITextView(usingTextLayoutManager: true)
    var neighbor: ((String, Bool) -> Message?)?
    var reply: ((String) -> Void)?
    var ask: ((String) -> Void)?
    private let start: Message
    private let initialRange: NSRange
    private var earlier: Message?
    private var later: Message?
    private lazy var earlierButton = neighborButton(earlier: true)
    private lazy var laterButton = neighborButton(earlier: false)

    init(start: Message, selection: NSRange?) {
      self.start = start
      let whole = NSRange(location: 0, length: start.text.utf16.count)
      initialRange = selection.map { NSIntersectionRange($0, whole) } ?? whole
      super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
      super.viewDidLoad()
      title = "Select Across Messages"
      navigationItem.rightBarButtonItem = UIBarButtonItem(
        systemItem: .done,
        primaryAction: UIAction { [weak self] _ in
          self?.dismiss(animated: true)
        })
      view.backgroundColor = .systemBackground
      textView.translatesAutoresizingMaskIntoConstraints = false
      textView.isEditable = false
      textView.isSelectable = true
      textView.font = .preferredFont(forTextStyle: .body)
      textView.adjustsFontForContentSizeCategory = true
      textView.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
      textView.accessibilityIdentifier = "transcript-quote-text"
      textView.delegate = self
      view.addSubview(textView)
      let area = view.safeAreaLayoutGuide
      NSLayoutConstraint.activate([
        textView.leadingAnchor.constraint(equalTo: area.leadingAnchor),
        textView.trailingAnchor.constraint(equalTo: area.trailingAnchor),
        textView.topAnchor.constraint(equalTo: area.topAnchor),
        textView.bottomAnchor.constraint(equalTo: area.bottomAnchor),
      ])
      toolbarItems = [earlierButton, .flexibleSpace(), laterButton]
      let previous = neighbor?(start.id, true)
      let next = neighbor?(start.id, false)
      let prefix = previous.map { $0.text + "\n\n" } ?? ""
      textView.text = prefix + start.text + (next.map { "\n\n" + $0.text } ?? "")
      textView.selectedRange = NSRange(
        location: prefix.utf16.count + initialRange.location, length: initialRange.length)
      earlier = neighbor?(previous?.id ?? start.id, true)
      later = neighbor?(next?.id ?? start.id, false)
      updateButtons()
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      let range = textView.selectedRange
      textView.becomeFirstResponder()
      textView.selectedRange = range
      textView.scrollRangeToVisible(range)
    }

    private func neighborButton(earlier: Bool) -> UIBarButtonItem {
      let title = earlier ? "Earlier Message" : "Later Message"
      return UIBarButtonItem(
        title: title, primaryAction: UIAction { [weak self] _ in self?.extend(earlier: earlier) })
    }

    func extend(earlier before: Bool) {
      guard let message = before ? earlier : later else { return }
      let selection = textView.selectedRange
      let added = before ? message.text + "\n\n" : "\n\n" + message.text
      let location = before ? 0 : textView.textStorage.length
      let text = NSAttributedString(
        string: added,
        attributes: [
          .font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: UIColor.label,
        ])
      textView.textStorage.insert(text, at: location)
      textView.selectedRange = NSRange(
        location: selection.location + (before ? text.length : 0), length: selection.length)
      if before {
        earlier = neighbor?(message.id, true)
      } else {
        later = neighbor?(message.id, false)
      }
      updateButtons()
      textView.scrollRangeToVisible(textView.selectedRange)
    }

    private func updateButtons() {
      earlierButton.isEnabled = earlier != nil
      laterButton.isEnabled = later != nil
    }

    func textView(
      _ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
      guard let source = textView.text, let selected = Range(range, in: source) else { return nil }
      let text = source[selected].trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { return nil }
      func action(_ title: String, target: @escaping (String) -> Void) -> UIAction {
        UIAction(title: title) { [weak self] _ in self?.dismiss(animated: true) { target(text) } }
      }
      let own = [
        reply.map { action("Reply", target: $0) },
        ask.map { action("Ask in Side Chat", target: $0) },
      ].compactMap { $0 }
      return UIMenu(
        children: Array(suggestedActions.prefix(1)) + own + suggestedActions.dropFirst())
    }
  }
#endif
