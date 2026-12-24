import CoreGraphics
import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
#else
  import UIKit
#endif

/// The inline group and reusable table have different view hierarchies at the fourth receipt.
@MainActor
struct HarnessInputFocus {
  let previewID: String
  #if os(macOS)
    private let range: NSRange?

    init?(in panel: HarnessInputStatusView) {
      guard let window = unsafe panel.window else { return nil }
      if let button = window.firstResponder as? NSButton,
        let row = unsafe button.superview as? HarnessInputRowView, row.isDescendant(of: panel)
      {
        previewID = row.preview.accessibilityIdentifier()
        range = nil
      } else if let editor = window.firstResponder as? NSTextView,
        let field = editor.delegate as? NSTextField,
        let row = unsafe field.superview as? HarnessInputRowView,
        field === row.preview, row.isDescendant(of: panel)
      {
        previewID = field.accessibilityIdentifier()
        range = editor.selectedRange()
      } else {
        return nil
      }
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
  #else
    private enum Part { case title, preview, button }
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
      previewID = id
      voiceOver = spoken != nil
      if focused === row.button {
        part = .button
      } else if focused === row.preview {
        part = .preview
      } else {
        part = .title
      }
    }

    func restore(to row: HarnessInputRowView) {
      let target: UIView
      switch part {
      case .title: target = row.title
      case .preview: target = row.preview
      case .button: target = row.button.isHidden || !row.button.isEnabled ? row.preview : row.button
      }
      if voiceOver {
        unsafe UIAccessibility.post(notification: .layoutChanged, argument: target)
      } else if let system = UIFocusSystem.focusSystem(for: target) {
        system.requestFocusUpdate(to: target)
        system.updateFocusIfNeeded()
      }
    }
  #endif
}

struct HarnessInputStyle: Equatable {
  let locale: Locale
  let rtl: Bool
  let enabled: Bool
  let size: CGFloat
  let bold: Bool

  init(_ values: NativeViewContext) {
    locale = values.locale
    rtl = values.layoutDirection == .rightToLeft
    enabled = values.isEnabled
    bold = values.legibilityWeight == .bold
    #if os(macOS)
      size = NSFont.preferredFont(forTextStyle: .caption1).pointSize
    #else
      let traits = UITraitCollection(
        preferredContentSizeCategory: values.dynamicTypeSize.category)
      size = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits).pointSize
    #endif
  }

  var font: PlatformFont { .systemFont(ofSize: size, weight: bold ? .semibold : .regular) }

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

/// Frames are shared by the inline rows, reusable scrolling rows and their height delegates.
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
    let gap = Theme.Spacing.small
    let tiny = Theme.Spacing.tiny
    let symbol = min(symbolSize, width)
    let titleStart = min(width, symbol + Theme.Spacing.extraSmall)
    let titleWidth = min(titleSize.width, width - titleStart)
    let labelWidth = titleStart + titleWidth
    let hasButton = buttonSize.width > 0
    let buttonWidth = min(width, buttonSize.width)
    let inline = width >= labelWidth + gap + 144 + (hasButton ? gap + buttonWidth : 0)
    let wrapButton = hasButton && !inline && labelWidth + gap + buttonWidth > width
    let topHeight = max(titleSize.height, wrapButton ? 0 : buttonSize.height, symbol)
    icon = CGRect(x: 0, y: (topHeight - symbol) / 2, width: symbol, height: symbol)
    title = CGRect(
      x: titleStart, y: (topHeight - titleSize.height) / 2, width: titleWidth,
      height: titleSize.height)
    let buttonOrigin = CGPoint(
      x: inline ? width - buttonWidth : (wrapButton ? 0 : labelWidth + gap),
      y: wrapButton ? topHeight + tiny : (topHeight - buttonSize.height) / 2)
    button = CGRect(
      origin: buttonOrigin, size: CGSize(width: buttonWidth, height: buttonSize.height))
    if inline {
      let start = labelWidth + gap
      let end = hasButton ? button.minX - gap : width
      preview = CGRect(
        x: start, y: (topHeight - titleSize.height) / 2, width: end - start,
        height: titleSize.height)
      height = topHeight
    } else {
      let top = max(topHeight, button.maxY) + tiny
      preview = CGRect(x: 0, y: top, width: width, height: previewHeight)
      height = preview.maxY
    }
    if rtl {
      icon.origin.x = width - icon.maxX
      title.origin.x = width - title.maxX
      preview.origin.x = width - preview.maxX
      button.origin.x = width - button.maxX
    }
  }
}

