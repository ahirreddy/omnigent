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

final class TaskHeaderCell: InspectorAutoRow {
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
  override var defaultRowHeight: CGFloat { 1 }

  override init(frame: CGRect) {
    super.init(frame: frame)
    name.truncatesLastLine()
    configureSemanticGroup()
    name.isHeading = true
    for (view, id) in [
      (name, "tasks-plan-name"), (summary, "tasks-summary"), (updated, "tasks-plan-updated"),
      (stopping, "tasks-plan-stopping"), (actions, "tasks-plan-menu"),
    ] as [(NativeView, String)] { view.identify(id) }
    spinner.configureAccessibility(isElement: false)
    progress.configureAccessibility(id: "tasks-progress", role: .group, isElement: true)
    run.onPress = { [weak self] in
      if let self, self.run.isEnabled, let header = self.header {
        self.source?.performRun(header.run)
      }
    }
    graph.onPress = { [weak self] in
      if let self, self.graph.isEnabled, self.header?.showsGraph == true {
        self.source?.openGraph()
      }
    }
    addSubview(summary)
    clock.changed = { [weak self] text in
      guard let self else { return }
      (self.updated.value, self.measuredWidth) = (text ?? "", nil)
      self.invalidateMeasurement()
      if self.bounds.width > 1 { self.measure(width: self.bounds.width) }
    }
    attachmentDidChange = { [weak self] _ in self?.updateActivity() }
  }

  func show(_ source: InspectorTaskList, environment: NativeViewContext, width: CGFloat = 0) {
    self.source = source
    progress.show(source.progress, environment: environment)
    let (next, style, rtl) = (
      source.header, InspectorTaskAppearance(environment, expanded: false, flashed: false),
      environment.layoutDirection == .rightToLeft
    )
    if header != next || style != headerAppearance || rtl != rightToLeft
      || locale != environment.locale || actions.isEnabled != environment.isEnabled
      || progress.isHidden != progress.buttons.isEmpty
    {
      (header, headerAppearance, locale, rightToLeft, measuredWidth) = (
        next, style, environment.locale, rtl, nil
      )
      configure(next, environment: environment)
      updateActivity()
    }
    if width > 1 { measure(width: width) }
  }

  private func configure(_ next: TaskHeaderPresentation, environment: NativeViewContext) {
    (name.font, name.textColor, name.value) = (
      environment.font(.headline), ThemeColor.primary.resolve(in: environment), next.planName ?? ""
    )
    summary.attributedText = next.summary(in: environment)
    let (caption, muted) = (environment.font(.caption1), Theme.secondary.resolve(in: environment))
    for label in [updated, stopping] { (label.font, label.textColor) = (caption, muted) }
    for field in [name, updated, stopping, summary] { field.align(rightToLeft ? .right : .left) }
    configureActions(next, locale: environment.locale)
    for control in [run, graph, actions] as [NativeControl] {
      control.isEnabled = environment.isEnabled
    }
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
    setAccessibleElements(controls.compactMap { $1 && $0 !== spinner ? $0 : nil })
    invalidateMeasurement()
  }

