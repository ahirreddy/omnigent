import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension TranscriptTableRow {
  /// Ordinary single tool cards share the same native header whether live or reopened.
  nonisolated var toolMember: TranscriptToolMember? {
    guard case .segment(let segment) = content else { return nil }
    let entry: ToolEntry
    switch segment.segment {
    case .item(.toolFragment(.execution(let call))): entry = call
    case .item(.tools(_, let entries)) where entries.count == 1: entry = entries[0]
    default: return nil
    }
    return TranscriptToolMember(entry)
  }

  nonisolated var toolExecution: ToolEntry? {
    guard case .execution(let entry) = toolMember else { return nil }
    return entry
  }

  nonisolated var nativeToolKind: TranscriptTableCellKind? {
    if toolGroup != nil { return .toolSummary }
    switch toolMember {
    case .execution: return .native(.tools)
    case .outbound: return .sentMessage
    case .routing: return .smartRouting
    case nil: return nil
    }
  }
}

nonisolated enum TranscriptToolMember {
  case execution(ToolEntry)
  case outbound(ToolEntry, OutboundSessionMessage)
  case routing(ToolEntry, Activity)

  init(_ entry: ToolEntry) {
    switch entry.specializedCard {
    case nil: self = .execution(entry)
    case .outbound(let message): self = .outbound(entry, message)
    case .routing(let call): self = .routing(entry, call)
    }
  }

  var id: String {
    switch self {
    case .execution(let entry), .outbound(let entry, _), .routing(let entry, _): entry.id
    }
  }

  var disclosureKey: String {
    switch self {
    case .execution: "tool-\(id)"
    case .outbound: "outbound-\(id)"
    case .routing: "routing-raw-\(id)"
    }
  }
}

extension TranscriptNativeTextStyle {
  func toolCardMetrics(width: CGFloat, grouped: Bool) -> TranscriptTableTextMetrics {
    var result = metrics(width: width)
    if grouped {
      result.columnX = 0
      result.columnWidth = width
    }
    return result
  }
}

struct TranscriptShellPresentation {
  let title: ToolTitle
  let symbol: String
  let subtitle: String
  let status: ActivityStatusView.State
  let added: String
  let removed: String
  private(set) var failureCount: String?

  init(summary entries: [ToolEntry], running: Bool) {
    title = ToolTitle(body: ToolGroupView.title(entries, isRunning: running))
    symbol = "wrench.and.screwdriver"
    subtitle = ""
    let failed = entries.count(where: \.isFailure)
    status = running ? .running : (failed > 0 ? .failed : .completed)
    failureCount = !running && failed > 0 ? "\(failed) failed" : nil
    added = ""
    removed = ""
  }

  init(_ entry: ToolEntry, diff: DiffSummary?) {
    let activity = entry.primary?.activity
    title = activity?.formattedTitle ?? ToolTitle(body: "Tool")
    symbol = activity?.kind.systemImage ?? "wrench.and.screwdriver"
    subtitle = entry.cardSubtitle
    status =
      ActivityStatusView(
        isRunning: entry.isRunning, isFailure: entry.isFailure,
        status: (entry.result ?? entry.call)?.activity?.status
      ).state
    added = diff.map { $0.added > 0 ? "+\($0.added)" : "" } ?? ""
    removed = diff.map { $0.removed > 0 ? "−\($0.removed)" : "" } ?? ""
  }
}

extension ToolEntry {
  func executionTime(at now: Date) -> String? {
    ToolExecutionTime.duration(of: self, now: now).map(ToolExecutionTime.label)
  }

  var inputToCopy: String? { call.map { $0.activity?.summary ?? "" } }
  var outputToCopy: String? { result.map { $0.activity?.detail("output") ?? $0.text } }
}

