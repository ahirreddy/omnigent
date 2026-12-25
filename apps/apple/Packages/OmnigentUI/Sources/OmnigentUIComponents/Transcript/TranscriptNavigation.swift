import CoreGraphics
import Foundation
import Observation
import OmnigentPlatform
import QuartzCore

#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif
nonisolated enum TranscriptNavigation {
  enum Direction { case previous, next }
  static func target<Rows: BidirectionalCollection>(
    _ direction: Direction, in rows: Rows, from top: Rows.Index?,
    isUserMessage: (Rows.Element) -> Bool
  ) -> Rows.Element? {
    switch direction {
    case .previous: rows[..<(top ?? rows.endIndex)].last(where: isUserMessage)
    case .next: top.flatMap { rows[rows.index(after: $0)...].first(where: isUserMessage) }
    }
  }
}
nonisolated extension SegmentEntry {
  var isUserMessage: Bool {
    if case .item(let item) = segment { item.isUserMessage } else { false }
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
@MainActor final class TranscriptReadingPosition {
  enum PageOutcome { case settled, readNext, arrive }
  var historyPrefetch = TranscriptHistoryPrefetch()
  var visible: Set<String> = []
  var prependAnchor, topBeforePage: String?
  var (awaitsPage, seeksTop, arrivesAtTop) = (false, false, false)
  func reset() {
    (visible, historyPrefetch, topBeforePage) = ([], .init(), nil)
    endSeekingTop()
  }
  func pageEnded(sourceTop: String?, hasMore: Bool) -> PageOutcome {
    let added = sourceTop != topBeforePage
    if !added { (awaitsPage, prependAnchor) = (false, nil) }
    guard seeksTop else { return .settled }
    if added, hasMore { return .readNext }
    arrivesAtTop = true
    return .arrive
  }
  func endSeekingTop() {
    (prependAnchor, awaitsPage, seeksTop, arrivesAtTop) = (nil, false, false, false)
  }
}
@MainActor @Observable final class ScrollTopTracker {
  @ObservationIgnored private var lastOffset: CGFloat = 0
  @ObservationIgnored private var isScrolling = false
  @ObservationIgnored private var lastRevealAt = ContinuousClock.now
  @ObservationIgnored private var hideTask: Task<Void, Never>?
  private var isHovering = false
  private var scrolledUp = false
  private var isAtTop = true
  func isShown(hasMoreHistory has: Bool) -> Bool { (isHovering || scrolledUp) && (has || !isAtTop) }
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
    switch ScrollTopReveal.change(delta: delta, isAtTop: updateIsAtTop(), isRevealed: scrolledUp) {
    case .reveal:
      if !scrolledUp { scrolledUp = true }
      lastRevealAt = .now
      if hideTask == nil {
        hideTask = Task {
          var since = lastRevealAt
          while true {
            let end = since + Theme.Timing.pause(ScrollTopReveal.scrollReveal)
            guard end > .now else { break }
            do { try await Task.sleep(until: end, clock: .continuous) } catch { return }
            guard lastRevealAt != since else { break }
            since = lastRevealAt
          }
          (hideTask, scrolledUp) = (nil, false)
        }
      }
    case .hide:
      hideTask?.cancel()
      (hideTask, scrolledUp) = (nil, false)
    case .unchanged: break
    }
  }
  @discardableResult private func updateIsAtTop() -> Bool {
    let atTop = ScrollTopReveal.isAtTop(lastOffset, wasAtTop: isAtTop)
    if atTop != isAtTop { isAtTop = atTop }
    return atTop
  }
}
enum ScrollTopReveal: Equatable {
  case reveal, hide, unchanged
  static let (band, scrollReveal): (CGFloat, Duration) = (140, .seconds(2))
  static func isAtTop(_ offset: CGFloat, wasAtTop: Bool) -> Bool { offset <= (wasAtTop ? 8 : 1) }
  static func change(delta: CGFloat, isAtTop: Bool, isRevealed: Bool) -> Self {
    delta < -1 && !isAtTop ? .reveal : (delta > 1 && isRevealed ? .hide : .unchanged)
  }
}
nonisolated struct TranscriptFollow: Equatable {
  struct Pill: Equatable {
    var isShown = false
    var hasUnseenOutput = false
    var title: String { hasUnseenOutput ? "New output" : "Jump to latest" }
    func accessibilityValue(locale: Locale) -> String {
      hasUnseenOutput ? String(localized: "New output", locale: locale) : ""
    }
  }
  private(set) var follows = true
  private(set) var isUserScrolling = false
  private(set) var hasUnseenOutput = false
  private(set) var isNearBottom = true
  private var owesCatchUp = false
  private var awaiting = false
  @MainActor static func waitForFrameLanding() async throws {
    for _ in 0..<10 { try await Task.sleep(for: Theme.Timing.pause(.milliseconds(50))) }
  }
  var showsJumpToLatest: Bool { !follows && !(awaiting && isNearBottom) }
  var jumpTitle: String { pill.title }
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
    if !follows { hasUnseenOutput = true } else if isUserScrolling { owesCatchUp = true }
    return follows && !isUserScrolling
  }
  func layoutGrew() -> Bool { follows && !isUserScrolling }
  mutating func jumpToLatest() { follow() }
  mutating func readEarlier() { (follows, owesCatchUp, awaiting) = (false, false, false) }
  mutating func frameLatest() {
    readEarlier()
    awaiting = true
  }
  mutating func frameLandingWaitEnded() {
    guard awaiting else { return }
    awaiting = false
    if isNearBottom { follow() }
  }
  mutating func reset() { self = Self() }
  private mutating func follow() { (follows, hasUnseenOutput, awaiting) = (true, false, false) }
}
#if os(macOS)
  @MainActor final class TranscriptQuoteHistory {
    typealias Piece = TranscriptDragSelection.Piece
    struct End {
      var pieces: [Piece]
      let index, part: Int
      var piece: Piece { pieces[index] }
      let point: CGPoint
      let down: Bool
      let shown: TranscriptTableShown
    }
    private struct Position {
      let row, prefix, suffix: String
      let version, part: Int
    }
    private weak var controller: TranscriptTableController?
    private let (session, start): (String?, Position)
    private var rows: [String: (version: Int, parts: [String])] = [:]
    init?(controller: TranscriptTableController, origin: MessageTextKitView, anchor: Int) {
      let idx = controller.tableView.row(for: origin)
      guard let cell = controller.realizedCell(at: idx), let shown = cell.shown,
        let part = Self.parts(of: cell).firstIndex(where: { $0.contains(origin) })
      else { return nil }
      self.controller = controller
      session = controller.sessionID
      start = Self.position(shown, part: part, in: origin, offset: anchor)
    }
    private func validStart() -> (TranscriptTableController, Int)? {
      guard let ctl = controller, ctl.sessionID == session,
        let idx = ctl.model.index(of: start.row), ctl.model.version(at: idx) == start.version
      else { return nil }
      return (ctl, idx)
    }
    private static func parts(of cell: any TranscriptTableCell) -> [Piece] {
      TranscriptDragSelection.pieces(in: cell).filter {
        $0.document != nil || $0.displayedText != nil
      }
    }
    private static func position(
      _ shown: TranscriptTableShown, part: Int, in txt: MessageTextKitView, offset: Int
    ) -> Position {
      let (len, cut) = (txt.string.utf16.count, min(max(0, offset), txt.string.utf16.count))
      return Position(
        row: shown.id, prefix: txt.copiedText(in: nsRange(0, cut)),
        suffix: txt.copiedText(in: nsRange(cut, len - cut)), version: shown.version, part: part)
    }
    func rememberViewport() {
      guard let ctl = controller, ctl.sessionID == session else { return }
      let rng = ctl.tableView.rows(in: ctl.tableView.visibleRect)
      guard rng.location != NSNotFound else { return }
      for idx in rng.location..<NSMaxRange(rng) {
        guard let cell = ctl.realizedCell(at: idx), let shown = cell.shown,
          rows[shown.id]?.version != shown.version
        else { continue }
        rows[shown.id] = (shown.version, Self.parts(of: cell).compactMap(\.plainText))
      }
    }
    var needsVisibleOwner: Bool {
      guard let (ctl, idx) = validStart(), let cell = ctl.realizedCell(at: idx) else { return true }
      let pieces = Self.parts(of: cell)
      guard pieces.indices.contains(start.part) else { return true }
      let clip = ctl.clipView
      return !pieces[start.part].frame.intersects(clip.convert(clip.bounds, to: nil))
    }
    func text(through end: End, editor: MessageTextKitView?) -> String? {
      guard let (ctl, from) = validStart(), let to = ctl.model.index(of: end.shown.id) else {
        return nil
      }
      let shown = end.shown
      let pos: Position
      if let editor {
        let off = editor.characterIndexForInsertion(at: editor.convert(end.point, from: nil))
        pos = Self.position(shown, part: end.part, in: editor, offset: off)
      } else if let txt = end.piece.displayedText {
        pos = .init(row: shown.id, prefix: txt, suffix: txt, version: shown.version, part: end.part)
      } else {
        return nil
      }
      let (lower, upper) = end.down ? (start, pos) : (pos, start)
      var parts: [String] = []
      for idx in min(from, to)...max(from, to) {
        let id = ctl.model.ids[idx]
        guard let row = rows[id], row.version == ctl.model.version(at: idx) else { return nil }
        for (part, text) in row.parts.enumerated() {
          if id == lower.row, part < lower.part { continue }
          if id == upper.row, part > upper.part { break }
          let piece =
            id == lower.row && part == lower.part
            ? lower.suffix : (id == upper.row && part == upper.part ? upper.prefix : text)
          if !piece.isEmpty { parts.append(piece) }
        }
      }
      return parts.isEmpty ? nil : parts.nlJoined
    }
    func visibleEnd(at point: CGPoint) -> End? {
      guard let (ctl, startIdx) = validStart() else { return nil }
      let (clip, table) = (ctl.clipView, ctl.tableView)
      let view = clip.convert(clip.bounds, to: nil)
      guard point.x >= view.minX, point.x < view.maxX, needsVisibleOwner else { return nil }
      let clamped = cgPoint(point.x, min(max(view.minY + 1, point.y), view.maxY - 1))
      let visible = table.rows(in: table.visibleRect)
      guard visible.location != NSNotFound else { return nil }
      var (pieces, bestDist, found) = ([] as [Piece], CGFloat.infinity, nil as End?)
      for row in visible.location..<NSMaxRange(visible) {
        guard let cell = ctl.realizedCell(at: row), let shown = cell.shown else { continue }
        for (part, piece) in Self.parts(of: cell).enumerated() where piece.frame.intersects(view) {
          pieces.append(piece)
          let dist = max(piece.frame.minY - clamped.y, clamped.y - piece.frame.maxY, 0)
          if dist < bestDist {
            bestDist = dist
            let down = row == startIdx ? part > start.part : row > startIdx
            found = End(
              pieces: [], index: pieces.count - 1, part: part, point: clamped, down: down,
              shown: shown)
          }
        }
      }
      guard var found else { return nil }
      found.pieces = pieces
      return found
    }
  }
  struct MacTranscriptNavigation {
    let rail: TurnRail
    let model: TranscriptTablePill
    let feed: TranscriptScrollFeed
    let keys: TranscriptTableKeys
    let step: (TranscriptNavigation.Direction) -> Void
    let hasMoreHistory, isLoading: Bool
    let first, latest: () -> Void
    let tracker: ScrollTopTracker
    func apply(_ view: Buttons, in env: TabCtx) {
      view.turns.mount(rail, in: view, environment: env)
      (feed.offsetChanged, feed.scrollPhaseChanged) = (tracker.scrolled, tracker.phaseChanged)
      (view.hover, view.first, view.latest) = (tracker.hover, first, latest)
      view.step = keys.hasUserMessages && env.isEnabled ? step : nil
      let top = tracker.isShown(hasMoreHistory: hasMoreHistory)
      view.show(top: top, loading: isLoading, pill: model.pill, environment: env)
    }
    final class Buttons: TranscriptFlippedView {
      let turns = TurnRailSurface(frame: .zero)
      var hover: ((Bool) -> Void)?
      var step: ((TranscriptNavigation.Direction) -> Void)?
      var (first, latest) = (nil as (() -> Void)?, nil as (() -> Void)?)
      private var (band, progress) = (nil as NSTrackingArea?, nil as NativeSpinner?)
      private var (topBtn, latestBtn) = (nil as NSButton?, nil as NSButton?)
      private var (shown, lang) = (nil as TranscriptFollow.Pill?, nil as Locale?)
      private var (tint, showsTop) = (nil as NSColor?, false)
      override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let dir: TranscriptNavigation.Direction? =
          event.specialKey == .upArrow ? .previous : (event.specialKey == .downArrow ? .next : nil)
        if let step, let dir, !isHiddenOrHasHiddenAncestor, !visibleRect.isEmpty,
          mods == [.command, .option]
        {
          step(dir)
          return true
        }
        return super.performKeyEquivalent(with: event)
      }
      override func updateTrackingAreas() {
        super.updateTrackingAreas()
        track(
          &band, rect: cgRect(0, 0, bounds.width, min(bounds.height, ScrollTopReveal.band)),
          options: [.mouseEnteredAndExited, .activeInActiveApp])
      }
      override func mouseEntered(with event: NSEvent) { hover?(true) }
      override func mouseExited(with event: NSEvent) { hover?(false) }
      func show(top: Bool, loading: Bool, pill: TranscriptFollow.Pill, environment env: TabCtx) {
        let (locale, color) = (env.locale, env.tint(Theme.running))
        if topBtn == nil, top || (step != nil && !env.isTabContentHidden) {
          let btn = addBtn("transcript-jump-top", symbol: "arrow.up", action: #selector(goFirst))
          (btn.imagePosition, btn.alphaValue) = (.imageOnly, 0)
          btn.symbolConfiguration = .init(pointSize: NSFont.systemFontSize, weight: .semibold)
          btn.cell?.setAccessibilityElement(top)
          topBtn = btn
        }
        if let btn = topBtn {
          if lang != locale || btn.toolTip == nil {
            let title = locale.loc("Jump to the first message")
            btn.setToolTip(title)
            btn.a11y(label: title)
          }
          let spins = loading && top
          if spins, progress == nil {
            let spin = NativeSpinner(size: .small, spinning: false)
            spin.isHidden = true
            spin.configureAccessibility(isElement: false)
            spin.setFrameSize(spin.intrinsicContentSize)
            btn.addSubview(spin)
            progress = spin
          }
          progress?.isHidden = !spins
          progress?.isSpinning = spins
          btn.imagePosition = spins ? .noImage : .imageOnly
          if top != showsTop {
            (showsTop, btn.isEnabled) = (top, top)
            btn.cell?.setAccessibilityElement(top)
            if top { btn.isHidden = false }
            btn.fadeOpacity(
              to: top ? 1 : 0, duration: 0.15, animated: !env.accessibilityReduceMotion
            ) { [weak self, weak btn] in if self?.showsTop == false { btn?.isHidden = true } }
          }
        }
        if pill.isShown, latestBtn == nil {
          latestBtn = addBtn("jump-to-latest", symbol: "arrow.down", action: #selector(goLatest))
        }
        if let btn = latestBtn, shown != pill || lang != locale || color != tint {
          btn.a11y(
            label: locale.loc("Jump to latest message"),
            value: pill.accessibilityValue(locale: locale))
          let title = MutAttrStr()
          if pill.hasUnseenOutput { title.add("● ", color: color) }
          title.add(pill.title)
          (btn.attributedTitle, btn.isHidden, tint) = (title, !pill.isShown, color)
          requestLayout()
        }
        (lang, shown) = (locale, pill)
      }
      private func addBtn(_ id: String, symbol: String, action: Selector) -> NSButton {
        let btn = NSButton(title: "", target: self, action: action)
        (btn.bezelStyle, btn.image) = (.glass, .sym(symbol))
        (btn.imagePosition, btn.isHidden) = (.imageLeading, true)
        let pts = NSFont.preferredFont(forTextStyle: .callout).pointSize
        btn.font = .systemFont(ofSize: pts, weight: .medium)
        btn.a11y(id: id)
        btn.cell?.setAccessibilityIdentifier(id)
        addSubview(btn)
        requestLayout()
        return btn
      }
      override func layout() {
        super.layout()
        turns.frame = bounds
        if let topBtn {
          topBtn.place(x: (bounds.width - 28) / 2, y: Gap.small, width: 28, height: 28)
          let size = progress?.frame.size ?? .zero
          progress?.setFrameOrigin(cgPoint((28 - size.width) / 2, (28 - size.height) / 2))
        }
        if let latestBtn {
          let wid = min(bounds.width, latestBtn.intrinsicContentSize.width)
          let hgt = Theme.Control.target
          let topY = bounds.height - Gap.medium - hgt
          latestBtn.place(x: (bounds.width - wid) / 2, y: topY, width: wid, height: hgt)
        }
      }
      override func hitTest(_ point: NSPoint) -> NSView? {
        let pos = convert(point, from: unsafe superview)
        if showsTop, let topBtn, topBtn.frame.contains(pos) { return topBtn }
        if let latestBtn, !latestBtn.isHidden, latestBtn.frame.contains(pos) { return latestBtn }
        return turns.hitTest(pos)
      }
      @objc private func goFirst() { first?() }
      @objc private func goLatest() { latest?() }
    }
  }
  final class TranscriptAccessibleHistory<Element> {
    private typealias Row = TranscriptTableRow
    private var order: [String] = []
    private var byID: [String: Element] = [:]
    private var proxies: [Element?] = []
    private var labels: [String: (version: Int, text: String?)] = [:]
    func children(ids: [String], mounted: [Int: [Element]], makeProxy: (String) -> Element)
      -> [Element]
    {
      if ids != order {
        var retained = [String: Element](minimumCapacity: ids.count)
        proxies = ids.map { id in
          guard id != Row.headerID, id != Row.footerID else { return nil }
          let child = byID[id] ?? makeProxy(id)
          retained[id] = child
          return child
        }
        (byID, order) = (retained, ids)
      }
      var out: [Element] = []
      out.reserveCapacity(ids.count)
      for idx in proxies.indices {
        if let controls = mounted[idx] {
          out.append(contentsOf: controls)
        } else if let child = proxies[idx] {
          out.append(child)
        }
      }
      return out
    }
    func label(for id: String, version: Int, read: () -> String?) -> String? {
      if let prev = labels[id], prev.version == version { return prev.text }
      let text = read()
      labels[id] = (version, text)
      return text
    }
    func removed(_ id: String) { labels[id] = nil }
  }
#else
  @MainActor final class TranscriptQuotePicker: UIViewController, UITextViewDelegate {
    static let actionTitle = "Select Across Messages\u{2026}"
    struct Message { let id, text: String }
    let textView = UITextView(usingTextLayoutManager: true)
    var neighbor: ((String, Bool) -> Message?)?
    var (reply, ask) = (nil as ((String) -> Void)?, nil as ((String) -> Void)?)
    private let (start, initialRange): (Message, NSRange)
    private var (earlier, later) = (nil as Message?, nil as Message?)
    private lazy var earlierButton = neighborButton(earlier: true)
    private lazy var laterButton = neighborButton(earlier: false)
    init(start: Message, selection: NSRange?) {
      let whole = nsRange(0, start.text.utf16.count)
      self.start = start
      initialRange = selection.map { NSIntersectionRange($0, whole) } ?? whole
      super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }
    override func viewDidLoad() {
      super.viewDidLoad()
      title = "Select Across Messages"
      navigationItem.rightBarButtonItem = UIBarButtonItem(
        systemItem: .done,
        primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
      view.backgroundColor = .systemBackground
      textView.translatesAutoresizingMaskIntoConstraints = false
      (textView.isEditable, textView.isSelectable) = (false, true)
      textView.font = .preferredFont(forTextStyle: .body)
      (textView.adjustsFontForContentSizeCategory, textView.delegate) = (true, self)
      textView.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
      textView.accessibilityIdentifier = "transcript-quote-text"
      view.addSubview(textView)
      let area = view.safeAreaLayoutGuide
      NSLayoutConstraint.activate([
        textView.leadingAnchor.tabPin(area.leadingAnchor),
        textView.trailingAnchor.tabPin(area.trailingAnchor),
        textView.topAnchor.tabPin(area.topAnchor), textView.bottomAnchor.tabPin(area.bottomAnchor),
      ])
      toolbarItems = [earlierButton, .flexibleSpace(), laterButton]
      let (prev, next) = (neighbor?(start.id, true), neighbor?(start.id, false))
      let prefix = prev.map { $0.text + "\n\n" } ?? ""
      textView.text = prefix + start.text + (next.map { "\n\n" + $0.text } ?? "")
      textView.selectedRange = nsRange(
        prefix.utf16.count + initialRange.location, initialRange.length)
      earlier = neighbor?(prev?.id ?? start.id, true)
      later = neighbor?(next?.id ?? start.id, false)
      (earlierButton.isEnabled, laterButton.isEnabled) = (earlier != nil, later != nil)
    }
    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      let rng = textView.selectedRange
      textView.becomeFirstResponder()
      textView.selectedRange = rng
      textView.scrollRangeToVisible(rng)
    }
    private func neighborButton(earlier: Bool) -> UIBarButtonItem {
      UIBarButtonItem(
        title: earlier ? "Earlier Message" : "Later Message",
        primaryAction: UIAction { [weak self] _ in self?.extend(earlier: earlier) })
    }
    func extend(earlier before: Bool) {
      guard let msg = before ? earlier : later else { return }
      let sel = textView.selectedRange
      let text = AttrStr.styled(
        before ? msg.text + "\n\n" : "\n\n" + msg.text, font: .preferredFont(forTextStyle: .body),
        color: .label)
      textView.textStorage.insert(text, at: before ? 0 : textView.textStorage.length)
      textView.selectedRange = nsRange(sel.location + (before ? text.length : 0), sel.length)
      if before { earlier = neighbor?(msg.id, true) } else { later = neighbor?(msg.id, false) }
      (earlierButton.isEnabled, laterButton.isEnabled) = (earlier != nil, later != nil)
      textView.scrollRangeToVisible(textView.selectedRange)
    }
    func textView(
      _ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
      guard let src = textView.text, let sel = Range(range, in: src) else { return nil }
      let text = src[sel].trimmed
      guard !text.isEmpty else { return nil }
      func action(_ title: String, target: @escaping (String) -> Void) -> UIAction {
        UIAction(title: title) { [weak self] _ in self?.dismiss(animated: true) { target(text) } }
      }
      let own = [
        reply.map { action("Reply", target: $0) },
        ask.map { action("Ask in Side Chat", target: $0) },
      ].compactMap(\.self)
      return UIMenu(
        children: Array(suggestedActions.prefix(1)) + own + suggestedActions.dropFirst())
    }
  }
  struct MobileTranscriptNavigation {
    let rail: TurnRail
    let tracker: ScrollTopTracker
    let hasMoreHistory, isLoading: Bool
    let first: () -> Void
    let pill: TranscriptTablePill
    let keys: TranscriptTableKeys
    let previous, next, latest: () -> Void
    func apply(_ view: Buttons, in env: TabCtx) {
      view.turns.mount(rail, in: view, environment: env)
      (view.firstAction, view.previousAction) = (first, previous)
      (view.nextAction, view.latestAction) = (next, latest)
      view.show(
        top: tracker.isShown(hasMoreHistory: hasMoreHistory), loading: isLoading, pill: pill.pill,
        steps: keys.hasUserMessages, environment: env)
    }
    final class Buttons: UIView {
      let turns = TurnRailSurface(frame: .zero)
      var (firstAction, previousAction) = ({}, {})
      var (nextAction, latestAction) = ({}, {})
      private let (oldest, earlier) = (UIButton(type: .system), UIButton(type: .system))
      private let (later, newest) = (UIButton(type: .system), UIButton(type: .system))
      private let (stepper, unread) = (UIView(), UIView())
      private var (displayed, titleFont) = (nil as TranscriptFollow.Pill?, nil as UIFont?)
      override init(frame: CGRect) {
        super.init(frame: frame)
        configureSemanticGroup()
        stepper.configureSemanticGroup()
        (shouldGroupAccessibilityChildren, stepper.shouldGroupAccessibilityChildren) = (true, true)
        stepper.identify("transcript-message-stepper")
        let specs: [(UIButton, String, @MainActor () -> Void)] = [
          (oldest, "arrow.up", { [weak self] in self?.firstAction() }),
          (earlier, "chevron.up", { [weak self] in self?.previousAction() }),
          (later, "chevron.down", { [weak self] in self?.nextAction() }),
          (newest, "arrow.down", { [weak self] in self?.latestAction() }),
        ]
        for (btn, sym, run) in specs {
          var cfg = UIButton.Configuration.glass()
          (cfg.cornerStyle, cfg.image) = (.capsule, .sym(sym))
          (cfg.imagePadding, cfg.contentInsets) = (Gap.small, .zero)
          cfg.baseForegroundColor = .label
          cfg.preferredSymbolConfigurationForImage = .init(textStyle: .body, scale: .medium)
          btn.configuration = cfg
          btn.setPrimaryAction(run)
        }
        oldest.identify("transcript-jump-top")
        newest.identify("jump-to-latest")
        oldest.setOpacity(0)
        oldest.isHidden = true
        oldest.setInteractionEnabled(false)
        addSubviews([oldest, stepper])
        stepper.addSubviews([earlier, later])
        stepper.setAccessibleElements([earlier, later])
        insert(newest, below: stepper)
        unread.makePassive()
        unread.setSurface(cornerRadius: 3, continuous: false)
        newest.addSubview(unread)
      }
      required init?(coder: NSCoder) { nil }
      func show(
        top: Bool, loading: Bool, pill: TranscriptFollow.Pill, steps: Bool, environment env: TabCtx
      ) {
        let locale = env.locale
        oldest.a11y(label: locale.loc("Jump to the first message"))
        let spin = top && loading
        if oldest.configuration?.showsActivityIndicator != spin {
          oldest.configuration?.showsActivityIndicator = spin
        }
        earlier.a11y(label: locale.loc("Previous user message"))
        later.a11y(label: locale.loc("Next user message"))
        newest.a11y(
          label: locale.loc("Jump to latest message"),
          value: pill.accessibilityValue(locale: locale))
        unread.backgroundColor = env.tint(Theme.running)
        if oldest.isUserInteractionEnabled != top || stepper.isHidden == steps
          || displayed?.isShown != pill.isShown
        {
          stepper.isHidden = !steps
          if oldest.isUserInteractionEnabled != top {
            oldest.isUserInteractionEnabled = top
            if top { oldest.isHidden = false }
            let anim = !env.accessibilityReduceMotion && UIView.areAnimationsEnabled
            oldest.fadeOpacity(to: top ? 1 : 0, duration: Theme.Motion.feedback, animated: anim) {
              [weak oldest] in
              if oldest?.isUserInteractionEnabled == false { oldest?.isHidden = true }
            }
          }
          let elems =
            (top ? [oldest] : []) + (steps ? [earlier, later] : []) + (pill.isShown ? [newest] : [])
          setAccessibleElements(elems)
        }
        let traits = UITraitCollection(preferredContentSizeCategory: env.dynamicTypeSize.category)
        let font = UIFont.systemFont(
          ofSize: UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits).pointSize,
          weight: env.legibilityWeight == .bold ? .semibold : .medium)
        guard displayed != pill || titleFont != font else { return }
        (titleFont, displayed) = (font, pill)
        (newest.isHidden, unread.isHidden) = (!pill.isShown, !pill.hasUnseenOutput)
        var cfg = newest.configuration
        cfg?.preferredSymbolConfigurationForImage = .init(textStyle: .callout, scale: .small)
        cfg?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
          var attrs = $0
          attrs.font = font
          return attrs
        }
        cfg?.title = pill.title
        cfg?.contentInsets = .init(
          top: Gap.small, leading: Gap.medium + (pill.hasUnseenOutput ? 10 : 0), bottom: Gap.small,
          trailing: Gap.medium)
        newest.configuration = cfg
        setNeedsLayout()
      }
      override func layoutSubviews() {
        super.layoutSubviews()
        turns.frame = bounds
        let (pad, tgt, rtl) = (Gap.medium, Theme.Control.target, isLayoutRightToLeft)
        let wid = tgt + 14
        oldest.place(x: (bounds.width - tgt) / 2, y: Gap.small, width: tgt, height: tgt)
        let stepH = 2 * wid + Gap.small
        stepper.place(
          in: .rtl(
            leading: bounds.width - pad - wid, top: bounds.height - pad - stepH, width: wid,
            height: stepH, in: bounds.width, rtl: rtl))
        earlier.frame = cgRect(0, 0, wid, wid)
        later.frame = earlier.frame.offsetBy(dx: 0, dy: wid + Gap.small)
        let fit = newest.sizeThatFits(bounds.size)
        let size = cgSize(min(bounds.width, fit.width), max(tgt, fit.height))
        newest.place(
          x: (bounds.width - size.width) / 2, y: bounds.height - pad - size.height,
          width: size.width, height: size.height)
        let dot = CGRect.rtl(
          leading: pad, top: (size.height - 6) / 2, width: 6, height: 6, in: size.width, rtl: rtl)
        unread.place(in: dot)
      }
      override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self || hit === stepper ? nil : hit
      }
    }
  }
#endif
