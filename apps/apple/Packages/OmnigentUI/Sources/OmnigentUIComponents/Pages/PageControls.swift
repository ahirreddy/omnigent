import Foundation
public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension ContentField {
  func focusWhenShown() {
    attachmentDidChange = { [weak self] attached in
      guard attached else { return }
      self?.attachmentDidChange = nil
      Task { @MainActor [weak self] in if let self, contentIsAttached { focus() } }
    }
  }
}

func bindAction<Value>(
  _ value: Value?, to perform: (@MainActor (Value) -> Void)?
) -> (@MainActor () -> Void)? {
  guard let value, let perform else { return nil }
  return { perform(value) }
}

extension NativeValue where Value: Equatable {
  func onChange(_ handler: @escaping @MainActor (Value) -> Void) -> Self {
    NativeValue(
      get: { value },
      set: {
        guard value != $0 else { return }
        value = $0
        handler($0)
      })
  }
}

extension NativeValue where Value == String {
  func prefixing(_ limit: Int) -> Self {
    NativeValue(get: { value }, set: { value = String($0.prefix(limit)) })
  }
}

extension NativeValue where Value == String? {
  func orEmpty() -> NativeValue<String> {
    NativeValue<String>(get: { value ?? "" }, set: { value = $0 })
  }
}

extension NativeSlot {
  func display(_ view: NativeView?) { (content, isHidden) = (view, view == nil) }
}

extension NativeStack {
  static func row(
    spacing: CGFloat = Theme.Spacing.small, insets: ContentInsets = .zero,
    alignment: Alignment = .center, _ views: [NativeView?] = []
  ) -> NativeStack {
    NativeStack(
      .horizontal, spacing: spacing, insets: insets, alignment: alignment,
      views: views.compactMap(\.self))
  }
  static func column(
    spacing: CGFloat = Theme.Spacing.small, insets: ContentInsets = .zero,
    alignment: Alignment = .fill, _ views: [NativeView?] = []
  ) -> NativeStack {
    NativeStack(
      .vertical, spacing: spacing, insets: insets, alignment: alignment,
      views: views.compactMap(\.self))
  }
  static func spread(
    _ primary: NativeView, _ trailing: [NativeView?] = [], spacing: CGFloat = Theme.Spacing.small,
    insets: ContentInsets = .zero, alignment: Alignment = .center
  ) -> NativeStack {
    let stack = row(spacing: spacing, insets: insets, alignment: alignment)
    stack.append(primary, share: 1)
    for view in trailing.compactMap(\.self) { stack.append(view) }
    return stack
  }
  static func iconRow(
    _ icon: NativeView, fixed: CGFloat = 0, _ body: NativeView, trailing: [NativeView?] = [],
    spacing: CGFloat = Theme.Spacing.medium, insets: ContentInsets = .zero,
    alignment: Alignment = .start
  ) -> NativeStack {
    let stack = row(spacing: spacing, insets: insets, alignment: alignment)
    if fixed > 0 { stack.append(icon, fixed: fixed) } else { stack.append(icon) }
    stack.append(body, share: 1)
    for view in trailing.compactMap(\.self) { stack.append(view) }
    return stack
  }
  func set(_ views: [NativeView?]) { setViews(views.compactMap(\.self)) }
}

extension TabMenuEntry {
  static func item(
    _ title: String, symbol: String? = nil, id: String? = nil, help: String? = nil,
    enabled: Bool = true, run: @escaping @MainActor () -> Void
  ) -> TabMenuEntry {
    .action(
      .init(title: title, symbol: symbol, identifier: id, help: help, enabled: enabled, run: run))
  }
}

enum PageButtonStyle {
  case plain
  case secondary
  case primary
}

