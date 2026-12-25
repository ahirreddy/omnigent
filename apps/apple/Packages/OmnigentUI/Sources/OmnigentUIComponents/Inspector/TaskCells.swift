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
final class TaskHeaderCell: InspectorAutoRow {
  private let (name, updated) = (NativeLabel(lines: 2), NativeLabel())
  private let (summary, stopping) = (NativeLabel(), NativeLabel())
  private let spinner = NativeSpinner(size: .mini, spinning: false)
  private let run = NativeButton("", iconOnly: true)
  private let graph = NativeButton(
    "", symbol: "arrow.up.left.and.arrow.down.right", id: "tasks-plan-graph", iconOnly: true)
  private let actions = NativeMenuButton()
  private let (progress, clock) = (TaskProgressView(), TaskHeaderClock())
  private var (source, header): (InspectorTaskList?, TaskHeaderPresentation?) = (nil, nil)
  private var (renderKey, measuredWidth): (InspectorRenderKey?, CGFloat?) = (nil, nil)
  private var rightToLeft: Bool { renderKey?.direction == .rightToLeft }
  override var defaultRowHeight: CGFloat { 1 }
  override init(frame: CGRect) {
    super.init(frame: frame)
    name.truncatesLastLine()
    configureSemanticGroup()
    name.isHeading = true
    for (view, id): (NativeView, String) in [
      (name, "tasks-plan-name"), (summary, "tasks-summary"), (updated, "tasks-plan-updated"),
      (stopping, "tasks-plan-stopping"), (actions, "tasks-plan-menu"),
    ] { view.identify(id) }
    spinner.configureAccessibility(isElement: false)
    progress.configureAccessibility(id: "tasks-progress", role: .group, isElement: true)
    run.onPress = { [weak self] in
      if let self, run.isEnabled, let header { source?.performRun(header.run) }
    }
    graph.onPress = { [weak self] in
      if let self, graph.isEnabled, header?.showsGraph == true { source?.openGraph() }
    }
    addSubview(summary)
    clock.changed = { [weak self] text in
      guard let self else { return }
      (updated.value, measuredWidth) = (text ?? "", nil)
      invalidateMeasurement()
      if bounds.width > 1 { measure(width: bounds.width) }
    }
    attachmentDidChange = { [weak self] _ in self?.updateActivity() }
  }
  func show(_ source: InspectorTaskList, environment: NativeViewContext, width: CGFloat = 0) {
    self.source = source
    progress.show(source.progress, environment: environment)
    let (next, style) = (source.header, InspectorRenderKey(environment))
    if header != next || style != renderKey || actions.isEnabled != environment.isEnabled
      || progress.isHidden != progress.buttons.isEmpty
    {
      (header, renderKey, measuredWidth) = (next, style, nil)
      configure(next, environment: environment)
      updateActivity()
    }
    if width > 1 { measure(width: width) }
  }
  private func configure(_ next: TaskHeaderPresentation, environment: NativeViewContext) {
    (name.font, name.textColor) = (environment.font(.headline), environment.tint(.primary))
    (name.value, summary.attributedText) = (next.planName ?? "", next.summary(in: environment))
    let (caption, muted) = (environment.font(.caption1), environment.tint(Theme.secondary))
    for label in [updated, stopping] { (label.font, label.textColor) = (caption, muted) }
    for field in [name, updated, stopping, summary] { field.align(rightToLeft ? .right : .left) }
    configureActions(next, locale: environment.locale)
    for control: NativeControl in [run, graph, actions] {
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
        title: locale.loc(isStop ? "Stop" : "Continue"),
        symbol: isStop ? "stop.fill" : "play.fill",
        help: locale.loc(isStop ? "Stop the plan" : "Continue the plan"))
    }
    stopping.value = locale.loc("Stopping\u{2026}")
    stopping.setToolTip(locale.loc("Stopping the plan"))
    let graphTitle = locale.loc("View the plan on the graph")
    graph.configureIcon(id: "tasks-plan-graph", title: graphTitle, help: graphTitle)
    let menuLabel = locale.loc("Plan actions")
    actions.show(menuLabel, symbol: "ellipsis", iconOnly: true)
    actions.identify("tasks-plan-menu", label: menuLabel)
    let saveTitle = locale.loc("Save as workflow\u{2026}")
    let (reason, plan) = (next.saveDisabledReason, next.planName)
    actions.items = { [weak self] in
      [
        NativeMenuItem(
          title: saveTitle, symbol: "flowchart", identifier: "tasks-save-workflow",
          isEnabled: reason == nil, help: reason
        ) { [weak self] in
          guard let self, actions.isEnabled, header?.showsSave == true, header?.planName == plan,
            header?.saveDisabledReason == nil
          else { return }
          source?.saveWorkflow()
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
    let inset = min(Space.medium, width / 4)
    let available = max(1, width - 2 * inset)
    var top = Space.medium
    if !name.isHidden || !updated.isHidden {
      top = placeHeading(top: top, inset: inset, width: available, placing: placing) + Space.small
    }
    let summaryH = summary.height(for: available)
    if placing { summary.place(x: inset, y: top, width: available, height: summaryH) }
    top += summaryH
    if !progress.isHidden {
      if placing { progress.place(x: inset, y: top + Space.small, width: available, height: 14) }
      top += Space.small + 14
    }
    return ceil(top + Space.large)
  }
  private func placeHeading(top startTop: CGFloat, inset: CGFloat, width: CGFloat, placing: Bool)
    -> CGFloat
  {
    var top = startTop
    let buttons = ([run, graph, actions] as [NativeView]).filter { !$0.isHidden }
    let side = min(
      platformValue(mac: 24, ios: Theme.Control.target),
      width / CGFloat(max(1, buttons.count + (stopping.isHidden ? 0 : 2))))
    var trailing = width - side * CGFloat(buttons.count)
    let statusW: CGFloat = stopping.isHidden ? 0 : stopping.lineWidth + 16
    let dateW: CGFloat = updated.isHidden ? 0 : updated.lineWidth + Space.extraSmall
    let free = trailing - statusW - dateW
    let stackName = !name.isHidden && free < min(100, name.lineWidth) + Space.extraSmall
    let stackDate = !updated.isHidden && free < 0
    for (label, stacked) in [(name, stackName), (updated, stackDate)] where stacked {
      let height = label.height(for: width)
      if placing { label.place(x: inset, y: top, width: width, height: height) }
      top += height + Space.extraSmall
    }
    var bottom = top - Space.extraSmall
    func put(_ view: NativeView, _ offset: CGFloat, _ span: CGFloat, _ height: CGFloat) {
      let base = CGRect(
        x: offset, y: top + max(0, floor((side - height) / 2)), width: span, height: height)
      let rect = directedFrame(base, in: width, inset: inset, rtl: rightToLeft)
      if placing { view.place(in: rect) }
      bottom = max(bottom, rect.maxY)
    }
    for (index, button) in buttons.enumerated() {
      put(button, trailing + side * CGFloat(index), side, side)
    }
    if !stopping.isHidden {
      let span = min(statusW, trailing)
      trailing -= span
      let iconW = min(16, span / 2)
      let labelW = max(1, span - iconW)
      put(spinner, trailing, min(12, iconW), 12)
      put(stopping, trailing + iconW, labelW, stopping.height(for: labelW))
    }
    if !updated.isHidden && !stackDate {
      trailing -= dateW
      let span = max(1, dateW - Space.extraSmall)
      put(updated, trailing, span, updated.height(for: span))
    }
    if !name.isHidden && !stackName {
      let span = max(1, trailing - Space.extraSmall)
      put(name, 0, span, name.height(for: span))
    }
    return bottom
  }
}
final class TaskRowCell: InspectorAutoRow {
  private let (card, glyph) = (NativeView(), NativeIcon())
  private let (number, busy) = (NativeLabel(lines: 1), NativeSpinner(size: .mini, spinning: false))
  private let (title, detail) = (NativeLabel(), NativeLabel(lines: 3))
  private let (timestamp, showChat) = (NativeLabel(lines: 1), TaskMarkerButton(frame: .zero))
  private let (history, actions) = (NativeButton("", iconOnly: true), NativeMenuButton())
  private var (renderKey, row): (InspectorRenderKey?, TaskRowState?) = (nil, nil)
  private var (expanded, flashed, showsMarker) = (false, false, false)
  private var (runningSince, lastDetailRefresh): (Date?, Date?) = (nil, nil)
  private var (timestampWidth, measuredWidth): (CGFloat, CGFloat?) = (0, nil)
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
    for view: NativeView in [card, title, detail, timestamp] { view.setInteractionEnabled(false) }
    for view: NativeView in [card, glyph, number, busy] {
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
    let nextKey = InspectorRenderKey(environment)
    guard
      self.row != row || renderKey != nextKey || self.expanded != expanded
        || self.flashed != flashed || showsMarker != hasMarker
    else {
      if width > 1 { measure(width: width) }
      return
    }
    (renderKey, self.row, self.expanded, self.flashed, showsMarker, measuredWidth) = (
      nextKey, row, expanded, flashed, hasMarker, nil
    )
    card.setSurface(
      background: environment.tint(row.tint(flashed: flashed)), cornerRadius: Theme.Radius.small)
    configureGlyph(row, env: environment)
    configureText(row, env: environment, now: .now)
    configureControls(row, expanded: expanded, hasMarker: hasMarker)
    configureAccessibility(id: "tasks-row-\(row.id)", value: row.stateLabel)
    updateClockSubscription()
    if width > 1 { measure(width: width) }
    invalidateMeasurement()
  }
  private func configureGlyph(_ row: TaskRowState, env: NativeViewContext) {
    let (info, color) = (row.glyph, env.tint(row.glyph.tint))
    glyph.show(symbol: info.symbol, tintColor: color)
    glyph.isHidden = info.symbol == nil
    number.isHidden = info.symbol != nil || row.state == .running
    if !number.isHidden {
      (number.value, number.textColor) = ("\(row.number)", color)
      number.setSurface(border: color, borderWidth: 1, cornerRadius: 9)
    }
    (busy.isSpinning, busy.isHidden) = (row.state == .running, row.state != .running)
  }
  private func configureText(_ row: TaskRowState, env: NativeViewContext, now: Date) {
    let (caption, secondary) = (env.font(.caption1), env.tint(Theme.secondary))
    (title.value, title.font, title.textColor) = (
      row.name,
      .systemFont(
        ofSize: env.font(.callout).pointSize, weight: row.emphasized ? .medium : .regular),
      env.tint(row.state == .waiting ? Theme.secondary : .primary)
    )
    (detail.font, detail.textColor, detail.isHidden) = (caption, secondary, row.detail == nil)
    if let words = row.detail?.words(at: now) {
      let text = NSMutableAttributedString()
      if let lead = words.lead {
        text.append(
          prText(
            lead, font: .systemFont(ofSize: caption.pointSize, weight: .medium),
            color: words.tint.map(env.tint) ?? secondary))
      }
      text.append(prText(words.rest, font: caption, color: secondary))
      if detail.attributedText != text { detail.attributedText = text }
    }
    lastDetailRefresh = now
    timestamp.font = .monospacedDigit(size: caption.pointSize)
    timestamp.textColor = row.state == .running ? env.tint(.controlTint) : secondary
    runningSince = row.endedDate == nil ? row.runningSince : nil
    timestamp.value = row.timestamp(at: now) ?? ""
    timestamp.setToolTip(
      row.endedDate?.formatted(date: .abbreviated, time: .shortened)
        ?? runningSince.map { "Started \($0.formatted(date: .abbreviated, time: .shortened))" })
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
            if let self, self.row?.id == expectedID, self.row?.menuItem?.kind == expectedKind {
              perform(expectedID, expectedKind)
            }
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
  private var outerInset: CGFloat { Space.medium + Space.extraSmall }
  private var buttonWidth: CGFloat { platformValue(mac: 24, ios: 36) }
  private var controlsWidth: CGFloat {
    (actions.isHidden ? 0 : buttonWidth) + (history.isHidden ? 0 : buttonWidth)
  }
  private func layoutPass(width: CGFloat, rect: CGRect?) -> CGFloat {
    guard width > 2 * outerInset else { return defaultRowHeight }
    let columnW = max(1, width - 2 * outerInset - 18 - Space.medium - controlsWidth)
    let timeW = min(timestampWidth, max(0, columnW * 0.45))
    let labelW = max(1, columnW - timeW - (timeW > 0 ? Space.medium : 0))
    let titleH = title.height(for: labelW)
    let detailH = detail.isHidden ? 0 : detail.height(for: labelW)
    let timeH = timestamp.isHidden ? 0 : timestamp.height(for: max(1, timeW))
    let total = max(
      titleH + (detail.isHidden ? 0 : 1 + detailH), timestamp.isHidden ? 0 : 2 + timeH)
    let rowH = ceil(max(buttonWidth > 24 ? 36 : 20, total) + 2 * Space.extraSmall)
    if let rect {
      let (rtl, top) = (isLayoutRightToLeft, Space.extraSmall)
      card.place(in: rect.insetBy(dx: Space.medium, dy: 0))
      let iconFrame = directedFrame(
        CGRect(x: outerInset, y: top + 2, width: 18, height: 18), in: rect.width, rtl: rtl)
      for icon: NativeView in [glyph, number, busy] { icon.place(in: iconFrame) }
      let textStart = outerInset + 18 + Space.medium
      title.placeDirected(textStart, top, labelW, titleH, in: rect.width, rtl: rtl)
      detail.placeDirected(textStart, top + titleH + 1, labelW, detailH, in: rect.width, rtl: rtl)
      timestamp.placeDirected(
        textStart + columnW - timeW, top + 2, timeW, timeH, in: rect.width, rtl: rtl)
      showChat.placeDirected(
        outerInset, 0, max(1, rect.width - 2 * outerInset - controlsWidth), rect.height,
        in: rect.width, rtl: rtl)
      var trailing = rect.width - outerInset
      let buttonH: CGFloat = buttonWidth > 24 ? 36 : 22
      for button: NativeView in [history, actions] where !button.isHidden {
        trailing -= buttonWidth
        button.placeDirected(trailing, top, buttonWidth, buttonH, in: rect.width, rtl: rtl)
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
final class TaskRowClock {
  enum Cadence: TimeInterval {
    case elapsed = 1
    case relative = 30
  }
  static let shared = TaskRowClock()
  private let elapsed = NSHashTable<TaskRowCell>.weakObjects()
  private let relative = NSHashTable<TaskRowCell>.weakObjects()
  private var (timer, cadence): (Timer?, Cadence?) = (nil, nil)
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
  private var (source, rtl): (TaskProgressStrip?, Bool) = (nil, false)
  func show(_ next: TaskProgressStrip, environment: NativeViewContext) {
    source = next
    if environment.isRightToLeft != rtl {
      rtl = environment.isRightToLeft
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
      let color = colors[segment.state] ?? environment.tint(TaskStyle.segment(segment.state))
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
  private var (color, prefix, count) = (NativeColor.clear, "", 0)
  override init(frame: CGRect) {
    super.init(frame: frame)
    configurePlainPress(target: self, action: #selector(openSegment))
    configureAccessibility(role: .button)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  func show(
    _ segment: TaskProgressSegment, prefix: String, count: Int, color: NativeColor, enabled: Bool
  ) {
    let changed = self.segment != segment || self.prefix != prefix || self.count != count
    let enabledChanged = isEnabled != enabled
    if enabledChanged { isEnabled = enabled }
    if changed {
      (self.segment, self.prefix, self.count) = (segment, prefix, count)
      let help = segment.help(count: count)
      configureAccessibility(id: "\(prefix)-\(segment.id)", label: segment.label, help: help)
      setToolTip(help)
    }
    #if os(iOS)
      if changed || enabledChanged { menu = actionMenuItem().map { NativeMenu.makeUIMenu([$0]) } }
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
    let (expectedID, expectedAction) = ("\(prefix)-\(segment.id)", action)
    return NativeMenuItem(
      title: action.title, symbol: TaskStyle.symbol(action.kind), identifier: action.kind.rawValue
    ) { [weak self] in
      guard let self, isEnabled, strip?.canPerform == true, let current = self.segment,
        "\(prefix)-\(current.id)" == expectedID, current.action == expectedAction
      else { return }
      strip?.perform(expectedAction.kind, for: current.id)
    }
  }
  #if os(macOS)
    override var acceptsFirstResponder: Bool { isEnabled }
    override func keyDown(with event: NSEvent) {
      if isEnabled, event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
        [36, 49, 76].contains(event.keyCode)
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
    guard let context = currentGraphicsContext else { return }
    let rect = CGRect(x: 0, y: (bounds.height - 6) / 2, width: bounds.width, height: 6)
    let radius = min(3, rect.width / 2)
    let path = unsafe CGPath(
      roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    for fill in isHighlighted ? [color, .primaryLabel.withAlphaComponent(0.12)] : [color] {
      context.addPath(path)
      context.setFillColor(fill.cgColor)
      context.fillPath()
    }
  }
  @objc private func openSegment() { if let segment { strip?.open(segment.id) } }
}
final class TaskHistoryDocument: NativeSlot {
  private let stack = vCol()
  private var rendered: ([TaskHistoryLine], InspectorRenderKey)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    content = stack
    configureSemanticGroup()
  }
  func show(_ entries: [TaskHistoryLine], environment env: NativeViewContext) {
    let key = InspectorRenderKey(env)
    guard rendered?.0 != entries || rendered?.1 != key else { return }
    rendered = (entries, key)
    let (font, primary) = (env.font(.caption1), env.tint(.primary))
    let secondary = env.tint(Theme.secondary)
    let timeWeight: NativeFontWeight = env.legibilityWeight == .bold ? .bold : .regular
    let timeFont = NativeFont.monospacedDigit(size: font.pointSize, weight: timeWeight)
    let restartText = env.locale.loc("Restarted")
    let stacked = env.dynamicTypeSize.isAccessibilitySize
    var (rows, accessible): ([NativeView], [NativeView]) = ([], [])
    for entry in entries {
      if entry.restarted {
        let sep = hRow(Space.small, alignment: .center)
        sep.append(contentDivider(), share: 1)
        sep.append(contentLabel(restartText, font: env.font(.caption2), color: secondary, lines: 1))
        sep.append(contentDivider(), share: 1)
        sep.hideFromAccessibility()
        rows.append(sep)
      }
      let dot = NativeView()
      dot.setSurface(background: env.tint(TaskStyle.segment(entry.state)), cornerRadius: 3)
      let text = NSMutableAttributedString(
        attributedString: prText(entry.label, font: font, color: primary))
      text.append(prText(entry.detailSuffix, font: font, color: secondary))
      let msg = NativeLabel()
      msg.attributedText = text
      msg.align(env.isRightToLeft ? .right : .left)
      let time = contentLabel(entry.timeText, font: timeFont, color: secondary, lines: 1)
      let body: NativeView =
        stacked
        ? vCol(Space.small, [msg, time]) : NativeStack.spread(msg, [time], alignment: .start)
      let dotBox = NativeStack(
        insets: .init(top: max(0, ceil(font.ascender) - 6)),
        views: [SizedContent(dot, width: 6, height: 6)])
      let line = hRow(Space.small, alignment: .start, [dotBox])
      line.append(body, share: 1)
      let spoken =
        (entry.restarted ? "\(restartText), " : "") + entry.label + entry.detailSuffix + ", "
        + entry.timeText
      line.configureAccessibility(label: spoken, role: .staticText, isElement: true)
      line.setAccessibleElements([])
      rows.append(line)
      accessible.append(line)
    }
    stack.setViews(rows)
    setAccessibleElements(accessible)
    invalidateMeasurement()
  }
}
