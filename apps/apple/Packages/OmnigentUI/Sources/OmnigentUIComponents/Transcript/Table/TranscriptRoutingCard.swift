import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias RoutingParagraph = NSTextField
  typealias MacSystemNoticeCell = TranscriptSystemNoticeCell
  typealias MacSideQuestionActivity = TranscriptSideQuestionCard
  private typealias SideQuestionOpenButton = MacPressButton
#else
  import UIKit
  typealias RoutingParagraph = UITextView
  typealias TranscriptCollectionNoticeView = TranscriptSystemNoticeCell
  private typealias SideQuestionOpenButton = TouchPrimaryActionButton
#endif

typealias RoutingCaption = NativeLabel
typealias RoutingFont = NativeFont

/// Smart-routing decision card shared across standalone rows and tool groups.
final class TranscriptRoutingCard: TranscriptNativeCellView, TranscriptGroupCard, TranscriptFlashRow
{
  let style: TranscriptNativeTextStyle
  let face = TranscriptRoutingFace(frame: .zero)
  private let disclosures: TranscriptDisclosures
  private let grouped: Bool
  private var key = ""
  private var content: Content?
  private var styleSerial = -1
  private(set) var shown: TranscriptTableShown?
  private(set) var memberExpanded = false
  var memberHeight: CGFloat { idealHeight }
  var kind: TranscriptTableCellKind? { .smartRouting }
  var memberSizeChanged: (() -> Void)?
  var flashView: NativeView?
  var flashingRowID: String?
  var flashFading: Task<Void, Never>?
  var flashFrame: CGRect { face.frame }
  private var raw: ToolCodePanel?
  private var observingWrap = false

  private struct Content: Equatable {
    let arguments: String?
    let output: String?
    let judging: Bool
  }

