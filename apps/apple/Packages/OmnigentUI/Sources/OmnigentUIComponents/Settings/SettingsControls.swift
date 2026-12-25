public import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
nonisolated extension StringProtocol {
  var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
  var trimmedSpaces: String { trimmingCharacters(in: .whitespaces) }
}
nonisolated extension Set {
  mutating func toggle(_ member: Element) {
    if contains(member) { remove(member) } else { insert(member) }
  }
  mutating func setMember(_ element: Element, present: Bool) {
    if present { insert(element) } else { remove(element) }
  }
}
extension NativeValue {
  init(_ get: @escaping @MainActor () -> Value, _ set: @escaping @MainActor (Value) -> Void) {
    self.init(get: get, set: set)
  }
  static func readOnly(_ get: @escaping @MainActor () -> Value) -> Self { Self(get, { _ in }) }
}
extension ObservedContent {
  convenience init<Value: Equatable>(
    _ read: @escaping @MainActor () -> Value, _ render: @escaping @MainActor (Value) -> NativeView?
  ) { self.init(reading: read, render: render) }
}
extension SettingsContent {
  func hostForm(_ build: (NativeValue<Self>) -> NativeView) -> NativeView {
    ContentFormHost(self, build: build)
  }
  func refreshForm(_ view: NativeView) { (view as? ContentFormHost<Self>)?.input.value = self }
}
func vStack(_ spacing: CGFloat = 8, insets: ContentInsets = .zero, _ views: [NativeView])
  -> NativeStack
{ NativeStack(spacing: spacing, insets: insets, views: views) }
func hStack(_ spacing: CGFloat = 8, _ views: [NativeView]) -> NativeStack {
  NativeStack(.horizontal, spacing: spacing, views: views)
}
func settingsRow(
  leading: NativeView? = nil, _ middle: NativeView, trailing: [NativeView] = [],
  spacing: CGFloat = 8, alignment: NativeStack.Alignment = .center
) -> NativeStack {
  let row = NativeStack(.horizontal, spacing: spacing, alignment: alignment)
  if let leading { row.append(leading) }
  row.append(middle, share: 1)
  for item in trailing { row.append(item) }
  return row
}
func settingsForm(
  in ctx: NativeViewContext, spacing: CGFloat = Theme.Spacing.extraLarge,
  _ build: @MainActor (SettingsColumn) -> [NativeView]
) -> SettingsColumn {
  let form = SettingsColumn(in: ctx)
  form.stack.spacing = spacing
  for view in build(form) { form.stack.append(view) }
  form.apply(ctx)
  return form
}
#if os(macOS)
  extension ContentAction {
    fileprivate func applyPrimarySubmit(in ctx: NativeViewContext) {
      (isBordered, bezelStyle, keyEquivalent) = (true, .rounded, "\r")
    }
    fileprivate func applyCancelKey() { keyEquivalent = "\u{1B}" }
    fileprivate func applyCodeStyle(_ font: NativeFont) {
      (isBordered, bezelStyle, self.font) = (true, .rounded, font)
    }
  }
  extension NativeView {
    func matchesAnchor(_ anchor: String) -> Bool { accessibilityIdentifier() == anchor }
  }
#else
  extension ContentAction {
    fileprivate func applyPrimarySubmit(in ctx: NativeViewContext) {
      configuration?.baseForegroundColor = .white
      configuration?.background.backgroundColor = ctx.controlAccent
    }
    fileprivate func applyCancelKey() {}
    fileprivate func applyCodeStyle(_ codeFont: NativeFont) {
      configuration?.titleTextAttributesTransformer = .init {
        var copy = $0
        copy.font = codeFont
        return copy
      }
    }
  }
  extension NativeView {
    func matchesAnchor(_ anchor: String) -> Bool { accessibilityIdentifier == anchor }
  }