  private func configureActions(_ next: TaskHeaderPresentation, locale: Locale) {
    if next.run == .stop || next.run == .resume {
      let isStop = next.run == .stop
      run.configureIcon(
        id: isStop ? "tasks-plan-stop" : "tasks-plan-continue",
        title: String(localized: isStop ? "Stop" : "Continue", locale: locale),
        symbol: isStop ? "stop.fill" : "play.fill",
        help: String(localized: isStop ? "Stop the plan" : "Continue the plan", locale: locale))
    }
    stopping.value = String(localized: "Stopping\u{2026}", locale: locale)
    stopping.setToolTip(String(localized: "Stopping the plan", locale: locale))
    let graphTitle = String(localized: "View the plan on the graph", locale: locale)
    graph.configureIcon(id: "tasks-plan-graph", title: graphTitle, help: graphTitle)
    let menuLabel = String(localized: "Plan actions", locale: locale)
    actions.show(menuLabel, symbol: "ellipsis", iconOnly: true)
    actions.identify("tasks-plan-menu", label: menuLabel)
    let (saveTitle, reason, plan) = (
      String(localized: "Save as workflow\u{2026}", locale: locale), next.saveDisabledReason,
      next.planName
    )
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
    actions.refreshMenu()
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
    private var isViewVisible: Bool { isAttachedToWindow && !isHiddenOrHasHiddenAncestor }
  #else
    private var isViewVisible: Bool { isAttachedToWindow && !isHidden }
  #endif

  private func updateActivity() {
    let visible = isViewVisible
    clock.update(header?.updatedAt, visible: visible)
    spinner.isSpinning = visible && header?.run == .stopping
  }

  override func rowHeight(for width: CGFloat) -> CGFloat {
    layoutPass(width: width, placing: false)
  }
  override func layoutRow(in rect: CGRect) -> CGFloat {
    layoutPass(width: rect.width, placing: true)
  }
  override func measure(width: CGFloat) {
    guard width > 1, measuredWidth != width else { return }
    measuredWidth = width
    setMeasuredHeight(layoutPass(width: width, placing: true))
  }

  private func layoutPass(width: CGFloat, placing: Bool) -> CGFloat {
    let inset = min(Theme.Spacing.medium, width / 4)
    let available = max(1, width - 2 * inset)
    var top = Theme.Spacing.medium
    if !name.isHidden || !updated.isHidden {
      top =
        placeHeading(top: top, inset: inset, width: available, placing: placing)
        + Theme.Spacing.small
    }
    let summaryH = summary.height(for: available)
    if placing { summary.place(x: inset, y: top, width: available, height: summaryH) }
    top += summaryH
    if !progress.isHidden {
      if placing {
        progress.place(x: inset, y: top + Theme.Spacing.small, width: available, height: 14)
      }
      top += Theme.Spacing.small + 14
    }
    return ceil(top + Theme.Spacing.large)
  }

  private func placeHeading(
    top startTop: CGFloat, inset: CGFloat, width: CGFloat, placing: Bool
  ) -> CGFloat {
    var top = startTop
    let gap = Theme.Spacing.extraSmall
    let buttons = ([run, graph, actions] as [NativeView]).filter { !$0.isHidden }
    let side = min(
      platformValue(mac: 24, ios: Theme.Control.target),
      width / CGFloat(max(1, buttons.count + (stopping.isHidden ? 0 : 2))))
    var trailing = width - side * CGFloat(buttons.count)
    func frame(_ offset: CGFloat, _ span: CGFloat, _ height: CGFloat) -> CGRect {
      directedFrame(
        CGRect(
          x: offset, y: top + max(0, floor((side - height) / 2)), width: span, height: height),
        in: width, inset: inset, rtl: rightToLeft)
    }
    let statusW = stopping.isHidden ? 0 : stopping.lineWidth + 16
    let dateW = updated.isHidden ? 0 : updated.lineWidth + gap
    let free = trailing - statusW - dateW
    let (stackName, stackDate) = (
      !name.isHidden && free < min(100, name.lineWidth) + gap, !updated.isHidden && free < 0
    )
    for (label, stacked) in [(name, stackName), (updated, stackDate)] where stacked {
      let height = label.height(for: width)
      if placing { label.place(x: inset, y: top, width: width, height: height) }
      top += height + gap
    }
    var bottom = top - gap
    func put(_ view: NativeView, _ offset: CGFloat, _ span: CGFloat, _ height: CGFloat) {
      let rect = frame(offset, span, height)
      if placing { view.place(in: rect) }
      bottom = max(bottom, rect.maxY)
    }
    for (index, button) in buttons.enumerated() {
      put(button, trailing + side * CGFloat(index), side, side)
    }
    if !stopping.isHidden {
      let span = min(statusW, trailing)
      trailing -= span
      let (iconW, labelW) = (min(16, span / 2), max(1, span - min(16, span / 2)))
      if placing { spinner.place(in: frame(trailing, min(12, iconW), 12)) }
      put(stopping, trailing + iconW, labelW, stopping.height(for: labelW))
    }
    if !updated.isHidden && !stackDate {
      trailing -= dateW
      let span = max(1, dateW - gap)
      put(updated, trailing, span, updated.height(for: span))
    }
    if !name.isHidden && !stackName {
      let span = max(1, trailing - gap)
      put(name, 0, span, name.height(for: span))
    }
    return bottom
  }
}

// MARK: - TaskRowCell

final class TaskRowCell: InspectorAutoRow {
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
  var open: (String) -> Void = { _ in }
  var toggle: (String) -> Void = { _ in }
  var perform: (String, TaskMenuAction) -> Void = { _, _ in }

