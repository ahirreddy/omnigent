import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias MacToolDetails = TranscriptToolDetails
  typealias MacToolDetailStyle = TranscriptToolDetailStyle
  typealias MacToolRawSections = TranscriptToolRawSections
  typealias MacWorkedReasoning = TranscriptReasoningFold
  typealias ToolCodePanel = MacCodeBlock.Panel
#else
  import UIKit
  typealias MobileToolDetails = TranscriptToolDetails
  typealias MobileToolDetailSection = TranscriptToolDetailSection
  typealias MobileReasoningFold = TranscriptReasoningFold
  typealias ToolCodePanel = MobileBoundedCodeBlock.Panel
#endif

/// Fonts and code-block configuration for expanded tool and inspector detail sections.
struct TranscriptToolDetailStyle {
  let values: NativeViewContext
  let wrap: NativeValue<Bool>
  let text: MessageTextStyle

  init(_ values: NativeViewContext, wrap: NativeValue<Bool>) {
    self.values = values
    self.wrap = wrap
    text = MessageTextStyle(environment: values, code: MessageCodeFont())
  }

  init(style: TranscriptNativeTextStyle) {
    self.init(style.environment.values ?? NativeViewContext(), wrap: style.codeWrapBinding)
  }
}

// MARK: - TranscriptToolDetails

/// Expanded Fields and Raw pages of a tool execution, keeping controls mounted across updates.
final class TranscriptToolDetails: TranscriptFlippedView {
  fileprivate enum Key: Hashable {
    case patch, input, result
    case raw(result: Bool, id: TranscriptToolDetailSection.ID)
    case missing
  }
  private enum Page { case fields, raw }

  fileprivate let textStyle: TranscriptNativeTextStyle
  private var environment: TranscriptTableEnvironment { textStyle.environment }
  private let disclosures: TranscriptDisclosures
  let picker = NativeSegments(label: String(localized: "Tool call view"))
  fileprivate var sections: [Key: TranscriptToolDetailSection] = [:]
  fileprivate var order: [Key] = []
  private var pageKeys: [Page: [Key]] = [:]
  fileprivate var entry: ToolEntry?
  private var found: (summary: DiffSummary, isInput: Bool)?
  private var fields: [ToolField] = []
  private var output: ToolFieldOutput?
  private var isPlacing = false
  fileprivate var lastWidth: CGFloat = 0
  private var styleSerial = -1
  private var renderedWrap = true
  fileprivate(set) var idealHeight: CGFloat = 0
  var sizeChanged: (() -> Void)?

  #if os(macOS)
    fileprivate var attachments: TranscriptTableAccessory?
    fileprivate var fileCards: (any TranscriptTableAccessorySurface)?
  #else
    fileprivate var files: [Attachment] = []
    fileprivate var fileCards: TranscriptCollectionFileCards?
  #endif

