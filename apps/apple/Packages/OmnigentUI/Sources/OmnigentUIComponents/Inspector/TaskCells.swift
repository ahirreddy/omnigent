import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias MacTaskHeaderCell = TaskHeaderCell
  typealias MacTaskProgressView = TaskProgressView
#else
  import UIKit
#endif

// MARK: - TaskHeaderCell

/// Plan header with title, relative update time, run/graph/save controls, summary, and progress strip.
final class TaskHeaderCell: NativeLayoutView {
  private let name = NativeLabel(lines: 2)
  private let updated = NativeLabel()
  private let summary = NativeLabel()
  private let stopping = NativeLabel()
  private let spinner = NativeSpinner(size: .mini, spinning: false)
  private let run = NativeButton("", iconOnly: true)
  private let graph = NativeButton(
    "", symbol: "arrow.up.left.and.arrow.down.right", id: "tasks-plan-graph", iconOnly: true)
  private let actions = NativeMenuButton()
  private let progress = TaskProgressView()
  private let clock = TaskHeaderClock()
  private var source: InspectorTaskList?
  private var header: TaskHeaderPresentation?
  private var headerAppearance: InspectorTaskAppearance?
  private var locale: Locale?
  private var rightToLeft = false
  private var measuredWidth: CGFloat?
  private var measuredHeightValue: CGFloat = 1
  #if os(macOS)
    private lazy var measuredHeight = heightAnchor.constraint(equalToConstant: 1)
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      measuredHeight.isActive = true
      name.cell?.truncatesLastVisibleLine = true
    #else
      accessibilityContainerType = .semanticGroup
    #endif
    name.isHeading = true
    name.identify("tasks-plan-name")
    summary.identify("tasks-summary")
    updated.identify("tasks-plan-updated")
    stopping.identify("tasks-plan-stopping")
    spinner.configureAccessibility(isElement: false)
    run.onPress = { [weak self] in
      guard let self, self.run.isEnabled, let header = self.header else { return }
      self.source?.performRun(header.run)
    }
    graph.onPress = { [weak self] in
      guard let self, self.graph.isEnabled, self.header?.showsGraph == true else { return }
      self.source?.openGraph()
    }
    actions.identify("tasks-plan-menu")
    progress.configureAccessibility(id: "tasks-progress", role: .group, isElement: true)
    addSubview(summary)
    clock.changed = { [weak self] text in
      guard let self else { return }
      self.updated.value = text ?? ""
      self.measuredWidth = nil
      self.invalidateMeasurement()
      if self.bounds.width > 1 { self.measure(width: self.bounds.width) }
    }
    attachmentDidChange = { [weak self] _ in self?.updateActivity() }
  }

  func show(_ source: InspectorTaskList, environment: NativeViewContext, width: CGFloat = 0) {
    self.source = source
    progress.show(source.progress, environment: environment)
    let next = source.header
    let style = InspectorTaskAppearance(environment, expanded: false, flashed: false)
    let rtl = environment.layoutDirection == .rightToLeft
    if header != next || style != headerAppearance || rtl != rightToLeft
      || locale != environment.locale
      || actions.isEnabled != environment.isEnabled
      || progress.isHidden != progress.buttons.isEmpty
    {
      header = next
      headerAppearance = style
      locale = environment.locale
      rightToLeft = rtl
      measuredWidth = nil
      configure(next, environment: environment)
      updateActivity()
    }
    if width > 1 { measure(width: width) }
  }

  private func configure(_ next: TaskHeaderPresentation, environment: NativeViewContext) {
    name.font = environment.font(.headline)
    name.textColor = ThemeColor.primary.resolve(in: environment)
    name.value = next.planName ?? ""
    summary.attributedText = next.summary(in: environment)
    for label in [updated, stopping] {
      label.font = environment.font(.caption1)
      label.textColor = Theme.secondary.resolve(in: environment)
    }
    for field in [name, updated, stopping, summary] {
      field.align(rightToLeft ? .right : .left)
    }
    configureActions(next, locale: environment.locale)
    run.isEnabled = environment.isEnabled
    graph.isEnabled = environment.isEnabled
    actions.isEnabled = environment.isEnabled
    let controls: [(NativeView, Bool)] = [
      (name, next.planName != nil), (updated, next.updatedAt != nil),
      (spinner, next.run == .stopping), (stopping, next.run == .stopping),
      (run, next.run == .stop || next.run == .resume), (graph, next.showsGraph),
      (actions, next.showsSave), (summary, true), (progress, !progress.buttons.isEmpty),
    ]
    for (view, present) in controls {
      view.isHidden = !present
      display(view, when: present)
    }
    let accessible = controls.compactMap { $1 && $0 !== spinner ? $0 : nil }
    #if os(macOS)
      setAccessibilityChildren(accessible)
    #else
      accessibilityElements = accessible
    #endif
    invalidateMeasurement()
  }

  private func configureActions(_ next: TaskHeaderPresentation, locale: Locale) {
    if next.run == .stop {
      let title = String(localized: "Stop", locale: locale)
      let help = String(localized: "Stop the plan", locale: locale)
      run.setSymbol("stop.fill")
      run.setTitle(title)
      run.setHelp(help)
      run.configureAccessibility(id: "tasks-plan-stop", label: title, help: help)
    } else if next.run == .resume {
      let title = String(localized: "Continue", locale: locale)
      let help = String(localized: "Continue the plan", locale: locale)
      run.setSymbol("play.fill")
      run.setTitle(title)
      run.setHelp(help)
      run.configureAccessibility(id: "tasks-plan-continue", label: title, help: help)
    }
    stopping.value = String(localized: "Stopping\u{2026}", locale: locale)
    stopping.setToolTip(String(localized: "Stopping the plan", locale: locale))
    let graphTitle = String(localized: "View the plan on the graph", locale: locale)
    graph.setTitle(graphTitle)
    graph.setHelp(graphTitle)
    graph.configureAccessibility(id: "tasks-plan-graph", label: graphTitle, help: graphTitle)

    let menuLabel = String(localized: "Plan actions", locale: locale)
    actions.show(menuLabel, symbol: "ellipsis", iconOnly: true)
    actions.identify("tasks-plan-menu", label: menuLabel)
    let saveTitle = String(localized: "Save as workflow\u{2026}", locale: locale)
    let reason = next.saveDisabledReason
    let plan = next.planName
    actions.items = { [weak self] in
      [
        NativeMenuItem(
          title: saveTitle, symbol: "flowchart", identifier: "tasks-save-workflow",
          isEnabled: reason == nil, help: reason
        ) { [weak self] in
          guard let self, self.actions.isEnabled, self.header?.showsSave == true,
            self.header?.planName == plan, self.header?.saveDisabledReason == nil
          else { return }
          self.source?.saveWorkflow()
        }
      ]
    }
    #if os(macOS)
      if let menu = actions.menu { actions.menuNeedsUpdate(menu) }
    #endif
  }

  #if os(macOS)
    override func viewDidHide() {
      super.viewDidHide()
      updateActivity()
    }

    override func viewDidUnhide() {
      super.viewDidUnhide()
      updateActivity()
    }
  #endif

  private func updateActivity() {
    #if os(macOS)
      let visible = isAttachedToWindow && !isHiddenOrHasHiddenAncestor
    #else
      let visible = isAttachedToWindow && !isHidden
    #endif
    clock.update(header?.updatedAt, visible: visible)
    spinner.isSpinning = visible && header?.run == .stopping
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    guard width > 1 else { return CGSize(width: width, height: measuredHeightValue) }
    return CGSize(width: width, height: layoutPass(width: width, placing: false))
  }

  override func arrange(in rect: CGRect) {
    guard rect.width > 1 else { return }
    _ = layoutPass(width: rect.width, placing: true)
  }

  func measure(width: CGFloat) {
    guard width > 1, measuredWidth != width else { return }
    measuredWidth = width
    let height = layoutPass(width: width, placing: true)
    measuredHeightValue = height
    #if os(macOS)
      if measuredHeight.constant != height { measuredHeight.constant = height }
    #endif
  }

  private func layoutPass(width: CGFloat, placing: Bool) -> CGFloat {
    let inset = min(Theme.Spacing.medium, width / 4)
    let available = max(1, width - 2 * inset)
    var top = Theme.Spacing.medium
    if !name.isHidden || !updated.isHidden {
      top = placeHeading(top: top, inset: inset, width: available, placing: placing)
        + Theme.Spacing.small
    }
    let summaryHeight = summary.height(for: available)
    if placing { summary.place(x: inset, y: top, width: available, height: summaryHeight) }
    top += summaryHeight
    if !progress.isHidden {
      let barTop = top + Theme.Spacing.small
      if placing { progress.place(x: inset, y: barTop, width: available, height: 14) }
      top = barTop + 14
    }
    return ceil(top + Theme.Spacing.large)
  }

  private func placeHeading(
    top startTop: CGFloat, inset: CGFloat, width: CGFloat, placing: Bool
  ) -> CGFloat {
    var top = startTop
    let gap = Theme.Spacing.extraSmall
    let buttons = ([run, graph, actions] as [NativeView]).filter { !$0.isHidden }
    let slots = buttons.count + (stopping.isHidden ? 0 : 2)
    #if os(macOS)
      let target: CGFloat = 24
    #else
      let target: CGFloat = Theme.Control.target
    #endif
    let side = min(target, width / CGFloat(max(1, slots)))
    var trailing = width - side * CGFloat(buttons.count)
    func frame(_ offset: CGFloat, _ span: CGFloat, _ height: CGFloat) -> CGRect {
      CGRect(
        x: inset + (rightToLeft ? width - offset - span : offset),
        y: top + max(0, floor((side - height) / 2)),
        width: span, height: height)
    }
    let statusWidth = stopping.isHidden ? 0 : stopping.lineWidth + 16
    let dateWidth = updated.isHidden ? 0 : updated.lineWidth + gap
    let free = trailing - statusWidth - dateWidth
    let stackName = !name.isHidden && free < min(100, name.lineWidth) + gap
    let stackDate = !updated.isHidden && free < 0
    for (label, stacked) in [(name, stackName), (updated, stackDate)] where stacked {
      let height = label.height(for: width)
      if placing { label.place(x: inset, y: top, width: width, height: height) }
      top += height + gap
    }
    var bottom = top - gap
    for (index, button) in buttons.enumerated() {
      let rect = frame(trailing + side * CGFloat(index), side, side)
      if placing { button.place(in: rect) }
      bottom = max(bottom, rect.maxY)
    }
    if !stopping.isHidden {
      let span = min(statusWidth, trailing)
      trailing -= span
      let iconWidth = min(16, span / 2)
      let spinnerRect = frame(trailing, min(12, iconWidth), 12)
      let labelWidth = max(1, span - iconWidth)
      let stopRect = frame(trailing + iconWidth, labelWidth, stopping.height(for: labelWidth))
      if placing {
        spinner.place(in: spinnerRect)
        stopping.place(in: stopRect)
      }
      bottom = max(bottom, stopRect.maxY)
    }
    if !updated.isHidden && !stackDate {
      trailing -= dateWidth
      let span = max(1, dateWidth - gap)
      let rect = frame(trailing, span, updated.height(for: span))
      if placing { updated.place(in: rect) }
      bottom = max(bottom, rect.maxY)
    }
    if !name.isHidden && !stackName {
      let span = max(1, trailing - gap)
      let rect = frame(0, span, name.height(for: span))
      if placing { name.place(in: rect) }
      bottom = max(bottom, rect.maxY)
    }
    return bottom
  }
}