  override var defaultRowHeight: CGFloat { 26 }
  override var usesMinimumHeight: Bool { true }
  var cadence: TaskRowClock.Cadence? {
    if runningSince != nil { return .elapsed }
    if case .started = row?.detail { return .relative }
    return nil
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    detail.truncatesLastLine()
    for view in [card, title, detail, timestamp] as [NativeView] {
      view.setInteractionEnabled(false)
    }
    for view in [card, glyph, number, busy] as [NativeView] {
      view.configureAccessibility(isElement: false)
    }
    number.align(.center)
    number.font = .monospacedDigit(size: 11, weight: .medium)
    timestamp.align(.natural)
    showChat.configurePlainPress(target: self, action: #selector(openChat))
    showChat.spokenText = { [weak self] in self?.spokenSummary }
    history.onPress = { [weak self] in if let id = self?.row?.id { self?.toggle(id) } }
    addSubviews([card, glyph, number, busy, title, detail, timestamp, showChat, actions, history])
    configureAccessibility(role: .group, isElement: true)
    attachmentDidChange = { [weak self] _ in self?.updateClockSubscription() }
  }

  private var spokenSummary: String {
    [title, detail, timestamp].filter { !$0.isHidden }.map(\.value).joined(separator: ", ")
  }

  func show(
    _ row: TaskRowState, expanded: Bool, flashed: Bool, hasMarker: Bool,
    environment: NativeViewContext, width: CGFloat = 0
  ) {
    let nextAppearance = InspectorTaskAppearance(environment, expanded: expanded, flashed: flashed)
    guard self.row != row || rowAppearance != nextAppearance || showsMarker != hasMarker else {
      if width > 1 { measure(width: width) }
      return
    }
    (rowAppearance, self.row, showsMarker, measuredWidth) = (nextAppearance, row, hasMarker, nil)
    card.setSurface(
      background: row.tint(flashed: flashed).resolve(in: environment),
      cornerRadius: Theme.Radius.small)
    configureGlyph(row, environment: environment)
    configureText(row, environment: environment, now: .now)
    configureControls(row, expanded: expanded, hasMarker: hasMarker)
    configureAccessibility(id: "tasks-row-\(row.id)", value: row.stateLabel)
    updateClockSubscription()
    if width > 1 { measure(width: width) }
    invalidateMeasurement()
  }

  private func configureGlyph(_ row: TaskRowState, environment: NativeViewContext) {
    let info = row.glyph
    let color = info.tint.resolve(in: environment)
    glyph.show(symbol: info.symbol, tintColor: color)
    (glyph.isHidden, number.isHidden) = (
      info.symbol == nil, info.symbol != nil || row.state == .running
    )
    if !number.isHidden {
      (number.value, number.textColor) = ("\(row.number)", color)
      number.setSurface(border: color, borderWidth: 1, cornerRadius: 9)
    }
    (busy.isSpinning, busy.isHidden) = (row.state == .running, row.state != .running)
  }

  private func configureText(_ row: TaskRowState, environment: NativeViewContext, now: Date) {
    let (caption, secondary) = (
      environment.font(.caption1), Theme.secondary.resolve(in: environment)
    )
    title.value = row.name
    title.font = .systemFont(
      ofSize: environment.font(.callout).pointSize, weight: row.emphasized ? .medium : .regular)
    title.textColor = (row.state == .waiting ? Theme.secondary : ThemeColor.primary).resolve(
      in: environment)
    (detail.font, detail.textColor, detail.isHidden) = (caption, secondary, row.detail == nil)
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
    timestamp.font = .monospacedDigit(size: caption.pointSize)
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
    for field in [title, detail, timestamp] { field.configureAccessibility(isElement: !hasMarker) }
    history.isHidden = row.isNative
    history.configureIcon(
      id: "tasks-row-history-\(row.id)", title: "\(expanded ? "Hide" : "Show") \(row.name) history",
      symbol: expanded ? "chevron.down" : "chevron.forward")
    actions.isHidden = row.menuItem == nil
    let menuLabel = "Actions for \(row.name)"
    actions.show(menuLabel, symbol: "ellipsis", iconOnly: true)
    actions.identify("tasks-row-menu-\(row.id)", label: menuLabel)
    if let item = row.menuItem {
      let (expectedID, expectedKind) = (row.id, item.kind)
      actions.items = { [weak self] in
        [
          NativeMenuItem(
            title: item.title, symbol: TaskStyle.symbol(expectedKind),
            identifier: "tasks-row-\(expectedKind.rawValue)-\(expectedID)"
          ) { [weak self] in
            guard let self, self.row?.id == expectedID, self.row?.menuItem?.kind == expectedKind
            else { return }
            self.perform(expectedID, expectedKind)
          }
        ]
      }
    } else {
      actions.items = { [] }
    }
    actions.refreshMenu()
    let primary: [NativeView] = hasMarker ? [showChat] : [title, detail, timestamp]
    setAccessibleElements((primary + [actions, history]).filter { !$0.isHidden })
  }

  func refreshClock(at now: Date) {
    if let runningSince {
      let value = TaskTimes.duration(now.timeIntervalSince(runningSince))
      if timestamp.value != value {
        timestamp.value = value
        if timestamp.lineWidth > timestampWidth {
          timestampWidth = timestamp.lineWidth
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
  private var buttonWidth: CGFloat { platformValue(mac: 24, ios: 36) }
  private var controlsWidth: CGFloat {
    (actions.isHidden ? 0 : buttonWidth) + (history.isHidden ? 0 : buttonWidth)
  }

  private func layoutPass(width: CGFloat, rect: CGRect?) -> CGFloat {
    guard width > 2 * outerInset else { return defaultRowHeight }
    let columnW = max(1, width - 2 * outerInset - 18 - Theme.Spacing.medium - controlsWidth)
    let timeW = min(timestampWidth, max(0, columnW * 0.45))
    let labelW = max(1, columnW - timeW - (timeW > 0 ? Theme.Spacing.medium : 0))
    let (titleH, detailH, timeH) = (
      title.height(for: labelW), detail.isHidden ? 0 : detail.height(for: labelW),
      timestamp.isHidden ? 0 : timestamp.height(for: max(1, timeW))
    )
    let total = max(
      titleH + (detail.isHidden ? 0 : 1 + detailH), timestamp.isHidden ? 0 : 2 + timeH)
    let rowH = ceil(max(buttonWidth > 24 ? 36 : 20, total) + 2 * Theme.Spacing.extraSmall)
    if let rect {
      let (rtl, top) = (isLayoutRightToLeft, Theme.Spacing.extraSmall)
      func put(
        _ view: NativeView, _ left: CGFloat, _ topY: CGFloat, _ span: CGFloat, _ height: CGFloat
      ) {
        view.placeDirected(
          CGRect(x: left, y: topY, width: span, height: height), in: rect.width, rtl: rtl)
      }
      card.place(in: rect.insetBy(dx: Theme.Spacing.medium, dy: 0))
      let iconFrame = directedFrame(
        CGRect(x: outerInset, y: top + 2, width: 18, height: 18), in: rect.width, rtl: rtl)
      for icon in [glyph, number, busy] as [NativeView] { icon.place(in: iconFrame) }
      let textStart = outerInset + 18 + Theme.Spacing.medium
      put(title, textStart, top, labelW, titleH)
      put(detail, textStart, top + titleH + 1, labelW, detailH)
      put(timestamp, textStart + columnW - timeW, top + 2, timeW, timeH)
      put(showChat, outerInset, 0, max(1, rect.width - 2 * outerInset - controlsWidth), rect.height)
      var trailing = rect.width - outerInset
      let buttonH: CGFloat = buttonWidth > 24 ? 36 : 22
      for button in [history, actions] as [NativeView] where !button.isHidden {
        trailing -= buttonWidth
        put(button, trailing, top, buttonWidth, buttonH)
      }
    }
    return rowH
  }

  override func rowHeight(for width: CGFloat) -> CGFloat { layoutPass(width: width, rect: nil) }
  override func layoutRow(in rect: CGRect) -> CGFloat { layoutPass(width: rect.width, rect: rect) }
  override func measure(width: CGFloat) {
    guard width > 2 * outerInset, measuredWidth != width else { return }
    measuredWidth = width
    setMeasuredHeight(layoutPass(width: width, rect: nil))
  }
  @objc private func openChat() { if let id = row?.id { open(id) } }
}

private final class TaskMarkerButton: ContentButton {
  var spokenText: (() -> String?)?
  #if os(macOS)
    override func accessibilityLabel() -> String? { spokenText?() }
  #else
    override var accessibilityLabel: String? {
      get { spokenText?() }
      set {}
    }
  #endif
}

// MARK: - TaskRowClock & TaskProgressStrip

final class TaskRowClock {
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
    (timer, cadence) = (nil, next)
    if let next { timer = makeMainTimer(interval: next.rawValue) { [weak self] in self?.tick() } }
  }

  private func tick() {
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
      setAccessibleElements(buttons)
      requestLayout()
    }
    var colors: [TaskState: NativeColor] = [:]
    for (index, segment) in segments.enumerated() {
      let color = colors[segment.state] ?? TaskStyle.segment(segment.state).resolve(in: environment)
      colors[segment.state] = color
      buttons[index].show(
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
  fileprivate func perform(_ action: TaskMenuAction, for id: String) {
    source?.perform?(id, action)
  }
}

final class TaskProgressButton: ContentButton {
  fileprivate weak var strip: TaskProgressView?
  private(set) var segment: TaskProgressSegment?
  private var color = NativeColor.clear
  private var prefix = ""
  private var count = 0

  override init(frame: CGRect) {
    super.init(frame: frame)
    configurePlainPress(target: self, action: #selector(openSegment))
    configureAccessibility(role: .button)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(
    _ segment: TaskProgressSegment, prefix: String, count: Int, color: NativeColor, enabled: Bool
  ) {
    let (changed, enabledChanged) = (
      self.segment != segment || self.prefix != prefix || self.count != count, isEnabled != enabled
    )
    if enabledChanged { isEnabled = enabled }
    if changed {
      (self.segment, self.prefix, self.count) = (segment, prefix, count)
      let help = segment.help(count: count)
      configureAccessibility(id: "\(prefix)-\(segment.id)", label: segment.label, help: help)
      setToolTip(help)
    }
    if changed || enabledChanged { syncPlatformMenu() }
    if self.color != color {
      self.color = color
      setNeedsRedraw()
    }
  }

  private func actionMenuItem() -> NativeMenuItem? {
    guard isEnabled, strip?.canPerform == true, let segment, let action = segment.action else {
      return nil
    }
    let (expectedID, expectedAction) = ("\(prefix)-\(segment.id)", action)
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
    private func syncPlatformMenu() {}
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
    private func syncPlatformMenu() { menu = actionMenuItem().map { NativeMenu.makeUIMenu([$0]) } }
    override var isHighlighted: Bool { didSet { setNeedsDisplay() } }
  #endif

  override func draw(_ dirtyRect: CGRect) {
    guard let context = currentDrawingContext() else { return }
    let rect = CGRect(x: 0, y: (bounds.height - 6) / 2, width: bounds.width, height: 6)
    context.fillRoundedRect(rect, radius: 3, color: color.cgColor)
    if isHighlighted {
      context.fillRoundedRect(
        rect, radius: 3, color: NativeColor.primaryLabel.withAlphaComponent(0.12).cgColor)
    }
  }

  @objc private func openSegment() { if let segment { strip?.open(segment.id) } }
}

// MARK: - TaskHistoryDocument

final class TaskHistoryDocument: NativeLayoutView {
  let content = TaskHistoryEventLayout()
  private var rtl = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    makeTransparentDrawing(redraw: true)
    configureSemanticGroup()
  }

  func show(_ entries: [TaskHistoryLine], environment: NativeViewContext) {
    let direction = environment.layoutDirection == .rightToLeft
    guard content.update(entries, environment: environment) || rtl != direction else { return }
    rtl = direction
    invalidateMeasurement()
    setNeedsRedraw()
  }

  func layoutLines(width: CGFloat) -> TaskHistoryEventLayout.Geometry {
    content.geometry(width: width)
  }

  fileprivate func spokenLine(at index: Int) -> String {
    let line = content.lines[index]
    return (line.entry.restarted ? content.restart.string + ", " : "") + line.text.string + ", "
      + line.time.string
  }

  override func draw(_ dirtyRect: CGRect) {
    guard let context = currentDrawingContext() else { return }
    let (geometry, separatorSize, gap) = (
      layoutLines(width: bounds.width), content.restart.size(), Theme.Spacing.small
    )
    for index in geometry.firstVisible(at: dirtyRect.minY)..<content.lines.count {
      let (line, frame) = (content.lines[index], geometry.frames[index])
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
      layoutLines(width: bounds.width).frames.enumerated().map { index, frame in
        let item = NSAccessibilityElement()
        item.setAccessibilityRole(.staticText)
        item.setAccessibilityParent(self)
        item.setAccessibilityLabel(spokenLine(at: index))
        item.setAccessibilityFrameInParentSpace(
          CGRect(
            x: frame.minX, y: bounds.height - frame.maxY, width: frame.width, height: frame.height))
        return item
      }
    }
  #else
    private final class EventElement: UIAccessibilityElement {
      private weak var document: TaskHistoryDocument?
      private let originalIndex: Int
      let id: String
      init(index: Int, id: String, document: TaskHistoryDocument) {
        (originalIndex, self.id, self.document) = (index, id, document)
        super.init(accessibilityContainer: document)
        (isAccessibilityElement, accessibilityTraits) = (true, .staticText)
      }
      var indexInDocument: Int? {
        guard let lines = document?.content.lines else { return nil }
        if lines.indices.contains(originalIndex), lines[originalIndex].entry.id == id {
          return originalIndex
        }
        return lines.firstIndex { $0.entry.id == id }
      }
      override var accessibilityLabel: String? {
        get { indexInDocument.flatMap { document?.spokenLine(at: $0) } }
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

    private var accessible = BoundedCache<Int, EventElement>(limit: 64)
    override func accessibilityElementCount() -> Int { content.lines.count }
    override func accessibilityElement(at index: Int) -> Any? {
      guard content.lines.indices.contains(index) else { return nil }
      let id = content.lines[index].entry.id
      if let element = accessible.cached(index), element.id == id { return element }
      let element = EventElement(index: index, id: id, document: self)
      accessible.store(element, for: index)
      return element
    }
    override func index(ofAccessibilityElement element: Any) -> Int {
      (element as? EventElement)?.indexInDocument ?? NSNotFound
    }
  #endif
}