/// Receipts from the harness are already in execution order. Each promotion targets its receipt.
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
    active = state.activePrompt.map {
      Row(status: .active, text: $0, previewID: "harness-active-prompt")
    }
    queue = state.harnessQueue
    scope = state.harnessQueueScope
    offersPromotion = hasStart && !state.isReadOnly
    canPromote = state.isEditable && !state.startingHarnessQueue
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

#if os(macOS)
  typealias HarnessInputRowBase = NSView
#else
  typealias HarnessInputRowBase = UIView
#endif

/// Native controls are retained while the composer, receipt, or start callback changes.
final class HarnessInputRowView: HarnessInputRowBase {
  private var row: HarnessInputRows.Row?
  private var style: HarnessInputStyle?
  private var start: (@MainActor (String) -> Void)?
  private var measured: (width: CGFloat, layout: HarnessInputLayout)?
  #if os(macOS)
    let title = NSTextField(labelWithString: "")
    let preview = NSTextField(wrappingLabelWithString: "")
    let button = MacDecisionButton(frame: .zero)
    private let icon = NSImageView()
    override var isFlipped: Bool { true }
  #else
    let title = UILabel()
    let preview = UILabel()
    let button = UIButton(type: .system)
    private let icon = UIImageView()
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    for child in [icon, title, preview, button] as [HarnessInputRowBase] { addSubview(child) }
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      icon.setAccessibilityElement(false)
      icon.cell?.setAccessibilityElement(false)
      icon.contentTintColor = .labelColor
      icon.imageScaling = .scaleProportionallyUpOrDown
      preview.maximumNumberOfLines = 2
      preview.isSelectable = true
      preview.lineBreakMode = .byTruncatingTail
      preview.textColor = .secondaryLabelColor
      button.secondary = true
      button.bezelStyle = .inline
      button.contentTintColor = .controlAccentColor
      button.onPress = { [weak self] _ in self?.promote() }
      button.setAccessibilityIdentifier("harness-queue-start")
    #else
      icon.isAccessibilityElement = false
      icon.contentMode = .scaleAspectFit
      icon.tintColor = .label
      preview.numberOfLines = 2
      preview.textColor = .secondaryLabel
      button.addTarget(self, action: #selector(promote), for: .primaryActionTriggered)
      button.accessibilityIdentifier = "harness-queue-start"
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func apply(
    _ value: HarnessInputRows.Row, style next: HarnessInputStyle,
    start: (@MainActor (String) -> Void)?
  ) {
    self.start = start
    guard row != value || style != next else { return }
    row = value
    style = next
    measured = nil
    let status = next.status(value.status)
    let font = next.font
    let align: NSTextAlignment = next.rtl ? .right : .left
    title.font = font
    preview.font = font
    button.isHidden = value.promotion == nil
    button.isEnabled = value.promotion?.enabled == true && next.enabled
    #if os(macOS)
      title.stringValue = status.title
      title.alignment = align
      preview.alignment = align
      if preview.stringValue != value.text { preview.stringValue = value.text }
      preview.toolTip = value.text
      preview.setAccessibilityIdentifier(value.previewID)
      preview.cell?.setAccessibilityIdentifier(value.previewID)
      icon.image = NSImage(systemSymbolName: status.symbol, accessibilityDescription: nil)
      button.font = font
      button.identify("harness-queue-start", title: value.promotion.map(next.title) ?? "")
      button.toolTip = value.promotion.map(next.hint)
      button.setAccessibilityHelp(button.toolTip)
      needsLayout = true
    #else
      title.textAlignment = align
      title.text = status.title
      preview.textAlignment = align
      preview.text = value.text
      preview.accessibilityIdentifier = value.previewID
      icon.image = UIImage(systemName: status.symbol)
      button.titleLabel?.font = font
      button.setTitle(value.promotion.map(next.title), for: .normal)
      button.accessibilityHint = value.promotion.map(next.hint)
      accessibilityElements = value.promotion == nil ? [title, preview] : [title, preview, button]
      setNeedsLayout()
    #endif
    invalidateIntrinsicContentSize()
  }

  @objc private func promote() {
    guard button.isEnabled, let promotion = row?.promotion else { return }
    start?(promotion.token)
  }

  func size(at width: CGFloat) -> CGSize {
    guard width.isFinite && width >= 0 else { return .zero }
    return CGSize(width: width, height: geometry(at: width)?.height ?? 0)
  }

  private func geometry(at width: CGFloat) -> HarnessInputLayout? {
    if let measured, measured.width == width { return measured.layout }
    guard let row, let style else { return nil }
    let titleSize = title.intrinsicContentSize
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

  private func placeContents() {
    guard let layout = geometry(at: bounds.width) else { return }
    icon.frame = layout.icon
    title.frame = layout.title
    preview.frame = layout.preview
    button.frame = layout.button
  }

  #if os(macOS)
    override func layout() {
      super.layout()
      placeContents()
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      placeContents()
    }
  #endif
}

/// The active input stays above the queue when a longer list scrolls.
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
  {
    control.size(at: limit.width ?? 400)
  }
}

/// Keeps the active line and each inline receipt attached as their text, actions or order change.
final class HarnessInputStatusView: HarnessInputRowBase {
  private var rows: HarnessInputRows?
  private var style: HarnessInputStyle?
  private var start: (@MainActor (String) -> Void)?
  private var lines: [String: HarnessInputRowView] = [:]
  private var ordered: [HarnessInputRowBase] = []
  private var queue: HarnessInputQueueView?
  private var pendingFocus: HarnessInputFocus?

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      setAccessibilityIdentifier("harness-input-status")
    #else
      isAccessibilityElement = false
      accessibilityContainerType = .semanticGroup
      accessibilityIdentifier = "harness-input-status"
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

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
    rows = next
    style = nextStyle

