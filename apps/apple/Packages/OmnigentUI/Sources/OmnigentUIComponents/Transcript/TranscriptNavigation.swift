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
@MainActor final class TranscriptReadingPosition {
  var historyPrefetch = TranscriptHistoryPrefetch()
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
      (hideTask, scrolledUp) = (nil, false)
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
    (hideTask, scrolledUp) = (nil, false)
  }
  @discardableResult private func updateIsAtTop() -> Bool {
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
  @MainActor static func waitForFrameLanding() async throws {
    for _ in 0..<10 { try await Task.sleep(for: Theme.Timing.pause(.milliseconds(50))) }
  }
  var showsJumpToLatest: Bool { !follows && !(awaitsFrameLanding && isNearBottom) }
  var jumpTitle: String { pill.title }
  struct Pill: Equatable {
    var isShown = false
    var hasUnseenOutput = false
    var title: String { hasUnseenOutput ? "New output" : "Jump to latest" }
    func accessibilityValue(locale: Locale) -> String {
      hasUnseenOutput ? String(localized: "New output", locale: locale) : ""
    }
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
  mutating func readEarlier() { (follows, owesCatchUp, awaitsFrameLanding) = (false, false, false) }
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
  @MainActor final class TranscriptQuoteHistory {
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
          row: end.shown.id, version: end.shown.version, part: end.part, prefix: text, suffix: text)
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
      return fragments.isEmpty ? nil : fragments.joined(separator: "\n")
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
        pieces: pieces, index: closest.index, point: point, down: closest.down,
        shown: closest.shown, part: closest.part)
    }
  }
