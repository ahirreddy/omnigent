import CoreGraphics
import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
#else
  import UIKit
#endif
final class HarnessInputRowView: NativeLayoutView {
  struct Config: Equatable {
    let prompt: HarnessQueuedPrompt
    let startsAll, interrupts, offersPromo, canPromote, rtl, enabled, bold: Bool
    let size: CGFloat
    let locale: Locale
  }
  private var config: Config?
  private var start: (@MainActor (String) -> Void)?
  let (title, preview) = (NativeLabel("", lines: 1), NativeLabel("", secondary: true, lines: 2))
  private let icon = NativeIcon(tintColor: .primaryLabel)
  #if os(macOS)
    let button = MacDecisionButton(frame: .zero)
  #else
    let button = UIButton(type: .system)
  #endif
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubviews([icon, title, preview, button])
    preview.lineBreakMode = .byTruncatingTail
    button.identify("harness-queue-start")
    #if os(macOS)
      configureAccessibility(role: .group, isElement: true)
      icon.hideControlCellAccessibility()
      (preview.isSelectable, button.secondary) = (true, true)
      (button.bezelStyle, button.contentTintColor) = (.inline, .controlAccentColor)
      button.onPress = { [weak self] _ in self?.promote() }
    #else
      button.addTarget(self, action: #selector(promote), for: .primaryActionTriggered)
    #endif
  }
  func apply(_ next: Config, start: (@MainActor (String) -> Void)?) {
    self.start = start
    guard config != next else { return }
    config = next
    let font: NativeFont = .systemFont(ofSize: next.size, weight: next.bold ? .semibold : .regular)
    let status =
      next.prompt.isQueued
      ? (next.locale.loc("Queued"), "clock")
      : (next.locale.loc("Submitted"), "paperplane")
    (title.font, preview.font) = (font, font)
    (title.value, preview.value) = (status.0, next.prompt.text)
    title.alignRTL(next.rtl)
    preview.alignRTL(next.rtl)
    let previewID = "harness-queue-prompt-\(next.prompt.id)"
    preview.setToolTip(next.prompt.text)
    preview.identify(previewID)
    icon.show(symbol: status.1, tintColor: .primaryLabel)
    let hasPromo = next.offersPromo && next.prompt.action != nil
    (button.isHidden, button.isEnabled) = (!hasPromo, hasPromo && next.canPromote && next.enabled)
    let btnTitle =
      hasPromo ? PendingSubmission.title(startsAll: next.startsAll, locale: next.locale) : nil
    let hint: String? =
      !hasPromo
      ? nil
      : next.interrupts
        ? String(
          localized: "Interrupt the current response and start this queued message.",
          locale: next.locale)
        : next.locale.loc("Ask the harness to start its queued input now.")
    #if os(macOS)
      preview.cell?.setAccessibilityIdentifier(previewID)
      (button.font, button.toolTip) = (font, hint)
      button.identify("harness-queue-start", title: btnTitle ?? "")
      button.setAccessibilityHelp(hint)
    #else
      button.titleLabel?.font = font
      button.setTitle(btnTitle, for: .normal)
      button.accessibilityHint = hint
      accessibilityElements = hasPromo ? [title, preview, button] : [title, preview]
    #endif
    invalidateMeasurement()
  }
  @objc private func promote() {
    if button.isEnabled, let token = config?.prompt.action { start?(token) }
  }
  func size(at width: CGFloat) -> CGSize {
    width.isFinite && width >= 0
      ? CGSize(width: width, height: placeParts(width: width, apply: false)) : .zero
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { size(at: limit.width ?? 0) }
  override func arrange(in rect: CGRect) { _ = placeParts(width: rect.width, apply: true) }
  private func placeParts(width: CGFloat, apply: Bool) -> CGFloat {
    guard let config else { return 0 }
    let (gap, tiny, symbol) = (Gap.small, Gap.tiny, min(ceil(config.size), width))
    let titleSize = title.contentSizeThatFits()
    let btnSize = button.isHidden ? .zero : button.intrinsicContentSize
    let titleStart = min(width, symbol + Gap.extraSmall)
    let titleW = min(titleSize.width, width - titleStart)
    let (labelW, hasBtn, btnW) = (titleStart + titleW, btnSize.width > 0, min(width, btnSize.width))
    let inline = width >= labelW + gap + 144 + (hasBtn ? gap + btnW : 0)
    let wrapBtn = hasBtn && !inline && labelW + gap + btnW > width
    let topH = max(titleSize.height, wrapBtn ? 0 : btnSize.height, symbol)
    let btnY = wrapBtn ? topH + tiny : (topH - btnSize.height) / 2
    let btnMaxY = btnY + btnSize.height
    let height: CGFloat
    var previewRect: CGRect
    if inline {
      let start = labelW + gap
      let prevW = (hasBtn ? width - btnW - gap : width) - start
      previewRect = CGRect(
        x: start, y: (topH - titleSize.height) / 2, width: prevW, height: titleSize.height)
      height = topH
    } else {
      let font: NativeFont = .systemFont(
        ofSize: config.size, weight: config.bold ? .semibold : .regular)
      let box = CGSize(width: max(1, width), height: titleSize.height * 2)
      let measured = config.prompt.text.boundingRect(
        with: box, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font],
        context: nil)
      let prevH = min(titleSize.height * 2, max(titleSize.height, ceil(measured.height)))
      previewRect = CGRect(x: 0, y: max(topH, btnMaxY) + tiny, width: width, height: prevH)
      height = previewRect.maxY
    }
    guard apply else { return height }
    let rtl = config.rtl
    icon.placeRTL(0, (topH - symbol) / 2, symbol, symbol, in: width, rtl: rtl)
    title.placeRTL(
      titleStart, (topH - titleSize.height) / 2, titleW, titleSize.height, in: width, rtl: rtl)
    let btnX = inline ? width - btnW : (wrapBtn ? 0 : labelW + gap)
    button.placeRTL(btnX, btnY, btnW, btnSize.height, in: width, rtl: rtl)
    preview.placeRTL(
      previewRect.minX, previewRect.minY, previewRect.width, previewRect.height, in: width, rtl: rtl
    )
    return height
  }
}
final class HarnessInputStatusView: NativeLayoutView {
  private struct Snapshot: Equatable {
    let queue: [HarnessQueuedPrompt]
    let scope: String?
    let offersPromo, canPromote, rtl, enabled, bold: Bool
    let size: CGFloat
    let locale: Locale
    var scrolls: Bool { queue.count > 3 }
    func config(for prompt: HarnessQueuedPrompt) -> HarnessInputRowView.Config {
      .init(
        prompt: prompt, startsAll: scope == "all" && queue.count > 1, interrupts: scope == "first",
        offersPromo: offersPromo, canPromote: canPromote, rtl: rtl, enabled: enabled, bold: bold,
        size: size, locale: locale)
    }
  }
  private var snapshot: Snapshot?
  private var start: (@MainActor (String) -> Void)?
  private var (lines, ordered): ([String: HarnessInputRowView], [NativeView]) = ([:], [])
  private var (list, pendingFocus): (NativeListView<Int, String>?, HarnessInputFocus?) = (nil, nil)
  private let measuring = HarnessInputRowView()
  private var (heights, measuredWidth): ([Int: CGFloat], CGFloat?) = ([:], nil)
  private var indexByID: [String: Int] = [:]
  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("harness-input-status")
    configureSemanticGroup()
  }
  func apply(
    _ state: ComposerViewState, start nextStart: (@MainActor (String) -> Void)?,
    in env: NativeViewContext
  ) {
    start = nextStart
    let next = Snapshot(
      queue: state.harnessQueue, scope: state.harnessQueueScope,
      offersPromo: nextStart != nil && !state.isReadOnly,
      canPromote: state.isEditable && !state.startingHarnessQueue, rtl: env.isRightToLeft,
      enabled: env.isEnabled, bold: env.legibilityWeight == .bold,
      size: env.font(.caption1).pointSize, locale: env.locale)
    guard snapshot != next else { return }
    let prev = snapshot
    if let prev, prev.scrolls != next.scrolls { pendingFocus = HarnessInputFocus(in: self) }
    snapshot = next
    let visible = next.scrolls ? [] : next.queue
    let oldLines = lines
    lines.removeAll(keepingCapacity: true)
    var items: [NativeView] = []
    for prompt in visible {
      let key = "harness-queue-prompt-\(prompt.id)"
      let line = oldLines[key] ?? HarnessInputRowView()
      line.apply(next.config(for: prompt)) { [weak self] in self?.start?($0) }
      if oldLines[key] == nil { addSubview(line) }
      lines[key] = line
      items.append(line)
    }
    for (id, line) in oldLines where lines[id] == nil { line.removeFromSuperview() }
    if next.scrolls {
      let table = list ?? makeList()
      let sameRows =
        prev?.scrolls == true && prev?.queue == next.queue && prev?.scope == next.scope
        && prev?.offersPromo == next.offersPromo && prev?.rtl == next.rtl
        && prev?.bold == next.bold && prev?.size == next.size && prev?.locale == next.locale
      if !sameRows { heights.removeAll(keepingCapacity: true) }
      indexByID = Dictionary(
        next.queue.enumerated().map { ($0.element.id, $0.offset) },
        uniquingKeysWith: { first, _ in first })
      table.apply(rows: next.queue.map(\.id))
      if prev?.scrolls == true && !sameRows { table.invalidateRowHeights() }
      items.append(table)
    } else {
      list?.removeFromSuperview()
      list = nil
    }
    if ordered != items {
      ordered = items
      setAccessibleElements(items)
    }
    invalidateMeasurement()
  }
  private func makeList() -> NativeListView<Int, String> {
    let table = NativeListView<Int, String>(style: .plain, scrolls: true, nestedScrolling: true)
    (table.selectionMode, table.highlightStyle, table.showsSeparators) = (.none, .none, false)
    table.makeRow = { _ in HarnessInputRowView() }
    table.configureRow = { [weak self] view, id, _ in
      if let self, let row = view as? HarnessInputRowView, let idx = indexByID[id] {
        configureRow(row, at: idx)
      }
    }
    table.rowHeight = .measured(estimated: 24) { [weak self] id, width in
      guard let self, let idx = indexByID[id] else { return 24 }
      return rowHeight(at: idx, width: width)
    }
    #if os(macOS)
      table.allowsInnerControlFocus = true
      table.scrollView?.scrollerStyle = .overlay
      table.scrollView?.borderType = .noBorder
    #else
      table.tableView.contentInsetAdjustmentBehavior = .never
    #endif
    addSubview(table)
    list = table
    return table
  }
  private func configureRow(_ view: HarnessInputRowView, at idx: Int) {
    guard let snapshot, snapshot.queue.indices.contains(idx) else { return }
    view.apply(snapshot.config(for: snapshot.queue[idx])) { [weak self] in self?.start?($0) }
  }
  private func rowHeight(at idx: Int, width: CGFloat) -> CGFloat {
    if measuredWidth != width {
      measuredWidth = width
      heights.removeAll(keepingCapacity: true)
    }
    if let cached = heights[idx] { return cached }
    configureRow(measuring, at: idx)
    let height = measuring.size(at: width).height + Gap.extraSmall
    heights[idx] = height
    return height
  }
  private func revealReceipt(at idx: Int) -> HarnessInputRowView? {
    guard let list, let queue = snapshot?.queue, queue.indices.contains(idx) else { return nil }
    let id = queue[idx].id
    layoutNow()
    list.reveal(id, position: .nearest)
    #if os(macOS)
      return list.tableView.view(atColumn: 0, row: idx, makeIfNecessary: true)
        as? HarnessInputRowView
    #else
      list.tableView.layoutNow()
      return list.visibleRowView(for: id) as? HarnessInputRowView
    #endif
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? 400
    return width.isFinite && width >= 0
      ? CGSize(width: width, height: arrangeRows(width: width, place: false)) : .zero
  }
  override func arrange(in rect: CGRect) { _ = arrangeRows(width: rect.width, place: true) }
  private func arrangeRows(width: CGFloat, place: Bool) -> CGFloat {
    let inset = min(Gap.medium, width / 2)
    let contentW = width - 2 * inset
    var top: CGFloat = 0
    for (idx, item) in ordered.enumerated() {
      if idx > 0 { top += Gap.extraSmall }
      let height = (item as? HarnessInputRowView)?.size(at: contentW).height ?? 100
      if place { item.place(x: inset, y: top, width: contentW, height: height) }
      top += height
    }
    if place, width > 0, let focus = pendingFocus {
      pendingFocus = nil
      if let line = lines[focus.previewID] {
        focus.restore(to: line)
      } else if let queue = snapshot?.queue,
        let idx = queue.firstIndex(where: { "harness-queue-prompt-\($0.id)" == focus.previewID }),
        let line = revealReceipt(at: idx)
      {
        focus.restore(to: line)
      }
    }
    return top
  }
}
#if os(macOS)
  @MainActor struct HarnessInputFocus {
    let previewID: String
    private let range: NSRange?
    init?(in panel: HarnessInputStatusView) {
      guard let window = unsafe panel.window else { return nil }
      if let button = window.firstResponder as? NSButton,
        let row = unsafe button.superview as? HarnessInputRowView, row.isDescendant(of: panel)
      {
        (previewID, range) = (row.preview.accessibilityIdentifier(), nil)
      } else if let editor = window.firstResponder as? NSTextView,
        let field = editor.delegate as? NSTextField,
        let row = unsafe field.superview as? HarnessInputRowView, field === row.preview,
        row.isDescendant(of: panel)
      {
        (previewID, range) = (field.accessibilityIdentifier(), editor.selectedRange())
      } else {
        return nil
      }
    }
    func restore(to row: HarnessInputRowView) {
      if let range {
        guard unsafe row.window?.makeFirstResponder(row.preview) == true,
          let editor = row.preview.currentEditor() as? NSTextView
        else { return }
        let len = editor.string.utf16.count
        let loc = min(range.location, len)
        editor.setSelectedRange(NSRange(location: loc, length: min(range.length, len - loc)))
      } else if !row.button.isHidden, row.button.isEnabled {
        unsafe row.window?.makeFirstResponder(row.button)
      }
    }
  }
