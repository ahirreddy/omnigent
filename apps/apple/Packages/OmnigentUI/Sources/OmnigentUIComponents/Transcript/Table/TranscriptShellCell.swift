import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias TranscriptTableShellCell = TranscriptShellCell
  typealias TranscriptShellHeader = TranscriptTableShellHeader
#else
  import UIKit
  typealias TranscriptCollectionShellView = TranscriptShellCell
  typealias TranscriptShellHeader = TranscriptCollectionShellHeader
#endif
private struct ShellHeaderColors {
  let iconTint: NativeColor
  let statusTint: NativeColor
  let added: NativeColor
  let removed: NativeColor
  let stateLabel: String
  init(_ presentation: TranscriptShellPresentation, in values: NativeViewContext) {
    let state = presentation.status
    let failure = Theme.failure.resolve(in: values)
    iconTint = state == .failed ? failure : .secondaryLabel
    statusTint =
      switch state {
      case .failed: failure
      case .completed: .tertiaryLabel
      case .cancelled, .running: .secondaryLabel
      }
    added = ThemeColor.diffAdded.resolve(in: values)
    removed = (presentation.failureCount == nil ? ThemeColor.diffRemoved : Theme.failure).resolve(
      in: values)
    stateLabel = presentation.failureCount == nil ? String(localized: state.label) : ""
  }
  static func accessibilitySummary(
    prefix: String, state: String, duration: String?, added: String?, removed: String?
  ) -> String {
    [prefix, state, duration, added, removed].compactMap { $0 }.filter { !$0.isEmpty }.joined(
      separator: ", ")
  }
}
extension TranscriptNativeCellView {
  fileprivate func shellFlashFrame(for header: NativeView) -> CGRect {
    CGRect(
      x: header.frame.minX, y: 0, width: header.frame.width,
      height: max(0, idealHeight - Theme.Spacing.row)
    ).insetBy(dx: -Theme.Spacing.small, dy: -Theme.Spacing.small)
  }
}
final class TranscriptShellCell: TranscriptNativeCellView, TranscriptFlashRow {
  let style: TranscriptNativeTextStyle
  private let disclosures: TranscriptDisclosures
  let header = TranscriptShellHeader()
  private let grouped: Bool
  private var entry: ToolEntry?
  private var presentation: TranscriptShellPresentation?
  private var diff: (summary: DiffSummary, isInput: Bool)?
  private var styleSerial = -1
  private var nativeDetails: TranscriptToolDetails?
  private let clock = TranscriptSecondClock()
  var kind: TranscriptTableCellKind? { .native(.tools) }
  var flashFrame: CGRect { shellFlashFrame(for: header) }
  #if os(iOS)
    private let details = TranscriptHostedContent()
  #endif
  init(style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures, grouped: Bool = false)
  {
    (self.style, self.disclosures, self.grouped) = (style, disclosures, grouped)
    super.init(frame: .zero)
    configureAccessibility(role: .group)
    header.toggle.setPrimaryAction(target: self, action: #selector(toggleDetails))
    installCopyMenu()
    addSubview(header)
  }
  required init?(coder: NSCoder) { nil }
  func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
    if let entry = row.toolExecution {
      show(entry, as: .init(id: row.id, version: version, width: width))
    }
  }
  func show(_ entry: ToolEntry, as next: TranscriptTableShown) {
    let open = disclosures.madeChoice(entry.disclosureKey) ?? false
    guard shown != next || styleSerial != style.serial || open != header.expanded else { return }
    if shown?.id != next.id || (shown?.version != next.version && (!grouped || self.entry != entry))
    {
      if self.entry?.id != entry.id { detachView(&nativeDetails) }
      self.entry = entry
      diff = entry.cardDiff
      presentation = TranscriptShellPresentation(entry, diff: diff?.summary)
      updateCopyMenu(for: entry)
    }
    guard let presentation else { return }
    (shown, styleSerial) = (next, style.serial)
    identify("tool-\(entry.id)")
    header.fileIdentifier = "tool-file-\(entry.id)"
    header.show(
      presentation, style: style, expanded: open, identifier: "tool-toggle-\(entry.id)",
      tooltip: entry.primary?.activity?.title)
    updateTime()
    updateDetails()
    if !grouped { showFlash(style.environment.values?.transcriptFocus?.flashedRowID) }
    updateClock()
  }
  @objc private func toggleDetails() {
    guard let entry else { return }
    let next = !header.expanded
    disclosures.choice(entry.disclosureKey).isExpanded = next
    header.expanded = next
    updateDetails()
    notifyRowSizeChanged()
  }
  private func updateDetails() {
    guard let entry, let shown else { return }
    let width = style.toolCardMetrics(width: shown.width, grouped: grouped).columnWidth
    if header.expanded {
      if !showHostedDetailsIfNeeded(entry, width: width) {
        let view = nativeDetails ?? TranscriptToolDetails(style: style, disclosures: disclosures)
        if nativeDetails == nil {
          nativeDetails = view
          view.sizeChanged = { [weak self] in self?.resizeDetails() }
        }
        if view.parentView == nil { addSubview(view) }
        view.show(entry, diff: diff, width: width, styleSerial: style.serial)
      }
    } else {
      nativeDetails?.removeFromSuperview()
      closeHostedDetails()
    }
    placeContent()
  }
  private func resizeDetails() {
    let previous = idealHeight
    placeContent()
    if abs(idealHeight - previous) >= 0.5 { notifyRowSizeChanged() }
  }
  private func placeContent() {
    guard let shown else { return }
    let metrics = style.toolCardMetrics(width: shown.width, grouped: grouped)
    header.frame = CGRect(
      x: metrics.columnX, y: 0, width: metrics.columnWidth,
      height: header.idealHeight(width: metrics.columnWidth) + headerBottomExtra)
    var bottom = header.frame.maxY
    if header.expanded {
      if let nativeDetails {
        nativeDetails.frame = CGRect(
          x: metrics.columnX, y: bottom, width: metrics.columnWidth,
          height: nativeDetails.idealHeight)
        bottom = nativeDetails.frame.maxY
      } else {
        bottom += placeHostedDetails(
          at: CGPoint(x: metrics.columnX, y: bottom), width: metrics.columnWidth)
      }
    }
    idealHeight = ceil(bottom + (grouped ? 0 : Theme.Spacing.row))
    if flashingRowID != nil { flashView?.frame = flashFrame }
  }
  override func attachmentChanged() {
    if !isAttachedToWindow, !header.expanded { nativeDetails = nil }
    updateClock()
  }
  private func updateTime() { if let entry { header.setDuration(entry.executionTime(at: Date())) } }
  private func updateClock() {
    let running = isAttachedToWindow && entry?.isRunning == true && entry?.call?.createdAt != nil
    clock.update(running: running, immediate: true) { [weak self] in self?.updateTime() }
  }
}
extension TranscriptTableRow {
  nonisolated var toolMember: TranscriptToolMember? {
    guard case .segment(let segment) = content else { return nil }
    return switch segment.segment {
    case .item(.toolFragment(.execution(let call))): TranscriptToolMember(call)
    case .item(.tools(_, let entries)) where entries.count == 1: TranscriptToolMember(entries[0])
    default: nil
    }
  }
  nonisolated var toolExecution: ToolEntry? {
    if case .execution(let entry) = toolMember { entry } else { nil }
  }
  nonisolated var nativeToolKind: TranscriptTableCellKind? {
    if toolGroup != nil { return .toolSummary }
    return switch toolMember {
    case .execution: .native(.tools)
    case .outbound: .sentMessage
    case .routing: .smartRouting
    case nil: nil
    }
  }
}
nonisolated enum TranscriptToolMember {
  case execution(ToolEntry)
  case outbound(ToolEntry, OutboundSessionMessage)
  case routing(ToolEntry, Activity)
  init(_ entry: ToolEntry) {
    self =
      switch entry.specializedCard {
      case nil: .execution(entry)
      case .outbound(let message): .outbound(entry, message)
      case .routing(let call): .routing(entry, call)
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
    if grouped { (result.columnX, result.columnWidth) = (0, width) }
    return result
  }
  func shellCodeFont(size: CGFloat) -> NativeFont {
    let code = style?.code ?? MessageCodeFont()
    return code.font(size: size, weight: code.isHeavier ? .medium : .regular)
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
    let failed = entries.count(where: \.isFailure)
    (title, symbol, subtitle) = (
      ToolTitle(body: ToolGroupView.title(entries, isRunning: running)), "wrench.and.screwdriver",
      ""
    )
    (status, failureCount, added, removed) = (
      running ? .running : (failed > 0 ? .failed : .completed),
      !running && failed > 0 ? "\(failed) failed" : nil, "", ""
    )
  }
  init(_ entry: ToolEntry, diff: DiffSummary?) {
    let activity = entry.primary?.activity
    (title, symbol, subtitle) = (
      activity?.formattedTitle ?? ToolTitle(body: "Tool"),
      activity?.kind.systemImage ?? "wrench.and.screwdriver", entry.cardSubtitle
    )
    status =
      ActivityStatusView(
        isRunning: entry.isRunning, isFailure: entry.isFailure,
        status: (entry.result ?? entry.call)?.activity?.status
      ).state
    (added, removed) = (
      diff.map { $0.added > 0 ? "+\($0.added)" : "" } ?? "",
      diff.map { $0.removed > 0 ? "−\($0.removed)" : "" } ?? ""
    )
  }
}
extension ToolEntry {
  func executionTime(at now: Date) -> String? {
    ToolExecutionTime.duration(of: self, now: now).map(ToolExecutionTime.label)
  }
  var inputToCopy: String? { call.map { $0.activity?.summary ?? "" } }
  var outputToCopy: String? { result.map { $0.activity?.detail("output") ?? $0.text } }
}
final class TranscriptToolSummaryCell: TranscriptNativeCellView, TranscriptFlashRow {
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
  private let clock = TranscriptSecondClock()
  var flashFrame: CGRect { shellFlashFrame(for: header) }
  init(
    style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures, inWorkedFold: Bool = false
  ) {
    (self.inWorkedFold, self.style, self.disclosures) = (inWorkedFold, style, disclosures)
    super.init(frame: .zero)
    configureAccessibility(role: .group)
    header.toggle.setPrimaryAction(target: self, action: #selector(toggle))
    addSubview(header)
  }
  required init?(coder: NSCoder) { nil }
  func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
    guard let group = row.toolGroup, let first = group.entries.first else { return }
    let entries = group.entries
    let next = TranscriptTableShown(id: row.id, version: version, width: width)
    if shown?.id != next.id || shown?.version != version {
      (self.entries, presentation, timing, key) = (
        entries, .init(summary: entries, running: entries.contains(where: \.isRunning)),
        group.timing, ToolGroupView.disclosureKey(entries)
      )
      identify("tool-group-\(first.id)")
    }
    let open = disclosures.madeChoice(key) ?? (presentation?.status == .running)
    guard next != shown || styleSerial != style.serial || expanded != open else {
      details?.refreshDisclosures()
      return
    }
    (shown, styleSerial, expanded) = (next, style.serial, open)
    render()
    if !inWorkedFold { showFlash(style.environment.values?.transcriptFocus?.flashedRowID) }
    updateClock()
  }
  @objc private func toggle() {
    guard shown != nil else { return }
    expanded.toggle()
    disclosures.choice(key).isExpanded = expanded
    render()
    notifyRowSizeChanged()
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
      let children = mount(&details) {
        let view = TranscriptToolGroupChildren(style: style, disclosures: disclosures)
        view.sizeChanged = { [weak self] in self?.detailsResized() }
        return view
      }
      children.show(entries, group: shown, width: metrics.columnWidth)
    } else {
      details?.sizeChanged = nil
      detachView(&details)
    }
    placeDetails()
  }
  private func detailsResized() {
    let previous = idealHeight
    placeDetails()
    if idealHeight != previous { notifyRowSizeChanged() }
  }
  private func placeDetails() {
    let origin = CGPoint(x: header.frame.minX, y: header.frame.maxY)
    let detailsHeight = details?.idealHeight ?? 0
    details?.frame = CGRect(
      origin: origin, size: CGSize(width: header.frame.width, height: detailsHeight))
    idealHeight = ceil(origin.y + detailsHeight + (inWorkedFold ? 0 : Theme.Spacing.row))
    if flashingRowID != nil { flashView?.frame = flashFrame }
  }
  private func updateClock() {
    clock.update(running: isAttachedToWindow && timing?.runs == true, immediate: true) {
      [weak self] in self?.header.setDuration(self?.timing?.label(at: Date()))
    }
  }
  override func attachmentChanged() { updateClock() }
}
typealias TranscriptToolChildCard = TranscriptShellCell
@MainActor protocol TranscriptGroupCard: NativeView {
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
    (self.style, self.disclosures) = (style, disclosures)
    super.init(frame: .zero)
    addSubview(divider)
  }
  required init?(coder: NSCoder) { nil }
  func show(_ entries: [ToolEntry], group next: TranscriptTableShown, width: CGFloat) {
    updating = true
    if group?.id != next.id || group?.version != next.version {
      members = entries.map(TranscriptToolMember.init)
    }
    (self.width, group) = (width, next)
    showCards(version: next.version)
    updating = false
    place()
  }
  private func showCards(version: Int) {
    var existing = Dictionary(
      cards.map { ($0.shown?.id, $0) }, uniquingKeysWith: { first, _ in first })
    let changed: () -> Void = { [weak self] in self?.resized() }
    let next: [any TranscriptGroupCard] = members.map { member in
      let prior = existing.removeValue(forKey: member.id)
      let card = member.card(
        keeping: prior, style: style, disclosures: disclosures, changed: changed)
      card.show(member, as: .init(id: member.id, version: version, width: cardWidth))
      if prior !== card {
        prior?.removeFromSuperview()
        addSubview(card)
      }
      return card
    }
    for card in existing.values { card.removeFromSuperview() }
    if !next.elementsEqual(cards, by: { $0 === $1 }) {
      cards = next
      setTranscriptAccessibilityOrder(next.isEmpty ? nil : next)
    }
  }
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
      card.frame = CGRect(x: rtl ? 0 : width - cardWidth, y: top, width: cardWidth, height: height)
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
extension TranscriptListController {
  func makeToolHost(_ kind: TranscriptTableCellKind) -> any TranscriptNativeRowProtocol {
    let view: any TranscriptNativeCellView & TranscriptNativeRowProtocol =
      switch kind {
      case .smartRouting: TranscriptRoutingCard(style: textStyle, disclosures: disclosures)
      case .sentMessage: TranscriptSentMessageCell(style: textStyle, disclosures: disclosures)
      case .toolSummary: TranscriptToolSummaryCell(style: textStyle, disclosures: disclosures)
      default: TranscriptShellCell(style: textStyle, disclosures: disclosures)
      }
    #if os(iOS)
      view.sizeChanged = { [weak self] in self?.scheduleRemeasure($0) }
    #endif
    return view
  }
}
final class TranscriptToolFileButton: NativeButtonBase {
  private var toolTitle = ToolTitle(body: "")
  private weak var links: WorkspaceFileLinks?
  private var actionFont: NativeFont?
  private var choice: ToolFileAction?
  private let observer = TranscriptObservation()
  private var changed: ((ToolFileAction?) -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    isHidden = true
    configureAccessibility(role: .link)
    configureFileButtonChrome()
    setPrimaryAction(target: self, action: #selector(openFile))
  }
  required init?(coder: NSCoder) { nil }
  func show(
    _ title: ToolTitle, links: WorkspaceFileLinks?, font: NativeFont,
    changed: @escaping (ToolFileAction?) -> Void
  ) {
    (toolTitle, self.links, actionFont, self.changed) = (title, links, font, changed)
    refresh()
  }
  private func refresh() {
    if toolTitle.file != nil, let links {
      choice = observer.retrack {
        toolTitle.fileAction(using: links)
      } onChange: { [weak self] in
        self?.refresh()
      }
    } else {
      observer.reset()
      choice = nil
    }
    isHidden = choice == nil
    if let choice, let actionFont {
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakMode = .byTruncatingHead
      applyFileTitle(
        NSAttributedString(
          string: choice.path,
          attributes: [
            .font: actionFont, .foregroundColor: NativeColor.controlAccent,
            .paragraphStyle: paragraph,
            .underlineStyle: NSUnderlineStyle.single.union(.patternDot).rawValue,
          ]), path: choice.path)
      configureAccessibility(label: String(localized: "Open file \(choice.path)"))
    }
    changed?(choice)
  }
  @objc private func openFile() { choice?.open() }
}
final class TranscriptTableFoldToolGroup: TranscriptFlippedView {
  let group: TranscriptToolSummaryCell
  private let rule = NativeRule(.vertical)
  init(style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures) {
    group = TranscriptToolSummaryCell(style: style, disclosures: disclosures, inWorkedFold: true)
    super.init(frame: .zero)
    addSubviews([rule, group])
  }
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
#if os(macOS)
  extension TranscriptShellCell {
    convenience init(
      style: TranscriptTableTextStyle, folds: TranscriptTableFolds, grouped: Bool = false
    ) { self.init(style: style, disclosures: folds.disclosures, grouped: grouped) }
    fileprivate var headerBottomExtra: CGFloat { grouped ? Theme.Spacing.tiny : 0 }
    fileprivate func installCopyMenu() {
      let menu = NSMenu()
      menu.autoenablesItems = false
      for (label, action) in [
        ("Copy Input", #selector(copyInput)), ("Copy Output", #selector(copyOutput)),
      ] { menu.addItem(withTitle: label, action: action, keyEquivalent: "").target = self }
      (self.menu, header.toggle.menu) = (menu, menu)
    }
    fileprivate func updateCopyMenu(for entry: ToolEntry) {
      menu?.items.first?.isEnabled = entry.call != nil
      menu?.items.last?.isEnabled = entry.result != nil
    }
    @objc private func copyInput() { if let input = entry?.inputToCopy { Pasteboard.copy(input) } }
    @objc private func copyOutput() {
      if let output = entry?.outputToCopy { Pasteboard.copy(output) }
    }
    fileprivate func showHostedDetailsIfNeeded(_: ToolEntry, width _: CGFloat) -> Bool { false }
    fileprivate func closeHostedDetails() {}
    fileprivate func placeHostedDetails(at _: CGPoint, width _: CGFloat) -> CGFloat { 0 }
  }
  final class TranscriptTableShellHeader: TranscriptFlippedView {
    private var operand: TranscriptToolFileButton?
    var fileIdentifier: String? { didSet { operand?.identify(fileIdentifier) } }
    var fileButton: TranscriptToolFileButton {
      mount(&operand) {
        let button = TranscriptToolFileButton(frame: .zero)
        button.identify(fileIdentifier)
        button.menu = toggle.menu
        return button
      }
    }
    private var rtl = false
    let toggle = TranscriptMessageActionButton()
    let command = TranscriptToolHeaderLabel(textCell: "")
    let elapsed = TranscriptToolHeaderLabel(textCell: "")
    private let icon = TranscriptToolHeaderSymbol(imageCell: nil)
    private let status = TranscriptToolHeaderSymbol(imageCell: nil)
    private let chevron = TranscriptToolHeaderSymbol(imageCell: nil)
    private var suffix: TranscriptToolHeaderLabel?
    private var added: TranscriptToolHeaderLabel?
    private var removed: TranscriptToolHeaderLabel?
    private var subtitle: TranscriptToolHeaderLabel?
    private var subtitleText = ""
    private var subtitleFont: NSFont = .systemFont(ofSize: 12)
    private var stateLabel = ""
    var expanded = false {
      didSet {
        subtitle = field(expanded ? subtitleText : "", reusing: subtitle, font: subtitleFont)
        toggle.setAccessibilityValueOptional(expanded ? "Expanded" : "Collapsed")
        chevron.show(
          TranscriptChevron.symbol(expanded: expanded, rtl: rtl), tint: .tertiaryLabelColor)
        (needsDisplay, needsLayout) = (true, true)
      }
    }
    init() {
      super.init(frame: .zero)
      for field in [command, elapsed] {
        (field.textColor, field.lineBreakMode, field.usesSingleLineMode) = (
          .secondaryLabelColor, .byTruncatingTail, true
        )
      }
      elapsed.font = .monospacedDigitSystemFont(
        ofSize: NSFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .regular)
      (toggle.title, toggle.isBordered) = ("", false)
      addSubview(toggle)
    }
    required init?(coder: NSCoder) { nil }
    private func field(_ text: String, reusing existing: TranscriptToolHeaderLabel?, font: NSFont)
      -> TranscriptToolHeaderLabel?
    {
      guard !text.isEmpty else {
        existing?.stringValue = ""
        existing?.isHidden = true
        return existing
      }
      let field = existing ?? TranscriptToolHeaderLabel(textCell: "")
      if existing == nil {
        (field.lineBreakMode, field.usesSingleLineMode, field.textColor) = (
          .byTruncatingTail, true, .secondaryLabelColor
        )
      }
      (field.isHidden, field.stringValue, field.font) = (false, text, font)
      return field
    }
    func show(
      _ presentation: TranscriptShellPresentation, style: TranscriptTableTextStyle, expanded: Bool,
      identifier: String, tooltip: String?
    ) {
      let title = presentation.title
      let codeFont = style.shellCodeFont(size: 12)
      command.font =
        title.body.hasPrefix("$ ")
        ? codeFont
        : .systemFont(
          ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .medium)
      (subtitleFont, subtitleText) = (codeFont, presentation.subtitle)
      let caption = NSFont.preferredFont(forTextStyle: .caption1).pointSize
      let digits = NSFont.monospacedDigitSystemFont(ofSize: caption, weight: .medium)
      suffix = field(
        title.lineCountLabel ?? "", reusing: suffix, font: .systemFont(ofSize: caption))
      added = field(presentation.added, reusing: added, font: digits)
      removed = field(
        presentation.failureCount ?? presentation.removed, reusing: removed, font: digits)
      let values = style.environment.values ?? NativeViewContext()
      let colors = ShellHeaderColors(presentation, in: values)
      stateLabel = colors.stateLabel
      icon.show(presentation.symbol, tint: colors.iconTint)
      status.isHidden = presentation.failureCount != nil
      status.show(presentation.status.symbol, tint: colors.statusTint)
      added?.textColor = colors.added
      removed?.textColor = colors.removed
      (rtl, self.expanded, toggle.hoverColor) = (
        values.layoutDirection == .rightToLeft, expanded, style.palette?.hover
      )
      toggle.setToolTip(tooltip)
      toggle.identify(identifier)
      let display: (ToolFileAction?) -> Void = { [weak self] file in
        guard let self else { return }
        command.stringValue = file?.verb ?? title.body
        toggle.setAccessibilityLabelOptional(file.map { "\($0.verb) \($0.path)" } ?? title.label)
        (needsLayout, needsDisplay) = (true, true)
      }
      if operand != nil || (title.file != nil && values.workspaceFileLinks != nil) {
        fileButton.show(
          title, links: values.workspaceFileLinks, font: command.font ?? .systemFont(ofSize: 12),
          changed: display)
      } else {
        display(nil)
      }
    }
    func setDuration(_ duration: String?) {
      let text = duration ?? ""
      if elapsed.stringValue != text {
        (elapsed.stringValue, needsLayout, needsDisplay) = (text, true, true)
      }
      toggle.setAccessibilityHelpOptional(
        ShellHeaderColors.accessibilitySummary(
          prefix: "Shows details", state: stateLabel, duration: text, added: added?.stringValue,
          removed: removed?.stringValue))
    }
    private var lineHeight: CGFloat {
      ceil(max(command.cellSize.height, elapsed.cellSize.height, Theme.Control.icon))
    }
    private var showsSubtitle: Bool { expanded && !subtitleText.isEmpty }
    var idealHeight: CGFloat {
      lineHeight + 2 * Theme.Spacing.small
        + (showsSubtitle ? Theme.Spacing.tiny + ceil(subtitle?.cellSize.height ?? 0) : 0)
    }
    func idealHeight(width _: CGFloat) -> CGFloat { idealHeight }
    override func layout() {
      super.layout()
      toggle.frame = bounds
      let (gap, height, iconWidth) = (Theme.Spacing.small, lineHeight, Theme.Control.icon)
      let leading = iconWidth + 2 * gap
      icon.frame = CGRect(x: gap, y: gap, width: iconWidth, height: height)
      var right = max(leading, bounds.width - gap)
      func trailing(width: CGFloat) -> CGRect {
        let fitted = min(width, max(0, right - leading))
        let frame = CGRect(x: right - fitted, y: gap, width: fitted, height: height)
        right -= fitted + gap
        return frame
      }
      chevron.frame = trailing(width: 10)
      if !status.isHidden { status.frame = trailing(width: 14) }
      elapsed.isHidden = elapsed.stringValue.isEmpty
      for label in [removed, added, elapsed].compactMap({ $0 }) where !label.isHidden {
        label.frame = trailing(width: ceil(label.cellSize.width))
      }
      let available = max(0, right - leading)
      let suffixWidth =
        suffix.flatMap { $0.isHidden ? nil : min(available, ceil($0.cellSize.width)) } ?? 0
      let commandWidth = min(
        max(0, available - suffixWidth - (suffixWidth == 0 ? 0 : gap)), ceil(command.cellSize.width)
      )
      command.frame = CGRect(x: leading, y: gap, width: commandWidth, height: height)
      suffix?.frame = CGRect(
        x: command.frame.maxX + gap, y: gap, width: suffixWidth, height: height)
      if let fileButton = operand, !fileButton.isHidden {
        let start = command.frame.maxX + gap
        fileButton.frame = CGRect(
          x: start, y: gap,
          width: min(max(0, right - start), ceil(fileButton.intrinsicContentSize.width)),
          height: height)
      }
      if showsSubtitle, let subtitle {
        subtitle.frame = CGRect(
          x: leading, y: gap + height + Theme.Spacing.tiny, width: available,
          height: ceil(subtitle.cellSize.height))
      }
      if rtl {
        for field in labels where !field.isHidden {
          field.frame.origin.x = bounds.width - field.frame.maxX
        }
        for item in [icon, status, chevron] { item.frame.origin.x = bounds.width - item.frame.maxX }
        if let operand, !operand.isHidden {
          operand.frame.origin.x = bounds.width - operand.frame.maxX
        }
      }
      needsDisplay = true
    }
    private var labels: [TranscriptToolHeaderLabel] {
      [command, elapsed, suffix, added, removed, subtitle].compactMap { $0 }
    }
    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      for field in labels where !field.isHidden && dirtyRect.intersects(field.frame) {
        field.paint(in: self)
      }
      for item in [icon, status, chevron] where !item.isHidden && dirtyRect.intersects(item.frame) {
        item.draw(withFrame: item.frame, in: self)
      }
    }
  }
  extension TranscriptToolFileButton {
    fileprivate func configureFileButtonChrome() {
      isBordered = false
      setLineBreakMode(.byTruncatingHead)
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
      let base = Self.symbols[name] ?? NativeImage.symbol(name)
      Self.symbols[name] = base
      (imageScaling, image) = (
        .scaleProportionallyDown, base?.withSymbolConfiguration(.init(paletteColors: [tint]))
      )
    }
  }
#else
  extension TranscriptShellCell {
    fileprivate var headerBottomExtra: CGFloat { 0 }
    fileprivate func installCopyMenu() {}
    fileprivate func updateCopyMenu(for entry: ToolEntry) {
      let options = [
        (String(localized: "Copy Input"), entry.inputToCopy),
        (String(localized: "Copy Output"), entry.outputToCopy),
      ]
      header.toggle.menu = UIMenu(
        children: options.map { title, text in
          UIAction(
            title: title, image: NativeImage.symbol("doc.on.doc"),
            attributes: text == nil ? [.disabled] : []
          ) { _ in if let text { Pasteboard.copy(text) } }
        })
      header.fileButton.menu = header.toggle.menu
      header.toggle.accessibilityCustomActions = options.compactMap { title, text in
        text.map { text in
          UIAccessibilityCustomAction(name: title) { _ in
            Pasteboard.copy(text)
            return true
          }
        }
      }
    }
    private struct HostedDetails: TranscriptTablePieceContent {
      let entry: ToolEntry
      let diff: (summary: DiffSummary, isInput: Bool)?
      let width: CGFloat
      let environment: TranscriptTableEnvironment
      let disclosures: TranscriptDisclosures
      func makeView(reusing previous: NativeView?) -> NativeView {
        ToolRowDetails(entry: entry, found: diff).makeView(
          in: (environment.values ?? NativeViewContext()).setting(
            \.transcriptDisclosures, disclosures))
      }
    }
    fileprivate func showHostedDetailsIfNeeded(_ entry: ToolEntry, width: CGFloat) -> Bool {
      guard style.environment.values == nil else {
        details.close()
        return false
      }
      detachView(&nativeDetails)
      details.show(
        HostedDetails(
          entry: entry, diff: diff, width: width, environment: style.environment,
          disclosures: disclosures), in: self
      ) { [weak self] in self?.resizeDetails() }
      return true
    }
    fileprivate func closeHostedDetails() { details.close() }
    fileprivate func placeHostedDetails(at origin: CGPoint, width: CGFloat) -> CGFloat {
      details.place(at: origin, width: width)
      return details.height
    }
  }
  final class TranscriptCollectionShellHeader: UIView {
    let toggle = TouchPrimaryActionButton(type: .custom)
    let fileButton = TranscriptToolFileButton(frame: .zero)
    private let column = UIStackView()
    private let commandLine = UIStackView()
    private let metadata = UIStackView()
    private let icon = NativeIcon()
    private let command = NativeLabel("", secondary: true, lines: 1)
    private let suffix = NativeLabel("", secondary: true, lines: 1)
    private let elapsed = NativeLabel("", secondary: true, lines: 1)
    private let added = NativeLabel("", secondary: true, lines: 1)
    private let removed = NativeLabel("", secondary: true, lines: 1)
    private let status = NativeIcon()
    private let chevron = NativeIcon(tintColor: .tertiaryLabel)
    private let subtitle = NativeLabel("", secondary: true, lines: 1)
    private var stateLabel = ""
    private var subtitleText = ""
    private var chevronConfig = UIImage.SymbolConfiguration(
      font: .preferredFont(forTextStyle: .caption1))
    var fileIdentifier: String? {
      get { fileButton.accessibilityIdentifier }
      set { fileButton.accessibilityIdentifier = newValue }
    }
    var expanded = false {
      didSet {
        guard expanded != oldValue else { return }
        subtitle.isHidden = !expanded || subtitleText.isEmpty
        chevron.image = UIImage(
          systemName: expanded ? "chevron.down" : "chevron.forward",
          withConfiguration: chevronConfig)
        setDuration(elapsed.text)
      }
    }
    init() {
      super.init(frame: .zero)
      addSubviews([toggle, column])
      (column.axis, column.spacing, column.isAccessibilityElement) = (
        .vertical, Theme.Spacing.tiny, false
      )
      (commandLine.alignment, commandLine.spacing, metadata.alignment, metadata.spacing) = (
        .center, Theme.Spacing.extraSmall, .center, Theme.Spacing.small
      )
      for view in [command, suffix, elapsed, added, removed, subtitle, icon, status, chevron]
        as [UIView]
      { view.setContentCompressionResistancePriority(.required, for: .horizontal) }
      command.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      suffix.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
      for view in [elapsed, added, removed, status] as [UIView] {
        metadata.addArrangedSubview(view)
      }
      let spacer = UIView()
      spacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
      for view in [icon, command, fileButton, suffix, spacer, metadata, chevron] as [UIView] {
        commandLine.addArrangedSubview(view)
      }
      for view in [commandLine, subtitle] as [UIView] { column.addArrangedSubview(view) }
    }
    required init?(coder: NSCoder) { nil }
    func show(
      _ presentation: TranscriptShellPresentation, style: TranscriptCollectionTextStyle,
      expanded: Bool, identifier: String, tooltip _: String? = nil
    ) {
      let values = style.environment.values ?? NativeViewContext()
      let category = values.dynamicTypeSize.category
      let traits = UITraitCollection(preferredContentSizeCategory: category)
      let fontSize = UIFontMetrics(forTextStyle: .callout).scaledValue(
        for: 12, compatibleWith: traits)
      let codeFont = style.shellCodeFont(size: fontSize)
      command.font =
        presentation.title.body.hasPrefix("$ ")
        ? codeFont : UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits)
      (subtitle.font, suffix.font) = (codeFont, style.captionFont)
      for field in [elapsed, added, removed] {
        field.font = .monospacedDigit(size: style.captionFont.pointSize)
      }
      (suffix.text, suffix.isHidden) = (
        presentation.title.lineCountLabel, presentation.title.lineCountLabel == nil
      )
      (subtitleText, subtitle.value, subtitle.isHidden) = (
        presentation.subtitle, presentation.subtitle, !expanded || presentation.subtitle.isEmpty
      )
      (added.value, added.isHidden) = (presentation.added, presentation.added.isEmpty)
      removed.text = presentation.failureCount ?? presentation.removed
      removed.isHidden = removed.text?.isEmpty != false
      let colors = ShellHeaderColors(presentation, in: values)
      (added.textColor, removed.textColor, icon.tintColor, status.tintColor, stateLabel) = (
        colors.added, colors.removed, colors.iconTint, colors.statusTint, colors.stateLabel
      )
      let config = UIImage.SymbolConfiguration(font: style.captionFont)
      chevronConfig = config
      (icon.image, status.isHidden, status.image, chevron.image) = (
        UIImage(systemName: presentation.symbol, withConfiguration: config),
        presentation.failureCount != nil,
        UIImage(systemName: presentation.status.symbol, withConfiguration: config),
        UIImage(
          systemName: expanded ? "chevron.down" : "chevron.forward", withConfiguration: config)
      )
      placeMetadata(onSeparateLine: category.isAccessibilityCategory)
      self.expanded = expanded
      applyLayoutDirection(values.layoutDirection == .rightToLeft)
      toggle.identify(identifier)
      fileButton.show(presentation.title, links: values.workspaceFileLinks, font: command.font) {
        [weak self] file in
        guard let self else { return }
        command.value = file?.verb ?? presentation.title.body
        command.setContentCompressionResistancePriority(
          file == nil ? .defaultLow : .required, for: .horizontal)
        toggle.setAccessibilityLabelOptional(
          file.map { "\($0.verb) \($0.path)" } ?? presentation.title.label)
        setAccessibleElements(file == nil ? [toggle] : [fileButton, toggle])
        setNeedsLayout()
      }
      toggle.setAccessibilityHelpOptional(String(localized: "Shows details"))
      setDuration(elapsed.text)
    }
    private func placeMetadata(onSeparateLine separate: Bool) {
      if separate, metadata.superview === commandLine {
        metadata.removeFromSuperview()
        column.insertArrangedSubview(metadata, at: 1)
      } else if !separate, metadata.superview === column {
        metadata.removeFromSuperview()
        commandLine.insertArrangedSubview(metadata, at: commandLine.arrangedSubviews.count - 1)
      }
    }
    func setDuration(_ duration: String?) {
      if elapsed.text != duration || elapsed.isHidden != (duration == nil) {
        (elapsed.text, elapsed.isHidden) = (duration, duration == nil)
      }
      let description = ShellHeaderColors.accessibilitySummary(
        prefix: expanded ? String(localized: "Expanded") : String(localized: "Collapsed"),
        state: stateLabel, duration: duration, added: added.text, removed: removed.text)
      if toggle.accessibilityValue != description { toggle.accessibilityValue = description }
    }
    func idealHeight(width: CGFloat) -> CGFloat {
      let inset = Theme.Spacing.small
      let size = column.systemLayoutSizeFitting(
        CGSize(width: max(0, width - 2 * inset), height: 0),
        withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
      return max(44, ceil(size.height + 2 * inset))
    }
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      guard let hit = super.hitTest(point, with: event) else { return nil }
      return hit === fileButton || hit.isDescendant(of: fileButton) ? hit : toggle
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      toggle.frame = bounds
      column.frame = bounds.insetBy(dx: Theme.Spacing.small, dy: Theme.Spacing.small)
    }
  }
  extension TranscriptToolFileButton {
    fileprivate func configureFileButtonChrome() {
      titleLabel?.numberOfLines = 1
      setLineBreakMode(.byTruncatingHead)
      setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    }
    fileprivate func applyFileTitle(_ text: NSAttributedString, path _: String) {
      setAttributedTitle(text, for: .normal)
    }
  }
#endif