  init(
    style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures, grouped: Bool = false
  ) {
    self.style = style
    self.disclosures = disclosures
    self.grouped = grouped
    super.init(frame: .zero)
    addSubview(face)
    face.toggleRaw = { [weak self] in self?.toggle() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
    if let member = row.toolMember {
      show(member, as: .init(id: row.id, version: version, width: width))
    }
  }

  func show(_ member: TranscriptToolMember, as next: TranscriptTableShown) {
    guard case .routing(let entry, let call) = member else { return }
    let choice = disclosures.madeChoice(member.disclosureKey) ?? false
    guard shown != next || choice != memberExpanded || style.serial != styleSerial else { return }
    let nextContent = Content(
      arguments: call.detail("arguments"), output: entry.outputToCopy, judging: entry.isRunning)
    let rebind = shown?.id != next.id
    let update = rebind || nextContent != content || style.serial != styleSerial
    if rebind, shown != nil {
      raw?.removeFromSuperview()
      raw = nil
      face.clearSelection()
    }
    shown = next
    key = member.disclosureKey
    styleSerial = style.serial
    content = nextContent
    memberExpanded = choice
    if update {
      face.show(
        .read(arguments: nextContent.arguments, output: nextContent.output),
        judging: nextContent.judging, output: nextContent.output, style: style)
    }
    render(updateRaw: update)
    if !grouped { showFlash(style.environment.values?.transcriptFocus?.flashedRowID) }
  }

  private func toggle() {
    guard content?.output != nil else { return }
    memberExpanded.toggle()
    disclosures.choice(key).isExpanded = memberExpanded
    render(updateRaw: false)
    notifySize()
  }

  private func render(updateRaw: Bool) {
    face.showDisclosure(memberExpanded)
    if memberExpanded, let output = content?.output {
      let panel = raw ?? ToolCodePanel()
      if updateRaw || raw == nil {
        TranscriptToolDetailStyle(style: style).showCode(
          output, language: "json", maxLines: 30, in: panel)
        observeWrap()
        raw = panel
      }
      if !face.subviews.contains(panel) { face.addSubview(panel) }
    } else {
      raw?.removeFromSuperview()
      if updateRaw { raw = nil }
    }
    place()
  }

  private func observeWrap() {
    guard !observingWrap else { return }
    observingWrap = true
    style.environment.onNextCodeWrapChange { [weak self] in
      guard let self else { return }
      self.observingWrap = false
      guard self.memberExpanded else {
        self.raw = nil
        return
      }
      guard self.raw != nil else { return }
      let previous = self.idealHeight
      self.render(updateRaw: true)
      if self.idealHeight != previous { self.notifySize() }
    }
  }

  override func attachmentChanged() {
    if !memberExpanded, !isAttachedToWindow { raw = nil }
  }

  override func didLeaveScreen() {
    if !memberExpanded { raw = nil }
    super.didLeaveScreen()
  }

  private func place() {
    guard let shown else { return }
    let metrics = style.toolCardMetrics(width: shown.width, grouped: grouped)
    let width = metrics.columnWidth
    var bottom = face.fit(width: width)
    if memberExpanded, content?.output != nil {
      let inset = Theme.Spacing.small
      let inner = max(0, width - 2 * inset)
      let height = raw?.height(for: inner) ?? 0
      raw?.frame = CGRect(x: inset, y: bottom, width: inner, height: height)
      bottom += height + inset
    }
    face.frame = CGRect(x: metrics.columnX, y: 0, width: width, height: ceil(bottom))
    idealHeight = face.frame.height + (grouped ? 0 : Theme.Spacing.row)
  }

  private func notifySize() {
    memberSizeChanged?()
    notifyRowSizeChanged()
  }
}

// MARK: - TranscriptRoutingFace

/// Native controls shared by standalone routing cards and reopened tool groups.
final class TranscriptRoutingFace: TranscriptFlippedView {
  private let heading = NativeLabel("", lines: 0)
  private let icon = NativeIcon(symbol: "brain", tintColor: .secondaryLabel)
  let toggle = NativeButton("Show raw routing response", id: "smart-routing-raw", iconOnly: true)
  private let progress = NativeSpinner(size: .mini, spinning: false)
  private(set) var tasks: [TranscriptRoutingTask] = []
  private(set) var unavailable: RoutingParagraph?
  private var rtl = false
  private var lastTasks: [SmartRoutingPlan.Task] = []
  private var styleSerial = -1
  private var judging = false
  private var disclosureSymbol = ""
  var toggleRaw: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    configureAccessibility(id: "smart-routing-card", role: .group)
    progress.configureAccessibility(isElement: false)
    toggle.onPress = { [weak self] in self?.toggleRaw?() }
    for child in [icon, heading, progress, toggle] as [NativeView] { addSubview(child) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func clearSelection() {
    for task in tasks { task.removeFromSuperview() }
    tasks.removeAll()
    lastTasks.removeAll()
    unavailable?.removeFromSuperview()
    unavailable = nil
  }

  func show(
    _ plan: SmartRoutingPlan, judging: Bool, output: String?, style: TranscriptNativeTextStyle
  ) {
    let restyled = styleSerial != style.serial || self.judging != judging
    self.judging = judging
    styleSerial = style.serial
    let values = style.environment.values ?? NativeViewContext()
    rtl = values.layoutDirection == .rightToLeft
    let font = RoutingText.font(style)
    let header = NSMutableAttributedString(
      attributedString: RoutingText.fragment(
        "Smart routing", font: .systemFont(ofSize: font.pointSize, weight: .medium)))
    header.append(
      RoutingText.fragment("  " + plan.status(judging: judging), font: font, secondary: true))
    RoutingText.set(heading, header)
    progress.isHidden = !judging
    progress.isSpinning = judging
    toggle.isHidden = output == nil
    setSurface(
      background: ThemeColor.surface.resolve(in: values),
      border: ThemeColor.border.resolve(in: values),
      borderWidth: values.colorSchemeContrast == .increased ? 1.5 : 0.5,
      cornerRadius: Theme.Radius.small)

    let displaysTasks = judging || plan.isSized
    let rows = displaysTasks ? plan.tasks : []
    while tasks.count > rows.count { tasks.removeLast().removeFromSuperview() }
    while tasks.count < rows.count {
      let row = TranscriptRoutingTask(frame: .zero)
      tasks.append(row)
      addSubview(row)
    }
    for index in rows.indices
    where restyled || index >= lastTasks.count || lastTasks[index] != rows[index] {
      tasks[index].show(rows[index], judging: judging, font: font)
    }
    lastTasks = rows
    if displaysTasks {
      unavailable?.removeFromSuperview()
      unavailable = nil
    } else {
      let text = unavailable ?? RoutingText.paragraph()
      if unavailable == nil {
        unavailable = text
        addSubview(text)
      }
      RoutingText.set(text, text: output ?? SmartRoutingPlan.missingDecision, font: font)
    }
  }

  func showDisclosure(_ expanded: Bool) {
    let symbol = expanded ? "chevron.down" : (rtl ? "chevron.left" : "chevron.right")
    guard symbol != disclosureSymbol else { return }
    disclosureSymbol = symbol
    toggle.setSymbol(symbol)
    toggle.configureAccessibility(
      value: expanded ? String(localized: "Expanded") : String(localized: "Collapsed"))
  }

  func fit(width: CGFloat) -> CGFloat {
    let inset = min(width / 2, Theme.Spacing.small)
    let room = max(0, width - 2 * inset)
    let gap = Theme.Spacing.extraSmall
    let natural = heading.intrinsicContentSize
    let line = ceil(max(natural.height, Theme.Control.icon))
    let symbol = min(room, line)
    let trailing = toggle.isHidden ? 0 : min(room, line + 2 * gap)
    let spinner = progress.isHidden ? 0 : min(14, line)
    let text = min(ceil(natural.width), max(0, room - symbol - trailing - spinner - 2 * gap))
    let height = text > 0 && text < natural.width ? max(line, heading.height(for: text)) : line
    var leading = inset
    func place(_ view: NativeView, _ length: CGFloat) {
      view.frame = CGRect(
        x: rtl ? width - leading - length : leading, y: inset, width: length, height: height)
      leading += length + gap
    }
    place(icon, symbol)
    place(heading, text)
    if !progress.isHidden { place(progress, spinner) }
    toggle.frame = CGRect(
      x: rtl ? inset : width - inset - trailing, y: inset, width: trailing, height: height)
    var bottom = inset + height
    for row in tasks {
      row.frame = CGRect(
        x: inset, y: bottom + Theme.Spacing.small, width: room,
        height: row.fit(width: room, rtl: rtl))
      bottom = row.frame.maxY
    }
    if let unavailable {
      unavailable.frame = CGRect(
        x: inset, y: bottom + Theme.Spacing.small, width: room,
        height: RoutingText.height(unavailable, width: room))
      bottom = unavailable.frame.maxY
    }
    return bottom + Theme.Spacing.small
  }
}

// MARK: - RoutingText & TranscriptRoutingTask

enum RoutingText {
  static func label() -> NativeLabel { NativeLabel("", lines: 1) }