// MARK: - TaskRowCell

/// Single task row with status glyph/spinner, live elapsed clock, chat jump button, history toggle, and menu.
final class TaskRowCell: NativeLayoutView {
  private let card = NativeView(frame: .zero)
  private let glyph = NativeIcon()
  private let number = NativeLabel(lines: 1)
  private let busy = NativeSpinner(size: .mini, spinning: false)
  private let title = NativeLabel()
  private let detail = NativeLabel(lines: 3)
  private let timestamp = NativeLabel(lines: 1)
  private let showChat = TaskMarkerButton(frame: .zero)
  private let history = NativeButton("", iconOnly: true)
  private let actions = NativeMenuButton()
  private var rowAppearance: InspectorTaskAppearance?
  private var row: TaskRowState?
  private var showsMarker = false
  private var runningSince: Date?
  private var lastDetailRefresh: Date?
  private var timestampWidth: CGFloat = 0
  private var measuredWidth: CGFloat?
  private var measuredHeightValue: CGFloat = 26
  #if os(macOS)
    private lazy var minHeight = heightAnchor.constraint(greaterThanOrEqualToConstant: 26)
  #endif
  var open: (String) -> Void = { _ in }
  var toggle: (String) -> Void = { _ in }
  var perform: (String, TaskMenuAction) -> Void = { _, _ in }