final class PageSheet: NativeLayoutView {
  struct Validation {
    let enabled: Bool
    var busy = false
    var canCancelWhileBusy = false
    var reason: String?
  }
  let fields = NativeStack.column(spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large))
  private let validation = NativeObservation()
  private let title: NativeLabel
  private let cancel: NativeButton
  private let submit: NativeButton
  private let spinner = NativeSpinner(size: .small, spinning: false)
  private let actions = NativeStack.row(insets: .init(Theme.Spacing.large))
  private let context: NativeViewContext

  init(
    _ name: String, action: String, identifier: String, in context: NativeViewContext,
    cancel: @escaping @MainActor () -> Void, submit: @escaping @MainActor () -> Void
  ) {
    self.context = context
    title = NativeLabel(name, font: context.font(.headline), lines: 1)
    self.cancel = NativeButton("Cancel", role: .cancel, pressed: cancel)
    self.submit = NativeButton(action, role: .primary, id: identifier, pressed: submit)
    super.init(frame: .zero)
    (title.isHeading, spinner.isHidden) = (true, true)
    addSubview(assembleBody(name: name, action: action, identifier: identifier))
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func validate(_ read: @escaping @MainActor () -> Validation) {
    validation.observe { [weak self] in
      guard let self else { return }
      let state = read()
      submit.isEnabled = context.isEnabled && state.enabled && !state.busy
      cancel.isEnabled = !state.busy || state.canCancelWhileBusy
      submit.setHelp(state.reason)
      (spinner.isHidden, spinner.isSpinning) = (!state.busy, state.busy)
      actions.invalidateMeasurement()
      context.setInteractiveDismissDisabled(!cancel.isEnabled)
      syncNavigation()
    }
  }

  #if os(macOS)
    private func assembleBody(name: String, action: String, identifier: String) -> NativeStack {
      for btn in [cancel, submit] { (btn.bezelStyle, btn.controlSize) = (.push, .large) }
      let header = NativeStack(
        insets: .init(top: Theme.Spacing.large, leading: Theme.Spacing.large), views: [title])
      let body = NativeStack(views: [header])
      body.append(NativeScrollPane(content: fields), share: 1)
      body.append(NativeRule(.horizontal))
      actions.append(spinner)
      actions.appendSpace()
      for btn in [cancel, submit] { actions.append(btn) }
      body.append(actions)
      return body
    }
    private func syncNavigation() {}
  #else
    private var navigationItem: UINavigationItem?
    private var confirmItem: UIBarButtonItem?
    private func assembleBody(name: String, action: String, identifier: String) -> NativeStack {
      for item in [cancel, title, spinner, submit] as [NativeView] {
        actions.append(item, share: item === title ? 1 : 0)
      }
      let body = NativeStack(views: [actions])
      body.append(NativeScrollPane(content: fields), share: 1)
      attachmentDidChange = { [weak self] attached in
        if attached { self?.installNavigation(title: name, action: action, identifier: identifier) }
      }
      return body
    }
    private func installNavigation(title: String, action: String, identifier: String) {
      guard let owner = containingController, owner.navigationController != nil else { return }
      let item = owner.navigationItem
      (navigationItem, item.title, item.largeTitleDisplayMode) = (item, title, .never)
      item.leftBarButtonItem = UIBarButtonItem(
        systemItem: .cancel,
        primaryAction: UIAction { [weak self] _ in self?.cancel.performPress() })
      confirmItem = UIBarButtonItem(
        title: action, primaryAction: UIAction { [weak self] _ in self?.submit.performPress() })
      confirmItem?.accessibilityIdentifier = identifier
      actions.isHidden = true
      syncNavigation()
      invalidateMeasurement()
    }
    private func syncNavigation() {
      guard let item = navigationItem else { return }
      (item.leftBarButtonItem?.isEnabled, confirmItem?.isEnabled) = (
        cancel.isEnabled, submit.isEnabled
      )
      item.rightBarButtonItem =
        spinner.isHidden ? confirmItem : UIBarButtonItem(customView: NativeSpinner(size: .small))
    }
  #endif
}

final class PageColumn: NativeLayoutView {
  let fields: NativeStack
  private let maximum: CGFloat
  init(
    maximum: CGFloat = Theme.inboxWidth, spacing: CGFloat = Theme.Spacing.section,
    insets: ContentInsets = .init(Theme.Spacing.gutter)
  ) {
    (self.maximum, fields) = (maximum, NativeStack.column(spacing: spacing, insets: insets))
    super.init(frame: .zero)
    addSubview(fields)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    fields.contentSizeThatFits(width: min(limit.width ?? maximum, maximum))
  }
  override func arrange(in rect: CGRect) {
    let width = min(maximum, rect.width)
    fields.place(x: floor(rect.midX - width / 2), y: rect.minY, width: width, height: rect.height)
  }
}