  static func set(_ label: NativeLabel, _ text: NSAttributedString, spoken: String? = nil) {
    label.attributedText = text
    label.setAccessibilityLabelOptional(spoken)
  }

  static func fragment(_ text: String, font: NativeFont, secondary: Bool = false)
    -> NSAttributedString
  {
    let color: NativeColor = secondary ? .secondaryLabel : .primaryLabel
    return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
  }

  static func font(_ style: TranscriptNativeTextStyle) -> NativeFont {
    (style.environment.values ?? NativeViewContext()).font(.callout)
  }

  #if os(macOS)
    static func paragraph() -> RoutingParagraph {
      let view = NSTextField(wrappingLabelWithString: "")
      view.textColor = .secondaryLabelColor
      view.isSelectable = true
      return view
    }

    static func set(_ view: RoutingParagraph, text: String, font: NativeFont) {
      view.font = font
      if view.stringValue != text { view.stringValue = text }
    }

    static func height(_ view: RoutingParagraph, width: CGFloat) -> CGFloat {
      let size = CGSize(width: max(1, width), height: .greatestFiniteMagnitude)
      return ceil(view.cell?.cellSize(forBounds: CGRect(origin: .zero, size: size)).height ?? 0)
    }
  #else
    static func paragraph() -> RoutingParagraph {
      let view = UITextView()
      view.isScrollEnabled = false
      view.isEditable = false
      view.textContainerInset = .zero
      view.textContainer.lineFragmentPadding = 0
      view.backgroundColor = .clear
      view.textColor = .secondaryLabel
      view.isSelectable = true
      return view
    }

    static func set(_ view: RoutingParagraph, text: String, font: NativeFont) {
      view.font = font
      if view.text != text { view.text = text }
    }

    static func height(_ view: RoutingParagraph, width: CGFloat) -> CGFloat {
      ceil(view.sizeThatFits(CGSize(width: max(1, width), height: .greatestFiniteMagnitude)).height)
    }
  #endif
}

final class TranscriptRoutingTask: TranscriptFlippedView {
  private let title = RoutingText.label()
  private let agent = RoutingText.label()
  private let model = RoutingText.label()
  private(set) var rationale: RoutingParagraph?
  private var badge = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    for child in [title, agent, model] { addSubview(child) }
    model.align(.center)
    model.clipsToBounds = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ task: SmartRoutingPlan.Task, judging: Bool, font: NativeFont) {
    RoutingText.set(title, RoutingText.fragment(task.title, font: .monospaced(size: font.pointSize)))
    agent.isHidden = task.agent.isEmpty
    if !agent.isHidden {
      RoutingText.set(agent, RoutingText.fragment("→ \(task.agent)", font: font, secondary: true))
    }
    badge = task.model != nil
    let modelFont =
      badge ? NativeFont.monospaced(size: max(9, font.pointSize * 0.76), weight: .medium) : font
    let label = task.model.map(SmartRoutingPlan.shortModelName) ?? (judging ? "Sizing…" : "—")
    RoutingText.set(
      model, RoutingText.fragment(label, font: modelFont, secondary: !badge), spoken: task.model)
    model.setToolTip(task.model)
    model.setSurface(
      background: badge ? .transcriptQuaternaryLabel : nil, cornerRadius: model.bounds.height / 2,
      continuous: false)
    if task.rationale.isEmpty {
      rationale?.removeFromSuperview()
      rationale = nil
    } else {
      let text = rationale ?? RoutingText.paragraph()
      if rationale == nil {
        rationale = text
        addSubview(text)
      }
      RoutingText.set(text, text: task.rationale, font: font)
    }
  }

  func fit(width: CGFloat, rtl: Bool) -> CGFloat {
    let height = ceil(
      max(title.intrinsicContentSize.height, model.intrinsicContentSize.height + (badge ? 4 : 0)))
    let badgeWidth = min(width * 0.5, ceil(model.intrinsicContentSize.width) + (badge ? 12 : 0))
    let room = max(0, width - badgeWidth - Theme.Spacing.small)
    let gap = agent.isHidden ? 0 : Theme.Spacing.small
    let agentWidth =
      agent.isHidden ? 0 : min(ceil(agent.intrinsicContentSize.width), max(0, (room - gap) / 2))
    let titleWidth = min(ceil(title.intrinsicContentSize.width), max(0, room - gap - agentWidth))
    title.frame = CGRect(x: rtl ? width - titleWidth : 0, y: 0, width: titleWidth, height: height)
    let leading = titleWidth + gap
    agent.frame = CGRect(
      x: rtl ? width - leading - agentWidth : leading, y: 0, width: agentWidth, height: height)
    model.frame = CGRect(x: rtl ? 0 : width - badgeWidth, y: 0, width: badgeWidth, height: height)
    model.setSurface(
      background: badge ? .transcriptQuaternaryLabel : nil, cornerRadius: height / 2,
      continuous: false)
    guard let rationale else { return height }
    rationale.frame = CGRect(
      x: 0, y: height + 2, width: width, height: RoutingText.height(rationale, width: width))
    return rationale.frame.maxY
  }
}

// MARK: - TranscriptSystemNoticeCell

/// Centered runtime notice keeping its header mounted while selectable details open or close.
final class TranscriptSystemNoticeCell: TranscriptNativeCellView, TranscriptFlashRow {
  let style: TranscriptNativeTextStyle
  private let isExpandedState: (String) -> Bool
  private let setExpandedState: (String, Bool) -> Void
  private let icon = NativeIcon(tintColor: .secondaryLabel)
  private let title = NativeLabel("", secondary: true)
  private let chevron = NativeIcon(tintColor: .secondaryLabel)
  private let toggle = TranscriptOverlayToggle.makeOverlayToggle()
  fileprivate var detail: RoutingParagraph?
  private var body: String?
  private var expanded = false
  private var serial = -1
  private(set) var shown: TranscriptTableShown?
  var flashView: NativeView?
  var flashingRowID: String?
  var flashFading: Task<Void, Never>?
  private(set) var flashFrame = CGRect.zero