  var cadence: TaskRowClock.Cadence? {
    if runningSince != nil { return .elapsed }
    if case .started = row?.detail { return .relative }
    return nil
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      detail.cell?.truncatesLastVisibleLine = true
      minHeight.isActive = true
    #else
      card.isUserInteractionEnabled = false
      for label in [title, detail, timestamp] { label.isUserInteractionEnabled = false }
    #endif
    number.align(.center)
    number.font = .monospacedDigit(size: 11, weight: .medium)
    timestamp.align(.natural)
    showChat.configure(target: self, action: #selector(openChat))
    showChat.spokenText = { [weak self] in self?.spokenSummary }
    history.onPress = { [weak self] in
      if let id = self?.row?.id { self?.toggle(id) }
    }
    for decorative in [card, glyph, number, busy] {
      decorative.configureAccessibility(isElement: false)
    }
    for child in [card, glyph, number, busy, title, detail, timestamp, showChat, actions, history]
      as [NativeView]
    {
      addSubview(child)
    }
    configureAccessibility(role: .group, isElement: true)
    attachmentDidChange = { [weak self] _ in self?.updateClockSubscription() }
  }

  private var spokenSummary: String {
    [title, detail, timestamp].filter { !$0.isHidden }.map(\.value).joined(separator: ", ")
  }

  func show(
    _ row: TaskRowState, expanded: Bool, flashed: Bool, hasMarker: Bool? = nil,
    environment: NativeViewContext, width: CGFloat = 0
  ) {
    let nextMarker = hasMarker ?? (row.markerRowID != nil)
    let nextAppearance = InspectorTaskAppearance(environment, expanded: expanded, flashed: flashed)
    guard self.row != row || rowAppearance != nextAppearance || showsMarker != nextMarker else {
      if width > 1 { measure(width: width) }
      return
    }
    rowAppearance = nextAppearance
    self.row = row
    showsMarker = nextMarker
    measuredWidth = nil
    card.setSurface(
      background: row.tint(flashed: flashed).resolve(in: environment),
      cornerRadius: Theme.Radius.small)
    configureGlyph(row, environment: environment)
    configureText(row, environment: environment, now: .now)
    configureControls(row, expanded: expanded, hasMarker: nextMarker)
    configureAccessibility(id: "tasks-row-\(row.id)", value: row.stateLabel)
    updateClockSubscription()
    if width > 1 { measure(width: width) }
    invalidateMeasurement()
  }

  private func configureGlyph(_ row: TaskRowState, environment: NativeViewContext) {
    let info = row.glyph
    let color = info.tint.resolve(in: environment)
    glyph.show(symbol: info.symbol, tintColor: color)
    glyph.isHidden = info.symbol == nil
    number.isHidden = info.symbol != nil || row.state == .running
    if !number.isHidden {
      number.value = "\(row.number)"
      number.textColor = color
      number.setSurface(border: color, borderWidth: 1, cornerRadius: 9)
    }
    busy.isSpinning = row.state == .running
    busy.isHidden = !busy.isSpinning
  }

  private func configureText(_ row: TaskRowState, environment: NativeViewContext, now: Date) {
    let calloutSize = environment.font(.callout).pointSize
    title.value = row.name
    title.font = .systemFont(ofSize: calloutSize, weight: row.emphasized ? .medium : .regular)
    title.textColor = (row.state == .waiting ? Theme.secondary : ThemeColor.primary).resolve(
      in: environment)
    let caption = environment.font(.caption1)
    let secondary = Theme.secondary.resolve(in: environment)
    detail.font = caption
    detail.textColor = secondary
    detail.isHidden = row.detail == nil
    if let words = row.detail?.words(at: now) {
      let text = NSMutableAttributedString()
      if let lead = words.lead {
        text.append(
          NSAttributedString(
            string: lead,
            attributes: [
              .font: NativeFont.systemFont(ofSize: caption.pointSize, weight: .medium),
              .foregroundColor: words.tint.map { $0.resolve(in: environment) } ?? secondary,
            ]))
      }
      text.append(
        NSAttributedString(
          string: words.rest, attributes: [.font: caption, .foregroundColor: secondary]))
      if detail.attributedText != text { detail.attributedText = text }
    }
    lastDetailRefresh = now
    timestamp.font = .monospacedDigit(size: caption.pointSize, weight: .regular)
    timestamp.textColor =
      row.state == .running ? ThemeColor.controlTint.resolve(in: environment) : secondary
    runningSince = row.endedDate == nil ? row.runningSince : nil
    if let ended = row.endedDate {
      timestamp.value = TaskTimes.stamp(ended, now: now)
      timestamp.setToolTip(ended.formatted(date: .abbreviated, time: .shortened))
    } else if let runningSince {
      timestamp.value = TaskTimes.duration(now.timeIntervalSince(runningSince))
      timestamp.setToolTip(
        "Started \(runningSince.formatted(date: .abbreviated, time: .shortened))")
    } else {
      timestamp.value = ""
      timestamp.setToolTip(nil)
    }
    timestamp.isHidden = timestamp.value.isEmpty
    timestampWidth = timestamp.isHidden ? 0 : timestamp.lineWidth
    if runningSince != nil, let font = timestamp.font {
      let reserve = NSAttributedString(string: "59m 59s", attributes: [.font: font]).size().width
      timestampWidth = max(timestampWidth, ceil(reserve) + 4)
    }
  }

  private func configureControls(_ row: TaskRowState, expanded: Bool, hasMarker: Bool) {
    showChat.isHidden = !hasMarker
    showChat.setToolTip("Show in the chat")
    showChat.configureAccessibility(
      id: "tasks-row-show-\(row.id)", label: spokenSummary, help: "Show in the chat")
    for field in [title, detail, timestamp] {
      field.configureAccessibility(isElement: !hasMarker)
    }
    history.isHidden = row.isNative
    history.setSymbol(expanded ? "chevron.down" : "chevron.forward")
    let historyLabel = "\(expanded ? "Hide" : "Show") \(row.name) history"
    history.setTitle(historyLabel)
    history.configureAccessibility(id: "tasks-row-history-\(row.id)", label: historyLabel)
    actions.isHidden = row.menuItem == nil
    let menuLabel = "Actions for \(row.name)"
    actions.show(menuLabel, symbol: "ellipsis", iconOnly: true)
    actions.identify("tasks-row-menu-\(row.id)", label: menuLabel)
    if let item = row.menuItem {
      let expectedID = row.id
      let expectedKind = item.kind
      actions.items = { [weak self] in
        [
          NativeMenuItem(
            title: item.title, symbol: TaskStyle.symbol(expectedKind),
            identifier: "tasks-row-\(expectedKind.rawValue)-\(expectedID)"
          ) { [weak self] in
            guard let self, self.row?.id == expectedID,
              self.row?.menuItem?.kind == expectedKind
            else { return }
            self.perform(expectedID, expectedKind)
          }
        ]
      }
    } else {
      actions.items = { [] }
    }
    #if os(macOS)
      if let menu = actions.menu { actions.menuNeedsUpdate(menu) }
    #endif
    #if os(iOS)
      let primary: [NativeView] = hasMarker ? [showChat] : [title, detail, timestamp]
      accessibilityElements = (primary + [actions, history]).filter { !$0.isHidden }
    #endif
  }

  func refreshClock(at now: Date) {
    if let runningSince {
      let value = TaskTimes.duration(now.timeIntervalSince(runningSince))
      if timestamp.value != value {
        timestamp.value = value
        let width = timestamp.lineWidth
        if width > timestampWidth {
          timestampWidth = width
          invalidateMeasurement()
        }
      }
    }
    if case .started = row?.detail, abs(lastDetailRefresh?.timeIntervalSince(now) ?? 30) >= 30 {
      let next = row?.detail?.words(at: now).rest ?? ""
      lastDetailRefresh = now
      if detail.value != next {
        detail.value = next
        invalidateMeasurement()
      }
    }
  }

  private func updateClockSubscription() {
    TaskRowClock.shared.set(self, active: isAttachedToWindow && cadence != nil)
  }

  private var outerInset: CGFloat { Theme.Spacing.medium + Theme.Spacing.extraSmall }
  private var buttonWidth: CGFloat {
    #if os(macOS)
      24
    #else
      36
    #endif
  }
  private var controlsWidth: CGFloat {
    (actions.isHidden ? 0 : buttonWidth) + (history.isHidden ? 0 : buttonWidth)
  }

  private func textColumnWidth(for width: CGFloat) -> CGFloat {
    max(1, width - 2 * outerInset - 18 - Theme.Spacing.medium - controlsWidth)
  }

  private func textMetrics(for columnWidth: CGFloat) -> (
    labelWidth: CGFloat, timeWidth: CGFloat, titleH: CGFloat, detailH: CGFloat, timeH: CGFloat,
    totalH: CGFloat
  ) {
    let timeW = min(timestampWidth, max(0, columnWidth * 0.45))
    let labelW = max(1, columnWidth - timeW - (timeW > 0 ? Theme.Spacing.medium : 0))
    let titleH = title.height(for: labelW)
    let detailH = detail.isHidden ? 0 : detail.height(for: labelW)
    let timeH = timestamp.isHidden ? 0 : timestamp.height(for: max(1, timeW))
    let total = max(titleH + (detail.isHidden ? 0 : 1 + detailH), timestamp.isHidden ? 0 : 2 + timeH)
    return (labelW, timeW, titleH, detailH, timeH, total)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    guard width > 2 * outerInset else { return CGSize(width: width, height: measuredHeightValue) }
    let metrics = textMetrics(for: textColumnWidth(for: width))
    let minContent: CGFloat = buttonWidth > 24 ? 36 : 20
    let height = ceil(max(minContent, metrics.totalH) + 2 * Theme.Spacing.extraSmall)
    return CGSize(width: width, height: height)
  }

  func measure(width: CGFloat) {
    guard width > 2 * outerInset, measuredWidth != width else { return }
    measuredWidth = width
    let height = preferredSize(in: .init(width: width)).height
    measuredHeightValue = height
    #if os(macOS)
      if minHeight.constant != height { minHeight.constant = height }
    #endif
  }

  override func arrange(in rect: CGRect) {
    guard rect.width > 2 * outerInset else { return }
    let rtl = isLayoutRightToLeft
    func frame(_ offset: CGFloat, _ span: CGFloat, _ height: CGFloat, top: CGFloat) -> CGRect {
      CGRect(x: rtl ? rect.width - offset - span : offset, y: top, width: span, height: height)
    }
    card.place(in: rect.insetBy(dx: Theme.Spacing.medium, dy: 0))
    let top = Theme.Spacing.extraSmall
    let iconFrame = frame(outerInset, 18, 18, top: top + 2)
    glyph.place(in: iconFrame)
    number.place(in: iconFrame)
    busy.place(in: iconFrame)
    let textStart = outerInset + 18 + Theme.Spacing.medium
    let columnW = textColumnWidth(for: rect.width)
    let metrics = textMetrics(for: columnW)
    title.place(in: frame(textStart, metrics.labelWidth, metrics.titleH, top: top))
    detail.place(
      in: frame(textStart, metrics.labelWidth, metrics.detailH, top: top + metrics.titleH + 1))
    timestamp.place(
      in: frame(textStart + columnW - metrics.timeWidth, metrics.timeWidth, metrics.timeH, top: top + 2))
    showChat.place(
      in: frame(outerInset, max(1, rect.width - 2 * outerInset - controlsWidth), rect.height, top: 0))
    var trailing = rect.width - outerInset
    let buttonHeight: CGFloat = buttonWidth > 24 ? 36 : 22
    for button in [history, actions] as [NativeView] where !button.isHidden {
      trailing -= buttonWidth
      button.place(in: frame(trailing, buttonWidth, buttonHeight, top: top))
    }
  }

  @objc private func openChat() { if let id = row?.id { open(id) } }
}

private final class TaskMarkerButton: ContentButton {
  var spokenText: (() -> String?)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      title = ""
      isBordered = false
    #else
      backgroundColor = .clear
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func configure(target: AnyObject, action: Selector) {
    #if os(macOS)
      self.target = target
      self.action = action
    #else
      addTarget(target, action: action, for: .primaryActionTriggered)
    #endif
  }

