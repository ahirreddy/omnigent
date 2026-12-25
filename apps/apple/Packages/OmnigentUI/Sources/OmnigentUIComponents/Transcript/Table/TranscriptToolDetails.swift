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
  typealias MobileToolDetailSection = TranscriptToolDetailSection
  typealias ToolCodePanel = MobileBoundedCodeBlock.Panel
#endif

private typealias TextStyle = TranscriptNativeTextStyle
private typealias DetailStyle = TranscriptToolDetailStyle
private typealias DetailSec = TranscriptToolDetailSection
private typealias DetailContent = TranscriptToolDetailValue.Content

extension NativeView {
  func addDecorative(_ views: [NativeView], interactive: Bool = true) {
    for view in views {
      view.configureAccessibility(isElement: false)
      if !interactive { view.setInteractionEnabled(false) }
      addSubview(view)
    }
  }
  @discardableResult func stackFrame(
    _ originX: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat
  ) -> CGFloat {
    frame = CGRect(x: originX, y: top, width: width, height: height)
    return frame.maxY
  }
  @discardableResult func placeRTL(
    _ lead: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat, in span: CGFloat,
    _ rtl: Bool
  ) -> CGFloat {
    frame = CGRect.rtl(leading: lead, top: top, width: width, height: height, in: span, rtl: rtl)
    return frame.maxY
  }
}
extension NativeViewContext {
  var isLiveAnimating: Bool { !accessibilityReduceMotion && appearsActive && windowIsActive }
  func localized(_ resource: LocalizedStringResource) -> String {
    var copy = resource
    copy.locale = locale
    return String(localized: copy)
  }
}
extension TranscriptNativeCellView {
  func resizeIfHeightChanged(tolerance: CGFloat = 0, _ update: () -> Void) {
    let prev = idealHeight
    update()
    let delta = abs(idealHeight - prev)
    if tolerance == 0 ? idealHeight != prev : delta >= tolerance { notifyRowSizeChanged() }
  }
}
func styledText(_ text: String, font: NativeFont, color: NativeColor? = nil) -> NSAttributedString {
  let attrs: [NSAttributedString.Key: Any] =
    color.map { [.font: font, .foregroundColor: $0] } ?? [.font: font]
  return NSAttributedString(string: text, attributes: attrs)
}
#if os(iOS)
  func copyAccessibilityAction(_ title: String, _ text: String) -> (String, @MainActor () -> Bool) {
    (
      title,
      {
        Pasteboard.copy(text)
        return true
      }
    )
  }