class AdaptivePage: NativeLayoutView {
  private var lastContext = NativeViewContext()
  private(set) var context = NativeViewContext()
  var narrowBelow: CGFloat { 560 }
  override init(frame: CGRect) {
    super.init(frame: frame)
    observeHorizontalSizeClass()
  }
  private func resolveContext(width: CGFloat) -> NativeViewContext {
    var copy = lastContext
    copy.presentationAnchor = self
    if isCompactWidth || (width > 0 && width < narrowBelow) { copy.layoutWidth = .compact }
    return copy
  }
  func show(in context: NativeViewContext) {
    lastContext = context
    redraw(width: bounds.width)
  }
  func redraw(width: CGFloat) {
    context = resolveContext(width: width)
    render()
  }
  func render() {}
  override func arrange(in rect: CGRect) {
    if context.layoutWidth != resolveContext(width: rect.width).layoutWidth {
      redraw(width: rect.width)
    }
    super.arrange(in: rect)
  }
}

class ScrollPage: AdaptivePage {
  let page: PageColumn
  var usesAdaptiveGutter: Bool { true }
  init(spacing: CGFloat = Theme.Spacing.large) {
    page = PageColumn(spacing: spacing)
    super.init(frame: .zero)
    addSubview(NativeScrollPane(content: page))
  }
  override func render() {
    if usesAdaptiveGutter {
      page.fields.insets = .init(
        horizontal: AutomationStyle.gutter(context.layoutWidth), vertical: Theme.Spacing.extraLarge)
    }
    page.fields.backdrop = ThemeBackdrop(.canvas, in: context)
    renderContent()
  }
  func renderContent() {}
}