  #if os(macOS)
    override func accessibilityLabel() -> String? { spokenText?() }
  #else
    override var accessibilityLabel: String? {
      get { spokenText?() }
      set {}
    }
  #endif
}

// MARK: - TaskRowClock

/// Visible task rows share one timer across macOS and iOS.
final class TaskRowClock: NSObject {
  enum Cadence: TimeInterval {
    case elapsed = 1
    case relative = 30
  }

  static let shared = TaskRowClock()
  private let elapsed = NSHashTable<TaskRowCell>.weakObjects()
  private let relative = NSHashTable<TaskRowCell>.weakObjects()
  private var timer: Timer?
  private(set) var cadence: Cadence?

  func set(_ row: TaskRowCell, active: Bool) {
    let wanted = active ? row.cadence : nil
    if wanted == .elapsed { elapsed.add(row) } else { elapsed.remove(row) }
    if wanted == .relative { relative.add(row) } else { relative.remove(row) }
    schedule()
  }

  private func schedule() {
    let next: Cadence? =
      elapsed.anyObject != nil ? .elapsed : (relative.anyObject != nil ? .relative : nil)
    guard next != cadence else { return }
    timer?.invalidate()
    timer = nil
    cadence = next
    guard let next else { return }
    let timer = Timer(
      timeInterval: next.rawValue, target: self, selector: #selector(tick),
      userInfo: nil, repeats: true)
    timer.tolerance = next.rawValue * 0.1
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  @objc private func tick() {
    let now = Date.now
    for group in [elapsed, relative] {
      for row in group.allObjects where row.isAttachedToWindow && !row.isHidden {
        #if os(macOS)
          guard !row.isHiddenOrHasHiddenAncestor, !row.visibleRect.isEmpty else { continue }
        #endif
        row.refreshClock(at: now)
      }
    }
    schedule()
  }
}

// MARK: - TaskProgressStrip

struct TaskProgressStripControl: NativeControlConfiguration {
  let source: TaskProgressStrip