#endif
final class SettingsColumn: NativeSlot {
  let stack = NativeStack(spacing: Theme.Spacing.extraLarge)
  private let (observation, defaults) = (NativeObservation(), SettingsDefaultsMonitor())
  private var ctx: NativeViewContext
  private var updates: [(NativeViewContext) -> Void] = []
  init(in ctx: NativeViewContext) {
    self.ctx = ctx
    super.init(frame: .zero)
    content = stack
  }
  func onUpdate(_ update: @escaping (NativeViewContext) -> Void) { updates.append(update) }
  func apply(_ ctx: NativeViewContext) {
    self.ctx = ctx
    defaults.watch(ctx.settingsDefaults) { [weak self] in self?.refresh() }
    refresh()
  }
  private func refresh() {
    observation.observe { [weak self] in
      guard let self else { return }
      for update in updates { update(ctx) }
      stack.invalidateMeasurement()
    }
  }
  func toggle(
    _ label: LocalizedStringResource, detail: LocalizedStringResource = "", identifier: String,
    isOn: NativeValue<Bool>
  ) -> NativeView {
    let row = SettingsSwitchRow(title: label, detail: detail, identifier: identifier, isOn: isOn)
    let view = row.makeView(in: ctx)
    onUpdate { view.apply(row, in: $0) }
    return view
  }
  func choice<Value: Equatable>(
    _ label: String, detail: String? = nil, identifier: String, selection: NativeValue<Value>,
    segmented: Bool = false, showsLabel: Bool = true, choices: [Value], title: (Value) -> String
  ) -> NativeView {
    let titles = choices.map(title)
    func index() -> Int? { choices.firstIndex(of: selection.value) }
    let control: NativeView
    if segmented {
      let seg = NativeSegments(label: label, id: identifier)
      seg.show(titles, selected: index() ?? -1)
      seg.onSelect = { if choices.indices.contains($0) { selection.value = choices[$0] } }
      onUpdate {
        seg.isEnabled = $0.isEnabled
        if let idx = index() { seg.show(titles, selected: idx) }
      }
      control = seg
    } else {
      let items = titles.enumerated().map { NativeMenuItem(title: $1, identifier: String($0)) }
      let picker = NativeChoicePicker(
        items: items, selectedID: index().map(String.init), label: label, id: identifier
      ) { if let idx = Int($0), choices.indices.contains(idx) { selection.value = choices[idx] } }
      onUpdate {
        picker.isEnabled = $0.isEnabled
        if let idx = index() { picker.selectedID = String(idx) }
      }
      control = picker
    }
    control.explain(detail)
    return showsLabel ? ContentPair(ctx.caption(label, detail: detail), control) : control
  }
  func pick(
    _ label: String, detail: String? = nil, id: String, selection: NativeValue<String>,
    options: [SettingChoice]
  ) -> NativeView {
    choice(label, detail: detail, identifier: id, selection: selection, choices: options.map(\.id))
    { chosen in options.first { $0.id == chosen }?.title ?? chosen }
  }
  func pickOptional(
    _ label: String, id: String, selection: NativeValue<String?>, options: [SettingChoice],
    noneTitle: String? = nil
  ) -> NativeView {
    let ids = (noneTitle == nil ? [] : [String?.none]) + options.map { Optional($0.id) }
    return choice(label, identifier: id, selection: selection, choices: ids) { chosen in
      options.first { $0.id == chosen }?.title ?? (noneTitle ?? "")
    }
  }
  func pointSize(
    _ label: String, identifier: String, value: NativeValue<Double>, range: ClosedRange<Double>,
    showsLabel: Bool = true
  ) -> NativeView {
    let readout = NativeLabel(
      "\(Int(value.value)) pt", font: .monospacedDigit(size: ctx.font(.body).pointSize), lines: 1)
    let stepper = NativeStepper(
      value: value.value, range: range, step: 1, label: label, id: identifier
    ) { [weak readout] in
      value.value = $0
      readout?.value = "\(Int($0)) pt"
    }
    onUpdate { [weak readout] in
      (stepper.isEnabled, stepper.value) = ($0.isEnabled, value.value)
      readout?.value = "\(Int(value.value)) pt"
    }
    let size = hStack(6, [readout, stepper])
    return showsLabel ? ContentPair(ctx.caption(label), size) : size
  }
}
func settingsGroup(
  _ title: String? = nil, footer: String? = nil, in ctx: NativeViewContext, rows: [NativeView]
) -> NativeStack {
  let controls = NativeStack(spacing: 10, insets: ContentInsets(10))
  controls.backdrop = ThemeBackdrop(.card(), in: ctx, radius: Theme.Radius.medium)
  for (idx, row) in rows.enumerated() {
    if idx != 0 { controls.append(contentDivider(), fixed: 1) }
    controls.append(row)
  }
  var views: [NativeView] = title.flatMap(\.nilIfEmpty).map { [ctx.formHeading($0)] } ?? []
  views.append(controls)
  if let footer = footer?.nilIfEmpty { views.append(ctx.formDetail(footer)) }
  return vStack(Theme.Spacing.small, views)
}
/// Reacts to settings written in other windows without replacing focused controls.
public final class SettingsDefaultsMonitor: NSObject {
  private var (store, observation): (UserDefaults?, NativeDefaultsObservation?) = (nil, nil)
  private var action: (() -> Void)?
  /// Creates an idle defaults monitor.
  public override init() { super.init() }
  /// Refreshes a settings reader when the observed store changes.
  public func watch(_ defaults: UserDefaults, action: @escaping () -> Void) {
    self.action = action
    guard defaults !== store else { return }
    store = defaults
    observation = NativeDefaultsObservation(defaults) { [weak self] in self?.action?() }
  }
}
extension UserDefaults {
  func setting(_ key: String, default fallback: Bool) -> NativeValue<Bool> {
    NativeValue({ self.object(forKey: key) as? Bool ?? fallback }, { self.set($0, forKey: key) })
  }
  func setting<Value: RawRepresentable & Sendable>(_ key: String, default fallback: Value)
    -> NativeValue<Value> where Value.RawValue == String
  {
    NativeValue(
      { self.string(forKey: key).flatMap(Value.init(rawValue:)) ?? fallback },
      { self.set($0.rawValue, forKey: key) })
  }
}
protocol SettingsPane: SettingsContent {
  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView
  func refresh(_ view: NativeView) -> Bool
}
extension SettingsPane {
  func makeView(in context: NativeViewContext) -> NativeView {
    ContentFormHost(self) { Self.controls($0, in: context) }
  }
  func refresh(_ view: NativeView) -> Bool {
    guard let form = view as? ContentFormHost<Self> else { return false }
    form.input.value = self
    return true
  }
}
final class SettingsSubmit: NativeSlot {
  let button: ContentAction
  private let enabled = NativeObservation()
  private let isValid: @MainActor () -> Bool
  private let action: () -> Void
  init(
    _ title: String, id: String? = nil, primary: Bool = false, in ctx: NativeViewContext,
    enabled: @escaping @MainActor () -> Bool, action: @escaping () -> Void
  ) {
    isValid = { ctx.isEnabled && enabled() }
    (self.action, button) = (action, ContentAction(title, in: ctx) {})
    super.init(frame: .zero)
    (button.invoke, content) = ({ [weak self] in self?.submit() }, button)
    button.identify(id)
    if primary { button.applyPrimarySubmit(in: ctx) }
    self.enabled.bind(isValid, update: { [weak button] in button?.isEnabled = $0 })
  }
  func submit() { if isValid() { action() } }
}
extension NativeViewContext {
  func group(footer: String? = nil, empty: String? = nil, _ rows: [NativeView]) -> NativeStack {
    group(nil, footer: footer, empty: empty, rows)
  }
  func group(_ title: String?, footer: String? = nil, empty: String? = nil, _ rows: [NativeView])
    -> NativeStack
  {
    let items = rows.isEmpty ? (empty.map { [formDetail($0)] } ?? []) : rows
    return settingsGroup(title, footer: footer, in: self, rows: items)
  }
  func caption(_ title: String, detail: String? = nil) -> NativeView {
    let label = contentLabel(title, font: font(.body))
    return detail.map { vStack(2, [label, formDetail($0)]) } ?? label
  }
  func errorView(_ text: String) -> NativeView {
    contentCaption(
      text, symbol: "exclamationmark.triangle.fill", in: self, color: .systemRed, selectable: true)
  }
  func noticeView(_ text: String) -> NativeView {
    contentCaption(text, symbol: "checkmark.circle.fill", in: self, color: .systemGreen)
  }
  func warningView(_ text: String, filled: Bool = false) -> NativeView {
    contentCaption(
      text, symbol: filled ? "exclamationmark.triangle.fill" : "exclamationmark.triangle", in: self,
      color: .systemOrange)
  }
  func bar(_ buttons: [NativeView], leading: NativeView? = nil) -> NativeView {
    settingsRow(leading ?? NativeSlot(), trailing: buttons, spacing: 10)
  }
  func cancelButton(_ title: String = "Cancel", action: (@MainActor () -> Void)? = nil)
    -> ContentAction
  {
    let cancel = ContentAction(title, in: self, action: action ?? dismiss)
    cancel.applyCancelKey()
    return cancel
  }
  func backButton(_ title: String, id: String? = nil, action: @escaping @MainActor () -> Void)
    -> ContentAction
  { actionButton(title, symbol: "chevron.backward", id: id, action: action) }
  func actionButton(
    _ title: String, symbol: String? = nil, iconOnly: Bool = false, id: String? = nil,
    enabled: Bool = true, tint: NativeColor? = nil, help: String? = nil,
    action: @escaping @MainActor () -> Void
  ) -> ContentAction {
    let btn = ContentAction(title, symbol: symbol, iconOnly: iconOnly, in: self, action: action)
    if let id { btn.identify(id) }
    btn.isEnabled = isEnabled && enabled
    if let tint { btn.setTintColor(tint) }
    if let help { btn.explain(help) }
    return btn
  }
  func submitButton(
    _ title: String, id: String? = nil, primary: Bool = false,
    enabled: @escaping @MainActor () -> Bool = { true }, action: @escaping () -> Void
  ) -> SettingsSubmit {
    SettingsSubmit(title, id: id, primary: primary, in: self, enabled: enabled, action: action)
  }
  func switchRow(
    _ title: LocalizedStringResource, detail: LocalizedStringResource = "", id: String,
    isOn: NativeValue<Bool>, enabled: Bool = true
  ) -> SettingsSwitchView {
    SettingsSwitchRow(title: title, detail: detail, identifier: id, isOn: isOn).makeView(
      in: setting(\.isEnabled, isEnabled && enabled))
  }
  func listLink(
    _ title: String, symbol: String, detail: String? = nil, id: String, iconSize: CGFloat? = nil,
    action: @escaping @MainActor () -> Void
  ) -> PressableContent {
    let icon = contentIcon(symbol, color: iconSize == nil ? .secondaryText : .primaryText)
    let lead: NativeView = iconSize.map { SizedContent(icon, width: $0) } ?? icon
    let line = settingsRow(
      leading: lead, caption(title, detail: detail?.nilIfEmpty),
      trailing: [contentIcon("chevron.forward", size: 13)], spacing: iconSize == nil ? 8 : 10)
    let btn = PressableContent(line, label: title, in: self, action: action)
    btn.button.identify(id)
    return btn
  }
  func scrollPage(_ views: [NativeView], spacing: CGFloat = 16, inset: CGFloat = 16)
    -> NativeScrollPane
  { NativeScrollPane(content: vStack(spacing, insets: ContentInsets(inset), views)) }
  func sheetLayout(
    heading: NativeView, id: String? = nil, spacing: CGFloat = 12, body: NativeView,
    footer: NativeView
  ) -> NativeStack {
    let page = NativeStack(spacing: spacing, insets: ContentInsets(16))
    if let id { page.identify(id) }
    page.append(heading)
    page.append(NativeScrollPane(content: body), share: 1)
    page.append(footer)
    return page
  }
  func spinner(_ active: NativeValue<Bool>) -> NativeView {
    ObservedContent({ active.value }, { $0 ? NativeSpinner(size: .small) : nil })
  }
  func fieldRow(
    _ title: String, placeholder: String? = nil, text: NativeValue<String>, secure: Bool = false,
    id: String? = nil
  ) -> NativeView {
    let field = ContentField(placeholder ?? title, text: text, secure: secure, in: self)
    field.field.configureAccessibility(id: id, label: title)
    field.setEditable(isEnabled)
    let line = NativeStack(.horizontal, spacing: 8, alignment: .center)
    line.append(caption(title), share: 1)
    line.append(field, share: 2)
    return line
  }
  func choiceRow<Value: Equatable>(
    _ label: String, detail: String? = nil, id: String, selection: NativeValue<Value>,
    segmented: Bool = false, showsLabel: Bool = true, choices: [Value], title: (Value) -> String
  ) -> NativeView {
    settingsForm(in: self) {
      [
        $0.choice(
          label, detail: detail, identifier: id, selection: selection, segmented: segmented,
          showsLabel: showsLabel, choices: choices, title: title)
      ]
    }
  }
}
struct SettingsSwitchRow {
  let title: LocalizedStringResource
  let detail: LocalizedStringResource
  let identifier: String
  @NativeValue var isOn: Bool
  func makeView(in context: NativeViewContext = .init()) -> SettingsSwitchView {
    let view = SettingsSwitchView(frame: .zero)
    view.apply(self, in: context)
    return view
  }
}
final class SettingsSwitchView: NativeLayoutView {
  let toggle = NativeToggle()
  private var row: SettingsSwitchRow?
  private var text = NSAttributedString(string: "")
  private var style: TextStyle?
  private var measurement: (width: CGFloat, height: CGFloat)?
  private var (reveal, highlight): (NativeSettingsRowReveal?, NativeColor?) = (nil, nil)
  @objc var drawnText: String { text.string }
  private struct TextStyle: Equatable {
    let title: String
    let detail: String
    let bodyFont: NativeFont
    let detailFont: NativeFont
    let rtl: Bool
    init(_ row: SettingsSwitchRow, in env: NativeViewContext) {
      var (titleRes, detailRes) = (row.title, row.detail)
      (titleRes.locale, detailRes.locale) = (env.locale, env.locale)
      let weight: NativeFontWeight? = env.legibilityWeight == .bold ? .semibold : nil
      (title, detail, rtl) = (
        String(localized: titleRes), String(localized: detailRes), env.isRightToLeft
      )
      (bodyFont, detailFont) = (
        env.font(.body, weight: weight), env.font(.subheadline, weight: weight)
      )
    }
  }
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(toggle)
    toggle.onChange = { [weak self] in self?.row?.isOn = $0 }
    makeTransparentDrawing(redraw: true)
    setAccessibleElements([toggle])
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { size(at: limit.width) }
  func apply(_ row: SettingsSwitchRow, in env: NativeViewContext) {
    if self.row?.identifier != row.identifier {
      toggle.identify(row.identifier)
      reveal = NativeSettingsRowReveal(row.identifier, row: self, control: toggle)
    }
    (self.row, toggle.isEnabled) = (row, env.isEnabled)
    if toggle.isOn != row.isOn { toggle.isOn = row.isOn }
    let fill = reveal?.update(in: env)
    if highlight != fill {
      highlight = fill
      setNeedsRedraw()
    }
    let next = TextStyle(row, in: env)
    guard style != next else { return }
    style = next
    let para = NSMutableParagraphStyle()
    (para.alignment, para.lineBreakMode) = (next.rtl ? .right : .left, .byWordWrapping)
    func part(_ str: String, _ font: NativeFont, _ color: NativeColor) -> NSAttributedString {
      NSAttributedString(
        string: str, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: para])
    }
    let label = NSMutableAttributedString(
      attributedString: part(
        next.detail.isEmpty ? next.title : next.title + "\n", next.bodyFont, .primaryText))
    label.append(part(next.detail, next.detailFont, .secondaryText))
    (text, measurement) = (label, nil)
    invalidateIntrinsicContentSize()
    toggle.configureAccessibility(label: next.title, help: next.detail)
    setNeedsRedraw()
    requestLayout()
  }
  private var switchSize: CGSize { toggle.contentSizeThatFits() }
  private var switchSpace: CGFloat { switchSize.width + 12 }
  private func textHeight(at width: CGFloat) -> CGFloat {
    if let measurement, measurement.width == width { return measurement.height }
    let limit = CGSize(width: max(1, width - switchSpace), height: .greatestFiniteMagnitude)
    let height = ceil(
      text.boundingRect(
        with: limit, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil
      ).height)
    measurement = (width, height)
    return height
  }
  func size(at proposal: CGFloat?) -> CGSize {
    let width =
      proposal.flatMap { $0.isFinite ? max(0, $0) : nil } ?? ceil(text.size().width) + switchSpace
    return CGSize(
      width: width,
      height: max(max(platformValue(mac: 0, ios: 44), switchSize.height), textHeight(at: width)))
  }
  override func arrange(in rect: CGRect) {
    let size = switchSize
    toggle.place(
      x: style?.rtl == true ? 0 : max(0, rect.width - size.width),
      y: floor((rect.height - size.height) / 2), width: size.width, height: size.height)
  }
  #if os(macOS)
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      reveal?.revealIfMounted()
    }
    override func mouseUp(with event: NSEvent) {
      if toggle.isEnabled && bounds.contains(convert(event.locationInWindow, from: nil)) {
        toggle.performClick(nil)
      }
    }
  #else
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
      super.touchesEnded(touches, with: event)
      if toggle.isEnabled, let touch = touches.first, bounds.contains(touch.location(in: self)) {
        toggle.setOn(!toggle.isOn, animated: true)
        toggle.sendActions(for: .valueChanged)
      }
    }
  #endif
  override func draw(_ rect: CGRect) {
    if let highlight, bounds.width > 0, bounds.height > 0, let ctx = currentGraphicsContext {
      let radius = min(6, bounds.width / 2, bounds.height / 2)
      ctx.setFillColor(highlight.cgColor)
      ctx.addPath(
        unsafe CGPath(
          roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil))
      ctx.fillPath()
    }
    let height = textHeight(at: bounds.width)
    let frame = CGRect(
      x: style?.rtl == true ? switchSpace : 0, y: floor((bounds.height - height) / 2),
      width: max(0, bounds.width - switchSpace), height: height)
    text.draw(with: frame, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
  }
}
struct CopyCommandButton: SettingsContent {
  let command: String
  func makeView(in ctx: NativeViewContext = .init()) -> NativeView {
    let button = contentCopy(command, label: command, showsLabel: true, in: ctx)
    button.identify("harness-setup-command")
    button.explain("Copy command")
    button.applyCodeStyle(Theme.codeFont)
    let copy = button.invoke
    button.invoke = { [weak button] in
      copy()
      button?.explain("Copied")
      button?.setPresentation(symbol: "checkmark")
    }
    return button
  }
}
struct ArchivedSessionsPane: SettingsPane {
  let sessions: [SessionSummary]
  let info: [String: ArchivedSessionInfo]
  let projects: [SettingChoice]
  let hasMore: Bool
  let actions: ServerSettingsActions
  var selectedProject: String?
  var revision = 0
  var projectFailure: String?
  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    ArchivedSessionsList(source: input, in: context)
  }
}
struct ArchivedGroup: Equatable {
  let label: String
  let sessions: [SessionSummary]
  static func groups(_ sessions: [SessionSummary], now: Date, calendar: Calendar = .current)
    -> [Self]
  {
    guard !sessions.isEmpty else { return [] }
    let labelForDate = dateLabel(now: now, calendar: calendar)
    var (labels, members) = ([String](), [String: [SessionSummary]]())
    for session in sessions {
      let key = labelForDate(session.updatedAt.unixDate)
      if members[key] == nil { labels.append(key) }
      members[key, default: []].append(session)
    }
    return labels.map { Self(label: $0, sessions: members[$0] ?? []) }
  }
  static func label(_ date: Date, _ now: Date, _ calendar: Calendar) -> String {
    dateLabel(now: now, calendar: calendar)(date)
  }
  private static func dateLabel(now: Date, calendar: Calendar) -> (Date) -> String {
    let today = calendar.startOfDay(for: now)
    func ago(_ days: Int) -> Date {
      calendar.date(byAdding: .day, value: -days, to: today) ?? today
    }
    let (yesterday, week, month) = (ago(1), ago(7), ago(30))
    var style = Date.FormatStyle.dateTime.month(.wide).year()
    (style.calendar, style.timeZone) = (calendar, calendar.timeZone)
    return { date in
      if date >= today { return "Today" }
      if date >= yesterday { return "Yesterday" }
      if date >= week { return "Previous 7 days" }
      if date >= month { return "Previous 30 days" }
      return date.formatted(style)
    }
  }
}
private enum ArchiveSectionID: Hashable {
  case header
  case date(String)
  case loadMore
}
private enum ArchiveRowID: Hashable {
  case header
  case session(String)
  case loadMore
}
extension SessionSummary {
  fileprivate var archiveDetail: String {
    [self.agentName, self.workspace].filter { !$0.isEmpty }.joined(separator: " · ")
  }
}
private final class ArchivedSessionsList: NativeSlot {
  private let source: NativeValue<ArchivedSessionsPane>
  private let context: NativeViewContext
  private let selection = NativeValue<Set<String>>.local([])
  private let (localProject, retryCount) = (NativeValue<String?>.local(nil), NativeValue.local(0))
  private let (changes, discovery) = (NativeObservation(), NativeObservation())
  private let defaults = SettingsDefaultsMonitor()
  private let list: NativeListView<ArchiveSectionID, ArchiveRowID>
  private var task: Task<Void, Never>?
  private var sessionsByID: [String: SessionSummary] = [:]
  private var (groups, protectedIDs): ([ArchivedGroup], Set<String>) = ([], [])
  private var (lastCanRestore, lastCanDelete) = (false, false)
  private var (headerView, reveal): (NativeView?, SettingsReveal?) = (nil, nil)
  init(source: NativeValue<ArchivedSessionsPane>, in context: NativeViewContext) {
    (self.source, self.context) = (source, context)
    list = NativeListView(
      style: platformValue(mac: .plain, ios: .insetGrouped), scrolls: true,
      rowHeight: platformValue(mac: .fixed(44), ios: .automatic(estimated: 70)))
    super.init(frame: .zero)
    (list.selectionMode, list.highlightStyle) = (.none, .none)
    (list.preserveScrollAnchor, list.allowsInnerControlFocus) = (true, true)
    list.isAnchorCandidate = {
      if case .session = $0 { return true }
      return false
    }
    list.trailingSwipeActions = { [weak self] in self?.rowActions(for: $0) ?? [] }
    list.contextMenu = { [weak self] in self?.rowActions(for: $0) ?? [] }
    configurePlatform()
    attachmentDidChange = { [weak self] in self?.discover($0) }
    defaults.watch(context.settingsDefaults) { [weak self] in self?.refresh() }
    refresh()
  }
  deinit { task?.cancel() }
  private var storedRetention: String? {
    get { context.settingsDefaults.string(forKey: ArchivedRetention.key) }
    set { context.settingsDefaults.set(newValue, forKey: ArchivedRetention.key) }
  }
  private var shownProject: String? {
    let state = source.value
    if state.actions.selectArchiveProject != nil { return state.selectedProject }
    return localProject.value.flatMap { id in state.projects.contains { $0.id == id } ? id : nil }
  }
  private var visibleSessions: [SessionSummary] {
    let state = source.value
    guard state.actions.selectArchiveProject == nil, let shownProject else { return state.sessions }
    return state.sessions.filter { state.info[$0.id]?.projectID == shownProject }
  }
  private func discover(_ attached: Bool) {
    task?.cancel()
    discovery.cancel()
    guard attached else { return }
    discovery.bind(
      { [source, retryCount] in [source.value.revision, retryCount.value] },
      update: { [weak self] _ in
        guard let self else { return }
        task?.cancel()
        guard let scan = source.value.actions.discoverArchivedProjects else { return }
        task = Task { if !Task.isCancelled { await scan() } }
      })
  }
  private func refresh() {
    changes.observe { [weak self] in
      guard let self else { return }
      let (state, visible) = (source.value, visibleSessions)
      let nextGroups = ArchivedGroup.groups(visible, now: .now)
      let nextProtected = Set(state.info.compactMap { $0.value.canDelete ? nil : $0.key })
      let (canRestore, canDelete) = (state.actions.unarchive != nil, state.actions.delete != nil)
      let heightsChanged =
        groups != nextGroups || protectedIDs != nextProtected || lastCanRestore != canRestore
        || lastCanDelete != canDelete
      (groups, protectedIDs, lastCanRestore, lastCanDelete) = (
        nextGroups, nextProtected, canRestore, canDelete
      )
      sessionsByID = visible.keyed(by: \.id)
      list.isEnabled = context.isEnabled
      let header = makeHeader(visible: visible, state: state)
      headerView = header
      let nextSections = buildSections(
        groups: nextGroups, hasLoadMore: state.hasMore && state.actions.loadMoreArchived != nil)
      let structureChanged = list.sections != nextSections
      if structureChanged { list.apply(sections: nextSections) } else { list.reconfigureVisible() }
      applyPlatform(
        header: header, emptyMessage: visible.isEmpty ? emptyText(state) : nil, state: state,
        heightsChanged: heightsChanged && !structureChanged)
    }
  }
  private func buildSections(groups: [ArchivedGroup], hasLoadMore: Bool) -> [NativeListSection<
    ArchiveSectionID, ArchiveRowID
  >] {
    let dateSections = groups.map { group in
      NativeListSection<ArchiveSectionID, ArchiveRowID>(
        id: .date(group.label),
        header: platformValue(
          mac: .custom(reuseID: "archive-date", height: 30), ios: .title(group.label)),
        rows: group.sessions.map { .session($0.id) })
    }
    let extra: [NativeListSection<ArchiveSectionID, ArchiveRowID>] =
      hasLoadMore ? [NativeListSection(id: .loadMore, rows: [.loadMore])] : []
    return platformValue(
      mac: dateSections,
      ios: [NativeListSection(id: .header, rows: [.header])] + dateSections + extra)
  }
  private func emptyText(_ state: ArchivedSessionsPane) -> String {
    state.hasMore ? "No archived sessions on this page." : "No archived sessions."
  }
  private func sessionCount(_ count: Int) -> String { "\(count) session\(count == 1 ? "" : "s")" }
  private func confirmDelete(_ ids: [String]) -> (@MainActor () -> Void)? {
    guard !ids.isEmpty, source.value.actions.delete != nil else { return nil }
    return { [weak self] in
      guard let self else { return }
      context.confirm(
        "Delete \(sessionCount(ids.count))?",
        message: "Their history is deleted for everyone. This can't be undone.", accept: "Delete",
        destructive: true
      ) { [weak self] in
        guard let self else { return }
        let current = source.value
        let allowed = Set(
          current.sessions.lazy.filter { current.info[$0.id]?.canDelete != false }.map(\.id))
        let confirmed = ids.filter(allowed.contains)
        guard !confirmed.isEmpty else { return }
        selection.value.subtract(confirmed)
        current.actions.delete?(confirmed)
      }
    }
  }
  private func makeHeader(visible: [SessionSummary], state: ArchivedSessionsPane) -> NativeView {
    settingsForm(in: context, spacing: 8) { col in
      let days = ArchivedRetention.days(storedRetention)
      let retention = NativeValue<Int?>(
        { [weak self] in ArchivedRetention.days(self?.storedRetention) },
        { [weak self] in
          let text = $0.map(String.init)
          if self?.storedRetention != text { self?.storedRetention = text }
        })
      var rows: [NativeView] = [
        col.choice(
          "Mark as expired after", identifier: "settings.archived.retention", selection: retention,
          choices: ArchivedRetention.choices, title: ArchivedRetention.title)
      ]
      if !state.projects.isEmpty {
        let projectChoice = NativeValue<String?>(
          { [weak self] in self?.shownProject },
          { [weak self] id in
            guard let self else { return }
            if let select = source.value.actions.selectArchiveProject {
              select(source.value.projects.first { $0.id == id })
            } else {
              localProject.value = id
            }
          })
        rows.append(
          col.pickOptional(
            "Project", id: "settings.archived.project", selection: projectChoice,
            options: state.projects, noneTitle: "All projects"))
      }
      if let failure = state.projectFailure {
        rows.append(
          ContentPair(
            context.formDetail(failure),
            context.actionButton("Retry project list", id: "settings.archived.retry") {
              [retryCount] in retryCount.value += 1
            }))
      }
      let expired = ArchivedRetention.expired(visible, info: state.info, days: days, now: .now)
      if !expired.isEmpty, let days {
        let deleteExpired = confirmDelete(expired)
        let title =
          "\(sessionCount(expired.count)) \(state.hasMore ? "on loaded pages " : "")past the \(days)-day retention"
        rows.append(
          ContentPair(
            contentCaption(title, symbol: "clock.badge.exclamationmark", in: context),
            context.actionButton(
              "Delete Expired…", id: "settings.archived.delete-expired",
              enabled: deleteExpired != nil, tint: .systemRed
            ) { deleteExpired?() }))
      }
      if visible.isEmpty {
        if platformValue(mac: false, ios: true) {
          rows.append(context.formDetail(emptyText(state)))
        }
      } else {
        let ids = visible.compactMap { selection.value.contains($0.id) ? $0.id : nil }
        let deletable = ids.filter { state.info[$0]?.canDelete ?? true }
        let allSelected = NativeValue<Bool>(
          { [selection] in
            !visible.isEmpty && visible.allSatisfy { selection.value.contains($0.id) }
          }, { [selection] in selection.value = $0 ? Set(visible.map(\.id)) : [] })
        let select = ContentToggle(
          ids.isEmpty ? "Select all" : "\(ids.count) selected", isOn: allSelected,
          identifier: "settings.archived.select-all", in: context)
        let restore = context.actionButton(
          "Unarchive", id: "settings.archived.unarchive",
          enabled: !ids.isEmpty && state.actions.unarchive != nil
        ) { [weak self] in
          guard let self, let unarchive = source.value.actions.unarchive else { return }
          selection.value = []
          unarchive(ids)
        }
        let deleteAction = confirmDelete(deletable)
        let delete = context.actionButton(
          "Delete…", id: "settings.archived.delete", enabled: deleteAction != nil, tint: .systemRed,
          help: deletable.count < ids.count ? "Only your own sessions can be deleted." : nil
        ) { deleteAction?() }
        rows.append(context.bar([restore, delete], leading: select))
      }
      return rows
    }
  }
  private func rowActions(for row: ArchiveRowID) -> [NativeListAction] {
    guard context.isEnabled, case .session(let id) = row, sessionsByID[id] != nil else { return [] }
    var actions: [NativeListAction] = []
    if lastCanDelete && !protectedIDs.contains(id) {
      actions.append(
        NativeListAction(title: "Delete\u{2026}", symbol: "trash", isDestructive: true) {
          [weak self] in self?.performRemove(id)
        })
    }
    if lastCanRestore {
      actions.append(
        NativeListAction(title: "Unarchive", symbol: "tray.and.arrow.up") { [weak self] in
          self?.performRestore(id)
        })
    }
    return actions
  }
  private func performSelect(_ id: String) {
    if context.isEnabled, sessionsByID[id] != nil { selection.value.toggle(id) }
  }
  private func performRestore(_ id: String) {
    guard context.isEnabled, let session = sessionsByID[id] else { return }
    source.value.actions.unarchive?([session.id])
    source.value.actions.openSession?(session.id)
  }
  private func performRemove(_ id: String) {
    if context.isEnabled, sessionsByID[id] != nil, !protectedIDs.contains(id) {
      confirmDelete([id])?()
    }
  }
  #if os(macOS)
    private let (headerSlot, bodySlot, moreSlot) = (NativeSlot(), NativeSlot(), NativeSlot())
    private func configurePlatform() {
      let stack = NativeStack(spacing: 8)
      stack.append(headerSlot)
      stack.append(contentDivider(), fixed: 1)
      stack.append(bodySlot, share: 1)
      stack.append(moreSlot)
      content = stack
      list.tableView.configureAccessibility(label: "Archived sessions")
      list.rowHeight = .measured(estimated: 44) { [weak self] row, width in
        guard let self, case .session(let id) = row, let session = sessionsByID[id] else {
          return 44
        }
        return MacArchiveSessionCell.height(
          for: session, width: width, restore: lastCanRestore,
          delete: lastCanDelete && !protectedIDs.contains(id))
      }
      list.makeHeader = { _ in
        NativeLabel(
          "", font: .boldSystemFont(ofSize: NSFont.smallSystemFontSize), secondary: true, lines: 1)
      }
      list.configureHeader = { view, section in
        if case .date(let label) = section { (view as? NativeLabel)?.value = label }
      }
      list.reuseID = { _ in "archive-session" }
      list.makeRow = { _ in MacArchiveSessionCell() }
      list.configureRow = { [weak self] view, row, _ in
        guard let self, case .session(let id) = row, let session = sessionsByID[id],
          let cell = view as? MacArchiveSessionCell
        else { return }
        cell.apply(
          session, selected: selection.value.contains(id), restore: lastCanRestore,
          delete: lastCanDelete && !protectedIDs.contains(id), enabled: context.isEnabled)
        cell.didSelect = { [weak self] in self?.performSelect(id) }
        cell.didRestore = { [weak self] in self?.performRestore(id) }
        cell.didDelete = { [weak self] in self?.performRemove(id) }
      }
    }
    private func applyPlatform(
      header: NativeView, emptyMessage: String?, state: ArchivedSessionsPane, heightsChanged: Bool
    ) {
      headerSlot.content = header
      bodySlot.content = emptyMessage.map { context.formDetail($0) } ?? list
      moreSlot.content =
        state.hasMore
        ? state.actions.loadMoreArchived.map { ContentAction("Load More", in: context, action: $0) }
        : nil
      if heightsChanged { list.invalidateRowHeights() }
    }
  #else
    private func configurePlatform() {
      content = list
      list.tableView.identify("archived-sessions-list")
      (list.activationPolicy, list.canSelect) = (.singleClick, { $0 == .loadMore })
      list.onActivate = { [weak self] row, _ in
        if row == .loadMore { self?.source.value.actions.loadMoreArchived?() }
      }
      list.reuseID = {
        switch $0 {
        case .header: "archive-header"
        case .session: "archived-session"
        case .loadMore: "archive-page"
        }
      }
      list.makeUIKitCell = { _, key in
        switch key {
        case "archive-header": TouchArchivedHeaderCell(style: .default, reuseIdentifier: key)
        case "archived-session": TouchArchivedSessionCell(style: .default, reuseIdentifier: key)
        default: UITableViewCell(style: .default, reuseIdentifier: key)
        }
      }
      list.configureUIKitCell = { [weak self] cell, row, _ in
        guard let self else { return }
        switch row {
        case .header:
          cell.selectionStyle = .none
          if let headerCell = cell as? TouchArchivedHeaderCell, let headerView {
            headerCell.show(headerView, rtl: context.isRightToLeft)
          }
        case .session(let id):
          cell.selectionStyle = .none
          guard let sessionCell = cell as? TouchArchivedSessionCell, let session = sessionsByID[id]
          else { return }
          let restoreAction: (@MainActor () -> Void)? =
            lastCanRestore ? { [weak self] in self?.performRestore(id) } : nil
          let deleteAction: (@MainActor () -> Void)? =
            lastCanDelete && !protectedIDs.contains(id)
            ? { [weak self] in self?.performRemove(id) } : nil
          sessionCell.show(
            session, selected: selection.value.contains(id), enabled: context.isEnabled,
            actions: .init(
              select: { [weak self] in self?.performSelect(id) }, unarchive: restoreAction,
              delete: deleteAction))
        case .loadMore:
          cell.selectionStyle = .default
          var config = cell.defaultContentConfiguration()
          (config.text, config.textProperties.color) = ("Load More", .tintColor)
          (cell.contentConfiguration, cell.accessibilityTraits) = (config, .button)
        }
      }
    }
    private func applyPlatform(
      header: NativeView, emptyMessage: String?, state: ArchivedSessionsPane, heightsChanged: Bool
    ) {
      let request = context.settingsRevealRequest?.wrappedValue
      if request != reveal, request?.anchor == "settings.archived.retention" {
        list.reveal(.header, position: .top)
      }
      reveal = request
    }
  #endif
}
#if os(macOS)
  final class MacArchiveSessionCell: NSTableCellView {
    private static let (margin, gap, checkWidth, restoreWidth, trashWidth):
      (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat) = (12, 6, 18, 76, 24)
    private let check = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let title = NativeLabel("", font: .systemFont(ofSize: NSFont.systemFontSize))
    private let detail = NativeLabel(
      "", font: .systemFont(ofSize: NSFont.smallSystemFontSize), secondary: true, lines: 1)
    private let restore = NativeButton("Unarchive")
    private let trash = NativeButton("Delete", symbol: "trash", role: .destructive, iconOnly: true)
    var didSelect: (() -> Void)?
    var didRestore: (() -> Void)?
    var didDelete: (() -> Void)?
    override init(frame: NSRect) {
      super.init(frame: frame)
      for view in [check, title, detail, restore, trash] { addSubview(view) }
      detail.lineBreakMode = .byTruncatingMiddle
      (check.target, check.action) = (self, #selector(selectRow))
      restore.setSmallControlSize()
      restore.onPress = { [weak self] in self?.didRestore?() }
      trash.onPress = { [weak self] in self?.didDelete?() }
    }
    required init?(coder: NSCoder) { nil }
    private static func textWidth(_ width: CGFloat, restore: Bool, delete: Bool) -> CGFloat {
      max(
        1,
        width - 2 * margin - checkWidth - gap - (restore ? restoreWidth + gap : 0)
          - (delete ? trashWidth + gap : 0))
    }
    static func height(for session: SessionSummary, width: CGFloat, restore: Bool, delete: Bool)
      -> CGFloat
    {
      let measure = textWidth(width, restore: restore, delete: delete)
      let rect = session.title.boundingRect(
        with: NSSize(width: max(1, measure - 4), height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading],
        attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)])
      let detail: CGFloat = session.agentName.isEmpty && session.workspace.isEmpty ? 0 : 16
      return max(44, ceil(rect.height) + detail + 12)
    }
    func apply(
      _ session: SessionSummary, selected: Bool, restore canRestore: Bool, delete canDelete: Bool,
      enabled: Bool
    ) {
      (title.value, detail.value) = (session.title, session.archiveDetail)
      detail.isHidden = detail.value.isEmpty
      check.configureAccessibility(label: "Select \(session.title)")
      trash.configureAccessibility(label: "Delete \(session.title)")
      check.state = selected ? .on : .off
      (restore.isHidden, trash.isHidden) = (!canRestore, !canDelete)
      for button in [check, restore, trash] { button.isEnabled = enabled }
      requestLayout()
    }
    override func layout() {
      super.layout()
      let left = Self.margin + Self.checkWidth + Self.gap
      let width = Self.textWidth(bounds.width, restore: !restore.isHidden, delete: !trash.isHidden)
      let titleHeight = min(bounds.height, max(18, title.height(for: width)))
      let detailHeight: CGFloat = detail.isHidden ? 0 : 16
      let bottom = floor((bounds.height - titleHeight - detailHeight) / 2)
      title.place(x: left, y: bottom + detailHeight, width: width, height: titleHeight)
      detail.place(x: left, y: bottom, width: width, height: detailHeight)
      check.place(x: Self.margin, y: floor(bounds.midY - 10), width: Self.checkWidth, height: 20)
      var origin = left + width + Self.gap
      if !restore.isHidden {
        restore.place(x: origin, y: floor(bounds.midY - 12), width: Self.restoreWidth, height: 24)
        origin += Self.restoreWidth + Self.gap
      }
      trash.place(x: origin, y: floor(bounds.midY - 12), width: Self.trashWidth, height: 24)
    }
    @objc private func selectRow() { didSelect?() }
  }