  init(
    style: TranscriptNativeTextStyle,
    isExpanded: @escaping (String) -> Bool,
    setExpanded: @escaping (String, Bool) -> Void
  ) {
    self.style = style
    isExpandedState = isExpanded
    setExpandedState = setExpanded
    super.init(frame: .zero)
    for view in [icon, title, chevron] as [NativeView] {
      view.configureAccessibility(isElement: false)
      view.setUserInteractionEnabled(false)
      addSubview(view)
    }
    toggle.configureAccessibility(role: .button, isElement: true)
    toggle.setPrimaryAction(target: self, action: #selector(disclose))
    addSubview(toggle)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
    let next = TranscriptTableShown(id: row.id, version: version, width: width)
    let open = isExpandedState(TranscriptMarker.noticeKey(row.id))
    guard shown != next || serial != style.serial || expanded != (body != nil && open),
      let notice = row.systemNotice, let values = noticeValues
    else { return }
    let changed = shown?.id != row.id || shown?.version != version || serial != style.serial
    if changed {
      if shown?.id != row.id { removeDetail() }
      body = TranscriptMarker.noticeBody(notice)
      configure(notice, id: row.id, values: values)
    }
    serial = style.serial
    shown = next
    if changed || expanded != (body != nil && open) {
      expanded = body != nil && open
      updateDisclosure(values)
    }
    place(values)
    showFlash(values.transcriptFocus?.flashedRowID)
  }

  private func configure(_ notice: Activity, id: String, values: NativeViewContext) {
    let rtl = values.layoutDirection == .rightToLeft
    applyLayoutDirection(rtl)
    let font = values.font(.callout)
    let bold = values.font(.callout, weight: .semibold)
    let prefix = String(localized: "System:", locale: values.locale)
    let label = NSMutableAttributedString(
      attributedString: RoutingText.fragment(prefix, font: bold, secondary: true))
    label.append(RoutingText.fragment(" " + notice.title, font: font, secondary: true))
    title.attributedText = label
    title.align(rtl ? .right : .left)
    icon.showSymbol(TranscriptMarker.noticeSymbol(notice.status), pointSize: font.pointSize)
    identify("system-notice-\(id)")
    configureAccessibility(
      role: body == nil ? .staticText : .group,
      isElement: Self.isNoticeContainerElement(hasBody: body != nil))
    setAccessibilityLabelOptional(body == nil ? label.string : nil)
    chevron.isHidden = body == nil
    toggle.isHidden = body == nil
    toggle.isEnabled = body != nil && values.isEnabled
    toggle.setPointerInteractive(body != nil)
    toggle.setToggleHover(style.palette?.hover)
    toggle.configureAccessibility(label: label.string, role: .button, isElement: body != nil)
    toggle.identify(body == nil ? nil : "system-notice-toggle-\(id)")
    toggle.setAccessibilityHelpOptional(
      body == nil ? nil : String(localized: "Shows details", locale: values.locale))
  }

  @objc private func disclose() {
    guard let shown, toggle.isEnabled, body != nil, let values = noticeValues else { return }
    expanded.toggle()
    setExpandedState(TranscriptMarker.noticeKey(shown.id), expanded)
    updateDisclosure(values)
    place(values)
    notifyRowSizeChanged()
  }

  private func updateDisclosure(_ values: NativeViewContext) {
    let rtl = values.layoutDirection == .rightToLeft
    if body != nil {
      var state: LocalizedStringResource = expanded ? "Expanded" : "Collapsed"
      state.locale = values.locale
      toggle.setAccessibilityValueOptional(String(localized: state))
      toggle.setAccessibilityExpandedState(expanded)
      chevron.showSymbol(
        expanded ? "chevron.down" : (rtl ? "chevron.left" : "chevron.right"),
        pointSize: values.font(.caption1).pointSize, weight: .semibold)
    } else {
      toggle.setAccessibilityValueOptional(nil)
    }
  }

  private func place(_ values: NativeViewContext) {
    guard let shown else { return }
    let column = style.metrics(width: shown.width)
    let rtl = values.layoutDirection == .rightToLeft
    placeHeader(column, rtl: rtl)
    var bottom = toggle.frame.maxY
    if expanded, let body {
      bottom = placeDetail(body, column: column, top: bottom, rtl: rtl, values: values)
    } else {
      removeDetail()
    }
    flashFrame = CGRect(x: column.columnX, y: 0, width: column.columnWidth, height: bottom)
    idealHeight = flashFrame.height + Theme.Spacing.row
    flashView?.frame = flashFrame
    setNeedsRedraw()
  }

  private func placeHeader(_ column: TranscriptTableTextMetrics, rtl: Bool) {
    let width = column.columnWidth
    let gap = min(Theme.Spacing.small, width / 8)
    let iconSize = icon.symbolSize
    let iconWidth = min(width / 5, iconSize.width)
    let arrowSize = chevron.isHidden ? .zero : chevron.symbolSize
    let arrowWidth = chevron.isHidden ? 0 : min(width / 5, arrowSize.width)
    let leading = 2 * gap + iconWidth
    let trailing = gap + (chevron.isHidden ? 0 : arrowWidth + gap)
    let available = max(1, width - leading - trailing)
    let textWidth = min(available, ceil(title.attributedText?.size().width ?? 0))
    let inset = NativeLabel.transcriptLabelInset
    let labelHeight = title.height(for: textWidth + 2 * inset)
    let height = max(
      Self.minimumHeaderHeight(hasBody: body != nil),
      ceil(max(labelHeight, iconSize.height, arrowSize.height) + 2 * Theme.Spacing.tiny))
    let total = leading + textWidth + trailing
    let left = column.columnX + (width - total) / 2
    func frame(_ start: CGFloat, _ length: CGFloat) -> CGRect {
      let offset = rtl ? total - start - length : start
      return CGRect(x: left + offset, y: 0, width: length, height: height)
    }
    icon.frame = frame(gap, iconWidth)
    chevron.frame = frame(total - gap - arrowWidth, arrowWidth)
    title.frame = frame(leading, textWidth).insetBy(dx: -inset, dy: (height - labelHeight) / 2)
    toggle.frame = frame(0, total)
  }
}

// MARK: - TranscriptSideQuestionCard

extension TranscriptTableRow {
  var sideQuestion: Row? {
    guard case .segment(let entry) = content, case .item(.activity(let row)) = entry.segment,
      row.activity?.kind == .sidechat
    else { return nil }
    return row
  }
}

/// Side question card shared across macOS disclosure cells and iOS collection rows.
final class TranscriptSideQuestionCard: TranscriptFlippedView {
  fileprivate let style: TranscriptNativeTextStyle
  private let stripe = NativeView(frame: .zero)
  private let symbol = NativeIcon(tintColor: .secondaryLabel)
  private let title = NativeLabel("", secondary: true)
  fileprivate let question = NativeSelectableText()
  private let summary = NativeLabel("", secondary: true)
  fileprivate let openTab: SideQuestionOpenButton
  fileprivate var row: Row?
  fileprivate var cardWidth: CGFloat = 0
  private var serial = -1
  private(set) var height: CGFloat = 0
  var changed: (() -> Void)?