#if os(iOS)
  struct TranscriptShellDetails: TranscriptTablePieceContent {
    let entry: ToolEntry
    let diff: (summary: DiffSummary, isInput: Bool)?
    let width: CGFloat
    let environment: TranscriptTableEnvironment
    let disclosures: TranscriptDisclosures

    func makeView(reusing previous: NativeView?) -> NativeView {
      let context = environment.values ?? NativeViewContext()
      return ToolRowDetails(entry: entry, found: diff).makeView(
        in: context.setting(\.transcriptDisclosures, disclosures))
    }
  }
#endif

// MARK: - TranscriptToolSummaryCell

/// Native disclosure cell for a grouped tool row in regular chat.
final class TranscriptToolSummaryCell: TranscriptNativeCellView, TranscriptFlashRow {
  private(set) var shown: TranscriptTableShown?
  var kind: TranscriptTableCellKind? { .toolSummary }
  let style: TranscriptNativeTextStyle
  let header = TranscriptShellHeader()
  private let disclosures: TranscriptDisclosures
  private let inWorkedFold: Bool
  private var details: TranscriptToolGroupChildren?
  private var entries: [ToolEntry] = []
  private var presentation: TranscriptShellPresentation?
  private var timing: ToolGroupTiming?
  private var key = ""
  private var expanded = false
  private var styleSerial = -1
  private var clock: Task<Void, Never>?
  var flashView: NativeView?
  var flashingRowID: String?
  var flashFading: Task<Void, Never>?

  var flashFrame: CGRect {
    CGRect(
      x: header.frame.minX, y: 0, width: header.frame.width,
      height: max(0, idealHeight - Theme.Spacing.row)
    ).insetBy(dx: -Theme.Spacing.small, dy: -Theme.Spacing.small)
  }

