import CoreGraphics
import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
#else
  import UIKit
#endif

struct HarnessInputStyle: Equatable {
  let locale: Locale
  let rtl: Bool
  let enabled: Bool
  let bold: Bool
  let size: CGFloat

  init(_ values: NativeViewContext) {
    (locale, rtl, enabled, bold, size) = (
      values.locale, values.layoutDirection == .rightToLeft, values.isEnabled,
      values.legibilityWeight == .bold, values.font(.caption1).pointSize
    )
  }

  var font: NativeFont { .systemFont(ofSize: size, weight: bold ? .semibold : .regular) }

  func status(_ value: HarnessInputRows.Status) -> (title: String, symbol: String) {
    switch value {
    case .active: (String(localized: "Active", locale: locale), "play.fill")
    case .queued: (String(localized: "Queued", locale: locale), "clock")
    case .submitted: (String(localized: "Submitted", locale: locale), "paperplane")
    }
  }

  func title(_ promotion: HarnessInputRows.Promotion) -> String {
    PendingSubmission.title(startsAll: promotion.startsAll, locale: locale)
  }

  func hint(_ promotion: HarnessInputRows.Promotion) -> String {
    promotion.interrupts
      ? String(
        localized: "Interrupt the current response and start this queued message.", locale: locale)
      : String(localized: "Ask the harness to start its queued input now.", locale: locale)
  }
}

struct HarnessInputLayout {
  var icon: CGRect
  var title: CGRect
  var preview: CGRect
  var button: CGRect
  let height: CGFloat

  init(
    width: CGFloat, symbolSize: CGFloat, titleSize: CGSize, previewHeight: CGFloat,
    buttonSize: CGSize, rtl: Bool
  ) {
    let (gap, tiny) = (Theme.Spacing.small, Theme.Spacing.tiny)
    let symbol = min(symbolSize, width)
    let titleStart = min(width, symbol + Theme.Spacing.extraSmall)
    let titleWidth = min(titleSize.width, width - titleStart)
    let labelWidth = titleStart + titleWidth
    let (hasButton, buttonWidth) = (buttonSize.width > 0, min(width, buttonSize.width))
    let inline = width >= labelWidth + gap + 144 + (hasButton ? gap + buttonWidth : 0)
    let wrapButton = hasButton && !inline && labelWidth + gap + buttonWidth > width
    let topHeight = max(titleSize.height, wrapButton ? 0 : buttonSize.height, symbol)
    icon = CGRect(x: 0, y: (topHeight - symbol) / 2, width: symbol, height: symbol)
    title = CGRect(
      x: titleStart, y: (topHeight - titleSize.height) / 2, width: titleWidth,
      height: titleSize.height)
    button = CGRect(
      x: inline ? width - buttonWidth : (wrapButton ? 0 : labelWidth + gap),
      y: wrapButton ? topHeight + tiny : (topHeight - buttonSize.height) / 2, width: buttonWidth,
      height: buttonSize.height)
    if inline {
      let start = labelWidth + gap
      preview = CGRect(
        x: start, y: (topHeight - titleSize.height) / 2,
        width: (hasButton ? button.minX - gap : width) - start, height: titleSize.height)
      height = topHeight
    } else {
      preview = CGRect(
        x: 0, y: max(topHeight, button.maxY) + tiny, width: width, height: previewHeight)
      height = preview.maxY
    }
    if rtl {
      (icon.origin.x, title.origin.x, preview.origin.x, button.origin.x) = (
        width - icon.maxX, width - title.maxX, width - preview.maxX, width - button.maxX
      )
    }
  }
}

struct HarnessInputRows: Equatable {
  enum Status { case active, queued, submitted }
  struct Row: Equatable {
    let status: Status
    let text: String
    let previewID: String
    var promotion: Promotion?
  }
  struct Promotion: Equatable {
    let token: String
    let startsAll: Bool
    let interrupts: Bool
    let enabled: Bool
  }

  let active: Row?
  let queue: [HarnessQueuedPrompt]
  private let scope: String?
  private let offersPromotion: Bool
  private let canPromote: Bool

  init(_ state: ComposerViewState, hasStart: Bool) {
    // Active prompt state is highlighted directly on the user message bubble in the transcript.
    active = nil
    (queue, scope, offersPromotion, canPromote) = (
      state.harnessQueue, state.harnessQueueScope, hasStart && !state.isReadOnly,
      state.isEditable && !state.startingHarnessQueue
    )
  }