final class PageCard: ContentMenuHost {
  private var hoverTracker: NativeHoverTracker?
  init(
    _ stack: NativeStack, in context: NativeViewContext,
    entries: @escaping @MainActor (NativeView) -> [TabMenuEntry] = { _ in [] }
  ) {
    super.init(stack, entries: entries)
    stack.backdrop = AutomationStyle.card(in: context)
    hoverTracker = onHover { [weak stack] in
      stack?.backdrop = AutomationStyle.card(in: context, highlighted: $0)
    }
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}

extension NativeViewContext {
  func pageHeading(_ title: String) -> NativeView {
    let heading = text(title, style: .title1, weight: .bold)
    heading.configureAccessibility(role: .header)
    return heading
  }
  func backRow(_ title: String, id: String, action: @escaping @MainActor () -> Void) -> NativeView {
    NativeStack.row([
      button(title, symbol: "chevron.backward", help: "Back to \(title)", id: id, action: action)
    ])
  }
  func cardSection(_ views: [NativeView?]) -> NativeStack { cardSection(nil, views) }
  func cardSection(_ title: String?, _ views: [NativeView?]) -> NativeStack {
    formSection(title, views: views.compactMap(\.self))
  }
  func text(
    _ value: String, style: NativeFont.TextStyle = .body, weight: NativeFont.Weight? = nil,
    color: NativeColor = .primaryText, lines: Int = 0
  ) -> ContentLabel {
    contentLabel(value, font: font(style, weight: weight), color: color, lines: lines)
  }
  func labeledPair(
    _ title: String, _ control: NativeView, minimumLeading: CGFloat = 150,
    spacing: CGFloat = Theme.Spacing.medium
  ) -> ContentPair {
    ContentPair(text(title), control, minimumLeading: minimumLeading, spacing: spacing)
  }
  func button(
    _ title: String, symbol: String? = nil, iconOnly: Bool = false,
    style: PageButtonStyle = .plain, help: String? = nil, id: String? = nil, enabled: Bool = true,
    action: @escaping @MainActor () -> Void
  ) -> ContentAction {
    let control = ContentAction(title, symbol: symbol, iconOnly: iconOnly, in: self, action: action)
    if style != .plain { control.applyProminentChrome(primary: style == .primary, in: self) }
    control.isEnabled = isEnabled && enabled
    if let help { control.explain(help) }
    if let id { control.identify(id) }
    return control
  }
  func textField(
    _ prompt: String, text: NativeValue<String>, id: String? = nil, label: String? = nil,
    lines: ClosedRange<Int> = 1...1, verbatim: Bool = false, focus: Bool = false
  ) -> ContentField {
    let field = ContentField(prompt, text: text, lines: lines, in: self)
    if let id { field.identifyEditor(id) }
    if let label { (lines.upperBound > 1 ? field : field.field).describeContent(label) }
    if verbatim { field.setVerbatim() }
    if focus { field.focusWhenShown() }
    return field
  }
  func pressable(
    _ content: NativeView, label: String, id: String, enabled: Bool = true, help: String? = nil,
    action: @escaping @MainActor () -> Void
  ) -> PressableContent {
    let control = PressableContent(content, label: label, in: self, action: action)
    control.button.isEnabled = isEnabled && enabled
    control.button.identify(id)
    if let help { control.button.explain(help) }
    return control
  }
  func errorBanner(
    _ message: String, detail: String? = nil, actionTitle: String? = nil, id: String? = nil,
    action: (@MainActor () -> Void)? = nil
  ) -> NativeView {
    let copy = NativeStack.column(
      spacing: Theme.Spacing.tiny,
      [text(message), detail.map { text($0, style: .caption1, color: .secondaryText, lines: 2) }])
    let act = actionTitle.flatMap { title in
      action.map { ContentAction(title, in: self, action: $0) }
    }
    let line = NativeStack.iconRow(
      contentIcon("exclamationmark.triangle.fill", color: .systemRed), copy, trailing: [act],
      spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium), alignment: .center)
    line.backdrop = AutomationStyle.card(in: self)
    if let id { line.identify(id) }
    return line
  }
  func dismissibleError(_ message: String, dismiss: (@MainActor () -> Void)?) -> NativeView {
    errorBanner(message, actionTitle: "Dismiss", action: dismiss)
  }
  func loadingRow(_ title: String, verticalPadding: CGFloat = 48) -> NativeView {
    let row = NativeStack.row(insets: .init(horizontal: 0, vertical: verticalPadding))
    row.appendSpace()
    row.append(NativeSpinner(size: .small))
    row.append(text(title, color: .secondaryText))
    row.appendSpace()
    row.describeContent(title)
    return row
  }
  func loadMoreButton(
    _ title: String, loading: Bool, id: String? = nil, centered: Bool = false,
    spinner: Bool = false, action: @escaping @MainActor () -> Void
  ) -> NativeView {
    let control = button(
      loading && !spinner ? "Loading…" : title, id: id, enabled: !loading, action: action)
    guard centered || spinner else { return control }
    let bar = NativeStack.row()
    if centered { bar.appendSpace() }
    if loading && spinner { bar.append(NativeSpinner(size: centered ? .small : .mini)) }
    bar.append(control)
    if centered { bar.appendSpace() }
    return bar
  }
  func segmentedPicker<Option: Equatable>(
    _ title: String, options: [Option], label: (Option) -> String,
    selection: NativeValue<Option>, id: String, onChange: (@MainActor (Option) -> Void)? = nil
  ) -> ContentSegments {
    let chosen = NativeValue<Int>(
      get: { options.firstIndex(of: selection.value) ?? 0 },
      set: { index in
        guard options.indices.contains(index), selection.value != options[index] else { return }
        selection.value = options[index]
        onChange?(options[index])
      })
    let picker = ContentSegments(title, labels: options.map(label), selection: chosen, in: self)
    picker.content?.identify(id)
    return picker
  }
  func disclosureToggle(
    _ title: String, expanded: Bool, id: String, toggle: @escaping @MainActor () -> Void
  ) -> ContentAction {
    let control = button(
      title, symbol: expanded ? "chevron.down" : "chevron.forward", id: id, action: toggle)
    control.configureAccessibility(value: expanded ? "Expanded" : "Collapsed")
    return control
  }
  func pageGrid<Item>(
    _ items: [Item], columns: Int, spacing: CGFloat = Theme.Spacing.medium,
    cell: (Item) -> NativeView
  ) -> NativeStack {
    let count = layoutWidth == .compact ? 1 : max(1, columns)
    let grid = NativeStack.column(spacing: spacing)
    for index in stride(from: 0, to: items.count, by: count) {
      let row = NativeStack.row(spacing: spacing, alignment: .fill)
      for offset in 0..<count {
        if index + offset < items.count {
          row.append(cell(items[index + offset]), share: 1)
        } else {
          row.appendSpace()
        }
      }
      grid.append(row)
    }
    return grid
  }
}

final class PageDatePicker: NativeSlot {
  enum Component {
    case date
    case time
  }
  private let selection: NativeValue<Date>
  private let observation = NativeObservation()
  private let picker = PlatformDatePicker()