#else
  @MainActor final class TranscriptQuotePicker: UIViewController, UITextViewDelegate {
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
    @available(*, unavailable) required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }
    override func viewDidLoad() {
      super.viewDidLoad()
      title = "Select Across Messages"
      navigationItem.rightBarButtonItem = UIBarButtonItem(
        systemItem: .done,
        primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
      (view.backgroundColor, textView.translatesAutoresizingMaskIntoConstraints) = (
        .systemBackground, false
      )
      (
        textView.isEditable, textView.isSelectable, textView.font,
        textView.adjustsFontForContentSizeCategory, textView.textContainerInset,
        textView.accessibilityIdentifier, textView.delegate
      ) = (
        false, true, .preferredFont(forTextStyle: .body), true,
        UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16), "transcript-quote-text", self
      )
      view.addSubview(textView)
      let area = view.safeAreaLayoutGuide
      NSLayoutConstraint.activate([
        textView.leadingAnchor.constraint(equalTo: area.leadingAnchor),
        textView.trailingAnchor.constraint(equalTo: area.trailingAnchor),
        textView.topAnchor.constraint(equalTo: area.topAnchor),
        textView.bottomAnchor.constraint(equalTo: area.bottomAnchor),
      ])
      toolbarItems = [earlierButton, .flexibleSpace(), laterButton]
      let (previous, next) = (neighbor?(start.id, true), neighbor?(start.id, false))
      let prefix = previous.map { $0.text + "\n\n" } ?? ""
      textView.text = prefix + start.text + (next.map { "\n\n" + $0.text } ?? "")
      textView.selectedRange = NSRange(
        location: prefix.utf16.count + initialRange.location, length: initialRange.length)
      (earlier, later) = (
        neighbor?(previous?.id ?? start.id, true), neighbor?(next?.id ?? start.id, false)
      )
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
#if os(macOS)
  struct MacTranscriptNavigation {
    let rail: TurnRail
    let model: TranscriptTablePill
    let feed: TranscriptScrollFeed
    let keys: TranscriptTableKeys
    let step: (TranscriptNavigation.Direction) -> Void
    let hasMoreHistory: Bool
    let isLoading: Bool
    let first: () -> Void
    let latest: () -> Void
    let tracker: ScrollTopTracker
    func apply(_ view: Buttons, in environment: NativeViewContext) {
      view.turns.mount(rail, in: view, environment: environment)
      (feed.offsetChanged, feed.scrollPhaseChanged) = (tracker.scrolled, tracker.phaseChanged)
      (view.hover, view.first, view.latest) = (tracker.hover, first, latest)
      view.step = keys.hasUserMessages && environment.isEnabled ? step : nil
      view.show(
        top: tracker.isShown(hasMoreHistory: hasMoreHistory), loading: isLoading, pill: model.pill,
        environment: environment)
    }
    final class Buttons: TranscriptFlippedView {
      let turns = TurnRailSurface(frame: .zero)
      var hover: ((Bool) -> Void)?
      var step: ((TranscriptNavigation.Direction) -> Void)?
      var first: (() -> Void)?
      var latest: (() -> Void)?
      private var band: NSTrackingArea?
      private var topButton: NSButton?
      private var latestButton: NSButton?
      private var progress: NativeSpinner?
      private var displayed: TranscriptFollow.Pill?
      private var language: Locale?
      private var tint: NSColor?
      private var showsTop = false
      override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let step, !isHiddenOrHasHiddenAncestor, !visibleRect.isEmpty,
          event.modifierFlags.intersection([.command, .option, .control, .shift]) == [
            .command, .option,
          ]
        {
          switch event.specialKey {
          case .upArrow:
            step(.previous)
            return true
          case .downArrow:
            step(.next)
            return true
          default: break
          }
        }
        return super.performKeyEquivalent(with: event)
      }
      override func updateTrackingAreas() {
        super.updateTrackingAreas()
        let rect = NSRect(
          x: 0, y: 0, width: bounds.width, height: min(bounds.height, ScrollTopReveal.band))
        guard band?.rect != rect else { return }
        if let band { removeTrackingArea(band) }
        let area = NSTrackingArea(
          rect: rect, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self)
        addTrackingArea(area)
        band = area
      }
      override func mouseEntered(with event: NSEvent) { hover?(true) }
      override func mouseExited(with event: NSEvent) { hover?(false) }
      func show(
        top: Bool, loading: Bool, pill: TranscriptFollow.Pill, environment: NativeViewContext
      ) {
        showFirst(top, loading: loading, environment: environment)
        showLatest(pill, environment: environment)
        (language, displayed) = (environment.locale, pill)
      }
      private func showFirst(_ top: Bool, loading: Bool, environment: NativeViewContext) {
        let locale = environment.locale
        if topButton == nil, top || (step != nil && !environment.isTabContentHidden) {
          let button = makeButton(
            "transcript-jump-top", symbol: "arrow.up", action: #selector(goFirst))
          (button.imagePosition, button.alphaValue) = (.imageOnly, 0)
          button.symbolConfiguration = .init(pointSize: NSFont.systemFontSize, weight: .semibold)
          button.cell?.setAccessibilityElement(top)
          topButton = button
        }
        guard let button = topButton else { return }
        if language != locale || button.toolTip == nil {
          let title = String(localized: "Jump to the first message", locale: locale)
          button.setToolTip(title)
          button.configureAccessibility(label: title)
        }
        showProgress(loading && top, on: button)
        guard top != showsTop else { return }
        (showsTop, button.isEnabled) = (top, top)
        button.cell?.setAccessibilityElement(top)
        if top { button.isHidden = false }
        button.fadeOpacity(
          to: top ? 1 : 0, duration: 0.15, animated: !environment.accessibilityReduceMotion
        ) { [weak self, weak button] in if self?.showsTop == false { button?.isHidden = true } }
      }
      private func showProgress(_ spins: Bool, on button: NSButton) {
        if spins, progress == nil {
          let spinner = NativeSpinner(size: .small, spinning: false)
          spinner.isHidden = true
          spinner.configureAccessibility(isElement: false)
          spinner.setFrameSize(spinner.intrinsicContentSize)
          button.addSubview(spinner)
          progress = spinner
        }
        progress?.isHidden = !spins
        progress?.isSpinning = spins
        button.imagePosition = spins ? .noImage : .imageOnly
      }
      private func showLatest(_ pill: TranscriptFollow.Pill, environment: NativeViewContext) {
        let locale = environment.locale
        if pill.isShown, latestButton == nil {
          latestButton = makeButton(
            "jump-to-latest", symbol: "arrow.down", action: #selector(goLatest))
        }
        let color = Theme.running.resolve(in: environment)
        guard let button = latestButton, displayed != pill || language != locale || color != tint
        else { return }
        button.configureAccessibility(
          label: String(localized: "Jump to latest message", locale: locale),
          value: pill.accessibilityValue(locale: locale))
        let title = NSMutableAttributedString()
        if pill.hasUnseenOutput {
          title.append(NSAttributedString(string: "● ", attributes: [.foregroundColor: color]))
        }
        title.append(NSAttributedString(string: pill.title))
        (button.attributedTitle, button.isHidden, tint) = (title, !pill.isShown, color)
        requestLayout()
      }
      private func makeButton(_ id: String, symbol: String, action: Selector) -> NSButton {
        let button = NSButton(title: "", target: self, action: action)
        (button.bezelStyle, button.image, button.imagePosition, button.isHidden) = (
          .glass, NativeImage.symbol(symbol), .imageLeading, true
        )
        button.font = .systemFont(
          ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .medium)
        button.configureAccessibility(id: id)
        button.cell?.setAccessibilityIdentifier(id)
        addSubview(button)
        requestLayout()
        return button
      }
      override func layout() {
        super.layout()
        turns.frame = bounds
        if let topButton {
          topButton.frame = NSRect(
            x: (bounds.width - 28) / 2, y: Theme.Spacing.small, width: 28, height: 28)
          progress?.setFrameOrigin(
            NSPoint(
              x: (28 - (progress?.frame.width ?? 0)) / 2,
              y: (28 - (progress?.frame.height ?? 0)) / 2))
        }
        if let latestButton {
          let width = min(bounds.width, latestButton.intrinsicContentSize.width)
          let height = Theme.Control.target
          latestButton.frame = NSRect(
            x: (bounds.width - width) / 2, y: bounds.height - Theme.Spacing.medium - height,
            width: width, height: height)
        }
      }
      override func hitTest(_ point: NSPoint) -> NSView? {
        let point = convert(point, from: unsafe superview)
        if showsTop, let topButton, topButton.frame.contains(point) { return topButton }
        if let latestButton, !latestButton.isHidden, latestButton.frame.contains(point) {
          return latestButton
        }
        return turns.hitTest(point)
      }
      @objc private func goFirst() { first?() }
      @objc private func goLatest() { latest?() }
    }
  }
  struct TranscriptAccessibleHistory<Element> {
    private var order: [String] = []
    private var byID: [String: Element] = [:]
    private var proxies: [Element?] = []
    private var labels: [String: (version: Int, text: String?)] = [:]
    mutating func children(ids: [String], mounted: [Int: [Element]], makeProxy: (String) -> Element)
      -> [Element]
    {
      if ids != order {
        var retained: [String: Element] = [:]
        retained.reserveCapacity(ids.count)
        proxies = ids.map { id in
          guard id != TranscriptTableRow.headerID, id != TranscriptTableRow.footerID else {
            return nil
          }
          let child = byID[id] ?? makeProxy(id)
          retained[id] = child
          return child
        }
        (byID, order) = (retained, ids)
      }
      var children: [Element] = []
      children.reserveCapacity(ids.count)
      for index in proxies.indices {
        if let controls = mounted[index] {
          children.append(contentsOf: controls)
        } else if let child = proxies[index] {
          children.append(child)
        }
      }
      return children
    }
    mutating func label(for id: String, version: Int, read: () -> String?) -> String? {
      if let previous = labels[id], previous.version == version { return previous.text }
      let text = read()
      labels[id] = (version, text)
      return text
    }
    mutating func removed(_ id: String) { labels[id] = nil }
  }
#else
  struct MobileTranscriptNavigation {
    let rail: TurnRail
    let tracker: ScrollTopTracker
    let hasMoreHistory: Bool
    let isLoading: Bool
    let first: () -> Void
    let pill: TranscriptTablePill
    let keys: TranscriptTableKeys
    let previous: () -> Void
    let next: () -> Void
    let latest: () -> Void
    func apply(_ view: Buttons, in environment: NativeViewContext) {
      view.turns.mount(rail, in: view, environment: environment)
      (view.firstAction, view.previousAction, view.nextAction, view.latestAction) = (
        first, previous, next, latest
      )
      view.show(
        top: tracker.isShown(hasMoreHistory: hasMoreHistory), loading: isLoading, pill: pill.pill,
        steps: keys.hasUserMessages, environment: environment)
    }
    final class Buttons: UIView {
      let turns = TurnRailSurface(frame: .zero)
      var firstAction: () -> Void = {}
      var previousAction: () -> Void = {}
      var nextAction: () -> Void = {}
      var latestAction: () -> Void = {}
      private let oldest = UIButton(type: .system)
      private let stepper = UIView()
      private let earlier = UIButton(type: .system)
      private let later = UIButton(type: .system)
      private let newest = UIButton(type: .system)
      private let unread = UIView()
      private var displayed: TranscriptFollow.Pill?
      private var titleFont: UIFont?
      override init(frame: CGRect) {
        super.init(frame: frame)
        configureSemanticGroup()
        shouldGroupAccessibilityChildren = true
        stepper.configureSemanticGroup()
        stepper.shouldGroupAccessibilityChildren = true
        stepper.identify("transcript-message-stepper")
        for (button, symbol) in [
          (oldest, "arrow.up"), (earlier, "chevron.up"), (later, "chevron.down"),
          (newest, "arrow.down"),
        ] { configure(button, symbol: symbol) }
        oldest.identify("transcript-jump-top")
        (oldest.layer.opacity, oldest.isHidden) = (0, true)
        oldest.setInteractionEnabled(false)
        oldest.setPrimaryAction { [weak self] in self?.firstAction() }
        addSubviews([oldest, stepper])
        stepper.addSubviews([earlier, later])
        stepper.setAccessibleElements([earlier, later])
        insert(newest, below: stepper)
        newest.identify("jump-to-latest")
        earlier.setPrimaryAction { [weak self] in self?.previousAction() }
        later.setPrimaryAction { [weak self] in self?.nextAction() }
        newest.setPrimaryAction { [weak self] in self?.latestAction() }
        unread.setInteractionEnabled(false)
        unread.configureAccessibility(isElement: false)
        unread.setSurface(cornerRadius: 3, continuous: false)
        newest.addSubview(unread)
      }
      required init?(coder: NSCoder) { nil }
      private func configure(_ button: UIButton, symbol: String) {
        var config = UIButton.Configuration.glass()
        (config.cornerStyle, config.image, config.imagePadding, config.contentInsets) = (
          .capsule, NativeImage.symbol(symbol), Theme.Spacing.small, .zero
        )
        config.baseForegroundColor = .label
        config.preferredSymbolConfigurationForImage = .init(textStyle: .body, scale: .medium)
        button.configuration = config
      }
      func show(
        top: Bool, loading: Bool, pill: TranscriptFollow.Pill, steps: Bool,
        environment: NativeViewContext
      ) {
        let locale = environment.locale
        oldest.configureAccessibility(
          label: String(localized: "Jump to the first message", locale: locale))
        if oldest.configuration?.showsActivityIndicator != (top && loading) {
          oldest.configuration?.showsActivityIndicator = top && loading
        }
        earlier.configureAccessibility(
          label: String(localized: "Previous user message", locale: locale))
        later.configureAccessibility(label: String(localized: "Next user message", locale: locale))
        newest.configureAccessibility(
          label: String(localized: "Jump to latest message", locale: locale),
          value: pill.accessibilityValue(locale: locale))
        unread.backgroundColor = Theme.running.resolve(in: environment)
        if oldest.isUserInteractionEnabled != top || stepper.isHidden == steps
          || displayed?.isShown != pill.isShown
        {
          stepper.isHidden = !steps
          if oldest.isUserInteractionEnabled != top {
            showTop(top, animated: Theme.Motion.isEnabled && !environment.accessibilityReduceMotion)
          }
          setAccessibleElements(
            (top ? [oldest] : []) + (steps ? [earlier, later] : []) + (pill.isShown ? [newest] : [])
          )
        }
        showLatest(pill, environment: environment)
      }
      private func showLatest(_ pill: TranscriptFollow.Pill, environment: NativeViewContext) {
        let traits = UITraitCollection(
          preferredContentSizeCategory: environment.dynamicTypeSize.category)
        let font = UIFont.systemFont(
          ofSize: UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits).pointSize,
          weight: environment.legibilityWeight == .bold ? .semibold : .medium)
        guard displayed != pill || titleFont != font else { return }
        (titleFont, displayed, newest.isHidden, unread.isHidden) = (
          font, pill, !pill.isShown, !pill.hasUnseenOutput
        )
        var configuration = newest.configuration
        configuration?.preferredSymbolConfigurationForImage = .init(
          textStyle: .callout, scale: .small)
        configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
          var attributes = $0
          attributes.font = font
          return attributes
        }
        configuration?.title = pill.title
        configuration?.contentInsets = .init(
          top: Theme.Spacing.small, leading: Theme.Spacing.medium + (pill.hasUnseenOutput ? 10 : 0),
          bottom: Theme.Spacing.small, trailing: Theme.Spacing.medium)
        newest.configuration = configuration
        setNeedsLayout()
      }
      private func showTop(_ visible: Bool, animated: Bool) {
        let layer = oldest.layer
        let start = oldest.isHidden ? 0 : layer.presentation()?.opacity ?? layer.opacity
        let end: Float = visible ? 1 : 0
        oldest.isUserInteractionEnabled = visible
        layer.removeAnimation(forKey: "jumpToTop")
        if visible { oldest.isHidden = false }
        layer.opacity = end
        guard animated, UIView.areAnimationsEnabled, start != end else {
          if !visible { oldest.isHidden = true }
          return
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        (fade.fromValue, fade.toValue, fade.duration, fade.timingFunction) = (
          start, end, Theme.Motion.feedback, CAMediaTimingFunction(name: .easeInEaseOut)
        )
        CATransaction.begin()
        if !visible {
          CATransaction.setCompletionBlock { [weak oldest] in
            MainActor.assumeIsolated {
              if let oldest, !oldest.isUserInteractionEnabled { oldest.isHidden = true }
            }
          }
        }
        layer.add(fade, forKey: "jumpToTop")
        CATransaction.commit()
      }
      override func layoutSubviews() {
        super.layoutSubviews()
        turns.frame = bounds
        let (width, inset, target) = (
          Theme.Control.target + 14, Theme.Spacing.medium, Theme.Control.target
        )
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        oldest.frame = CGRect(
          x: (bounds.width - target) / 2, y: Theme.Spacing.small, width: target, height: target)
        let trailing = rtl ? inset : bounds.width - inset - width
        stepper.frame = CGRect(
          x: trailing, y: bounds.height - inset - 2 * width - Theme.Spacing.small, width: width,
          height: 2 * width + Theme.Spacing.small)
        earlier.frame = CGRect(origin: .zero, size: CGSize(width: width, height: width))
        later.frame = earlier.frame.offsetBy(dx: 0, dy: width + Theme.Spacing.small)
        let fit = newest.sizeThatFits(bounds.size)
        let size = CGSize(width: min(bounds.width, fit.width), height: max(target, fit.height))
        newest.frame = CGRect(
          x: (bounds.width - size.width) / 2, y: bounds.height - inset - size.height,
          width: size.width, height: size.height)
        unread.frame = CGRect(
          x: rtl ? size.width - inset - 6 : inset, y: (size.height - 6) / 2, width: 6, height: 6)
      }
      override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self || hit === stepper ? nil : hit
      }
    }
  }
#endif