  init(style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures) {
    textStyle = style
    self.disclosures = disclosures
    super.init(frame: .zero)
    picker.show([String(localized: "Fields"), String(localized: "Raw")], selected: 0)
    configurePicker()
    picker.onSelect = { [weak self] index in self?.changePresentation(raw: index == 1) }
    addSubview(picker)
    observeWrap()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(
    _ next: ToolEntry, diff: (summary: DiffSummary, isInput: Bool)? = nil, width: CGFloat,
    styleSerial: Int? = nil
  ) {
    let serial = styleSerial ?? textStyle.serial
    let raw = disclosures.madeChoice("tool-raw-\(next.id)") == true
    let wrapMatches = renderedWrap == environment.toolCodeWraps
    if entry == next, self.styleSerial == serial, wrapMatches, (picker.selectedIndex == 1) == raw {
      if lastWidth != width { place(width: width) }
      return
    }
    if entry?.id != next.id { clearAllSections() }
    let hadFields = !fields.isEmpty
    if entry?.call != next.call || found?.isInput != diff?.isInput {
      fields = diff?.isInput == true ? [] : next.inputFields
    }
    found = diff
    if fields.isEmpty {
      output = nil
    } else if !hadFields || entry?.result != next.result {
      output = next.outputToCopy.map(ToolFieldOutput.init)
    }
    syncAttachments(for: next)
    entry = next
    self.styleSerial = serial
    applyLayoutDirection(textStyle.layoutDirection == .rightToLeft)
    render(raw: raw)
    place(width: width)
  }

  private func observeWrap() {
    environment.onNextCodeWrapChange { [weak self] in
      self?.observeWrap()
      if self?.isMountedInSuperview == true { self?.refresh() }
    }
  }

  private func changePresentation(raw: Bool) {
    guard let entry else { return }
    disclosures.choice("tool-raw-\(entry.id)").isExpanded = raw
    disclosures.changed()
    refresh()
  }

  private func refresh() {
    guard let entry else { return }
    let previous = idealHeight
    let raw = disclosures.madeChoice("tool-raw-\(entry.id)") == true
    render(raw: raw)
    place(width: lastWidth)
    if idealHeight != previous { sizeChanged?() }
  }

  private func clearAllSections() {
    for section in sections.values { section.removeFromSuperview() }
    sections.removeAll()
    order.removeAll()
    pageKeys.removeAll()
  }

  private func render(raw: Bool) {
    guard let entry else { return }
    let values = environment.values ?? NativeViewContext()
    renderedWrap = environment.toolCodeWraps
    let style = TranscriptToolDetailStyle(style: textStyle)
    picker.isHidden = fields.isEmpty
    picker.isEnabled = values.isEnabled
    picker.show([String(localized: "Fields"), String(localized: "Raw")], selected: raw ? 1 : 0)

    let oldOrder = order
    let page: Page = fields.isEmpty || raw ? .raw : .fields
    order.removeAll(keepingCapacity: true)
    if let found { add(.patch, nil, .diff(found.summary), style: style) }
    if page == .raw {
      renderRaw(entry, style: style)
    } else {
      renderFields(style: style)
    }
    let visible = Set(order)
    for key in oldOrder where !visible.contains(key) { sections[key]?.removeFromSuperview() }
    for key in pageKeys[page] ?? [] where !visible.contains(key) {
      sections.removeValue(forKey: key)
    }
    pageKeys[page] = order
    updateAccessibilityOrder()
  }

  private func add(
    _ key: Key, _ title: String?, _ value: TranscriptToolDetailValue.Content,
    style: TranscriptToolDetailStyle
  ) {
    section(for: key).show(title: title, value: value, copy: nil, id: nil, style: style)
  }

  private func section(for key: Key) -> TranscriptToolDetailSection {
    let section = sections[key] ?? TranscriptToolDetailSection()
    sections[key] = section
    if !section.isMountedInSuperview { addSubview(section) }
    order.append(key)
    return section
  }

  private func renderFields(style: TranscriptToolDetailStyle) {
    add(.input, String(localized: "Input"), .grid(fields), style: style)
    guard let output else { return }
    let content: TranscriptToolDetailValue.Content =
      switch output {
      case .grid(let fields): .grid(fields)
      case .empty: .notice(String(localized: "No output"))
      case .text(let text): .text(text)
      case .code(let text): .code(text, language: nil, lines: 30)
      }
    add(.result, String(localized: "Result"), content, style: style)
  }

  private func renderRaw(_ entry: ToolEntry, style: TranscriptToolDetailStyle) {
    if found?.isInput != true, let call = entry.call, call.activity != nil {
      appendRaw(entry.rawInputSections, row: call.id, isResult: false, style: style)
    }
    if let result = entry.result, result.activity != nil {
      appendRaw(entry.rawResultSections, row: result.id, isResult: true, style: style)
    } else if entry.call != nil, !entry.isRunning {
      add(
        .missing, nil, .notice(String(localized: "No output recorded."), caption: true),
        style: style)
    }
  }

  private func appendRaw(
    _ parts: [DetailSection], row: String, isResult: Bool, style: TranscriptToolDetailStyle
  ) {
    TranscriptToolDetailSection.Item.forEach(parts, row: row) { id, item in
      section(for: .raw(result: isResult, id: id)).show(item, style: style)
    }
  }

  fileprivate func place(width: CGFloat) {
    guard !isPlacing else { return }
    isPlacing = true
    defer { isPlacing = false }
    lastWidth = width
    let inset = Theme.Spacing.medium
    let content = max(0, width - 2 * inset)
    let rtl = environment.values?.layoutDirection == .rightToLeft
    var top = Theme.Spacing.tiny
    let placedLeadingPatch = placeLeadingPatch(inset: inset, content: content, top: &top)
    if !picker.isHidden {
      let natural = picker.contentSizeThatFits(width: content)
      let pickerWidth = min(content, natural.width)
      picker.frame = CGRect(
        x: rtl ? inset : inset + content - pickerWidth, y: top, width: pickerWidth,
        height: natural.height)
      top = picker.frame.maxY + Theme.Spacing.medium
    }
    let sectionGap =
      picker.selectedIndex == 1 || fields.isEmpty ? Theme.Spacing.medium : Theme.Spacing.small
    var placedSection = false
    for key in order {
      if placedLeadingPatch && key == .patch { continue }
      guard let section = sections[key] else { continue }
      if placedSection { top += sectionGap }
      let height = section.place(width: content)
      section.frame = CGRect(x: inset, y: top, width: content, height: height)
      top += height
      placedSection = true
    }
    let cardsHeight = placeAttachments(width: content, inset: inset, top: top, rtl: rtl)
    if cardsHeight > 0 { top += cardsHeight }
    idealHeight = ceil(top + inset)
  }
}

// MARK: - TranscriptToolDetailSection & Raw Sections

/// One tool or inspector detail section with an optional heading, copy button, and selectable value.
final class TranscriptToolDetailSection: TranscriptFlippedView {
  nonisolated enum ID: Hashable {
    case part(String, occurrence: Int)
    case remainder
  }