  var scrollsQueue: Bool { queue.count > 3 }
  enum QueueChange { case unchanged, availability, rows }

  func queueChange(from previous: Self) -> QueueChange {
    guard queue == previous.queue, scope == previous.scope,
      offersPromotion == previous.offersPromotion
    else { return .rows }
    return canPromote == previous.canPromote ? .unchanged : .availability
  }

  func row(for input: HarnessQueuedPrompt) -> Row {
    Row(
      status: input.isQueued ? .queued : .submitted, text: input.text,
      previewID: "harness-queue-prompt-\(input.id)",
      promotion: offersPromotion
        ? input.action.map {
          Promotion(
            token: $0, startsAll: scope == "all" && queue.count > 1,
            interrupts: scope == "first", enabled: canPromote)
        } : nil)
  }
}

final class HarnessInputRowView: NativeLayoutView {
  private var row: HarnessInputRows.Row?
  private var style: HarnessInputStyle?
  private var start: (@MainActor (String) -> Void)?
  private var measured: (width: CGFloat, layout: HarnessInputLayout)?
  let title = NativeLabel("", lines: 1)
  let preview = NativeLabel("", secondary: true, lines: 2)
  private let icon = NativeIcon(tintColor: .primaryLabel)
  #if os(macOS)
    let button = MacDecisionButton(frame: .zero)
  #else
    let button = UIButton(type: .system)
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    for child in [icon, title, preview, button] as [NativeView] { addSubview(child) }
    preview.lineBreakMode = .byTruncatingTail
    button.identify("harness-queue-start")
    #if os(macOS)
      configureAccessibility(role: .group, isElement: true)
      icon.hideControlCellAccessibility()
      (preview.isSelectable, button.secondary, button.bezelStyle, button.contentTintColor) = (
        true, true, .inline, .controlAccentColor
      )
      button.onPress = { [weak self] _ in self?.promote() }
    #else
      button.addTarget(self, action: #selector(promote), for: .primaryActionTriggered)
    #endif
  }

  func apply(
    _ value: HarnessInputRows.Row, style next: HarnessInputStyle,
    start: (@MainActor (String) -> Void)?
  ) {
    self.start = start
    guard row != value || style != next else { return }
    (row, style, measured) = (value, next, nil)
    let (status, font, align): ((title: String, symbol: String), NativeFont, NSTextAlignment) = (
      next.status(value.status), next.font, next.rtl ? .right : .left
    )
    (title.font, preview.font, title.value, preview.value) = (font, font, status.title, value.text)
    title.align(align)
    preview.align(align)
    preview.setToolTip(value.text)
    preview.identify(value.previewID)
    icon.show(symbol: status.symbol, tintColor: .primaryLabel)
    (button.isHidden, button.isEnabled) = (
      value.promotion == nil, value.promotion?.enabled == true && next.enabled
    )
    let hint = value.promotion.map(next.hint)
    #if os(macOS)
      preview.cell?.setAccessibilityIdentifier(value.previewID)
      (button.font, button.toolTip) = (font, hint)
      button.identify("harness-queue-start", title: value.promotion.map(next.title) ?? "")
      button.setAccessibilityHelp(hint)
    #else
      button.titleLabel?.font = font
      button.setTitle(value.promotion.map(next.title), for: .normal)
      button.accessibilityHint = hint
      accessibilityElements = value.promotion == nil ? [title, preview] : [title, preview, button]
    #endif
    invalidateMeasurement()
  }

  @objc private func promote() {
    if button.isEnabled, let promotion = row?.promotion { start?(promotion.token) }
  }

  func size(at width: CGFloat) -> CGSize {
    width.isFinite && width >= 0 ? CGSize(width: width, height: geometry(at: width)?.height ?? 0) : .zero
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { size(at: limit.width ?? 0) }

  private func geometry(at width: CGFloat) -> HarnessInputLayout? {
    if let measured, measured.width == width { return measured.layout }
    guard let row, let style else { return nil }
    let titleSize = title.contentSizeThatFits()
    let bounds = row.text.boundingRect(
      with: CGSize(width: max(1, width), height: titleSize.height * 2),
      options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: style.font],
      context: nil)
    let layout = HarnessInputLayout(
      width: width, symbolSize: ceil(style.size), titleSize: titleSize,
      previewHeight: min(titleSize.height * 2, max(titleSize.height, ceil(bounds.height))),
      buttonSize: button.isHidden ? .zero : button.intrinsicContentSize, rtl: style.rtl)
    measured = (width, layout)
    return layout
  }