  typealias Coordinator = Void
  typealias Control = TaskProgressView
  func makeControl(context: Context) -> TaskProgressView { TaskProgressView() }
  func refresh(_ view: TaskProgressView, context: Context) {
    view.show(source, environment: context.environment)
  }
}

final class TaskProgressView: NativeLayoutView {
  private(set) var buttons: [TaskProgressButton] = []
  private var source: TaskProgressStrip?
  private var rtl = false

  func show(_ next: TaskProgressStrip, environment: NativeViewContext) {
    source = next
    let direction = environment.layoutDirection == .rightToLeft
    if direction != rtl {
      rtl = direction
      requestLayout()
    }
    let segments = next.segments
    if !buttons.elementsEqual(segments, by: { $0.segment?.id == $1.id }) {
      var available: [String: TaskProgressButton] = [:]
      for button in buttons {
        if let id = button.segment?.id {
          available.updateValue(button, forKey: id)?.removeFromSuperview()
        }
      }
      buttons = segments.map { segment in
        if let button = available.removeValue(forKey: segment.id) { return button }
        let button = TaskProgressButton(frame: .zero)
        button.strip = self
        addSubview(button)
        return button
      }
      for button in available.values { button.removeFromSuperview() }
      #if os(macOS)
        setAccessibilityChildren(buttons)
      #else
        accessibilityElements = buttons
      #endif
      requestLayout()
    }
    var colors: [TaskState: NativeColor] = [:]
    for (index, segment) in segments.enumerated() {
      let color = colors[segment.state] ?? TaskStyle.segment(segment.state).resolve(in: environment)
      colors[segment.state] = color
      let button = buttons[index]
      button.show(
        segment, prefix: next.prefix, count: segments.count, color: color,
        enabled: environment.isEnabled)
    }
  }