  enum Item: Equatable {
    case detail(row: String, part: DetailSection)
    case remainder(Int)

    static func forEach(_ parts: [DetailSection], row: String, visit: (ID, Self) -> Void) {
      var counts: [String: Int] = [:]
      for part in parts.prefix(DetailSectionsView.defaultLimit) {
        let index = counts[part.id, default: 0]
        counts[part.id] = index + 1
        visit(.part(part.id, occurrence: index), .detail(row: row, part: part))
      }
      let more = parts.count - DetailSectionsView.defaultLimit
      if more > 0 { visit(.remainder, .remainder(more)) }
    }
  }

  fileprivate let titleLabel = NativeLabel("", secondary: true)
  fileprivate let value = TranscriptToolDetailValue()
  fileprivate var copyButton: NativeToolCopyButton?
  private var copyText: String?
  private var rightToLeft = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(titleLabel)
    addSubview(value)
    setSemanticContainer()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ item: Item, style: TranscriptToolDetailStyle) {
    switch item {
    case .detail(let row, let part):
      let content: TranscriptToolDetailValue.Content =
        if !part.isCode {
          .text(part.text)
        } else if let diff = DiffSummary.parse(part.text) {
          .diff(diff)
        } else {
          .code(part.text, language: nil, lines: 30)
        }
      show(
        title: part.title, value: content, copy: part.isCode ? nil : part.text,
        id: "activity-detail-\(row)-\(part.id)", style: style)
    case .remainder(let more):
      let notice = String(localized: "\(more) more sections are available in the web app.")
      show(title: nil, value: .notice(notice, caption: true), copy: nil, id: nil, style: style)
    }
  }

  fileprivate func show(
    title: String?, value content: TranscriptToolDetailValue.Content, copy: String?, id: String?,
    style: TranscriptToolDetailStyle
  ) {
    rightToLeft = style.values.layoutDirection == .rightToLeft
    titleLabel.isHidden = title == nil
    if let title {
      titleLabel.value = title.uppercased(with: style.values.locale)
      titleLabel.font = style.values.font(.caption1, weight: .semibold)
      titleLabel.align(rightToLeft ? .right : .left)
    }
    identify(id)
    if let copy, let title {
      let button = copyButton ?? NativeToolCopyButton(frame: .zero)
      if copyButton == nil {
        copyButton = button
        addSubview(button)
      }
      button.show(
        label: String(localized: "Copy \(title)"), enabled: style.values.isEnabled,
        sourceChanged: copyText != copy
      ) { copy }
      copyText = copy
    } else {
      copyButton?.removeFromSuperview()
      copyButton = nil
      copyText = nil
    }
    value.show(content, style: style)
    updateSectionAccessibility()
  }

  func place(width: CGFloat) -> CGFloat {
    var top: CGFloat = 0
    if !titleLabel.isHidden {
      let button = copyButton == nil ? 0 : min(width, Theme.Control.target)
      let gap = copyButton == nil ? 0 : Theme.Spacing.small
      let labelWidth = max(1, width - button - gap)
      let labelHeight = titleLabel.height(for: labelWidth)
      let heading = max(button, labelHeight)
      titleLabel.frame = CGRect(
        x: rightToLeft ? width - labelWidth : 0, y: (heading - labelHeight) / 2,
        width: labelWidth, height: labelHeight)
      copyButton?.frame = CGRect(
        x: rightToLeft ? 0 : width - button, y: (heading - button) / 2, width: button,
        height: button)
      top = heading + Theme.Spacing.extraSmall
    }
    let height = value.place(width: width)
    value.frame = CGRect(x: 0, y: top, width: width, height: height)
    return top + height
  }
}

/// Raw call and result detail sections rendered as a vertical stack of reusable sections.
final class TranscriptToolRawSections: TranscriptFlippedView {
  private enum Key: Hashable {
    case part(result: Bool, id: TranscriptToolDetailSection.ID)
    case missing
  }

  private var sections: [Key: TranscriptToolDetailSection] = [:]
  private var order: [Key] = []

  func show(_ entry: ToolEntry, includesInput: Bool, style: TranscriptToolDetailStyle) {
    let input = includesInput ? entry.call.map { ($0.id, entry.rawInputSections) } : nil
    let result = entry.result.flatMap { row in
      row.activity == nil ? nil : (row.id, entry.rawResultSections)
    }
    show(input: input, result: result, missing: entry.call != nil && !entry.isRunning, style: style)
  }

  func show(_ parts: [DetailSection], row: String, style: TranscriptToolDetailStyle) {
    show(input: (row, parts), result: nil, missing: false, style: style)
  }