#endif
struct TranscriptToolDetailStyle {
  let values: NativeViewContext
  let wrap: NativeValue<Bool>
  let text: MessageTextStyle
  init(_ values: NativeViewContext, wrap: NativeValue<Bool>) {
    (self.values, self.wrap, text) = (values, wrap, .init(environment: values, code: .init()))
  }
  init(style: TranscriptNativeTextStyle) {
    self.init(style.environment.values ?? NativeViewContext(), wrap: style.codeWrapBinding)
  }
  func showCode(_ code: String, language: String?, maxLines: Int, in panel: ToolCodePanel) {
    #if os(macOS)
      let block = MacCodeBlock(
        code: code, language: language, maxLines: maxLines, wraps: wrap,
        isOpen: values.markdownBlockIsOpen, codeFont: text.code)
      panel.show(block, style: text, isEnabled: values.isEnabled, direction: values.layoutDirection)
    #else
      panel.applyLayoutDirection(values.isRightToLeft)
      panel.setInteractionEnabled(values.isEnabled)
      let block = MobileBoundedCodeBlock(
        code: code, language: language, maxLines: maxLines, wraps: wrap,
        isOpen: values.markdownBlockIsOpen, codeFont: text.code)
      panel.show(block, style: text)
    #endif
  }
  #if os(macOS)
    func label(_ label: NSTextField, _ title: String, font: NSFont?, secondary: Bool) {
      if label.stringValue != title { label.stringValue = title }
      (label.alignment, label.font, label.textColor) = (
        values.isRightToLeft ? .right : .left, font ?? values.font(.callout),
        secondary ? .secondaryLabelColor : .labelColor
      )
    }
  #endif
}
final class TranscriptToolDetails: TranscriptFlippedView {
  private enum Key: Hashable {
    case patch
    case input
    case result
    case missing
    case raw(result: Bool, id: DetailSec.ID)
  }
  private enum Page {
    case fields
    case raw
  }
  private let (textStyle, disclosures): (TextStyle, TranscriptDisclosures)
  private var environment: TranscriptTableEnvironment { textStyle.environment }
  let picker = NativeSegments(label: String(localized: "Tool call view"))
  private var sections: [Key: DetailSec] = [:]
  private var (order, pageKeys) = ([] as [Key], [:] as [Page: [Key]])
  private var (entry, output) = (nil as ToolEntry?, nil as ToolFieldOutput?)
  private var (found, fields) = (nil as (summary: DiffSummary, isInput: Bool)?, [] as [ToolField])
  private var (files, fileCards) = ([] as [Attachment], nil as TranscriptFileCards?)
  private var (isPlacing, lastWidth, styleSerial, renderedWrap) = (false, CGFloat(0), -1, true)
  private(set) var idealHeight: CGFloat = 0
  var sizeChanged: (() -> Void)?
  init(style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures) {
    (textStyle, self.disclosures) = (style, disclosures)
    super.init(frame: .zero)
    picker.show([String(localized: "Fields"), String(localized: "Raw")], selected: 0)
    #if os(macOS)
      picker.controlSize = .small
    #endif
    picker.onSelect = { [weak self] in self?.changePresentation(raw: $0 == 1) }
    addSubview(picker)
    observeWrap()
  }
  required init?(coder: NSCoder) { nil }
  func show(
    _ next: ToolEntry, diff: (summary: DiffSummary, isInput: Bool)? = nil, width: CGFloat,
    styleSerial: Int? = nil
  ) {
    let serial = styleSerial ?? textStyle.serial
    let raw = disclosures.madeChoice("tool-raw-\(next.id)") == true
    if entry == next, self.styleSerial == serial, renderedWrap == environment.toolCodeWraps,
      (picker.selectedIndex == 1) == raw
    {
      if lastWidth != width { place(width: width) }
      return
    }
    if entry?.id != next.id {
      for sec in sections.values { sec.removeFromSuperview() }
      (sections, order, pageKeys) = ([:], [], [:])
    }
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
    if entry != next, files != next.attachments {
      files = next.attachments
      if files.isEmpty {
        fileCards?.sizeChanged = nil
        fileCards?.retire()
        detachView(&fileCards)
      } else {
        let cards = mount(&fileCards) {
          let cards = TranscriptFileCards(style: textStyle)
          #if os(iOS)
            cards.addInteraction(UIContextMenuInteraction(delegate: self))
          #endif
          return cards
        }
        cards.sizeChanged = { [weak self] in
          guard let self else { return }
          let prev = idealHeight
          place(width: lastWidth)
          if idealHeight != prev { sizeChanged?() }
        }
      }
    }
    (entry, self.styleSerial) = (next, serial)
    applyLayoutDirection(textStyle.layoutDirection == .rightToLeft)
    render(raw: raw)
    place(width: width)
  }
  private func observeWrap() {
    environment.onNextCodeWrapChange { [weak self] in
      self?.observeWrap()
      if self?.parentView != nil { self?.refresh() }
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
    let prev = idealHeight
    render(raw: disclosures.madeChoice("tool-raw-\(entry.id)") == true)
    place(width: lastWidth)
    if idealHeight != prev { sizeChanged?() }
  }
  private func render(raw: Bool) {
    guard let entry else { return }
    let ctx = environment.values ?? NativeViewContext()
    renderedWrap = environment.toolCodeWraps
    let style = DetailStyle(style: textStyle)
    (picker.isHidden, picker.isEnabled) = (fields.isEmpty, ctx.isEnabled)
    picker.show([String(localized: "Fields"), String(localized: "Raw")], selected: raw ? 1 : 0)
    let (oldOrder, page): ([Key], Page) = (order, fields.isEmpty || raw ? .raw : .fields)
    order.removeAll(keepingCapacity: true)
    if let found { add(.patch, nil, .diff(found.summary), style: style) }
    if page == .raw {
      if found?.isInput != true, let call = entry.call, call.activity != nil {
        DetailSec.Item.forEach(entry.rawInputSections, row: call.id) { key, item in
          section(for: .raw(result: false, id: key)).show(item, style: style)
        }
      }
      if let res = entry.result, res.activity != nil {
        DetailSec.Item.forEach(entry.rawResultSections, row: res.id) { key, item in
          section(for: .raw(result: true, id: key)).show(item, style: style)
        }
      } else if entry.call != nil, !entry.isRunning {
        add(
          .missing, nil, .notice(String(localized: "No output recorded."), caption: true),
          style: style)
      }
    } else {
      add(.input, String(localized: "Input"), .grid(fields), style: style)
      if let output {
        let content: DetailContent =
          switch output {
          case .grid(let fields): .grid(fields)
          case .empty: .notice(String(localized: "No output"))
          case .text(let text): .text(text)
          case .code(let text): .code(text, language: nil, lines: 30)
          }
        add(.result, String(localized: "Result"), content, style: style)
      }
    }
    let visible = Set(order)
    for key in oldOrder where !visible.contains(key) { sections[key]?.removeFromSuperview() }
    for key in pageKeys[page] ?? [] where !visible.contains(key) {
      sections.removeValue(forKey: key)
    }
    pageKeys[page] = order
    #if os(iOS)
      let shownSecs = order.compactMap { sections[$0] }
      accessibilityElements =
        (picker.isHidden ? [] : [picker]) + shownSecs + [fileCards].compactMap { $0 }
    #endif
  }
  private func add(_ key: Key, _ title: String?, _ value: DetailContent, style: DetailStyle) {
    section(for: key).show(title: title, value: value, copy: nil, id: nil, style: style)
  }
  private func section(for key: Key) -> DetailSec {
    let sec = sections[key] ?? DetailSec()
    sections[key] = sec
    display(sec, when: true)
    order.append(key)
    return sec
  }
  private func place(width: CGFloat) {
    guard !isPlacing else { return }
    isPlacing = true
    defer { isPlacing = false }
    lastWidth = width
    let (pad, rtl) = (Theme.Spacing.medium, environment.values?.isRightToLeft ?? false)
    let content = max(0, width - 2 * pad)
    var (top, placedPatch) = (Theme.Spacing.tiny, false)
    #if os(macOS)
      if let patch = sections[.patch], order.first == .patch {
        top = patch.stackFrame(pad, top, content, patch.place(width: content))
        if !picker.isHidden || order.count > 1 { top += pad }
        placedPatch = true
      }
    #endif
    if !picker.isHidden {
      let nat = picker.contentSizeThatFits(width: content)
      let pickW = min(content, nat.width)
      top = picker.stackFrame(rtl ? pad : pad + content - pickW, top, pickW, nat.height) + pad
    }
    let gap = picker.selectedIndex == 1 || fields.isEmpty ? pad : Theme.Spacing.small
    var placedSec = false
    for key in order where !(placedPatch && key == .patch) {
      guard let sec = sections[key] else { continue }
      if placedSec { top += gap }
      top = sec.stackFrame(pad, top, content, sec.place(width: content))
      placedSec = true
    }
    if let fileCards, let entry {
      let size = fileCards.showAttachments(files, rowID: entry.id, width: content, style: textStyle)
      let cardGap = (!order.isEmpty || !picker.isHidden) ? pad : 0
      let cardX = rtl ? pad + content - size.width : pad
      top = fileCards.stackFrame(cardX, top + cardGap, size.width, size.height)
    }
    idealHeight = ceil(top + pad)
  }
}
#if os(iOS)
  extension TranscriptToolDetails: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard let fileCards, interaction.view === fileCards, let menu = fileCards.menu(at: location)
      else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
    }
  }