    var visible = next.active.map { [$0] } ?? []
    if !next.scrollsQueue { visible += next.queue.map(next.row(for:)) }
    let previous = lines
    lines.removeAll(keepingCapacity: true)
    var items: [HarnessInputRowBase] = []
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
      #if os(macOS)
        setAccessibilityChildren(items)
      #else
        accessibilityElements = items
      #endif
    }
    invalidateIntrinsicContentSize()
    #if os(macOS)
      needsLayout = true
    #else
      setNeedsLayout()
    #endif
  }

  func size(at width: CGFloat) -> CGSize {
    guard width.isFinite, width >= 0 else { return .zero }
    return CGSize(width: width, height: arrange(width: width, place: false))
  }

  @discardableResult
  private func arrange(width: CGFloat, place: Bool) -> CGFloat {
    let inset = min(Theme.Spacing.medium, width / 2)
    let contentWidth = width - 2 * inset
    var top: CGFloat = 0
    for (index, item) in ordered.enumerated() {
      if index > 0 { top += Theme.Spacing.extraSmall }
      let height = (item as? HarnessInputRowView)?.size(at: contentWidth).height ?? 100
      if place {
        item.frame = CGRect(x: inset, y: top, width: contentWidth, height: height)
      }
      top += height
    }
    if place, width > 0, let focus = pendingFocus {
      pendingFocus = nil
      if let line = lines[focus.previewID] {
        focus.restore(to: line)
      } else if let rows, let queue,
        let index = rows.queue.firstIndex(where: { rows.row(for: $0).previewID == focus.previewID }
        ),
        let line = queue.revealReceipt(at: index)
      {
        focus.restore(to: line)
      }
    }
    return top
  }

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func layout() {
      super.layout()
      arrange(width: bounds.width, place: true)
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      arrange(width: bounds.width, place: true)
    }
  #endif
}