  override func arrange(in rect: CGRect) {
    guard let source else { return }
    for (index, button) in buttons.enumerated() {
      button.place(in: source.frame(at: index, in: rect, rightToLeft: rtl))
    }
  }

  fileprivate func open(_ id: String) { source?.open(id) }
  fileprivate var canPerform: Bool { source?.perform != nil }
  fileprivate func perform(_ action: TaskMenuAction, for id: String) { source?.perform?(id, action) }
}

final class TaskProgressButton: ContentButton {
  fileprivate weak var strip: TaskProgressView?
  private(set) var segment: TaskProgressSegment?
  private var color = NativeColor.clear
  private var prefix = ""
  private var count = 0

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      title = ""
      isBordered = false
      target = self
      action = #selector(openSegment)
    #else
      addTarget(self, action: #selector(openSegment), for: .primaryActionTriggered)
    #endif
    configureAccessibility(role: .button)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(
    _ segment: TaskProgressSegment, prefix: String, count: Int, color: NativeColor, enabled: Bool
  ) {
    let changed = self.segment != segment || self.prefix != prefix || self.count != count
    let enabledChanged = isEnabled != enabled
    if enabledChanged { isEnabled = enabled }
    if changed {
      self.segment = segment
      self.prefix = prefix
      self.count = count
      let identifier = "\(prefix)-\(segment.id)"
      let help = segment.help(count: count)
      configureAccessibility(id: identifier, label: segment.label, help: help)
      setToolTip(help)
    }
    #if os(iOS)
      if changed || enabledChanged {
        menu = actionMenuItem().map { NativeMenu.makeUIMenu([$0]) }
      }
    #endif
    if self.color != color {
      self.color = color
      setNeedsRedraw()
    }
  }

  private func actionMenuItem() -> NativeMenuItem? {
    guard isEnabled, strip?.canPerform == true, let segment, let action = segment.action else {
      return nil
    }
    let expectedID = "\(prefix)-\(segment.id)"
    let expectedAction = action
    return NativeMenuItem(
      title: action.title, symbol: TaskStyle.symbol(action.kind), identifier: action.kind.rawValue
    ) { [weak self] in
      guard let self, self.isEnabled, self.strip?.canPerform == true,
        let current = self.segment, "\(self.prefix)-\(current.id)" == expectedID,
        current.action == expectedAction
      else { return }
      self.strip?.perform(expectedAction.kind, for: current.id)
    }
  }

  #if os(macOS)
    override var acceptsFirstResponder: Bool { isEnabled }

    override func keyDown(with event: NSEvent) {
      if isEnabled, event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
        event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76
      {
        openSegment()
        return
      }
      super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      actionMenuItem().map { NativeMenu.makeNSMenu([$0]) }
    }
  #else
    override var isHighlighted: Bool { didSet { setNeedsDisplay() } }
  #endif

  override func draw(_ dirtyRect: CGRect) {
    #if os(macOS)
      guard let context = NSGraphicsContext.current?.cgContext else { return }
    #else
      guard let context = UIGraphicsGetCurrentContext() else { return }
    #endif
    let rect = CGRect(x: 0, y: (bounds.height - 6) / 2, width: bounds.width, height: 6)
    let radius = min(3, rect.width / 2)
    let path = unsafe CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: 3, transform: nil)
    context.addPath(path)
    context.setFillColor(color.cgColor)
    context.fillPath()
    if isHighlighted {
      context.addPath(path)
      context.setFillColor(NativeColor.primaryLabel.withAlphaComponent(0.12).cgColor)
      context.fillPath()
    }
  }

