import Foundation
import Observation

#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

nonisolated enum TranscriptNavigation {
  enum Direction {
    case previous
    case next
  }
  static func target<Rows: BidirectionalCollection>(
    _ direction: Direction, in rows: Rows, from top: Rows.Index?,
    isUserMessage: (Rows.Element) -> Bool
  ) -> Rows.Element? {
    switch direction {
    case .previous: return rows[..<(top ?? rows.endIndex)].last(where: isUserMessage)
    case .next:
      guard let top else { return nil }
      return rows[rows.index(after: top)...].first(where: isUserMessage)
    }
  }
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

@MainActor
final class TranscriptReadingPosition {
  var historyPrefetch = TranscriptHistoryPrefetch()
  var nearHistoryStart = false
  var visible: Set<String> = []
  var prependAnchor: String?
  var awaitsPage = false
  var seeksTop = false
  var topBeforePage: String?
  var arrivesAtTop = false
  func reset() {
    visible = []
    historyPrefetch = TranscriptHistoryPrefetch()
    topBeforePage = nil
    endSeekingTop()
  }

  enum PageOutcome {
    case settled
    case readNext
    case arrive
  }
  func pageEnded(sourceTop: String?, hasMore: Bool) -> PageOutcome {
    let added = sourceTop != topBeforePage
    if !added {
      (awaitsPage, prependAnchor) = (false, nil)
    }
    guard seeksTop else { return .settled }
    if added, hasMore { return .readNext }
    arrivesAtTop = true
    return .arrive
  }
  func endSeekingTop() {
    (prependAnchor, awaitsPage, seeksTop, arrivesAtTop) = (nil, false, false, false)
  }
}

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
  func scrolled(to offset: CGFloat) {
    let delta = offset - lastOffset
    lastOffset = offset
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
    case .unchanged: break
    }
  }
  private func hideOnceStill() async {
    var since = lastRevealAt
    var end = since + Theme.Timing.pause(ScrollTopReveal.scrollReveal)
    while end > .now {
      do { try await Task.sleep(until: end, clock: .continuous) } catch { return }
      guard lastRevealAt != since else { break }
      since = lastRevealAt
      end = since + Theme.Timing.pause(ScrollTopReveal.scrollReveal)
    }
    hideTask = nil
    scrolledUp = false
  }
  @discardableResult
  private func updateIsAtTop() -> Bool {
    let atTop = ScrollTopReveal.isAtTop(lastOffset, wasAtTop: isAtTop)
    if atTop != isAtTop { isAtTop = atTop }
    return atTop
  }
}

enum ScrollTopReveal: Equatable {
  case reveal, hide, unchanged
  static let band: CGFloat = 140
  static let scrollReveal: Duration = .seconds(2)
  static func isAtTop(_ offset: CGFloat, wasAtTop: Bool) -> Bool { offset <= (wasAtTop ? 8 : 1) }
  static func change(delta: CGFloat, isAtTop: Bool, isRevealed: Bool) -> Self {
    if delta < -1, !isAtTop { return .reveal }
    if delta > 1, isRevealed { return .hide }
    return .unchanged
  }
}

nonisolated struct TranscriptFollow: Equatable {
  private(set) var follows = true
  private(set) var isUserScrolling = false
  private(set) var hasUnseenOutput = false
  private(set) var isNearBottom = true
  private var owesCatchUp = false
  private var awaitsFrameLanding = false
  @MainActor
  static func waitForFrameLanding() async throws {
    for _ in 0..<10 { try await Task.sleep(for: Theme.Timing.pause(.milliseconds(50))) }
  }
  var showsJumpToLatest: Bool { !follows && !(awaitsFrameLanding && isNearBottom) }
  var jumpTitle: String { pill.title }

  struct Pill: Equatable {
    var isShown = false
    var hasUnseenOutput = false
    var title: String { hasUnseenOutput ? "New output" : "Jump to latest" }
  }
  var pill: Pill { Pill(isShown: showsJumpToLatest, hasUnseenOutput: hasUnseenOutput) }
  mutating func scrollPhaseChanged(isUserScrolling: Bool) -> Bool {
    let ended = self.isUserScrolling && !isUserScrolling
    self.isUserScrolling = isUserScrolling
    guard ended else { return false }
    let catchUp = owesCatchUp
    owesCatchUp = false
    if isNearBottom { follow() }
    return follows && catchUp
  }
  mutating func geometryChanged(isNearBottom: Bool) {
    self.isNearBottom = isNearBottom
    guard isUserScrolling else { return }
    if isNearBottom {
      if hasUnseenOutput { owesCatchUp = true }
      follow()
    } else {
      follows = false
    }
  }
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
  func layoutGrew() -> Bool { follows && !isUserScrolling }
  mutating func jumpToLatest() { follow() }
  mutating func readEarlier() {
    (follows, owesCatchUp, awaitsFrameLanding) = (false, false, false)
  }
  mutating func frameLatest() {
    readEarlier()
    awaitsFrameLanding = true
  }
  mutating func frameLandingWaitEnded() {
    guard awaitsFrameLanding else { return }
    awaitsFrameLanding = false
    if isNearBottom { follow() }
  }
  mutating func reset() { self = Self() }
  private mutating func follow() {
    (follows, hasUnseenOutput, awaitsFrameLanding) = (true, false, false)
  }
}

#if os(macOS)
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
#else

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