#else
  @MainActor struct HarnessInputFocus {
    private enum Part { case title, preview, button }
    let previewID: String
    private let part: Part
    private let voiceOver: Bool
    init?(in panel: HarnessInputStatusView) {
      let spoken =
        unsafe UIAccessibility.isVoiceOverRunning
        ? UIAccessibility.focusedElement(using: .notificationVoiceOver) as? UIView : nil
      guard let focused = spoken ?? (UIFocusSystem.focusSystem(for: panel)?.focusedItem as? UIView),
        let row = focused.superview as? HarnessInputRowView, row.isDescendant(of: panel),
        let id = row.preview.accessibilityIdentifier
      else { return nil }
      (previewID, voiceOver) = (id, spoken != nil)
      part = focused === row.button ? .button : (focused === row.preview ? .preview : .title)
    }
    func restore(to row: HarnessInputRowView) {
      let target: UIView =
        switch part {
        case .title: row.title
        case .preview: row.preview
        case .button: row.button.isHidden || !row.button.isEnabled ? row.preview : row.button
        }
      if voiceOver {
        unsafe UIAccessibility.post(notification: .layoutChanged, argument: target)
      } else if let system = UIFocusSystem.focusSystem(for: target) {
        system.requestFocusUpdate(to: target)
        system.updateFocusIfNeeded()
      }
    }
  }
#endif