  @objc private func openSegment() {
    if let segment { strip?.open(segment.id) }
  }
}

// MARK: - TaskHistoryDocument

/// Draws a task's status-transition timeline over `CGContext` on both macOS and iOS.
final class TaskHistoryDocument: NativeLayoutView {
  let content = TaskHistoryEventLayout()
  private var rtl = false
  #if os(iOS)
    private var accessible = BoundedCache<Int, TaskHistoryEventElement>(limit: 64)
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(iOS)
      isOpaque = false
      contentMode = .redraw
    #endif
  }

  func show(_ entries: [TaskHistoryLine], environment: NativeViewContext) {
    let direction = environment.layoutDirection == .rightToLeft
    guard content.update(entries, environment: environment) || rtl != direction else { return }
    rtl = direction
    #if os(macOS)
      configureAccessibility(role: .group, isElement: true)
    #endif
    invalidateMeasurement()
    setNeedsRedraw()
  }

  func layoutLines(width: CGFloat) -> TaskHistoryEventLayout.Geometry {
    content.geometry(width: width)
  }

  override func draw(_ dirtyRect: CGRect) {
    #if os(macOS)
      guard let context = NSGraphicsContext.current?.cgContext else { return }
    #else
      guard let context = UIGraphicsGetCurrentContext() else { return }
    #endif
    let geometry = layoutLines(width: bounds.width)
    let separatorSize = content.restart.size()
    let gap = Theme.Spacing.small
    for index in geometry.firstVisible(at: dirtyRect.minY)..<content.lines.count {
      let line = content.lines[index]
      let frame = geometry.frames[index]
      if line.entry.restarted {
        let separator = CGRect(
          x: 0, y: frame.minY - gap - ceil(separatorSize.height),
          width: bounds.width, height: ceil(separatorSize.height))
        if separator.intersects(dirtyRect) {
          let title = CGRect(
            x: max(0, (separator.width - separatorSize.width) / 2), y: separator.minY,
            width: min(separator.width, ceil(separatorSize.width)), height: separator.height)
          context.setFillColor(NativeColor.separator.cgColor)
          context.fill(
            CGRect(x: 0, y: floor(title.midY), width: max(0, title.minX - gap), height: 1))
          context.fill(
            CGRect(
              x: title.maxX + gap, y: floor(title.midY),
              width: max(0, bounds.width - title.maxX - gap), height: 1))
          content.restart.draw(in: title)
        }
      }
      if frame.maxY <= dirtyRect.minY { continue }
      if frame.minY >= dirtyRect.maxY { break }
      let columns = content.columns(for: line, in: frame, rtl: rtl)
      context.setFillColor(line.tint.cgColor)
      context.fillEllipse(in: columns.dot)
      line.text.draw(
        with: columns.label, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
      line.time.draw(in: columns.time)
    }
  }

  #if os(macOS)
    override func accessibilityChildren() -> [Any] {
      let geometry = layoutLines(width: bounds.width)
      return zip(content.lines, geometry.frames).map { line, frame in
        let item = NSAccessibilityElement()
        item.setAccessibilityRole(.staticText)
        item.setAccessibilityParent(self)
        let text = (line.entry.restarted ? content.restart.string + ", " : "") + line.text.string
        item.setAccessibilityLabel(text + ", " + line.time.string)
        item.setAccessibilityFrameInParentSpace(
          CGRect(
            x: frame.minX, y: bounds.height - frame.maxY, width: frame.width, height: frame.height))
        return item
      }
    }
  #else
    override func accessibilityElementCount() -> Int { content.lines.count }

    override func accessibilityElement(at index: Int) -> Any? {
      guard content.lines.indices.contains(index) else { return nil }
      let id = content.lines[index].entry.id
      if let element = accessible.cached(index), element.id == id { return element }
      let element = TaskHistoryEventElement(index: index, id: id, document: self)
      accessible.store(element, for: index)
      return element
    }

    override func index(ofAccessibilityElement element: Any) -> Int {
      (element as? TaskHistoryEventElement)?.indexInDocument ?? NSNotFound
    }
  #endif
}

#if os(iOS)
  final class TaskHistoryEventElement: UIAccessibilityElement {
    private weak var document: TaskHistoryDocument?
    private let originalIndex: Int
    let id: String

    init(index: Int, id: String, document: TaskHistoryDocument) {
      originalIndex = index
      self.id = id
      self.document = document
      super.init(accessibilityContainer: document)
      isAccessibilityElement = true
      accessibilityTraits = .staticText
    }

    var indexInDocument: Int? {
      guard let lines = document?.content.lines else { return nil }
      if lines.indices.contains(originalIndex), lines[originalIndex].entry.id == id {
        return originalIndex
      }
      return lines.firstIndex { $0.entry.id == id }
    }

    override var accessibilityLabel: String? {
      get {
        guard let content = document?.content, let index = indexInDocument else { return nil }
        let line = content.lines[index]
        return (line.entry.restarted ? content.restart.string + ", " : "") + line.text.string + ", "
          + line.time.string
      }
      set { super.accessibilityLabel = newValue }
    }

    override var accessibilityFrameInContainerSpace: CGRect {
      get {
        guard let document, let index = indexInDocument else { return .zero }
        return document.content.geometry(width: document.bounds.width).frames[index]
      }
      set { super.accessibilityFrameInContainerSpace = newValue }
    }
  }
#endif