  init(
    style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures, inWorkedFold: Bool = false
  ) {
    self.inWorkedFold = inWorkedFold
    self.style = style
    self.disclosures = disclosures
    super.init(frame: .zero)
    configureAccessibility(role: .group)
    header.toggle.setPrimaryAction(target: self, action: #selector(toggle))
    addSubview(header)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
    guard let group = row.toolGroup, let first = group.entries.first else { return }
    let entries = group.entries
    let next = TranscriptTableShown(id: row.id, version: version, width: width)
    if shown?.id != next.id || shown?.version != version {
      self.entries = entries
      presentation = .init(summary: entries, running: entries.contains(where: \.isRunning))
      timing = group.timing
      key = ToolGroupView.disclosureKey(entries)
      identify("tool-group-\(first.id)")
    }
    let open = disclosures.madeChoice(key) ?? (presentation?.status == .running)
    guard next != shown || styleSerial != style.serial || expanded != open else {
      details?.refreshDisclosures()
      return
    }
    shown = next
    styleSerial = style.serial
    expanded = open
    render()
    if !inWorkedFold { showFlash(style.environment.values?.transcriptFocus?.flashedRowID) }
    updateClock()
  }

  @objc private func toggle() {
    guard shown != nil else { return }
    expanded.toggle()
    disclosures.choice(key).isExpanded = expanded
    render()
    notifyHeight()
  }

  private func render() {
    guard let shown, let presentation, let first = entries.first else { return }
    let metrics = style.toolCardMetrics(width: shown.width, grouped: inWorkedFold)
    header.show(
      presentation, style: style, expanded: expanded, identifier: "tool-group-toggle-\(first.id)",
      tooltip: nil)
    header.setDuration(timing?.label(at: Date()))
    header.frame = CGRect(
      x: metrics.columnX, y: 0, width: metrics.columnWidth,
      height: header.idealHeight(width: metrics.columnWidth))
    if expanded {
      let children =
        details ?? TranscriptToolGroupChildren(style: style, disclosures: disclosures)
      if details == nil {
        details = children
        children.sizeChanged = { [weak self] in self?.detailsResized() }
      }
      children.show(entries, group: shown, width: metrics.columnWidth)
      if !subviews.contains(children) { addSubview(children) }
    } else {
      details?.sizeChanged = nil
      details?.removeFromSuperview()
      details = nil
    }
    placeDetails()
  }

  private func detailsResized() {
    let previous = idealHeight
    placeDetails()
    if idealHeight != previous { notifyHeight() }
  }

  private func placeDetails() {
    let origin = CGPoint(x: header.frame.minX, y: header.frame.maxY)
    let detailsHeight = details?.idealHeight ?? 0
    details?.frame = CGRect(
      origin: origin, size: CGSize(width: header.frame.width, height: detailsHeight))
    idealHeight = ceil(origin.y + detailsHeight + (inWorkedFold ? 0 : Theme.Spacing.row))
    if flashingRowID != nil { flashView?.frame = flashFrame }
  }

  private func notifyHeight() { notifyRowSizeChanged() }

  private func updateClock() {
    guard isAttachedToWindow, timing?.runs == true else {
      clock?.cancel()
      clock = nil
      return
    }
    header.setDuration(timing?.label(at: Date()))
    guard clock == nil else { return }
    clock = Task { [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        guard let self else { return }
        header.setDuration(timing?.label(at: Date()))
      }
    }
  }

  override func attachmentChanged() { updateClock() }
}

// MARK: - TranscriptToolGroupChildren

typealias TranscriptToolChildCard = TranscriptShellCell

@MainActor
protocol TranscriptGroupCard: NativeView {
  var shown: TranscriptTableShown? { get }
  var memberExpanded: Bool { get }
  var memberHeight: CGFloat { get }
  func show(_ member: TranscriptToolMember, as next: TranscriptTableShown)
}

extension TranscriptShellCell: TranscriptGroupCard {
  var memberExpanded: Bool { header.expanded }
  var memberHeight: CGFloat { idealHeight }
  func show(_ member: TranscriptToolMember, as next: TranscriptTableShown) {
    if case .execution(let entry) = member { show(entry, as: next) }
  }
}

extension TranscriptToolMember {
  func card(
    keeping prior: (any TranscriptGroupCard)?, style: TranscriptNativeTextStyle,
    disclosures: TranscriptDisclosures, changed: @escaping () -> Void
  ) -> any TranscriptGroupCard {
    switch self {
    case .execution:
      let tool =
        prior as? TranscriptShellCell
        ?? TranscriptShellCell(style: style, disclosures: disclosures, grouped: true)
      tool.setRowSizeChanged(changed)
      return tool
    case .routing:
      let routing =
        prior as? TranscriptRoutingCard
        ?? TranscriptRoutingCard(style: style, disclosures: disclosures, grouped: true)
      routing.memberSizeChanged = changed
      return routing
    case .outbound:
      let sent =
        prior as? TranscriptSentMessageCell
        ?? TranscriptSentMessageCell(style: style, disclosures: disclosures, grouped: true)
      sent.memberSizeChanged = changed
      return sent
    }
  }
}

/// Expanded body of a tool group reusing standalone native tool cards.
final class TranscriptToolGroupChildren: TranscriptFlippedView {
  private let style: TranscriptNativeTextStyle
  private let disclosures: TranscriptDisclosures
  private let divider = NativeRule(.horizontal)
  private var group: TranscriptTableShown?
  private var members: [TranscriptToolMember] = []
  private var width: CGFloat = 0
  private var updating = false
  private(set) var cards: [any TranscriptGroupCard] = []
  private(set) var idealHeight: CGFloat = 0
  var sizeChanged: (() -> Void)?

  init(style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures) {
    self.style = style
    self.disclosures = disclosures
    super.init(frame: .zero)
    addSubview(divider)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ entries: [ToolEntry], group next: TranscriptTableShown, width: CGFloat) {
    updating = true
    if group?.id != next.id || group?.version != next.version {
      members = entries.map(TranscriptToolMember.init)
    }
    self.width = width
    group = next
    showCards(version: next.version)
    updating = false
    place()
  }