  #if os(macOS)
    fileprivate var answer: MacSentMessageBody?
    fileprivate var rich: TranscriptTablePieceView<RichAnswer>?
    fileprivate var observing = false
  #else
    fileprivate let environment: TranscriptCollectionRowEnvironment
    fileprivate let prose: TranscriptSecondaryProse
    fileprivate let rich = TranscriptCollectionHostedContent()
    fileprivate var richSource: String?
    fileprivate var richWidth: CGFloat = 0
    fileprivate var watch: Task<Void, Never>?
  #endif

  init(style: TranscriptNativeTextStyle) {
    self.style = style
    openTab = TranscriptSideQuestionCard.makeOpenTabButton()
    #if os(iOS)
      environment = TranscriptCollectionRowEnvironment(style.environment)
      prose = TranscriptSecondaryProse(environment: style.environment, usesSecondaryColor: false) {
        guard style.isEnabled, style.environment.unobservedValues?.markdownOutputRendering == .rich
        else { return nil }
        return style.palette
      }
    #endif
    super.init(frame: .zero)
    setSemanticContainer()
    clipsToBounds = true
    stripe.configureAccessibility(isElement: false)
    openTab.setPrimaryAction(target: self, action: #selector(open))
    for view in [stripe, symbol, title, openTab, question, summary] as [NativeView] {
      addSubview(view)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  fileprivate var inset: CGFloat { min(Theme.Spacing.medium, cardWidth / 5) }
  fileprivate var inner: CGFloat { cardWidth - 2 * inset }

  func show(_ row: Row, width: CGFloat) {
    prepareEnvironment()
    guard let activity = row.activity, let values = sideQuestionValues else { return }
    let canOpen = values.conversationActions.openSideChat != nil
    let refresh = self.row != row || serial != style.serial || openTab.isHidden == canOpen
    guard refresh || width != cardWidth else { return }
    if self.row?.id != row.id {
      resetForRowReuse()
      clearAnswer()
    }
    self.row = row
    cardWidth = width
    serial = style.serial
    let source = activity.detail("answer")
    if refresh {
      identify("sidechat-\(row.id)")
      configureAppearance(row, values: values, canOpen: canOpen)
      let prompt = activity.detail("question")
      question.isHidden = prompt == nil
      question.text = prompt ?? ""
      summary.isHidden = source != nil || activity.summary.isEmpty
      summary.value = summary.isHidden ? "" : activity.summary
    }
    updateAnswer(source)
    place()
  }

  fileprivate func configureAppearance(_ row: Row, values: NativeViewContext, canOpen: Bool) {
    let caption = values.font(.caption1, weight: .semibold)
    title.font = caption
    title.value = String(localized: "Side question", locale: values.locale)
    symbol.showSymbol(
      ActivityKind.sidechat.systemImage, pointSize: caption.pointSize, weight: .semibold)
    let callout = values.font(.callout)
    summary.font = callout
    question.font = NativeFont.systemFont(ofSize: callout.pointSize, weight: .medium)
    question.textColor = .primaryLabel
    let rtl = values.layoutDirection == .rightToLeft
    applyLayoutDirection(rtl)
    let alignment: NSTextAlignment = rtl ? .right : .left
    title.align(alignment)
    summary.align(alignment)
    question.alignment = alignment
    openTab.isHidden = !canOpen
    openTab.isEnabled = canOpen && values.isEnabled
    let tip = String(localized: "Open this side question in its own tab", locale: values.locale)
    openTab.setToolTip(tip)
    openTab.configureAccessibility(
      id: "sidechat-open-tab-\(row.id)",
      label: String(localized: "Open in Tab", locale: values.locale), help: tip)
    let border = ThemeColor.border.resolve(in: values)
    setSurface(
      background: ThemeColor.surface.resolve(in: values), border: border,
      borderWidth: values.colorSchemeContrast == .increased ? 1.5 : 0.5,
      cornerRadius: Theme.Radius.medium)
    stripe.setSurface(background: border)
  }

  @objc private func open() {
    guard openTab.isEnabled, let row, let values = sideQuestionValues, values.isEnabled else {
      return
    }
    values.conversationActions.openSideChat?(row)
  }

  override func attachmentChanged() {
    handleAttachmentChanged()
  }

  fileprivate func resized() {
    let previous = height
    place()
    if height != previous { changed?() }
  }

  fileprivate func place() {
    let rtl = style.layoutDirection == .rightToLeft
    let gap = min(Theme.Spacing.small, inner / 8)
    let side = min(symbol.intrinsicContentSize.width, inner / 5)
    let action = openTab.isHidden ? 0 : min(Theme.Control.target, inner / 3)
    let available = max(0, inner - side - gap - action)
    let labelHeight = title.height(for: available)
    let header = ceil(max(labelHeight, symbol.intrinsicContentSize.height, action))
    symbol.frame = CGRect(
      x: rtl ? cardWidth - inset - side : inset, y: inset, width: side, height: header)
    title.frame = CGRect(
      x: inset + (rtl ? action : side + gap),
      y: inset + floor((header - labelHeight) / 2), width: available, height: labelHeight)
    openTab.frame = CGRect(
      x: rtl ? inset : cardWidth - inset - action, y: inset, width: action, height: header)
    var top = inset + header
    for view in [question, summary] as [NativeView] where !view.isHidden {
      let measured = view.contentSizeThatFits(width: inner).height
      view.frame = CGRect(x: inset, y: top + Theme.Spacing.small, width: inner, height: measured)
      top = view.frame.maxY
    }
    let origin = CGPoint(x: inset, y: top + Theme.Spacing.small)
    if let answerHeight = placeAnswer(at: origin, width: inner) { top = origin.y + answerHeight }
    height = ceil(top + inset)
    let line = min(3, cardWidth)
    stripe.frame = CGRect(
      x: rtl ? max(0, cardWidth - line) : 0, y: 0, width: line, height: height)
  }
}

// MARK: - Platform Implementations

#if os(macOS)
  extension TranscriptSystemNoticeCell {
    convenience init(style: TranscriptTableTextStyle, folds: TranscriptTableFolds) {
      self.init(
        style: style,
        isExpanded: { folds.isExpanded($0, isLive: false) },
        setExpanded: { folds.setExpanded($1, for: $0) })
    }

    var kind: TranscriptTableCellKind? { .systemNotice }
    fileprivate var noticeValues: NativeViewContext? { style.environment.values }
    fileprivate static func minimumHeaderHeight(hasBody _: Bool) -> CGFloat { 0 }
    fileprivate static func isNoticeContainerElement(hasBody _: Bool) -> Bool { true }

    fileprivate func placeDetail(
      _ body: String, column: TranscriptTableTextMetrics, top: CGFloat, rtl: Bool,
      values: NativeViewContext
    ) -> CGFloat {
      let field = detail ?? makeDetail()
      detail = field
      let font = values.font(.callout)
      if field.font != font { field.font = font }
      if field.stringValue != body { field.stringValue = body }
      let alignment: NSTextAlignment = rtl ? .right : .left
      if field.alignment != alignment { field.alignment = alignment }
      let inset = Theme.Spacing.medium - TranscriptTableFoldButton.labelInset
      let width = max(0, column.columnWidth - 2 * inset)
      let height = RoutingText.height(field, width: width)
      let y = top + Theme.Spacing.extraSmall + Theme.Spacing.small
      field.frame = CGRect(x: column.columnX + inset, y: y, width: width, height: height)
      return field.frame.maxY + Theme.Spacing.small
    }

    private func makeDetail() -> NSTextField {
      let field = RoutingText.paragraph()
      field.maximumNumberOfLines = TranscriptMarker.noticeLineLimit
      field.cell?.truncatesLastVisibleLine = true
      addSubview(field)
      return field
    }

    fileprivate func removeDetail() {
      detail?.abortEditing()
      detail?.removeFromSuperview()
      detail = nil
    }

    override func draw(_ dirtyRect: NSRect) {
      guard let detail else { return }
      let frame = CGRect(
        x: flashFrame.minX, y: detail.frame.minY - Theme.Spacing.small,
        width: flashFrame.width, height: detail.frame.height + 2 * Theme.Spacing.small)
      NSColor.quinaryLabelColor.setFill()
      NSBezierPath(roundedRect: frame, xRadius: Theme.Radius.medium, yRadius: Theme.Radius.medium)
        .fill()
    }
  }

  extension TranscriptSideQuestionCard: MacActivityDisclosure {
    fileprivate static func makeOpenTabButton() -> MacPressButton {
      let button = MacPressButton(frame: .zero)
      button.cell = MacPressButton.AccessibleCell()
      button.isBordered = false
      button.image = NSImage(
        systemSymbolName: "rectangle.portrait.and.arrow.right", accessibilityDescription: nil)
      button.imagePosition = .imageOnly
      button.contentTintColor = .controlAccentColor
      return button
    }

    fileprivate var sideQuestionValues: NativeViewContext? { style.environment.values }
    fileprivate func prepareEnvironment() {}

    fileprivate func resetForRowReuse() {
      question.textField.abortEditing()
      openTab.cancelPress()
    }

    fileprivate func handleAttachmentChanged() { observeHost() }

    private func observeHost() {
      guard !observing, isAttachedToWindow else { return }
      observing = true
      let hidden = withObservationTracking {
        style.environment.values?.conversationActions.openSideChat == nil
      } onChange: { [weak self] in
        Task { @MainActor in
          guard let self else { return }
          self.observing = false
          self.observeHost()
        }
      }
      if let row, hidden != openTab.isHidden {
        let previous = height
        show(row, width: cardWidth)
        if height != previous { changed?() }
      }
    }

    fileprivate func updateAnswer(_ source: String?) {
      guard let source else {
        clearAnswer()
        return
      }
      if inner >= MessageTextContentView.minimumWidth,
        let split = MacSentMessageBody.split(for: source, style: style)
      {
        if rich != nil { clearAnswer() }
        let body = answer ?? MacSentMessageBody(frame: .zero)
        if answer == nil {
          answer = body
          body.sizeChanged = { [weak self] in self?.resized() }
          addSubview(body)
        }
        body.show(source, pieces: split.pieces, style: style, width: inner)
      } else {
        if answer != nil { clearAnswer() }
        let root = RichAnswer(source: source, width: inner, environment: style.environment)
        let host = rich ?? TranscriptTablePieceView(rootView: root)
        if rich == nil {
          rich = host
          host.sizeChanged = { [weak self] in self?.resized() }
          addSubview(host)
          host.present(root)
        } else if host.rootView.source != source || host.rootView.width != inner {
          host.present(root)
        }
      }
    }

    fileprivate func placeAnswer(at origin: CGPoint, width: CGFloat) -> CGFloat? {
      guard let view: NSView = answer ?? (rich as NSView?) else { return nil }
      let size = answer?.fit(width: width) ?? rich?.idealHeight ?? 0
      view.frame = CGRect(origin: origin, size: CGSize(width: width, height: size))
      return size
    }

    fileprivate func clearAnswer() {
      answer?.close()
      answer?.removeFromSuperview()
      answer = nil
      rich?.sizeChanged = nil
      rich?.removeFromSuperview()
      rich = nil
    }

    fileprivate struct RichAnswer: TranscriptTablePieceContent {
      let source: String
      let width: CGFloat
      let environment: TranscriptTableEnvironment

      func makeView(reusing previous: NativeView?) -> NativeView {
        let context = environment.values ?? NativeViewContext()
        return MarkdownView(source).reusing(previous, in: context)
      }
    }
  }
#else
  extension TranscriptSystemNoticeCell {
    convenience init(style: TranscriptCollectionTextStyle, disclosures: TranscriptDisclosures) {
      self.init(
        style: style,
        isExpanded: { disclosures.madeChoice($0) == true },
        setExpanded: { key, open in
          disclosures.choice(key).isExpanded = open
          disclosures.changed()
        })
    }

    var kind: TranscriptTableCellKind? { .native(.activity) }
    fileprivate var noticeValues: NativeViewContext? { style.environment.unobservedValues }
    fileprivate static func minimumHeaderHeight(hasBody: Bool) -> CGFloat {
      hasBody ? Theme.Control.target : 0
    }
    fileprivate static func isNoticeContainerElement(hasBody: Bool) -> Bool { !hasBody }

    fileprivate func placeDetail(
      _ body: String, column: TranscriptTableTextMetrics, top: CGFloat, rtl _: Bool,
      values: NativeViewContext
    ) -> CGFloat {
      let view = detail ?? makeDetail()
      let font = values.font(.callout)
      if view.font != font { view.font = font }
      if view.text != body { view.text = body }
      let height = ceil(
        view.sizeThatFits(CGSize(width: column.columnWidth, height: .greatestFiniteMagnitude))
          .height)
      view.frame = CGRect(
        x: column.columnX, y: top + Theme.Spacing.extraSmall, width: column.columnWidth,
        height: height)
      return view.frame.maxY
    }

    private func makeDetail() -> UITextView {
      let view = UITextView(usingTextLayoutManager: false)
      view.isEditable = false
      view.isSelectable = true
      view.isScrollEnabled = false
      view.textContainer.lineFragmentPadding = 0
      view.textContainer.maximumNumberOfLines = TranscriptMarker.noticeLineLimit
      view.textContainer.lineBreakMode = .byTruncatingTail
      view.textContainerInset = UIEdgeInsets(
        top: Theme.Spacing.small, left: Theme.Spacing.medium, bottom: Theme.Spacing.small,
        right: Theme.Spacing.medium)
      view.layer.cornerRadius = Theme.Radius.medium
      view.layer.cornerCurve = .continuous
      view.backgroundColor = .quaternarySystemFill
      view.textColor = .secondaryLabel
      addSubview(view)
      detail = view
      return view
    }

    fileprivate func removeDetail() {
      detail?.removeFromSuperview()
      detail = nil
    }
  }

  extension TranscriptSideQuestionCard {
    fileprivate static func makeOpenTabButton() -> TouchPrimaryActionButton {
      let button = TouchPrimaryActionButton(type: .system)
      button.setImage(UIImage(systemName: "rectangle.portrait.and.arrow.right"), for: .normal)
      button.isPointerInteractionEnabled = true
      return button
    }

    fileprivate var sideQuestionValues: NativeViewContext? { style.environment.unobservedValues }
    fileprivate func prepareEnvironment() { environment.prepare() }

    fileprivate func resetForRowReuse() {
      openTab.cancelTracking(with: nil)
      question.textView.selectedRange = NSRange(location: 0, length: 0)
    }

    fileprivate func handleAttachmentChanged() {
      environment.setMounted(isAttachedToWindow)
      watch?.cancel()
      watch = nil
      guard isAttachedToWindow else { return }
      let source = style.environment
      watch = Task { [weak self] in
        let availability = Observations { source.values?.conversationActions.openSideChat != nil }
        for await canOpen in availability {
          guard !Task.isCancelled, let self, let row else { return }
          guard openTab.isHidden == canOpen, let values = source.unobservedValues else { continue }
          configureAppearance(row, values: values, canOpen: canOpen)
          resized()
        }
      }
    }

    fileprivate func updateAnswer(_ source: String?) {
      if source == nil { clearAnswer() }
    }

    fileprivate func placeAnswer(at origin: CGPoint, width: CGFloat) -> CGFloat? {
      guard let source = row?.activity?.detail("answer") else {
        clearAnswer()
        return nil
      }
      if let measured = prose.show(source, streaming: false, in: self, at: origin, width: width) {
        closeRichAnswer()
        return measured
      }
      if richSource != source || richWidth != width {
        richSource = source
        richWidth = width
        let answer = RichAnswer(source: source, width: width, environment: environment)
        rich.show(answer, in: self) { [weak self] in self?.resized() }
      }
      rich.place(at: origin, width: width)
      return rich.height
    }

    fileprivate func clearAnswer() {
      prose.close()
      closeRichAnswer()
    }

    private func closeRichAnswer() {
      guard richSource != nil else { return }
      rich.close()
      richSource = nil
    }

    fileprivate struct RichAnswer: TranscriptTablePieceContent {
      let source: String
      let width: CGFloat
      let environment: TranscriptCollectionRowEnvironment

      func makeView(reusing previous: NativeView?) -> NativeView {
        let context = environment.values ?? NativeViewContext()
        return MarkdownView(source).reusing(previous, in: context)
      }
    }
  }

  /// Side question collection row hosting `TranscriptSideQuestionCard` with flash support.
  final class TranscriptCollectionSideQuestion: TranscriptNativeCellView, TranscriptFlashRow {
    let style: TranscriptCollectionTextStyle
    private let card: TranscriptSideQuestionCard
    private(set) var shown: TranscriptTableShown?
    var kind: TranscriptTableCellKind? { .text(.activity) }
    var flashView: NativeView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    var flashFrame: CGRect {
      card.frame.insetBy(dx: -Theme.Spacing.small, dy: -Theme.Spacing.small)
    }

    init(style: TranscriptCollectionTextStyle) {
      self.style = style
      card = TranscriptSideQuestionCard(style: style)
      super.init(frame: .zero)
      accessibilityContainerType = .semanticGroup
      addSubview(card)
      card.changed = { [weak self] in self?.cardResized() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ item: TranscriptTableRow, version: Int, width: CGFloat) {
      guard let row = item.sideQuestion else { return }
      let next = TranscriptTableShown(id: item.id, version: version, width: width)
      let metrics = style.metrics(width: width)
      shown = next
      accessibilityIdentifier = "sidechat-\(row.id)"
      card.show(row, width: metrics.columnWidth)
      card.frame = CGRect(
        x: metrics.columnX, y: 0, width: metrics.columnWidth, height: card.height)
      idealHeight = ceil(card.height + Theme.Spacing.row)
      flashView?.frame = flashFrame
      showFlash(style.environment.unobservedValues?.transcriptFocus?.flashedRowID)
    }

    private func cardResized() {
      guard let shown else { return }
      let metrics = style.metrics(width: shown.width)
      card.frame = CGRect(
        x: metrics.columnX, y: 0, width: metrics.columnWidth, height: card.height)
      let nextHeight = ceil(card.height + Theme.Spacing.row)
      guard nextHeight != idealHeight else { return }
      idealHeight = nextHeight
      flashView?.frame = flashFrame
      notifyRowSizeChanged()
    }
  }
#endif