  override func arrange(in rect: CGRect) {
    guard let layout = geometry(at: rect.width) else { return }
    icon.place(in: layout.icon)
    title.place(in: layout.title)
    preview.place(in: layout.preview)
    button.place(in: layout.button)
  }
}

struct HarnessInputStatus: NativeControlConfiguration {
  let rows: HarnessInputRows
  let start: (@MainActor (String) -> Void)?

  init(state: ComposerViewState, actions: ComposerExtraActions) {
    rows = HarnessInputRows(state, hasStart: actions.startHarnessQueue != nil)
    start = actions.startHarnessQueue
  }

  var isEmpty: Bool { rows.active == nil && rows.queue.isEmpty }
  typealias Control = HarnessInputStatusView
  typealias Coordinator = Void

  func makeControl(context: Context) -> HarnessInputStatusView { .init(frame: .zero) }
  func refresh(_ view: HarnessInputStatusView, context: Context) {
    view.apply(rows, style: HarnessInputStyle(context.environment), start: start)
  }
  func measure(_ limit: ControlSizeLimit, control: HarnessInputStatusView, context: Context)
    -> CGSize?
  { control.size(at: limit.width ?? 400) }
}

final class HarnessInputStatusView: NativeLayoutView {
  private var rows: HarnessInputRows?
  private var style: HarnessInputStyle?
  private var start: (@MainActor (String) -> Void)?
  private var lines: [String: HarnessInputRowView] = [:]
  private var ordered: [NativeView] = []
  private var queue: HarnessInputQueueView?
  private var pendingFocus: HarnessInputFocus?

  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("harness-input-status")
    configureSemanticGroup()
  }

  func apply(
    _ next: HarnessInputRows, style nextStyle: HarnessInputStyle,
    start: (@MainActor (String) -> Void)?
  ) {
    self.start = start
    guard rows != next || style != nextStyle else { return }
    if let rows, rows.scrollsQueue != next.scrollsQueue {
      let focus = HarnessInputFocus(in: self)
      pendingFocus = focus?.previewID == next.active?.previewID ? nil : focus
    }
    (rows, style) = (next, nextStyle)
    let visible = (next.active.map { [$0] } ?? []) + (next.scrollsQueue ? [] : next.queue.map(next.row(for:)))
    let previous = lines
    lines.removeAll(keepingCapacity: true)
    var items: [NativeView] = []
    for row in visible {
      let line = previous[row.previewID] ?? HarnessInputRowView(frame: .zero)
      line.apply(row, style: nextStyle) { [weak self] in self?.start?($0) }
      if previous[row.previewID] == nil { addSubview(line) }
      lines[row.previewID] = line
      items.append(line)
    }
    for (id, line) in previous where lines[id] == nil { line.removeFromSuperview() }
    if next.scrollsQueue {
      let table = queue ?? HarnessInputQueueView(frame: .zero)
      if queue == nil { addSubview(table) }
      table.apply(next, style: nextStyle) { [weak self] in self?.start?($0) }
      queue = table
      items.append(table)
    } else {
      queue?.removeFromSuperview()
      queue = nil
    }
    if ordered != items {
      ordered = items
      setAccessibleElements(items)
    }
    invalidateMeasurement()
  }

  func size(at width: CGFloat) -> CGSize {
    width.isFinite && width >= 0
      ? CGSize(width: width, height: arrangeRows(width: width, place: false)) : .zero
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { size(at: limit.width ?? 400) }
  override func arrange(in rect: CGRect) { arrangeRows(width: rect.width, place: true) }

  @discardableResult
  private func arrangeRows(width: CGFloat, place: Bool) -> CGFloat {
    let inset = min(Theme.Spacing.medium, width / 2)
    let contentWidth = width - 2 * inset
    var top: CGFloat = 0
    for (index, item) in ordered.enumerated() {
      if index > 0 { top += Theme.Spacing.extraSmall }
      let height = (item as? HarnessInputRowView)?.size(at: contentWidth).height ?? 100
      if place { item.place(x: inset, y: top, width: contentWidth, height: height) }
      top += height
    }
    if place, width > 0, let focus = pendingFocus {
      pendingFocus = nil
      if let line = lines[focus.previewID] {
        focus.restore(to: line)
      } else if let rows, let queue,
        let index = rows.queue.firstIndex(where: { rows.row(for: $0).previewID == focus.previewID }),
        let line = queue.revealReceipt(at: index)
      { focus.restore(to: line) }
    }
    return top
  }
}