/// Both native tables measure only requested rows and preserve surviving receipt identities.
@MainActor final class HarnessInputQueueContent {
  private(set) var rows: HarnessInputRows?
  private(set) var style: HarnessInputStyle?
  var start: (@MainActor (String) -> Void)?
  private let measuring = HarnessInputRowView(frame: .zero)
  private(set) var heightsChanged = true
  private var heights: [Int: CGFloat] = [:]
  private var measuredWidth: CGFloat?

  func update(
    _ next: HarnessInputRows, style nextStyle: HarnessInputStyle,
    start: (@MainActor (String) -> Void)?
  ) -> CollectionDifference<String>? {
    self.start = start
    let previous = rows
    let change = previous.flatMap { style == nextStyle ? next.queueChange(from: $0) : nil } ?? .rows
    rows = next
    style = nextStyle
    heightsChanged = change == .rows
    switch change {
    case .unchanged: return nil
    case .availability: return CollectionDifference([])
    case .rows:
      heights.removeAll(keepingCapacity: true)
      return next.queue.map(\.id).difference(from: previous?.queue.map(\.id) ?? [])
    }
  }

  func configure(_ view: HarnessInputRowView, at index: Int) {
    guard let rows, let style, rows.queue.indices.contains(index) else { return }
    view.apply(rows.row(for: rows.queue[index]), style: style) { [weak self] token in
      self?.start?(token)
    }
  }

  func height(at index: Int, width: CGFloat) -> CGFloat {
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

final class HarnessInputQueueView: NativeLayoutView {
  let list: NativeListView<Int, String>
  private let content = HarnessInputQueueContent()
  private var indexByID: [String: Int] = [:]

  #if os(macOS)
    var table: NSTableView { list.tableView }
  #else
    var table: UITableView { list.tableView }
  #endif

  override init(frame: CGRect) {
    let list = NativeListView<Int, String>(style: .plain, scrolls: true, nestedScrolling: true)
    self.list = list
    super.init(frame: frame)
    list.selectionMode = .none
    list.highlightStyle = .none
    list.showsSeparators = false
    list.makeRow = { _ in HarnessInputRowView(frame: .zero) }
    list.configureRow = { [weak self] view, id, _ in
      guard let self, let row = view as? HarnessInputRowView, let index = self.indexByID[id] else {
        return
      }
      self.content.configure(row, at: index)
    }
    list.rowHeight = .measured(estimated: 24) { [weak self] id, width in
      guard let self, let index = self.indexByID[id] else { return 24 }
      return self.content.height(at: index, width: width)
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

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func arrange(in rect: CGRect) {
    list.place(in: rect)
  }

  func apply(
    _ rows: HarnessInputRows, style: HarnessInputStyle, start: (@MainActor (String) -> Void)?
  ) {
    let first = content.rows == nil
    guard content.update(rows, style: style, start: start) != nil else { return }
    indexByID = Dictionary(
      rows.queue.enumerated().map { ($0.element.id, $0.offset) },
      uniquingKeysWith: { first, _ in first })
    list.apply(rows: rows.queue.map(\.id))
    if !first && content.heightsChanged { list.invalidateRowHeights() }
  }

  func revealReceipt(at index: Int) -> HarnessInputRowView? {
    guard let queue = content.rows?.queue, queue.indices.contains(index) else { return nil }
    let id = queue[index].id
    #if os(macOS)
      layoutSubtreeIfNeeded()
      list.reveal(id, position: .nearest)
      return list.tableView.view(atColumn: 0, row: index, makeIfNecessary: true)
        as? HarnessInputRowView
    #else
      layoutIfNeeded()
      list.reveal(id, position: .nearest)
      list.tableView.layoutIfNeeded()
      return list.visibleRowView(for: id) as? HarnessInputRowView
    #endif
  }
}