  private func show(
    input: (row: String, parts: [DetailSection])?,
    result: (row: String, parts: [DetailSection])?, missing: Bool, style: TranscriptToolDetailStyle
  ) {
    var next: [Key] = []
    func section(_ key: Key) -> TranscriptToolDetailSection {
      next.append(key)
      if let view = sections[key] { return view }
      let view = TranscriptToolDetailSection()
      sections[key] = view
      addSubview(view)
      return view
    }
    func append(_ parts: [DetailSection], row: String, result: Bool) {
      TranscriptToolDetailSection.Item.forEach(parts, row: row) { id, item in
        section(.part(result: result, id: id)).show(item, style: style)
      }
    }
    if let input { append(input.parts, row: input.row, result: false) }
    if let result {
      append(result.parts, row: result.row, result: true)
    } else if missing {
      section(.missing).show(
        title: nil, value: .notice(String(localized: "No output recorded."), caption: true),
        copy: nil, id: nil, style: style)
    }
    let retained = Set(next)
    for key in order where !retained.contains(key) {
      sections.removeValue(forKey: key)?.removeFromSuperview()
    }
    order = next
  }

  func place(width: CGFloat) -> CGFloat {
    var top: CGFloat = 0
    for key in order {
      guard let view = sections[key] else { continue }
      if top > 0 { top += Theme.Spacing.medium }
      let height = view.place(width: width)
      view.frame = CGRect(x: 0, y: top, width: width, height: height)
      top += height
    }
    return top
  }
}

// MARK: - TranscriptToolDetailValue & Field Grid

/// Selectable text, nested field grid, diff panel, or bounded code block for one tool detail value.
final class TranscriptToolDetailValue: TranscriptFlippedView {
  enum Content: Equatable {
    case text(String)
    case diff(DiffSummary)
    case notice(String, caption: Bool = false)
    case null
    case grid([ToolField])
    case code(String, language: String?, lines: Int)
  }

  private var content: Content?
  private var bodyView: NativeView?
  private var measuredWidth: CGFloat?

  func show(_ next: Content, style: TranscriptToolDetailStyle) {
    measuredWidth = nil
    let rtl = style.values.layoutDirection == .rightToLeft
    switch next {
    case .text(let value):
      let view: NativeSelectableText = use { NativeSelectableText() }
      view.font = style.values.font(.callout)
      view.textColor = .primaryLabel
      view.alignment = rtl ? .right : .left
      Self.assignText(value, to: view)
    case .notice(let value, let caption):
      let label: NativeLabel = use { NativeLabel("", secondary: true) }
      label.font = style.values.font(caption ? .caption1 : .callout)
      label.align(rtl ? .right : .left)
      label.value = value
    case .null:
      let label: NativeLabel = use { NativeLabel("", secondary: true) }
      label.font = .monospaced(size: style.values.font(.callout).pointSize)
      label.align(rtl ? .right : .left)
      label.value = "null"
    case .diff(let diff):
      let panel: NativeToolDiffPanel = use { NativeToolDiffPanel(frame: .zero) }
      panel.show(DiffView(diff: diff), in: style.values)
    case .grid(let fields):
      let grid: TranscriptToolFieldGrid = use { TranscriptToolFieldGrid() }
      grid.show(fields, style: style)
    case .code(let source, let language, let lines):
      let panel: ToolCodePanel = use { ToolCodePanel() }
      style.showCode(source, language: language, maxLines: lines, in: panel)
    }
    content = next
  }

  private func use<View: NativeView>(_ make: () -> View) -> View {
    if let view = bodyView as? View { return view }
    bodyView?.removeFromSuperview()
    let view = make()
    addSubview(view)
    bodyView = view
    return view
  }

  func place(width: CGFloat) -> CGFloat {
    guard let bodyView else { return 0 }
    let width = max(1, width)
    if measuredWidth == width { return bodyView.frame.height }
    measuredWidth = width
    let height: CGFloat
    if let grid = bodyView as? TranscriptToolFieldGrid {
      height = grid.place(width: width)
    } else if let diff = bodyView as? NativeToolDiffPanel {
      height = diff.height(for: width)
    } else if let panel = bodyView as? ToolCodePanel {
      height = panel.height(for: width)
    } else {
      height = bodyView.contentSizeThatFits(width: width).height
    }
    bodyView.frame = CGRect(x: 0, y: 0, width: width, height: height)
    return height
  }
}

private final class TranscriptToolFieldGrid: TranscriptFlippedView {
  fileprivate struct Row {
    let key = NativeLabel("", secondary: true)
    let value = TranscriptToolDetailValue()
  }

  fileprivate var rows: [String: Row] = [:]
  private var order: [String] = []
  private var rightToLeft = false