#else
  private func pinToMargins(_ view: UIView, in contentView: UIView) {
    view.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(view)
    let guide = contentView.layoutMarginsGuide
    NSLayoutConstraint.activate([
      view.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
      view.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
      view.topAnchor.constraint(equalTo: guide.topAnchor),
      view.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
    ])
  }
  private final class TouchArchivedHeaderCell: UITableViewCell {
    private let slot = NativeSlot()
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      selectionStyle = .none
      configureAccessibility(isElement: false)
      configureSemanticGroup()
      pinToMargins(slot, in: contentView)
    }
    required init?(coder: NSCoder) { nil }
    func show(_ view: NativeView, rtl: Bool) {
      contentView.semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
      slot.content = view
    }
  }
  private final class TouchArchivedSessionCell: UITableViewCell {
    struct Actions {
      let select: () -> Void
      let unarchive: (() -> Void)?
      let delete: (() -> Void)?
    }
    private let check = UIButton(type: .system)
    private let titleLabel = NativeLabel("", font: .preferredFont(forTextStyle: .body))
    private let details = NativeLabel(
      "", font: .preferredFont(forTextStyle: .caption1), secondary: true, lines: 1)
    private let restore = NativeButton("Unarchive", symbol: "tray.and.arrow.up", iconOnly: true)
    private let trash = NativeButton("Delete", symbol: "trash", role: .destructive, iconOnly: true)
    private var actions: Actions?
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      (selectionStyle, details.lineBreakMode) = (.none, .byTruncatingMiddle)
      let labels = UIStackView(arrangedSubviews: [titleLabel, details])
      (labels.axis, labels.spacing) = (.vertical, 2)
      let line = UIStackView(arrangedSubviews: [check, labels, restore, trash])
      (line.alignment, line.spacing) = (.center, 4)
      pinToMargins(line, in: contentView)
      for button in [check, restore, trash] {
        let touchWidth = button.widthAnchor.constraint(equalToConstant: 44)
        touchWidth.priority = UILayoutPriority(999)
        touchWidth.isActive = true
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
      }
      check.addAction(UIAction { [weak self] _ in self?.actions?.select() }, for: .touchUpInside)
      restore.onPress = { [weak self] in self?.actions?.unarchive?() }
      trash.onPress = { [weak self] in self?.actions?.delete?() }
    }
    required init?(coder: NSCoder) { nil }
    func show(_ session: SessionSummary, selected: Bool, enabled: Bool, actions: Actions) {
      (titleLabel.value, details.value) = (session.title, session.archiveDetail)
      details.isHidden = details.value.isEmpty
      check.setButtonImage(UIImage(systemName: selected ? "checkmark.circle.fill" : "circle"))
      check.configureAccessibility(
        label: "Select \(session.title)", role: .button, selected: selected)
      restore.configureAccessibility(label: "Unarchive \(session.title)")
      trash.configureAccessibility(label: "Delete \(session.title)")
      (restore.isHidden, trash.isHidden) = (actions.unarchive == nil, actions.delete == nil)
      for button in [check, restore, trash] { button.isEnabled = enabled }
      self.actions = actions
    }
  }
#endif