#endif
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
        let idx = counts[part.id, default: 0]
        counts[part.id] = idx + 1
        visit(.part(part.id, occurrence: idx), .detail(row: row, part: part))
      }
      let more = parts.count - DetailSectionsView.defaultLimit
      if more > 0 { visit(.remainder, .remainder(more)) }
    }
  }
  private let (titleLabel, value) = (NativeLabel("", secondary: true), TranscriptToolDetailValue())
  private var (copyButton, copyText, rightToLeft) = (
    nil as NativeToolCopyButton?, nil as String?, false
  )
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubviews([titleLabel, value])
    configureSemanticGroup()
  }
  required init?(coder: NSCoder) { nil }
  #if os(iOS)
    func show(_ item: Item, style: TranscriptCollectionTextStyle) {
      show(item, style: DetailStyle(style: style))
    }
  #endif
  func show(_ item: Item, style: TranscriptToolDetailStyle) {
    switch item {
    case .detail(let row, let part):
      let content: DetailContent =
        if !part.isCode { .text(part.text) } else if let diff = DiffSummary.parse(part.text) {
          .diff(diff)
        } else { .code(part.text, language: nil, lines: 30) }
      let copy = part.isCode ? nil : part.text
      show(
        title: part.title, value: content, copy: copy, id: "activity-detail-\(row)-\(part.id)",
        style: style)
    case .remainder(let more):
      let note = String(localized: "\(more) more sections are available in the web app.")
      show(title: nil, value: .notice(note, caption: true), copy: nil, id: nil, style: style)
    }
  }
  fileprivate func show(
    title: String?, value content: DetailContent, copy: String?, id: String?, style: DetailStyle
  ) {
    (rightToLeft, titleLabel.isHidden) = (style.values.isRightToLeft, title == nil)
    if let title {
      let font = style.values.font(.caption1, weight: .semibold)
      (titleLabel.value, titleLabel.font) = (title.uppercased(with: style.values.locale), font)
      titleLabel.align(rightToLeft ? .right : .left)
    }
    identify(id)
    if let copy, let title {
      let btn = mount(&copyButton) { NativeToolCopyButton(frame: .zero) }
      let lbl = String(localized: "Copy \(title)")
      btn.show(label: lbl, enabled: style.values.isEnabled, sourceChanged: copyText != copy) {
        copy
      }
      copyText = copy
    } else {
      detachView(&copyButton)
      copyText = nil
    }
    value.show(content, style: style)
    #if os(iOS)
      let elems: [UIView?] = [titleLabel.isHidden ? nil : titleLabel, copyButton, value]
      accessibilityElements = elems.compactMap { $0 }
    #endif
  }
  func place(width: CGFloat) -> CGFloat {
    var top: CGFloat = 0
    if !titleLabel.isHidden {
      let btn = copyButton == nil ? 0 : min(width, Theme.Control.target)
      let lblW = max(1, width - btn - (copyButton == nil ? 0 : Theme.Spacing.small))
      let lblH = titleLabel.height(for: lblW)
      let hdrH = max(btn, lblH)
      titleLabel.placeRTL(0, (hdrH - lblH) / 2, lblW, lblH, in: width, rightToLeft)
      copyButton?.placeRTL(width - btn, (hdrH - btn) / 2, btn, btn, in: width, rightToLeft)
      top = hdrH + Theme.Spacing.extraSmall
    }
    return value.stackFrame(0, top, width, value.place(width: width))
  }
}
final class TranscriptToolRawSections: TranscriptFlippedView, NativeMeasuring {
  private var (sections, order) = ([:] as [DetailSec.ID: DetailSec], [] as [DetailSec.ID])
  func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    return CGSize(width: width, height: place(width: width))
  }
  func show(_ parts: [DetailSection], row: String, style: TranscriptToolDetailStyle) {
    var next: [DetailSec.ID] = []
    DetailSec.Item.forEach(parts, row: row) { key, item in
      next.append(key)
      let view = sections[key] ?? DetailSec()
      if sections[key] == nil {
        sections[key] = view
        addSubview(view)
      }
      view.show(item, style: style)
    }
    let kept = Set(next)
    for key in order where !kept.contains(key) {
      sections.removeValue(forKey: key)?.removeFromSuperview()
    }
    order = next
  }
  func place(width: CGFloat) -> CGFloat {
    var top: CGFloat = 0
    for key in order {
      guard let view = sections[key] else { continue }
      if top > 0 { top += Theme.Spacing.medium }
      top = view.stackFrame(0, top, width, view.place(width: width))
    }
    return top
  }
}
final class TranscriptToolDetailValue: TranscriptFlippedView {
  enum Content: Equatable {
    case text(String)
    case diff(DiffSummary)
    case notice(String, caption: Bool = false)
    case null
    case grid([ToolField])
    case code(String, language: String?, lines: Int)
  }
  private var (bodyView, measuredWidth) = (nil as NativeView?, nil as CGFloat?)
  func show(_ next: Content, style: TranscriptToolDetailStyle) {
    measuredWidth = nil
    let align: NSTextAlignment = style.values.isRightToLeft ? .right : .left
    switch next {
    case .text(let value):
      let view: NativeSelectableText = use { NativeSelectableText() }
      let font = style.values.font(.callout)
      (view.font, view.textColor, view.alignment) = (font, .primaryLabel, align)
      #if os(macOS)
        view.text = value
      #else
        if view.textView.text != value {
          let sel = view.textView.selectedRange
          view.text = value
          if sel.location != NSNotFound, NSMaxRange(sel) <= value.utf16.count {
            view.textView.selectedRange = sel
          }
        }
      #endif
    case .notice(let value, let caption):
      showLabel(value, font: style.values.font(caption ? .caption1 : .callout), alignment: align)
    case .null:
      let mono = NativeFont.monospaced(size: style.values.font(.callout).pointSize)
      showLabel("null", font: mono, alignment: align)
    case .diff(let diff):
      use { NativeToolDiffPanel(frame: .zero) }.show(DiffView(diff: diff), in: style.values)
    case .grid(let fields): use { TranscriptToolFieldGrid() }.show(fields, style: style)
    case .code(let src, let lang, let lines):
      style.showCode(src, language: lang, maxLines: lines, in: use { ToolCodePanel() })
    }
  }
  private func showLabel(_ text: String, font: NativeFont, alignment: NSTextAlignment) {
    let label: NativeLabel = use { NativeLabel("", secondary: true) }
    (label.font, label.value) = (font, text)
    label.align(alignment)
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
    let height: CGFloat =
      if let diff = bodyView as? NativeToolDiffPanel {
        diff.height(for: width)
      } else if let panel = bodyView as? ToolCodePanel { panel.height(for: width) } else {
        bodyView.contentSizeThatFits(width: width).height
      }
    return bodyView.stackFrame(0, 0, width, height)
  }
}
private final class TranscriptToolFieldGrid: TranscriptFlippedView, NativeMeasuring {
  private struct Row {
    let key = NativeLabel("", secondary: true)
    let value = TranscriptToolDetailValue()
  }
  private var (rows, order, rightToLeft) = ([:] as [String: Row], [] as [String], false)
  func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    return CGSize(width: width, height: place(width: width))
  }
  func show(_ fields: [ToolField], style: DetailStyle) {
    rightToLeft = style.values.isRightToLeft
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
      let row = rows[field.key] ?? Row()
      if rows[field.key] == nil {
        rows[field.key] = row
        addSubviews([row.key, row.value])
      }
      (row.key.font, row.key.value) = (keyFont, field.key)
      row.key.align(rightToLeft ? .right : .left)
      let content: DetailContent =
        switch field.value {
        case .scalar(let val): .text(val.isEmpty ? "\u{201C}\u{201D}" : val)
        case .empty: .null
        case .fields(let kids): .grid(kids)
        case .code(let code): .code(code, language: "json", lines: 12)
        }
      row.value.show(content, style: style)
    }
    #if os(iOS)
      accessibilityElements = fields.flatMap { rows[$0.key].map { [$0.key, $0.value] } ?? [] }
    #endif
  }
  func place(width: CGFloat) -> CGFloat {
    let gap = Theme.Spacing.medium
    let widest = rows.values.map { $0.key.intrinsicContentSize.width }.max() ?? 0
    #if os(macOS)
      let maxKey = max(0, (width - gap) / 2)
    #else
      let maxKey = floor(max(1, width - gap) * 0.45)
    #endif
    let keys = min(ceil(widest), maxKey)
    let col = max(1, width - keys - gap)
    var top: CGFloat = 0
    for id in order {
      guard let row = rows[id] else { continue }
      if top > 0 { top += 6 }
      let (keyH, valH) = (row.key.height(for: keys), row.value.place(width: col))
      row.key.placeRTL(0, top, keys, keyH, in: width, rightToLeft)
      row.value.placeRTL(keys + gap, top, col, valH, in: width, rightToLeft)
      top += max(keyH, valH)
    }
    return top
  }
}
final class TranscriptReasoningFold: TranscriptFlippedView {
  private let style: TextStyle
  private var state: TranscriptReasoningState
  private let (icon, title) = (
    NativeIcon(symbol: "brain", tintColor: .secondaryLabel), NativeLabel("", secondary: true)
  )
  private let (chevron, live, detail) = (
    NativeIcon(tintColor: .tertiaryLabel), LoopingLayerHost(), TranscriptHostedContent()
  )
  private let liveBox: SizedContent
  private let headerRow = NativeStack(
    .horizontal, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.small),
    alignment: .center)
  let toggle = TranscriptOverlayToggle.makeOverlayToggle()
  private let liveProse: TranscriptSecondaryProse
  private var (currentWidth, rtl, detailStreaming) = (CGFloat(0), false, false)
  private var (detailSource, detailWidth) = (nil as String?, nil as CGFloat?)
  private(set) var height: CGFloat = 0
  var changed: (() -> Void)?
  #if os(macOS)
    private var prose: MacWorkedProse?
  #endif
  init(style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures) {
    (self.style, liveProse, state) = (
      style, TranscriptSecondaryProse(style: style),
      TranscriptReasoningState(disclosures: disclosures)
    )
    let size = LiveIndicator.size
    liveBox = SizedContent(live, width: size.width, height: size.height)
    super.init(frame: .zero)
    configureAccessibility(role: .group)
    for view in [title, live, liveBox] as [NativeView] {
      view.configureAccessibility(isElement: false)
    }
    (liveBox.isHidden, title.lineBreakMode) = (true, .byTruncatingTail)
    headerRow.append(icon, fixed: Theme.Control.icon)
    headerRow.append(title, share: 1)
    headerRow.append(liveBox)
    headerRow.append(chevron)
    addSubviews([headerRow, toggle])
    toggle.setPointerInteractive(true)
    toggle.setPrimaryAction(target: self, action: #selector(disclose))
  }
  required init?(coder: NSCoder) { nil }
  func show(_ row: Row, width: CGFloat) {
    show(row, width: width, rightToLeft: style.layoutDirection == .rightToLeft)
  }
  func show(_ next: Row, width: CGFloat, rightToLeft: Bool) {
    state.show(next)
    (currentWidth, rtl) = (width, rightToLeft)
    render()
  }
  @objc private func disclose() {
    guard toggle.isEnabled else { return }
    state.toggle()
    resized()
  }
  private func closeHostedDetail() {
    guard detailSource != nil else { return }
    detail.close()
    detailSource = nil
  }
  private func renderDetail(
    open: Bool, source: String?, streaming: Bool, origin: CGPoint, width: CGFloat
  ) -> CGFloat {
    var usedProse = false
    defer {
      #if os(macOS)
        if !usedProse { detachView(&prose) }
      #endif
    }
    guard open else {
      liveProse.close()
      closeHostedDetail()
      return 0
    }
    #if os(macOS)
      let liveText = streaming && width >= MessageTextContentView.minimumWidth ? source : nil
    #else
      let liveText = source
    #endif
    if let span = liveProse.show(liveText, streaming: streaming, in: self, at: origin, width: width)
    {
      closeHostedDetail()
      return span
    }
    #if os(macOS)
      if !streaming, let source, let palette = style.palette, style.isEnabled,
        style.environment.values?.markdownOutputRendering == .rich,
        width >= MessageTextContentView.minimumWidth
      {
        if prose?.source != source || prose?.style != palette.style {
          detachView(&prose)
          prose = MacWorkedProse(source, palette: palette, environment: style.environment)
          if let prose { addSubview(prose) }
        }
        if let prose {
          usedProse = true
          closeHostedDetail()
          let span = prose.place(width: width, top: origin.y)
          prose.frame.origin = origin
          return span
        }
      }
      let hostedSrc = source ?? ""
    #else
      guard let hostedSrc = source else {
        closeHostedDetail()
        return 0
      }
    #endif
    if hostedSrc != detailSource || detailWidth != width || detailStreaming != streaming {
      (detailSource, detailWidth, detailStreaming) = (hostedSrc, width, streaming)
      let root = TranscriptReasoningDetail(
        source: hostedSrc, streaming: streaming, environment: style.environment, width: width)
      detail.show(root, in: self) { [weak self] in self?.resized() }
    }
    detail.place(at: origin, width: width)
    return detail.height
  }
  private func resized() {
    let prev = height
    render()
    if prev != height { changed?() }
  }
  private func render() {
    guard let row = state.row, let act = row.activity, let ctx = style.environment.values else {
      return
    }
    let source = ReasoningText.text(act)
    let enabled = row.isStreaming || source != nil
    let open = enabled && state.isExpanded
    let (caption, ptSz) = (ctx.font(.caption1), ctx.font(.callout).pointSize)
    let preview = ReasoningText.preview(act, isStreaming: row.isStreaming)
    let heading =
      preview ?? ReasoningRowView.title(isStreaming: row.isStreaming, duration: state.duration)
    let text = NSMutableAttributedString()
    if preview != nil {
      text.append(styledText("Thinking: ", font: .systemFont(ofSize: ptSz, weight: .semibold)))
    }
    text.append(styledText(heading, font: .systemFont(ofSize: ptSz, weight: .medium)))
    (title.attributedText, title.maximumNumberOfLines, title.lineBreakMode) = (
      text, preview == nil ? 2 : 1, .byTruncatingTail
    )
    title.align(rtl ? .right : .left)
    (toggle.isEnabled, chevron.isHidden, liveBox.isHidden) = (
      enabled && ctx.isEnabled, !enabled, !row.isStreaming
    )
    toggle.setToggleHover(style.palette?.hover)
    let togRole: NativeAccessibilityRole = enabled ? .button : .staticText
    toggle.configureAccessibility(label: text.string, role: togRole)
    toggle.identify(enabled ? "reasoning-toggle-\(row.id)" : nil)
    toggle.setAccessibilityValueOptional(
      enabled ? ctx.localized(open ? "Expanded" : "Collapsed") : nil)
    toggle.setAccessibilityHelpOptional(enabled ? String(localized: "Shows details") : nil)
    identify("reasoning-\(row.id)")
    if row.isStreaming {
      let colors = LoopingColors(.secondary, for: LiveIndicator.shape, in: ctx)
      live.configure(
        shape: LiveIndicator.shape, motion: LiveIndicator.motion, colors: colors,
        isAnimating: ctx.isLiveAnimating)
    }
    let sym = TranscriptChevron.symbol(expanded: open, rtl: rtl)
    chevron.showSymbol(sym, pointSize: caption.pointSize, weight: .semibold)
    let pad = Theme.Spacing.small
    headerRow.applyLayoutDirection(ctx.layoutDirection)
    let fitH = headerRow.preferredSize(in: .init(width: currentWidth)).height
    let hdrH = ceil(max(Theme.Control.icon + 2 * pad, fitH))
    headerRow.frame = CGRect(x: 0, y: 0, width: currentWidth, height: hdrH)
    headerRow.layoutNow()
    toggle.frame = headerRow.frame
    let (bodyX, bodyW) = (Theme.Spacing.section, max(0, currentWidth - Theme.Spacing.section - pad))
    let origin = CGRect.rtl(
      leading: bodyX, top: hdrH, width: bodyW, height: 0, in: currentWidth, rtl: rtl
    ).origin
    let bodyH = renderDetail(
      open: open, source: source, streaming: row.isStreaming, origin: origin, width: bodyW)
    height = hdrH + (open ? bodyH + pad : 0)
  }
}