  func show(_ fields: [ToolField], style: TranscriptToolDetailStyle) {
    rightToLeft = style.values.layoutDirection == .rightToLeft
    let next = fields.map(\.key)
    if order != next {
      let keep = Set(next)
      for key in order where !keep.contains(key) {
        if let row = rows.removeValue(forKey: key) {
          row.key.removeFromSuperview()
          row.value.removeFromSuperview()
        }
      }
      order = next
    }
    let keyFont = NativeFont.monospaced(size: style.values.font(.caption1).pointSize)
    for field in fields {
      let row: Row
      if let existing = rows[field.key] {
        row = existing
      } else {
        row = Row()
        rows[field.key] = row
        addSubview(row.key)
        addSubview(row.value)
      }
      row.key.font = keyFont
      row.key.align(rightToLeft ? .right : .left)
      row.key.value = field.key
      let content: TranscriptToolDetailValue.Content =
        switch field.value {
        case .scalar(let value): .text(value.isEmpty ? "\u{201C}\u{201D}" : value)
        case .empty: .null
        case .fields(let children): .grid(children)
        case .code(let code): .code(code, language: "json", lines: 12)
        }
      row.value.show(content, style: style)
    }
    updateGridAccessibility(fields)
  }

  func place(width: CGFloat) -> CGFloat {
    let gap = Theme.Spacing.medium
    let widest = rows.values.map { $0.key.intrinsicContentSize.width }.max() ?? 0
    let keys = min(ceil(widest), Self.maxKeyWidth(for: width, gap: gap))
    let column = max(1, width - keys - gap)
    var top: CGFloat = 0
    for id in order {
      guard let row = rows[id] else { continue }
      if top > 0 { top += 6 }
      let keyHeight = row.key.height(for: keys)
      let valueHeight = row.value.place(width: column)
      row.key.frame = CGRect(
        x: rightToLeft ? width - keys : 0, y: top, width: keys, height: keyHeight)
      row.value.frame = CGRect(
        x: rightToLeft ? 0 : keys + gap, y: top, width: column, height: valueHeight)
      top += max(keyHeight, valueHeight)
    }
    return top
  }
}

// MARK: - TranscriptReasoningFold

/// Expandable reasoning step keeping its toggle mounted while selectable Markdown opens and resizes.
final class TranscriptReasoningFold: TranscriptFlippedView {
  fileprivate let style: TranscriptNativeTextStyle
  private let showsLeadingRule: Bool
  private var leadingInset: CGFloat {
    showsLeadingRule ? min(currentWidth, Theme.Spacing.medium) : 0
  }
  private var state: TranscriptReasoningState
  private let rule = NativeRule(.vertical)
  private let icon = NativeIcon(symbol: "brain", tintColor: .secondaryLabel)
  private let title = NativeLabel("", secondary: true)
  private let chevron = NativeIcon(tintColor: .tertiaryLabel)
  private let live = LoopingLayerHost()
  let toggle = TranscriptOverlayToggle.makeOverlayToggle()
  fileprivate let liveProse: TranscriptSecondaryProse
  private var currentWidth: CGFloat = 0
  private var rtl = false
  private(set) var height: CGFloat = 0
  var changed: (() -> Void)?

  #if os(macOS)
    fileprivate var prose: MacWorkedProse?
    fileprivate var detail: TranscriptTablePieceView<TranscriptReasoningDetail>?
  #else
    fileprivate let detail = TranscriptCollectionHostedContent()
    fileprivate var detailSource: String?
    fileprivate var detailWidth: CGFloat?
    fileprivate var detailStreaming = false
  #endif