  private func showCards(version: Int) {
    var existing = Dictionary(
      cards.map { ($0.shown?.id, $0) }, uniquingKeysWith: { first, _ in first })
    let changed: () -> Void = { [weak self] in self?.resized() }
    var next: [any TranscriptGroupCard] = []
    for member in members {
      let prior = existing.removeValue(forKey: member.id)
      let card = member.card(
        keeping: prior, style: style, disclosures: disclosures, changed: changed)
      card.show(member, as: .init(id: member.id, version: version, width: cardWidth))
      if prior !== card {
        prior?.removeFromSuperview()
        addSubview(card)
      }
      next.append(card)
    }
    for card in existing.values { card.removeFromSuperview() }
    setCards(next)
  }

  private func setCards(_ next: [any TranscriptGroupCard]) {
    guard !next.elementsEqual(cards, by: { $0 === $1 }) else { return }
    cards = next
    setTranscriptAccessibilityOrder(next.isEmpty ? nil : next)
  }

  /// A sizing cell may have measured these cards before the visible cell opened one.
  func refreshDisclosures() {
    guard !updating else { return }
    updating = true
    var changed = false
    for (member, card) in zip(members, cards) {
      let open = disclosures.madeChoice(member.disclosureKey) ?? false
      guard open != card.memberExpanded, let shown = card.shown else { continue }
      card.show(member, as: shown)
      changed = true
    }
    updating = false
    if changed { resized() }
  }

  private var cardWidth: CGFloat { max(0, width - Theme.Spacing.large) }

  private func place() {
    let values = style.environment.values
    let rtl = values?.layoutDirection == .rightToLeft
    let thickness = 1 / max(1, values?.displayScale ?? 1)
    let dividerIndent = min(width, Theme.Spacing.section)
    divider.frame = CGRect(
      x: rtl ? 0 : dividerIndent, y: 0, width: width - dividerIndent, height: thickness)
    var top = thickness
    for card in cards {
      let height = card.memberHeight
      card.frame = CGRect(
        x: rtl ? 0 : width - cardWidth, y: top, width: cardWidth, height: height)
      top += height
    }
    idealHeight = top
  }

  private func resized() {
    guard !updating else { return }
    let previous = idealHeight
    place()
    if idealHeight != previous { sizeChanged?() }
  }
}

#if os(macOS)
  extension TranscriptTableController {
    func makeToolHost(_ kind: TranscriptTableCellKind) -> any TranscriptTableCell {
      switch kind {
      case .smartRouting: TranscriptRoutingCard(style: textStyle, disclosures: folds.disclosures)
      case .sentMessage: TranscriptSentMessageCell(style: textStyle, disclosures: folds.disclosures)
      case .toolSummary: TranscriptToolSummaryCell(style: textStyle, disclosures: folds.disclosures)
      default: TranscriptTableShellCell(style: textStyle, folds: folds)
      }
    }
  }

  extension TranscriptToolFileButton {
    fileprivate func configureFileButtonChrome() {
      isBordered = false
      cell?.lineBreakMode = .byTruncatingHead
    }

    fileprivate func applyFileTitle(_ text: NSAttributedString, path: String) {
      attributedTitle = text
      setToolTip(path)
    }
  }

  final class TranscriptToolHeaderLabel: NSTextFieldCell {
    var frame: CGRect = .zero
    var isHidden = false

    func paint(in view: NSView) {
      var rect = frame
      rect.size.height = min(rect.height, ceil(cellSize.height))
      rect.origin.y = floor(frame.midY - rect.height / 2)
      draw(withFrame: rect, in: view)
    }
  }

  final class TranscriptToolHeaderSymbol: NSImageCell {
    var frame: CGRect = .zero
    var isHidden = false
    private static var symbols: [String: NSImage] = [:]

