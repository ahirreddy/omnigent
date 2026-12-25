import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias TranscriptTableShellCell = TranscriptShellCell
#else
  import UIKit
  typealias TranscriptCollectionShellView = TranscriptShellCell
#endif


class TranscriptToolCardCell: TranscriptNativeCellView, TranscriptFlashRow {
  let (style, disclosures, grouped): (TranscriptNativeTextStyle, TranscriptDisclosures, Bool)
  let (header, clock) = (TranscriptShellHeader(), TranscriptSecondClock())
  var (presentation, styleSerial) = (nil as TranscriptShellPresentation?, -1)
  var kind: TranscriptTableCellKind? { nil }
  var flashFrame: CGRect {
    let rect = CGRect(
      x: header.frame.minX, y: 0, width: header.frame.width,
      height: max(0, idealHeight - Theme.Spacing.row))
    return rect.insetBy(dx: -Theme.Spacing.small, dy: -Theme.Spacing.small)
  }
  init(style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures, grouped: Bool = false) {
    (self.style, self.disclosures, self.grouped) = (style, disclosures, grouped)
    super.init(frame: .zero)
    configureAccessibility(role: .group)
    header.toggle.setPrimaryAction(target: self, action: #selector(toggleDisclosure))
    addSubview(header)
  }
  required init?(coder: NSCoder) { nil }
  @objc func toggleDisclosure() {}
  func updateClock() {}
  func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {}
  override func attachmentChanged() { updateClock() }
  func placeHeader(extra: CGFloat = 0) -> CGRect {
    guard let shown else { return .zero }
    let col = style.toolCardMetrics(width: shown.width, grouped: grouped)
    let hdrH = header.idealHeight(width: col.columnWidth) + extra
    header.frame = CGRect(x: col.columnX, y: 0, width: col.columnWidth, height: hdrH)
    return header.frame
  }
  func finishLayout(bottom: CGFloat) {
    idealHeight = ceil(bottom + (grouped ? 0 : Theme.Spacing.row))
    if flashingRowID != nil { flashView?.frame = flashFrame }
  }
  func flashIfStandalone() {
    if !grouped { showFlash(style.environment.values?.transcriptFocus?.flashedRowID) }
  }
}
final class TranscriptShellCell: TranscriptToolCardCell, TranscriptGroupCard {
  private var (entry, diff, nativeDetails) = (
    nil as ToolEntry?, nil as (summary: DiffSummary, isInput: Bool)?, nil as TranscriptToolDetails?
  )
  override var kind: TranscriptTableCellKind? { .native(.tools) }
  var memberExpanded: Bool { header.expanded }
  var memberHeight: CGFloat { idealHeight }
  #if os(iOS)
    private let details = TranscriptHostedContent()
  #endif
  #if os(macOS)
    convenience init(
      style: TranscriptTableTextStyle, folds: TranscriptTableFolds, grouped: Bool = false
    ) { self.init(style: style, disclosures: folds.disclosures, grouped: grouped) }
  #endif
  override func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
    if let entry = row.toolExecution {
      show(entry, as: .init(id: row.id, version: version, width: width))
    }
  }
  func show(_ member: TranscriptToolMember, as next: TranscriptTableShown) {
    if case .execution(let entry) = member { show(entry, as: next) }
  }
  func show(_ entry: ToolEntry, as next: TranscriptTableShown) {
    let open = disclosures.madeChoice(entry.disclosureKey) ?? false
    guard shown != next || styleSerial != style.serial || open != header.expanded else { return }
    let rebind =
      shown?.id != next.id || (shown?.version != next.version && (!grouped || self.entry != entry))
    if rebind {
      if self.entry?.id != entry.id { detachView(&nativeDetails) }
      (self.entry, diff) = (entry, entry.cardDiff)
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
    flashIfStandalone()
    updateClock()
  }
  private func updateCopyMenu(for entry: ToolEntry) {
    let opts = [
      (String(localized: "Copy Input"), entry.inputToCopy),
      (String(localized: "Copy Output"), entry.outputToCopy),
    ]
    let items = opts.map { title, text in
      NativeMenuItem(title: title, symbol: "doc.on.doc", isEnabled: text != nil) {
        if let text { Pasteboard.copy(text) }
      }
    }
    #if os(macOS)
      let copyMenu = NativeMenu.makeNSMenu(items)
      (menu, header.toggle.menu, header.fileButton.menu) = (copyMenu, copyMenu, copyMenu)
    #else
      let copyMenu = NativeMenu.makeUIMenu(items)
      (header.toggle.menu, header.fileButton.menu) = (copyMenu, copyMenu)
      header.toggle.setCustomAccessibilityActions(
        opts.compactMap { title, text in text.map { copyAccessibilityAction(title, $0) } })
    #endif
  }
  override func toggleDisclosure() {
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
      var hosted = false
      #if os(iOS)
        if style.environment.values == nil {
          detachView(&nativeDetails)
          let root = TranscriptClosureContent(width: width, env: style.environment) {
            [disclosures, diff] ctx, _ in
            let scoped = ctx.setting(\.transcriptDisclosures, disclosures)
            return ToolRowDetails(entry: entry, found: diff).makeView(in: scoped)
          }
          details.show(root, in: self) { [weak self] in self?.resizeDetails() }
          hosted = true
        } else {
          details.close()
        }
      #endif
      if !hosted {
        let view = mount(&nativeDetails) {
          TranscriptToolDetails(style: style, disclosures: disclosures)
        }
        view.sizeChanged = { [weak self] in self?.resizeDetails() }
        view.show(entry, diff: diff, width: width, styleSerial: style.serial)
      }
    } else {
      nativeDetails?.removeFromSuperview()
      #if os(iOS)
        details.close()
      #endif
    }
    placeContent()
  }
  private func resizeDetails() { resizeIfHeightChanged(tolerance: 0.5) { placeContent() } }
  private func placeContent() {
    #if os(macOS)
      let extra: CGFloat = grouped ? Theme.Spacing.tiny : 0
    #else
      let extra: CGFloat = 0
    #endif
    let rect = placeHeader(extra: extra)
    var bottom = rect.maxY
    if header.expanded {
      if let nativeDetails {
        bottom = nativeDetails.stackFrame(rect.minX, bottom, rect.width, nativeDetails.idealHeight)
      } else {
        #if os(iOS)
          details.place(at: CGPoint(x: rect.minX, y: bottom), width: rect.width)
          bottom += details.height
        #endif
      }
    }
    finishLayout(bottom: bottom)
  }
  override func attachmentChanged() {
    if !isAttachedToWindow, !header.expanded { nativeDetails = nil }
    super.attachmentChanged()
  }
  private func updateTime() { if let entry { header.setDuration(entry.executionTime(at: Date())) } }
  override func updateClock() {
    let running = isAttachedToWindow && entry?.isRunning == true && entry?.call?.createdAt != nil
    clock.update(running: running, immediate: true) { [weak self] in self?.updateTime() }
  }
}
extension TranscriptTableRow {
  nonisolated var toolMember: TranscriptToolMember? {
    guard case .segment(let seg) = content else { return nil }
    return switch seg.segment {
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
      case .outbound(let msg): .outbound(entry, msg)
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
  @MainActor func card(
    keeping prior: (any TranscriptGroupCard)?, style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures,
    changed: @escaping () -> Void
  ) -> any TranscriptGroupCard {
    switch self {
    case .execution:
      let view =
        prior as? TranscriptShellCell
        ?? .init(style: style, disclosures: disclosures, grouped: true)
      view.setRowSizeChanged(changed)
      return view
    case .routing:
      let view =
        prior as? TranscriptRoutingCard
        ?? .init(style: style, disclosures: disclosures, grouped: true)
      view.memberSizeChanged = changed
      return view
    case .outbound:
      let view =
        prior as? TranscriptSentMessageCell
        ?? .init(style: style, disclosures: disclosures, grouped: true)
      view.memberSizeChanged = changed
      return view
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
  let added: String
  let removed: String
  let status: ActivityStatusView.State
  private(set) var failureCount: String?
  init(summary entries: [ToolEntry], running: Bool) {
    let failed = entries.count(where: \.isFailure)
    title = ToolTitle(body: ToolGroupView.title(entries, isRunning: running))
    (symbol, subtitle, added, removed) = ("wrench.and.screwdriver", "", "", "")
    status = running ? .running : (failed > 0 ? .failed : .completed)
    failureCount = !running && failed > 0 ? "\(failed) failed" : nil
  }
  init(_ entry: ToolEntry, diff: DiffSummary?) {
    let act = entry.primary?.activity
    title = act?.formattedTitle ?? ToolTitle(body: "Tool")
    symbol = act?.kind.systemImage ?? "wrench.and.screwdriver"
    subtitle = entry.cardSubtitle
    added = diff.map { $0.added > 0 ? "+\($0.added)" : "" } ?? ""
    removed = diff.map { $0.removed > 0 ? "−\($0.removed)" : "" } ?? ""
    let lastStatus = (entry.result ?? entry.call)?.activity?.status
    let view = ActivityStatusView(
      isRunning: entry.isRunning, isFailure: entry.isFailure, status: lastStatus)
    status = view.state
  }
}
extension ToolEntry {
  func executionTime(at now: Date) -> String? {
    ToolExecutionTime.duration(of: self, now: now).map(ToolExecutionTime.label)
  }
  var inputToCopy: String? { call.map { $0.activity?.summary ?? "" } }
  var outputToCopy: String? { result.map { $0.activity?.detail("output") ?? $0.text } }
}
final class TranscriptToolSummaryCell: TranscriptToolCardCell {
  override var kind: TranscriptTableCellKind? { .toolSummary }
  private var (details, timing) = (nil as TranscriptToolGroupChildren?, nil as ToolGroupTiming?)
  private var (entries, key, expanded) = ([] as [ToolEntry], "", false)
  init(style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures, inWorkedFold: Bool = false) {
    super.init(style: style, disclosures: disclosures, grouped: inWorkedFold)
  }
  required init?(coder: NSCoder) { nil }
  override func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
    guard let group = row.toolGroup, let first = group.entries.first else { return }
    let next = TranscriptTableShown(id: row.id, version: version, width: width)
    if shown?.id != next.id || shown?.version != version {
      entries = group.entries
      presentation = .init(summary: entries, running: entries.contains(where: \.isRunning))
      (timing, key) = (group.timing, ToolGroupView.disclosureKey(entries))
      identify("tool-group-\(first.id)")
    }
    let open = disclosures.madeChoice(key) ?? (presentation?.status == .running)
    guard next != shown || styleSerial != style.serial || expanded != open else {
      details?.refreshDisclosures()
      return
    }
    (shown, styleSerial, expanded) = (next, style.serial, open)
    render()
    flashIfStandalone()
    updateClock()
  }
  override func toggleDisclosure() {
    guard shown != nil else { return }
    expanded.toggle()
    disclosures.choice(key).isExpanded = expanded
    render()
    notifyRowSizeChanged()
  }
  private func render() {
    guard let shown, let presentation, let first = entries.first else { return }
    let id = "tool-group-toggle-\(first.id)"
    header.show(presentation, style: style, expanded: expanded, identifier: id)
    header.setDuration(timing?.label(at: Date()))
    let rect = placeHeader()
    if expanded {
      let kids = mount(&details) {
        TranscriptToolGroupChildren(style: style, disclosures: disclosures)
      }
      kids.sizeChanged = { [weak self] in self?.resizeIfHeightChanged { self?.placeDetails() } }
      kids.show(entries, group: shown, width: rect.width)
    } else {
      details?.sizeChanged = nil
      detachView(&details)
    }
    placeDetails()
  }
  private func placeDetails() {
    let span = details?.idealHeight ?? 0
    details?.frame = CGRect(
      x: header.frame.minX, y: header.frame.maxY, width: header.frame.width, height: span)
    finishLayout(bottom: header.frame.maxY + span)
  }
  override func updateClock() {
    let running = isAttachedToWindow && timing?.runs == true
    clock.update(running: running, immediate: true) { [weak self] in
      self?.header.setDuration(self?.timing?.label(at: Date()))
    }
  }
}
typealias TranscriptToolChildCard = TranscriptShellCell
@MainActor protocol TranscriptGroupCard: NativeView {
  var shown: TranscriptTableShown? { get }
  var memberExpanded: Bool { get }
  var memberHeight: CGFloat { get }
  func show(_ member: TranscriptToolMember, as next: TranscriptTableShown)
}
final class TranscriptToolGroupChildren: TranscriptFlippedView {
  private let (style, disclosures): (TranscriptNativeTextStyle, TranscriptDisclosures)
  private let divider = NativeRule(.horizontal)
  private var (group, members, width, updating) = (
    nil as TranscriptTableShown?, [] as [TranscriptToolMember], CGFloat(0), false
  )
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
    let ctx = style.environment.values
    let (rtl, thin) = (ctx?.isRightToLeft ?? false, 1 / max(1, ctx?.displayScale ?? 1))
    let indent = min(width, Theme.Spacing.section)
    var top = divider.placeRTL(indent, 0, width - indent, thin, in: width, rtl)
    let cardX = rtl ? 0 : width - cardWidth
    for card in cards { top = card.stackFrame(cardX, top, cardWidth, card.memberHeight) }
    idealHeight = top
  }
  private func resized() {
    guard !updating else { return }
    let prev = idealHeight
    place()
    if idealHeight != prev { sizeChanged?() }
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
  private var (actionFont, choice) = (nil as NativeFont?, nil as ToolFileAction?)
  private let observer = TranscriptObservation()
  private var changed: ((ToolFileAction?) -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    isHidden = true
    configureAccessibility(role: .link)
    #if os(macOS)
      isBordered = false
    #else
      titleLabel?.numberOfLines = 1
      setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    #endif
    setLineBreakMode(.byTruncatingHead)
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
      let para = NSMutableParagraphStyle()
      para.lineBreakMode = .byTruncatingHead
      let dot = NSUnderlineStyle.single.union(.patternDot).rawValue
      let attrs: [NSAttributedString.Key: Any] = [
        .font: actionFont, .foregroundColor: NativeColor.controlAccent, .paragraphStyle: para,
        .underlineStyle: dot,
      ]
      let attr = NSAttributedString(string: choice.path, attributes: attrs)
      #if os(macOS)
        attributedTitle = attr
        setToolTip(choice.path)
      #else
        setAttributedTitle(attr, for: .normal)
      #endif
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
    let span = group.idealHeight
    group.frame = CGRect(x: rightToLeft ? 0 : indent, y: 0, width: width - indent, height: span)
    rule.placeRTL(0, 0, min(1, width), span, in: width, rightToLeft)
  }
}
final class TranscriptShellHeader: NativeLayoutView {
  private static func makeLabel() -> NativeLabel { NativeLabel("", secondary: true, lines: 1) }
  let (toggle, fileButton) = (
    TranscriptOverlayToggle.makeOverlayToggle(), TranscriptToolFileButton(frame: .zero)
  )
  private let (icon, status, chevron) = (
    NativeIcon(), NativeIcon(), NativeIcon(tintColor: .tertiaryLabel)
  )
  private let (command, suffix, elapsed, added, removed, subtitle) = (
    makeLabel(), makeLabel(), makeLabel(), makeLabel(), makeLabel(), makeLabel()
  )
  private var (rtl, separateMetadata, symbolPointSize) = (false, false, CGFloat(12))
  private var (subtitleText, stateLabel, durationText) = ("", "", "")
  var fileIdentifier: String? { didSet { fileButton.identify(fileIdentifier) } }
  var expanded = false {
    didSet {
      guard expanded != oldValue else { return }
      syncExpandedVisuals()
      requestLayout()
    }
  }
  init() {
    super.init(frame: .zero)
    let decor: [NativeView] = [
      icon, command, suffix, elapsed, added, removed, status, chevron, subtitle,
    ]
    addDecorative(decor, interactive: false)
    addSubviews([toggle, fileButton])
    for lbl in [suffix, elapsed, added, removed, subtitle] { lbl.isHidden = true }
    toggle.setPointerInteractive(true)
  }
  func show(
    _ pres: TranscriptShellPresentation, style: TranscriptNativeTextStyle, expanded: Bool, identifier: String, tooltip: String? = nil
  ) {
    let (ctx, title) = (style.environment.values ?? NativeViewContext(), pres.title)
    #if os(macOS)
      let (codePt, sufFont, cmdBase, digWeight, sepMeta):
        (CGFloat, NativeFont, NativeFont, NativeFontWeight, Bool) = (
          12, ctx.font(.caption1), ctx.font(.callout, weight: .medium), .medium, false
        )
    #else
      let traits = UITraitCollection(preferredContentSizeCategory: ctx.dynamicTypeSize.category)
      let codePt = UIFontMetrics(forTextStyle: .callout).scaledValue(
        for: 12, compatibleWith: traits)
      let (sufFont, cmdBase, digWeight, sepMeta): (NativeFont, NativeFont, NativeFontWeight, Bool) =
        (style.captionFont, ctx.font(.callout), .regular, ctx.dynamicTypeSize.isAccessibilitySize)
    #endif
    let codeFont = style.shellCodeFont(size: codePt)
    let cmdFont = title.body.hasPrefix("$ ") ? codeFont : cmdBase
    let digFont = NativeFont.monospacedDigit(size: sufFont.pointSize, weight: digWeight)
    (symbolPointSize, separateMetadata) = (sufFont.pointSize, sepMeta)
    (command.font, subtitle.font, suffix.font) = (cmdFont, codeFont, sufFont)
    for field in [elapsed, added, removed] { field.font = digFont }
    let (state, fail) = (pres.status, Theme.failure.resolve(in: ctx))
    let stateText = pres.failureCount == nil ? String(localized: state.label) : ""
    (stateLabel, subtitleText, rtl) = (stateText, pres.subtitle, ctx.isRightToLeft)
    let align: NSTextAlignment = rtl ? .right : .left
    for field in [command, suffix, elapsed, added, removed, subtitle] { field.align(align) }
    (suffix.value, suffix.isHidden) = (title.lineCountLabel ?? "", title.lineCountLabel == nil)
    let addColor = ThemeColor.diffAdded.resolve(in: ctx)
    (added.value, added.isHidden, added.textColor) = (pres.added, pres.added.isEmpty, addColor)
    let remText = pres.failureCount ?? pres.removed
    let remTint = (pres.failureCount == nil ? ThemeColor.diffRemoved : Theme.failure).resolve(
      in: ctx)
    (removed.value, removed.isHidden, removed.textColor, subtitle.value) = (
      remText, remText.isEmpty, remTint, subtitleText
    )
    let iconTint: NativeColor = state == .failed ? fail : .secondaryLabel
    icon.showSymbol(pres.symbol, pointSize: symbolPointSize, tint: iconTint)
    status.isHidden = pres.failureCount != nil
    let statusTint =
      state == .failed ? fail : (state == .completed ? .tertiaryLabel : .secondaryLabel)
    status.showSymbol(state.symbol, pointSize: symbolPointSize, tint: statusTint)
    toggle.setToggleHover(style.palette?.hover)
    toggle.setToolTip(tooltip)
    toggle.identify(identifier)
    applyLayoutDirection(rtl)
    self.expanded = expanded
    syncExpandedVisuals()
    let display: (ToolFileAction?) -> Void = { [weak self] file in
      guard let self else { return }
      command.value = file?.verb ?? title.body
      toggle.setAccessibilityLabelOptional(file.map { "\($0.verb) \($0.path)" } ?? title.label)
      #if os(iOS)
        setAccessibleElements(file == nil ? [toggle] : [fileButton, toggle])
      #endif
      requestLayout()
    }
    if !fileButton.isHidden || (title.file != nil && ctx.workspaceFileLinks != nil) {
      fileButton.show(title, links: ctx.workspaceFileLinks, font: cmdFont, changed: display)
    } else {
      display(nil)
    }
    updateAccessibilityDuration()
  }
  private func syncExpandedVisuals() {
    subtitle.isHidden = !expanded || subtitleText.isEmpty
    let sym = TranscriptChevron.symbol(expanded: expanded, rtl: rtl)
    chevron.showSymbol(sym, pointSize: symbolPointSize, tint: .tertiaryLabel)
    #if os(macOS)
      toggle.setAccessibilityValueOptional(expanded ? "Expanded" : "Collapsed")
    #else
      updateAccessibilityDuration()
    #endif
  }
  func setDuration(_ duration: String?) {
    let text = duration ?? ""
    if durationText != text || elapsed.isHidden != text.isEmpty {
      (durationText, elapsed.value, elapsed.isHidden) = (text, text, text.isEmpty)
      requestLayout()
    }
    updateAccessibilityDuration()
  }
  private func updateAccessibilityDuration() {
    let (addTxt, remTxt) = (
      added.isHidden ? nil : added.value, removed.isHidden ? nil : removed.value
    )
    func join(_ parts: [String?]) -> String {
      parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
    #if os(macOS)
      let help = join(["Shows details", stateLabel, durationText, addTxt, remTxt])
      toggle.setAccessibilityHelpOptional(help)
    #else
      toggle.setAccessibilityHelpOptional(String(localized: "Shows details"))
      let state = expanded ? String(localized: "Expanded") : String(localized: "Collapsed")
      let summary = join([state, stateLabel, durationText, addTxt, remTxt])
      if toggle.accessibilityValue != summary { toggle.accessibilityValue = summary }
    #endif
  }
  func idealHeight(width: CGFloat) -> CGFloat { layoutHeader(in: width, placing: false) }
  override func arrange(in rect: CGRect) { _ = layoutHeader(in: rect.width, placing: true) }
  private func layoutHeader(in width: CGFloat, placing: Bool) -> CGFloat {
    let (gap, iconW) = (Theme.Spacing.small, Theme.Control.icon)
    let maxH = max(command.intrinsicContentSize.height, elapsed.intrinsicContentSize.height, iconW)
    let (line, lead) = (ceil(maxH), iconW + 2 * gap)
    var right = max(lead, width - gap)
    func putTrail(_ view: NativeView, _ span: CGFloat) {
      let fit = min(span, max(0, right - lead))
      if placing { view.placeRTL(right - fit, gap, fit, line, in: width, rtl) }
      right -= fit + gap
    }
    if placing {
      toggle.frame = bounds
      icon.placeRTL(gap, gap, iconW, line, in: width, rtl)
    }
    putTrail(chevron, 10)
    let meta: [(NativeView, CGFloat)] = [
      (status, 14), (removed, ceil(removed.lineWidth)), (added, ceil(added.lineWidth)),
      (elapsed, ceil(elapsed.lineWidth)),
    ].filter { !$0.0.isHidden }
    if !separateMetadata { for (view, span) in meta { putTrail(view, span) } }
    let avail = max(0, right - lead)
    let sufW = suffix.isHidden ? 0 : min(avail, ceil(suffix.lineWidth))
    let cmdW = min(max(0, avail - sufW - (sufW == 0 ? 0 : gap)), ceil(command.lineWidth))
    if placing {
      command.placeRTL(lead, gap, cmdW, line, in: width, rtl)
      if !suffix.isHidden { suffix.placeRTL(lead + cmdW + gap, gap, sufW, line, in: width, rtl) }
      if !fileButton.isHidden {
        let start = lead + cmdW + gap
        let fileW = min(max(0, right - start), ceil(fileButton.intrinsicContentSize.width))
        fileButton.placeRTL(start, gap, fileW, line, in: width, rtl)
      }
    }
    var bottom = gap + line
    if separateMetadata, !meta.isEmpty {
      let metaTop = bottom + Theme.Spacing.tiny
      if placing {
        var cursor = gap
        for (view, span) in meta.reversed() {
          let fit = min(span, max(0, width - gap - cursor))
          view.placeRTL(cursor, metaTop, fit, line, in: width, rtl)
          cursor += fit + gap
        }
      }
      bottom = metaTop + line
    }
    if !subtitle.isHidden {
      let subH = ceil(subtitle.intrinsicContentSize.height)
      let subY = bottom + Theme.Spacing.tiny
      if placing { subtitle.placeRTL(lead, subY, max(0, width - lead - gap), subH, in: width, rtl) }
      bottom = subY + subH
    }
    #if os(macOS)
      return ceil(bottom + gap)
    #else
      return max(44, ceil(bottom + gap))
    #endif
  }
  #if os(iOS)
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      guard let hit = super.hitTest(point, with: event) else { return nil }
      return hit === fileButton || hit.isDescendant(of: fileButton) ? hit : toggle
    }
  #endif
}