  init(
    style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures,
    showsLeadingRule: Bool = false
  ) {
    self.showsLeadingRule = showsLeadingRule
    self.style = style
    liveProse = TranscriptSecondaryProse(style: style)
    state = TranscriptReasoningState(disclosures: disclosures)
    super.init(frame: .zero)
    configureAccessibility(role: .group)
    for view in [rule, icon, title, chevron, toggle] as [NativeView] { addSubview(view) }
    for view in [title, live] as [NativeView] { view.configureAccessibility(isElement: false) }
    rule.isHidden = !showsLeadingRule
    title.lineBreakMode = .byTruncatingTail
    toggle.setPointerInteractive(true)
    toggle.setPrimaryAction(target: self, action: #selector(disclose))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ row: Row, width: CGFloat) {
    show(row, width: width, rightToLeft: style.layoutDirection == .rightToLeft)
  }

  func show(_ next: Row, width: CGFloat, rightToLeft: Bool) {
    state.show(next)
    currentWidth = width
    rtl = rightToLeft
    render()
  }

  @objc private func disclose() {
    guard toggle.isEnabled else { return }
    state.toggle()
    resized()
  }

  fileprivate func resized() {
    let previous = height
    render()
    if previous != height { changed?() }
  }

  private func render() {
    guard let row = state.row, let activity = row.activity,
      let values = style.environment.values
    else { return }
    let source = ReasoningText.text(activity)
    let enabled = row.isStreaming || source != nil
    let open = enabled && state.isExpanded
    let caption = values.font(.caption1)
    let font = configureHeader(
      row, activity: activity, values: values, caption: caption, enabled: enabled, open: open)
    let headerHeight = layoutHeader(
      font: font, caption: caption, streaming: row.isStreaming, enabled: enabled)
    let inset = Theme.Spacing.small
    let bodyX = leadingInset + Theme.Spacing.section
    let bodyWidth = max(0, currentWidth - bodyX - inset)
    let origin = rect(bodyX, headerHeight, bodyWidth, 0).origin
    let bodyHeight = renderDetail(
      open: open, source: source, streaming: row.isStreaming, origin: origin, width: bodyWidth)
    height = headerHeight + (open ? bodyHeight + inset : 0)
    rule.frame = rect(0, 0, min(1, currentWidth), height)
  }

  private func rect(_ leading: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat)
    -> CGRect
  {
    CGRect(
      x: rtl ? currentWidth - leading - width : leading, y: top, width: width, height: height)
  }

  private func configureHeader(
    _ row: Row, activity: Activity, values: NativeViewContext, caption: NativeFont, enabled: Bool,
    open: Bool
  ) -> NativeFont {
    let preview = ReasoningText.preview(activity, isStreaming: row.isStreaming)
    let heading =
      preview ?? ReasoningRowView.title(isStreaming: row.isStreaming, duration: state.duration)
    let pointSize = values.font(.callout).pointSize
    let font = NativeFont.systemFont(ofSize: pointSize, weight: .medium)
    let text = NSMutableAttributedString(string: "")
    if preview != nil {
      text.append(
        NSAttributedString(
          string: "Thinking: ",
          attributes: [.font: NativeFont.systemFont(ofSize: pointSize, weight: .semibold)]))
    }
    text.append(NSAttributedString(string: heading, attributes: [.font: font]))
    title.attributedText = text
    title.maximumNumberOfLines = preview == nil ? 2 : 1
    title.lineBreakMode = .byTruncatingTail
    title.align(rtl ? .right : .left)
    toggle.isEnabled = enabled && values.isEnabled
    toggle.setToggleHover(style.palette?.hover)
    toggle.configureAccessibility(label: text.string, role: enabled ? .button : .staticText)
    toggle.identify(enabled ? "reasoning-toggle-\(row.id)" : nil)
    toggle.setAccessibilityValueOptional(
      enabled ? (open ? String(localized: "Expanded") : String(localized: "Collapsed")) : nil)
    toggle.setAccessibilityHelpOptional(enabled ? String(localized: "Shows details") : nil)
    identify("reasoning-\(row.id)")
    if row.isStreaming {
      if !live.isMountedInSuperview { insertSubview(live, below: toggle) }
      live.configure(
        shape: LiveIndicator.shape, motion: LiveIndicator.motion,
        colors: LoopingColors(.secondary, for: LiveIndicator.shape, in: values),
        isAnimating: !values.accessibilityReduceMotion && values.appearsActive
          && values.windowIsActive)
    } else {
      live.removeFromSuperview()
    }
    chevron.isHidden = !enabled
    let symbol = open ? "chevron.down" : (rtl ? "chevron.left" : "chevron.right")
    chevron.showSymbol(symbol, pointSize: caption.pointSize, weight: .semibold)
    return font
  }

  private func layoutHeader(
    font: NativeFont, caption: NativeFont, streaming: Bool, enabled: Bool
  ) -> CGFloat {
    let inset = Theme.Spacing.small
    let leading = leadingInset
    let iconWidth = Theme.Control.icon
    let textX = leading + 2 * inset + iconWidth
    let indicatorWidth = streaming ? LiveIndicator.size.width + inset : 0
    let chevronSpan = ceil(caption.lineHeight)
    let chevronWidth = enabled ? chevronSpan + inset : 0
    let textWidth = max(0, currentWidth - textX - indicatorWidth - chevronWidth - 2 * inset)
    let textHeight = title.height(for: textWidth)
    let headerHeight = max(iconWidth, textHeight) + 2 * inset
    icon.frame = rect(
      leading + inset, inset, iconWidth, min(font.lineHeight, headerHeight - 2 * inset))
    title.frame = rect(textX, inset, textWidth, textHeight)
    let center = inset + font.lineHeight / 2
    live.frame = rect(
      currentWidth - inset - chevronWidth - LiveIndicator.size.width,
      center - LiveIndicator.size.height / 2,
      LiveIndicator.size.width, LiveIndicator.size.height)
    chevron.frame = rect(
      currentWidth - inset - chevronSpan,
      center - chevronSpan / 2, chevronSpan, chevronSpan)
    toggle.frame = rect(leading, 0, max(0, currentWidth - leading), headerHeight)
    return headerHeight
  }
}

// MARK: - Platform Implementations

#if os(macOS)
  extension TranscriptToolDetailStyle {
    func showCode(_ code: String, language: String?, maxLines: Int, in panel: ToolCodePanel) {
      let block = MacCodeBlock(
        code: code, language: language, maxLines: maxLines, wraps: wrap,
        isOpen: values.markdownBlockIsOpen, codeFont: text.code)
      panel.show(block, style: text, isEnabled: values.isEnabled, direction: values.layoutDirection)
    }