    func show(_ name: String, tint: NSColor) {
      let base =
        Self.symbols[name] ?? NSImage(systemSymbolName: name, accessibilityDescription: nil)
      Self.symbols[name] = base
      imageScaling = .scaleProportionallyDown
      image = base?.withSymbolConfiguration(.init(paletteColors: [tint]))
    }
  }
#else
  extension TranscriptCollectionController {
    func makeToolHost(_ kind: TranscriptTableCellKind) -> any TranscriptCollectionRowView {
      let resized: (any TranscriptCollectionRowView) -> Void = { [weak self] in
        self?.scheduleRemeasure($0)
      }
      switch kind {
      case .smartRouting:
        let view = TranscriptRoutingCard(style: textStyle, disclosures: disclosures)
        view.sizeChanged = resized
        return view
      case .sentMessage:
        let view = TranscriptSentMessageCell(style: textStyle, disclosures: disclosures)
        view.sizeChanged = resized
        return view
      case .toolSummary:
        let view = TranscriptToolSummaryCell(style: textStyle, disclosures: disclosures)
        view.sizeChanged = resized
        return view
      default:
        let view = TranscriptCollectionShellView(style: textStyle, disclosures: disclosures)
        view.sizeChanged = resized
        return view
      }
    }
  }

  extension TranscriptToolFileButton {
    fileprivate func configureFileButtonChrome() {
      titleLabel?.numberOfLines = 1
      titleLabel?.lineBreakMode = .byTruncatingHead
      setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    }

    fileprivate func applyFileTitle(_ text: NSAttributedString, path _: String) {
      setAttributedTitle(text, for: .normal)
    }
  }
#endif

// MARK: - TranscriptToolFileButton

/// Actionable file operand inside a tool header that refreshes when workspace links change.
final class TranscriptToolFileButton: NativeButtonBase {
  private var toolTitle = ToolTitle(body: "")
  private weak var links: WorkspaceFileLinks?
  private var actionFont: NativeFont?
  private var choice: ToolFileAction?
  private var watch = 0
  private var changed: ((ToolFileAction?) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    isHidden = true
    configureAccessibility(role: .link)
    configureFileButtonChrome()
    setPrimaryAction(target: self, action: #selector(openFile))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(
    _ title: ToolTitle, links: WorkspaceFileLinks?, font: NativeFont,
    changed: @escaping (ToolFileAction?) -> Void
  ) {
    toolTitle = title
    self.links = links
    actionFont = font
    self.changed = changed
    refresh()
  }

  private func refresh() {
    watch += 1
    let current = watch
    if toolTitle.file != nil, let links {
      choice = withObservationTracking {
        toolTitle.fileAction(using: links)
      } onChange: { [weak self] in
        MainRunLoop.perform {
          MainActor.assumeIsolated {
            guard let self, self.watch == current else { return }
            self.refresh()
          }
        }
      }
    } else {
      choice = nil
    }
    isHidden = choice == nil
    if let choice, let actionFont {
      let label = String(localized: "Open file \(choice.path)")
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakMode = .byTruncatingHead
      let text = NSAttributedString(
        string: choice.path,
        attributes: [
          .font: actionFont, .foregroundColor: NativeColor.controlAccent,
          .paragraphStyle: paragraph,
          .underlineStyle: NSUnderlineStyle.single.union(.patternDot).rawValue,
        ])
      applyFileTitle(text, path: choice.path)
      configureAccessibility(label: label)
    }
    changed?(choice)
  }

  @objc private func openFile() { choice?.open() }
}

// MARK: - TranscriptTableFoldToolGroup

/// Reopened run of tools within a Worked fold, inset from the leading rule.
final class TranscriptTableFoldToolGroup: TranscriptFlippedView {
  let group: TranscriptToolSummaryCell
  private let rule = NativeRule(.vertical)

  init(style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures) {
    group = TranscriptToolSummaryCell(style: style, disclosures: disclosures, inWorkedFold: true)
    super.init(frame: .zero)
    addSubview(rule)
    addSubview(group)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ row: TranscriptTableRow, version: Int, width: CGFloat, rightToLeft: Bool = false) {
    let indent = min(width, Theme.Spacing.medium)
    group.show(row, version: version, width: width - indent)
    let height = group.idealHeight
    group.frame = CGRect(x: rightToLeft ? 0 : indent, y: 0, width: width - indent, height: height)
    let thickness = min(1, width)
    rule.frame = CGRect(
      x: rightToLeft ? width - thickness : 0, y: 0, width: thickness, height: height)
  }
}