final class HarnessInputQueueView: NativeLayoutView {
  let list: NativeListView<Int, String>
  private var rows: HarnessInputRows?
  private var style: HarnessInputStyle?
  private var start: (@MainActor (String) -> Void)?
  private let measuring = HarnessInputRowView(frame: .zero)
  private var heights: [Int: CGFloat] = [:]
  private var measuredWidth: CGFloat?
  private var indexByID: [String: Int] = [:]

  override init(frame: CGRect) {
    let list = NativeListView<Int, String>(style: .plain, scrolls: true, nestedScrolling: true)
    self.list = list
    super.init(frame: frame)
    (list.selectionMode, list.highlightStyle, list.showsSeparators) = (.none, .none, false)
    list.makeRow = { _ in HarnessInputRowView(frame: .zero) }
    list.configureRow = { [weak self] view, id, _ in
      if let self, let row = view as? HarnessInputRowView, let index = indexByID[id] {
        configure(row, at: index)
      }
    }
    list.rowHeight = .measured(estimated: 24) { [weak self] id, width in
      guard let self, let index = indexByID[id] else { return 24 }
      return rowHeight(at: index, width: width)
    }
    #if os(macOS)
      list.allowsInnerControlFocus = true
      list.scrollView?.scrollerStyle = .overlay
      list.scrollView?.borderType = .noBorder
    #else
      list.tableView.contentInsetAdjustmentBehavior = .never
    #endif
    addSubview(list)
  }

  override func arrange(in rect: CGRect) { list.place(in: rect) }

  func apply(
    _ next: HarnessInputRows, style nextStyle: HarnessInputStyle,
    start: (@MainActor (String) -> Void)?
  ) {
    let (first, previous) = (rows == nil, rows)
    let change = previous.flatMap { style == nextStyle ? next.queueChange(from: $0) : nil } ?? .rows
    self.start = start
    (rows, style) = (next, nextStyle)
    guard change != .unchanged else { return }
    if change == .rows { heights.removeAll(keepingCapacity: true) }
    indexByID = Dictionary(
      next.queue.enumerated().map { ($0.element.id, $0.offset) },
      uniquingKeysWith: { first, _ in first })
    list.apply(rows: next.queue.map(\.id))
    if !first && change == .rows { list.invalidateRowHeights() }
  }

  func revealReceipt(at index: Int) -> HarnessInputRowView? {
    guard let queue = rows?.queue, queue.indices.contains(index) else { return nil }
    let id = queue[index].id
    layoutNow()
    list.reveal(id, position: .nearest)
    #if os(macOS)
      return list.tableView.view(atColumn: 0, row: index, makeIfNecessary: true)
        as? HarnessInputRowView
    #else
      list.tableView.layoutNow()
      return list.visibleRowView(for: id) as? HarnessInputRowView
    #endif
  }

  private func configure(_ view: HarnessInputRowView, at index: Int) {
    guard let rows, let style, rows.queue.indices.contains(index) else { return }
    view.apply(rows.row(for: rows.queue[index]), style: style) { [weak self] in self?.start?($0) }
  }

  private func rowHeight(at index: Int, width: CGFloat) -> CGFloat {
    if measuredWidth != width {
      measuredWidth = width
      heights.removeAll(keepingCapacity: true)
    }
    if let height = heights[index] { return height }
    configure(measuring, at: index)
    let height = measuring.size(at: width).height + Theme.Spacing.extraSmall
    heights[index] = height
    return height
  }
}

#if os(macOS)
  @MainActor
  struct HarnessInputFocus {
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
      } else { return nil }
    }

    func restore(to row: HarnessInputRowView) {
      if let range {
        guard unsafe row.window?.makeFirstResponder(row.preview) == true,
          let editor = row.preview.currentEditor() as? NSTextView
        else { return }
        let length = editor.string.utf16.count
        let location = min(range.location, length)
        editor.setSelectedRange(
          NSRange(location: location, length: min(range.length, length - location)))
      } else if !row.button.isHidden, row.button.isEnabled {
        unsafe row.window?.makeFirstResponder(row.button)
      }
    }
  }
#else
  @MainActor
  struct HarnessInputFocus {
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