    func label(_ label: NSTextField, _ title: String, font: NSFont?, secondary: Bool) {
      if label.stringValue != title { label.stringValue = title }
      label.alignment = values.layoutDirection == .rightToLeft ? .right : .left
      label.font = font ?? values.font(.callout)
      label.textColor = secondary ? .secondaryLabelColor : .labelColor
    }

    static func height(_ label: NSTextField, width: CGFloat) -> CGFloat {
      let bounds = CGRect(x: 0, y: 0, width: max(1, width), height: CGFloat.greatestFiniteMagnitude)
      return ceil(
        label.cell?.cellSize(forBounds: bounds).height ?? label.intrinsicContentSize.height)
    }
  }

  extension TranscriptToolDetails {
    fileprivate func configurePicker() { picker.controlSize = .small }

    fileprivate func syncAttachments(for next: ToolEntry) {
      let nextFiles = next.attachments
      attachments = nextFiles.isEmpty ? nil : .attachments(nextFiles)
    }

    fileprivate func updateAccessibilityOrder() {}

    fileprivate func placeLeadingPatch(inset: CGFloat, content: CGFloat, top: inout CGFloat) -> Bool
    {
      guard let patch = sections[.patch], order.first == .patch else { return false }
      let height = patch.place(width: content)
      patch.frame = CGRect(x: inset, y: top, width: content, height: height)
      top += height
      if !picker.isHidden || order.count > 1 { top += Theme.Spacing.medium }
      return true
    }

    fileprivate func placeAttachments(width: CGFloat, inset: CGFloat, top: CGFloat, rtl: Bool)
      -> CGFloat
    {
      guard let attachments, let entry else {
        fileCards?.removeFromSuperview()
        fileCards = nil
        return 0
      }
      let renderer = TranscriptTableAccessoryRenderer(attachments, style: textStyle, width: width)
      let cards = renderer.surface(keeping: fileCards, in: self, style: textStyle) { [weak self] in
        guard let self else { return }
        let previous = idealHeight
        place(width: lastWidth)
        if idealHeight != previous { sizeChanged?() }
      }
      fileCards = cards
      cards.show(attachments, rowID: entry.id, width: width)
      let gap = top > Theme.Spacing.tiny ? Theme.Spacing.medium : 0
      cards.frame = CGRect(origin: CGPoint(x: inset, y: top + gap), size: cards.idealSize)
      return gap + cards.idealSize.height
    }
  }

  extension TranscriptToolDetailSection {
    fileprivate func updateSectionAccessibility() {}
  }

  extension TranscriptToolDetailValue {
    fileprivate static func assignText(_ value: String, to view: NativeSelectableText) {
      view.text = value
    }
  }

  extension TranscriptToolFieldGrid {
    fileprivate func updateGridAccessibility(_ fields: [ToolField]) {}

    fileprivate static func maxKeyWidth(for width: CGFloat, gap: CGFloat) -> CGFloat {
      max(0, (width - gap) / 2)
    }
  }

  extension TranscriptReasoningFold {
    fileprivate func renderDetail(
      open: Bool, source: String?, streaming: Bool, origin: CGPoint, width: CGFloat
    ) -> CGFloat {
      guard open else {
        liveProse.close()
        removeHostedDetail()
        prose?.removeFromSuperview()
        prose = nil
        return 0
      }
      let live = streaming && width >= MessageTextContentView.minimumWidth
      if let measured = liveProse.show(
        live ? source : nil, streaming: true, in: self, at: origin, width: width)
      {
        removeHostedDetail()
        prose?.removeFromSuperview()
        prose = nil
        return measured
      }
      if !streaming, let source, let palette = style.palette, style.isEnabled,
        style.environment.values?.markdownOutputRendering == .rich,
        width >= MessageTextContentView.minimumWidth
      {
        if prose?.source != source || prose?.style != palette.style {
          prose?.removeFromSuperview()
          prose = MacWorkedProse(source, palette: palette, environment: style.environment)
          if let prose { addSubview(prose) }
        }
        if let prose {
          removeHostedDetail()
          let height = prose.place(width: width, top: origin.y)
          prose.frame.origin = origin
          return height
        }
      }
      prose?.removeFromSuperview()
      prose = nil
      let content = TranscriptReasoningDetail(
        source: source ?? "", streaming: streaming, environment: style.environment, width: width)
      let host = detail ?? TranscriptTablePieceView(rootView: content)
      if detail == nil {
        detail = host
        host.sizeChanged = { [weak self] in self?.resized() }
        addSubview(host)
      } else if host.rootView.width != content.width || host.rootView.source != content.source
        || host.rootView.streaming != streaming
      {
        host.present(content)
      }
      let height = host.idealHeight
      host.frame = CGRect(origin: origin, size: CGSize(width: content.width, height: height))
      return height
    }