  init(
    _ title: String, selection: NativeValue<Date>, component: Component = .date,
    identifier: String? = nil, showsTitle: Bool = true,
    bounds: @escaping @MainActor () -> ClosedRange<Date> = { .distantPast ... .distantFuture },
    in context: NativeViewContext
  ) {
    self.selection = selection
    super.init(frame: .zero)
    picker.describeContent(title)
    picker.identify(identifier)
    (picker.isEnabled, picker.locale) = (context.isEnabled, context.locale)
    picker.configureDatePicker(component: component, target: self, action: #selector(picked))
    content = showsTitle ? NativeStack.row([context.text(title), picker]) : picker
    observation.observe { [weak self] in
      guard let self else { return }
      let range = bounds()
      let date = min(range.upperBound, max(selection.value, range.lowerBound))
      picker.setDateBounds(range)
      if picker.dateSelection != date { picker.dateSelection = date }
    }
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  @objc private func picked() {
    let value = picker.dateSelection
    if selection.value != value { selection.value = value }
  }
}

final class ScheduleStepper: NativeSlot {
  private let stepper: NativeStepper
  private let observation = NativeObservation()
  init(
    _ value: NativeValue<Int>, range: ClosedRange<Int>, identifier: String,
    in context: NativeViewContext, label: @escaping @MainActor (Int) -> String
  ) {
    stepper = NativeStepper(
      value: Double(value.value), range: Double(range.lowerBound)...Double(range.upperBound),
      id: identifier, onChange: { value.value = Int($0.rounded()) })
    super.init(frame: .zero)
    stepper.isEnabled = context.isEnabled
    let caption = context.text("")
    content = ContentPair(caption, stepper, minimumLeading: 100, spacing: Theme.Spacing.small)
    observation.bind(
      { value.value },
      update: { [weak self] next in
        guard let self else { return }
        let title = label(next)
        caption.setContent(title)
        stepper.configureAccessibility(label: title)
        stepper.value = Double(next)
        invalidateMeasurement()
      })
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}

#if os(macOS)
  private typealias PlatformDatePicker = NSDatePicker
  extension NSDatePicker {
    fileprivate var dateSelection: Date {
      get { dateValue }
      set { dateValue = newValue }
    }
    fileprivate func configureDatePicker(
      component: PageDatePicker.Component, target: AnyObject, action: Selector
    ) {
      (datePickerElements, datePickerStyle, self.target, self.action) = (
        component == .date ? .yearMonthDay : .hourMinute, .textFieldAndStepper, target, action
      )
    }
    fileprivate func setDateBounds(_ range: ClosedRange<Date>) {
      (minDate, maxDate) = (range.lowerBound, range.upperBound)
    }
  }
  extension ContentAction {
    func styleWeekdayPill(selected: Bool, in context: NativeViewContext) {
      (bezelStyle, isBordered, bezelColor) = (
        .circular, selected, selected ? context.controlAccent : nil
      )
    }
    func setCommandReturnShortcut() {
      (keyEquivalent, keyEquivalentModifierMask) = ("\r", [.command])
    }
  }
  extension ContentField { func setEmailInput() {} }
  extension NativeSegments {
    func setSegmentEnabled(_ enabled: Bool, at index: Int) {
      setEnabled(enabled, forSegment: index)
    }
  }
  extension NativeButton {
    func styleDisclosureLink(font: NativeFont, rtl: Bool) {
      (alignment, self.font, contentTintColor) = (rtl ? .right : .left, font, .secondaryLabel)
    }
  }
  extension NativeLayoutView { func observeHorizontalSizeClass() {} }
  extension NativeScrollView {
    func configureTwoAxisScroll(document: NativeView) {
      document.wantsLayer = true
      (drawsBackground, hasVerticalScroller, hasHorizontalScroller, autohidesScrollers) = (
        false, true, true, true
      )
      documentView = document
    }
    func setCanvasContentSize(_ size: CGSize) {}
  }
  extension NativeView {
    var isCompactWidth: Bool { false }
    var containsFocusedResponder: Bool {
      guard let responder = unsafe window?.firstResponder as? NSView else { return false }
      return responder === self || responder.isDescendant(of: self)
    }
    func hideFromAccessibility() {
      setAccessibilityElement(false)
      setAccessibilityChildren([])
    }
    func fadeOut(duration: TimeInterval) {
      NSAnimationContext.runAnimationGroup {
        $0.duration = duration
        animator().alphaValue = 0
      }
    }
    func setReviewMaxLines(_ lines: Int) { (self as? NSTextField)?.maximumNumberOfLines = lines }
  }
#else
  private typealias PlatformDatePicker = UIDatePicker
  extension UIDatePicker {
    fileprivate var dateSelection: Date {
      get { date }
      set { date = newValue }
    }
    fileprivate func configureDatePicker(
      component: PageDatePicker.Component, target: AnyObject, action: Selector
    ) {
      (datePickerMode, preferredDatePickerStyle) = (component == .date ? .date : .time, .compact)
      addTarget(target, action: action, for: .valueChanged)
    }
    fileprivate func setDateBounds(_ range: ClosedRange<Date>) {
      (minimumDate, maximumDate) = (range.lowerBound, range.upperBound)
    }
  }
  extension ContentAction {
    func styleWeekdayPill(selected: Bool, in context: NativeViewContext) {
      guard selected else { return }
      applyProminentChrome(primary: true, in: context)
      (configuration?.cornerStyle, configuration?.contentInsets) = (.capsule, .zero)
    }
    func setCommandReturnShortcut() {}
  }
  extension ContentField {
    func setEmailInput() {
      (field.autocapitalizationType, field.autocorrectionType) = (.none, .no)
      (field.textContentType, field.keyboardType) = (.emailAddress, .emailAddress)
    }
  }
  extension NativeSegments {
    func setSegmentEnabled(_ enabled: Bool, at index: Int) {
      setEnabled(enabled, forSegmentAt: index)
    }
  }
  extension NativeButton {
    func styleDisclosureLink(font: NativeFont, rtl: Bool) {
      (contentHorizontalAlignment, tintColor) = (.leading, .secondaryLabel)
      configuration?.baseForegroundColor = .secondaryLabel
    }
  }
  extension NativeLayoutView {
    func observeHorizontalSizeClass() {
      registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (view: NativeLayoutView, _) in
        view.requestLayout()
      }
    }
  }
  extension NativeScrollView {
    func configureTwoAxisScroll(document: NativeView) {
      contentInsetAdjustmentBehavior = .never
      addSubview(document)
    }
    func setCanvasContentSize(_ size: CGSize) { contentSize = size }
  }
  extension NativeView {
    var isCompactWidth: Bool { traitCollection.horizontalSizeClass == .compact }
    var containsFocusedResponder: Bool {
      isFocused || isFirstResponder || subviews.contains { $0.containsFocusedResponder }
    }
    func hideFromAccessibility() { accessibilityElementsHidden = true }
    func fadeOut(duration: TimeInterval) {
      UIView.animate(withDuration: duration) { self.alpha = 0 }
    }
    func setReviewMaxLines(_ lines: Int) {
      (self as? UITextView)?.textContainer.maximumNumberOfLines = lines
    }
  }
#endif

/// A viewer's shortcut to a pinned gadget.
nonisolated public struct GadgetPin: Hashable, Sendable, Identifiable {
  /// The identifier used to open the gadget.
  public let id: String
  /// Its sidebar title.
  public let name: String
  /// Creates a shortcut from a pinned directory entry.
  public init(id: String, name: String) { (self.id, self.name) = (id, name) }
}

/// Opens the native gadget directory for a signed-in viewer.
public struct OpenGadgetsAction: Sendable {
  nonisolated struct ShelfID: Hashable, Sendable {
    let account: String
    let revision: Int
  }
  let shelfID: ShelfID
  let loadPins: @MainActor @Sendable () async throws -> [GadgetPin]
  let openPin: @MainActor @Sendable (String) -> Void
  let refresh: @MainActor @Sendable () -> Void
  private let open: @MainActor @Sendable (String?) -> Void

  /// Creates the gadget directory action for an account revision.
  public init(
    account: String, revision: Int, open: @escaping @MainActor @Sendable (String?) -> Void,
    openPin: @escaping @MainActor @Sendable (String) -> Void,
    refresh: @escaping @MainActor @Sendable () -> Void,
    loadPins: @escaping @MainActor @Sendable () async throws -> [GadgetPin]
  ) {
    shelfID = ShelfID(account: account, revision: revision)
    (self.loadPins, self.openPin, self.refresh, self.open) = (loadPins, openPin, refresh, open)
  }
  /// Opens the library, or the gadgets linked to a session for this viewer.
  @MainActor public func callAsFunction(_ sessionID: String?) { open(sessionID) }
}

extension NativeViewContext {
  /// The server offers gadgets in this window.
  public var openGadgets: OpenGadgetsAction? {
    get { self[OpenGadgetsOption.self] }
    set { self[OpenGadgetsOption.self] = newValue }
  }
  private enum OpenGadgetsOption: NativeContextKey {
    static let defaultValue: OpenGadgetsAction? = nil
  }
}