    private func removeHostedDetail() {
      detail?.sizeChanged = nil
      detail?.removeFromSuperview()
      detail = nil
    }
  }
#else
  extension TranscriptToolDetailStyle {
    func showCode(_ code: String, language: String?, maxLines: Int, in panel: ToolCodePanel) {
      panel.applyLayoutDirection(values.layoutDirection == .rightToLeft)
      panel.isUserInteractionEnabled = values.isEnabled
      let block = MobileBoundedCodeBlock(
        code: code, language: language, maxLines: maxLines, wraps: wrap,
        isOpen: values.markdownBlockIsOpen, codeFont: text.code)
      panel.show(block, style: text)
    }
  }

  extension TranscriptNativeTextStyle {
    func showCode(
      _ source: String, language: String?, maxLines: Int, in panel: MobileBoundedCodeBlock.Panel
    ) {
      TranscriptToolDetailStyle(style: self).showCode(
        source, language: language, maxLines: maxLines, in: panel)
    }
  }

  extension TranscriptToolDetails: UIContextMenuInteractionDelegate {
    fileprivate func configurePicker() {}

    fileprivate func syncAttachments(for next: ToolEntry) {
      guard entry != next else { return }
      let nextFiles = next.attachments
      guard files != nextFiles else { return }
      files = nextFiles
      if files.isEmpty {
        fileCards?.retire()
        fileCards?.removeFromSuperview()
        fileCards = nil
      } else if fileCards == nil {
        let cards = TranscriptCollectionFileCards()
        cards.sizeChanged = { [weak self] in
          guard let self else { return }
          place(width: lastWidth)
          sizeChanged?()
        }
        cards.addInteraction(UIContextMenuInteraction(delegate: self))
        addSubview(cards)
        fileCards = cards
      }
    }

    fileprivate func updateAccessibilityOrder() {
      accessibilityElements =
        (picker.isHidden ? [] : [picker as UIView]) + order.compactMap { sections[$0] }
        + [fileCards].compactMap { $0 }
    }

    fileprivate func placeLeadingPatch(inset _: CGFloat, content _: CGFloat, top _: inout CGFloat)
      -> Bool
    { false }

    fileprivate func placeAttachments(width: CGFloat, inset: CGFloat, top: CGFloat, rtl: Bool)
      -> CGFloat
    {
      guard let fileCards else { return 0 }
      let gap = (!order.isEmpty || !picker.isHidden) ? Theme.Spacing.medium : 0
      let size = fileCards.show(files, width: width, style: textStyle)
      let left = rtl ? inset + width - size.width : inset
      fileCards.frame = CGRect(origin: CGPoint(x: left, y: top + gap), size: size)
      return gap + size.height
    }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard let fileCards, interaction.view === fileCards, let menu = fileCards.menu(at: location)
      else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
    }
  }

  extension TranscriptToolDetailSection {
    func show(_ item: Item, style: TranscriptCollectionTextStyle) {
      show(item, style: TranscriptToolDetailStyle(style: style))
    }

    fileprivate func updateSectionAccessibility() {
      accessibilityElements = [titleLabel.isHidden ? nil : titleLabel, copyButton, value]
        .compactMap { $0 }
    }
  }

  extension TranscriptToolDetailValue {
    fileprivate static func assignText(_ value: String, to view: NativeSelectableText) {
      guard view.textView.text != value else { return }
      let selection = view.textView.selectedRange
      view.text = value
      if selection.location != NSNotFound, NSMaxRange(selection) <= value.utf16.count {
        view.textView.selectedRange = selection
      }
    }
  }

  extension TranscriptToolFieldGrid {
    fileprivate func updateGridAccessibility(_ fields: [ToolField]) {
      accessibilityElements = fields.flatMap { field -> [UIView] in
        guard let row = rows[field.key] else { return [] }
        return [row.key, row.value]
      }
    }

    fileprivate static func maxKeyWidth(for width: CGFloat, gap: CGFloat) -> CGFloat {
      floor(max(1, width - gap) * 0.45)
    }
  }

  extension TranscriptReasoningFold {
    fileprivate func renderDetail(
      open: Bool, source: String?, streaming: Bool, origin: CGPoint, width: CGFloat
    ) -> CGFloat {
      if let measured = liveProse.show(
        open ? source : nil, streaming: streaming, in: self, at: origin, width: width)
      {
        if detailSource != nil {
          detail.close()
          detailSource = nil
        }
        return measured
      }
      if open, let source {
        if source != detailSource || detailWidth != width || detailStreaming != streaming {
          detailSource = source
          detailWidth = width
          detailStreaming = streaming
          detail.show(
            TranscriptReasoningDetail(
              source: source, streaming: streaming, environment: style.environment, width: width),
            in: self
          ) { [weak self] in
            self?.resized()
          }
        }
        detail.place(at: origin, width: width)
        return detail.height
      }
      detail.close()
      detailSource = nil
      return 0
    }
  }
#endif
