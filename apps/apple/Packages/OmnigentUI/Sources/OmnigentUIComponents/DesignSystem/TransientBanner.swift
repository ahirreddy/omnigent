import Accessibility
public import Foundation
public import OmnigentPlatform
import QuartzCore

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Connection status line shown while reconnecting, unreachable, or freshly reconnected.
nonisolated public enum ConnectionBannerState: Hashable, Sendable {
  case reconnecting(detail: String?)
  case unreachable(detail: String?)
  case reconnected
  /// Banner headline.
  public var title: String {
    switch self {
    case .reconnecting: "Connection lost. Reconnecting\u{2026}"
    case .unreachable: "Can\u{2019}t reach the server"
    case .reconnected: "Reconnected"
    }
  }
  /// Optional reason detail.
  public var detail: String? {
    if case .reconnecting(let detail) = self { return detail }
    if case .unreachable(let detail) = self { return detail }
    return nil
  }
  /// VoiceOver announcement posted when the status kind changes.
  public var announcement: String {
    switch self {
    case .reconnecting: "Connection lost. Reconnecting."
    case .unreachable: "Can\u{2019}t reach the server."
    case .reconnected: "Reconnected"
    }
  }
  var kind: Int {
    switch self {
    case .reconnecting: 0
    case .unreachable: 1
    case .reconnected: 2
    }
  }
}
/// Connection status bar displayed above detail panes, announcing kind transitions to VoiceOver.
public struct ConnectionStatusBanner {
  fileprivate let state: ConnectionBannerState
  fileprivate let retry: (@MainActor () -> Void)?
  /// Creates the connection status banner.
  public init(state: ConnectionBannerState, retry: (@MainActor () -> Void)? = nil) {
    (self.state, self.retry) = (state, retry)
  }
  /// Creates the connection status banner view.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let line = ConnectionLine(frame: .zero)
    line.show(self, in: context)
    return line
  }
  /// Updates an existing banner view in place.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ConnectionLine)?.show(self, in: context)
  }
  fileprivate var identifier: String {
    switch state {
    case .reconnecting: "connection.reconnecting"
    case .unreachable: "connection.unreachable"
    case .reconnected: "connection.reconnected"
    }
  }
}
private final class ConnectionLine: NativeSlot {
  private let line = NativeStack(
    .horizontal, spacing: Theme.Spacing.small, insets: ContentInsets(horizontal: 12, vertical: 6))
  private let label = contentLabel("", font: .preferredFont(forTextStyle: .callout))
  private let detail = contentLabel(
    "", font: .preferredFont(forTextStyle: .caption1), color: .secondaryText, lines: 2)
  private let icon = NativeSlot()
  private let retry = ContentAction("Retry Now", in: NativeViewContext()) {}
  private var status: ConnectionBannerState?
  override init(frame: CGRect) {
    super.init(frame: frame)
    content = line
    line.append(icon)
    line.append(NativeStack(spacing: 1, views: [label, detail]), share: 1)
    line.append(retry.named("connection.retry"))
    attachmentDidChange = { [weak self] attached in if attached { self?.announce() } }
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  func show(_ source: ConnectionStatusBanner, in context: NativeViewContext) {
    let state = source.state
    let changedKind = status?.kind != state.kind
    status = state
    identify(source.identifier)
    label.setContent(state.title)
    detail.setContent(state.detail ?? "")
    (label.font, detail.font, detail.isHidden) = (
      context.font(.callout, weight: .medium), context.font(.caption1), state.detail == nil
    )
    retry.isHidden = source.retry == nil || state == .reconnected
    retry.isEnabled = context.isEnabled
    retry.invoke = source.retry ?? {}
    let tint: NativeColor
    switch state {
    case .reconnecting:
      if changedKind {
        let spinner = NativeSpinner(size: .small)
        spinner.configureAccessibility(isElement: false)
        icon.content = spinner
      }
      tint = .clear
    case .unreachable:
      icon.content = contentIcon("wifi.exclamationmark", color: Theme.warning.resolve(in: context))
      tint = .systemOrange
    case .reconnected:
      icon.content = contentIcon("checkmark.circle.fill", color: Theme.success.resolve(in: context))
      tint = .systemGreen
    }
    let bar = (line.backdrop as? ThemeBackdrop) ?? ThemeBackdrop(.bar, in: context)
    bar.configure(.bar, in: context)
    line.backdrop = bar
    bar.setSurface(background: tint.applyingOpacity(0.1))
    if changedKind && isAttachedToWindow { announce() }
    line.invalidateMeasurement()
  }
  private func announce() {
    if let status { AccessibilityNotification.Announcement(status.announcement).post() }
  }
}
/// Short confirmation toast, optionally offering one action button.
nonisolated public struct TransientBanner: Hashable, Sendable, Identifiable {
  /// Unique token restarting the timer when identical messages repeat.
  public var id = UUID()
  /// Confirmation message text.
  public var message: String
  /// Optional action button title.
  public var actionTitle: String?
  /// Optional SF Symbol overriding the presenter's default icon.
  public var symbol: String?
  /// Keeps the banner on screen until cleared or dismissed.
  public var persists = false
  /// Creates a transient banner.
  public init(message: String, actionTitle: String? = nil) {
    (self.message, self.actionTitle) = (message, actionTitle)
  }
}
extension NativeView {
  /// Overlays a transient confirmation toast without intercepting input outside it.
  public func transientBanner(
    _ banner: NativeValue<TransientBanner?>, in context: NativeViewContext,
    duration: Duration? = .seconds(4), symbol: String = "checkmark.circle",
    dismissible: Bool = false, action: (@MainActor (TransientBanner) -> Void)? = nil
  ) -> NativeView {
    TransientBannerPresenter(
      content: self, banner: banner, context: context, duration: duration,
      symbol: symbol, dismissible: dismissible, action: action)
  }
}
final class TransientBannerPresenter: NativeSlot {
  private let banner: NativeValue<TransientBanner?>
  private let action: (@MainActor (TransientBanner) -> Void)?
  private let duration: Duration?
  private let symbol: String
  private let dismissible: Bool
  private let observation = NativeObservation()
  private var (timer, displayed): (Task<Void, Never>?, TransientBanner?) = (nil, nil)
  private var bar: NativeStack?
  var context: NativeViewContext
  init(
    content: NativeView?, banner: NativeValue<TransientBanner?>, context: NativeViewContext,
    duration: Duration? = .seconds(4), symbol: String = "checkmark.circle",
    dismissible: Bool = false, action: (@MainActor (TransientBanner) -> Void)? = nil
  ) {
    (self.banner, self.action, self.duration, self.symbol, self.dismissible, self.context) = (
      banner, action, duration, symbol, dismissible, context
    )
    super.init(frame: .zero)
    self.content = content
    attachmentDidChange = { [weak self] mounted in
      guard let self else { return }
      if mounted {
        observation.bind({ banner.value }, update: { [weak self] in self?.display($0) })
      } else {
        observation.cancel()
        display(nil as TransientBanner?)
      }
    }
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  deinit { timer?.cancel() }
  override func arrange(in rect: CGRect) {
    content?.place(in: rect)
    guard let bar else { return }
    let margin = Theme.Spacing.large
    let width = min(max(0, rect.width - 2 * margin), bar.contentSizeThatFits().width)
    let height = bar.contentSizeThatFits(width: width).height
    bar.place(
      x: rect.midX - width / 2, y: max(0, rect.maxY - margin - height), width: width, height: height
    )
  }
  func display(_ current: TransientBanner?) {
    guard current != displayed else { return }
    displayed = current
    timer?.cancel()
    bar?.removeFromSuperview()
    bar = nil
    guard let current else { return }
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.medium,
      insets: ContentInsets(horizontal: Theme.Spacing.large, vertical: Theme.Spacing.small))
    row.append(contentIcon(current.symbol ?? symbol))
    row.append(contentLabel(current.message, font: context.font(.callout)), share: 1)
    if let title = current.actionTitle, let action {
      row.append(
        ContentAction(title, in: context) { [weak self] in
          action(current)
          self?.hide(current)
        }.named("transient-banner-action"))
    }
    if dismissible {
      row.append(
        ContentAction("Dismiss", symbol: "xmark", iconOnly: true, in: context) { [weak self] in
          self?.hide(current)
        }.named("transient-banner-dismiss"))
    }
    row.backdrop = ThemeBackdrop(.glass(), in: context, radius: 24)
    bar = row.named("transient-banner")
    addSubview(row)
    requestLayout()
    animate(row)
    AccessibilityNotification.Announcement(current.message).post()
    guard !current.persists, let duration else { return }
    timer = Task { [weak self] in
      do { try await Task.sleep(for: Theme.Timing.pause(duration)) } catch { return }
      self?.hide(current)
    }
  }
  private func animate(_ row: NativeStack) {
    guard !context.accessibilityReduceMotion, Theme.Motion.feedback > 0,
      let layer = row.backingLayer
    else { return }
    func anim(_ keyPath: String, from: Any, to: Any) -> CABasicAnimation {
      let animation = CABasicAnimation(keyPath: keyPath)
      (animation.fromValue, animation.toValue) = (from, to)
      return animation
    }
    let group = CAAnimationGroup()
    (group.animations, group.duration, group.timingFunction) = (
      [
        anim("transform.translation.y", from: Theme.Spacing.large, to: 0),
        anim("opacity", from: 0, to: 1),
      ],
      Theme.Motion.feedback, CAMediaTimingFunction(name: .easeOut)
    )
    layer.add(group, forKey: "banner-enter")
  }
  private func hide(_ current: TransientBanner) {
    guard banner.value?.id == current.id else { return }
    banner.value = nil
    display(nil as TransientBanner?)
  }
}
/// Copies text to the pasteboard and shows a confirmation banner when inside a host.
public struct CopyAction: Equatable {
  let presenter: CopyConfirmationPresenter?
  /// Copies text to the pasteboard and displays a transient confirmation message.
  @MainActor public func callAsFunction(_ text: String, confirmation: String) {
    Pasteboard.copy(text)
    presenter?.confirm?(confirmation)
  }
  func filePath(_ text: String) {
    presenter?.confirm?(Pasteboard.write(text) ? "Copied path" : "Couldn't copy the path")
  }
  /// Equal when backed by the same window presenter.
  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.presenter === rhs.presenter }
}
@MainActor
final class CopyConfirmationPresenter {
  var confirm: (@MainActor (String) -> Void)?
}
extension NativeViewContext {
  var copyFileCitation: @MainActor (String) -> Void {
    let (links, copy) = (workspaceFileLinks, copyWithConfirmation)
    return { cited in
      copy.filePath(links?.copyPath(for: cited) ?? WorkspacePaths.citation(cited).path)
    }
  }
  /// Copies with a confirmation toast; copies silently outside a confirmation host.
  public var copyWithConfirmation: CopyAction {
    get { self[CopyWithConfirmationOption.self] }
    set { self[CopyWithConfirmationOption.self] = newValue }
  }
  private enum CopyWithConfirmationOption: NativeContextKey {
    static let defaultValue = CopyAction(presenter: nil)
  }
}
/// Hosts one copy confirmation overlay per window, preserving its timer across context updates.
public final class CopyConfirmationHost: NativeLayoutView {
  private let presenter = CopyConfirmationPresenter()
  private let banner = NativeValue<TransientBanner?>.local(nil)
  private let overlay: TransientBannerPresenter
  /// Child context whose copy action routes confirmations to this host.
  public private(set) var context: NativeViewContext
  /// Creates the confirmation host for a window.
  public init(in context: NativeViewContext) {
    self.context = context
    overlay = TransientBannerPresenter(content: nil, banner: banner, context: context)
    super.init(frame: .zero)
    presenter.confirm = { [weak self] message in
      guard let self else { return }
      let current = TransientBanner(message: message)
      banner.value = current
      overlay.display(current)
      #if os(iOS)
        UINotificationFeedbackGenerator(view: self).notificationOccurred(.success)
      #endif
    }
    update(context)
    addSubview(overlay)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  /// Refreshes window values while keeping the same copy confirmation presenter.
  public func update(_ context: NativeViewContext) {
    self.context = context
    self.context.copyWithConfirmation = CopyAction(presenter: presenter)
    overlay.context = self.context
  }
  /// Workspace content displayed beneath the confirmation toast.
  public var content: NativeView? {
    get { overlay.content }
    set { overlay.content = newValue }
  }
  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    overlay.preferredSize(in: limit)
  }
}
extension NativeViewContext {
  /// Wraps a root view in a window's copy-confirmation host.
  public func copyConfirmations(_ build: (NativeViewContext) -> NativeView) -> NativeView {
    let host = CopyConfirmationHost(in: self)
    host.content = build(host.context)
    return host
  }
}
struct ConfirmedCopyButton {
  let title: String
  let systemImage: String
  let text: String
  let confirmation: String
  func entry(in context: NativeViewContext) -> TabMenuEntry {
    .action(
      .init(title: title, symbol: systemImage) { [copy = context.copyWithConfirmation] in
        copy(text, confirmation: confirmation)
      })
  }
}
/// Single-line or multi-line text field bound to a `NativeValue<String>`.
@MainActor public final class ContentField: NativeLayoutView {
  /// Navigation and editing keys that a form can intercept before the editor handles them.
  public enum Key { case moveUp, moveDown, accept, cancel }
  /// Returns true when the form handles a key and the editor should skip it.
  public var keyPressed: (@MainActor (Key) -> Bool)? { didSet { syncSingleLineHooks() } }
  /// Invoked when the user submits the field.
  public var onSubmit: (@MainActor () -> Void)? { didSet { syncSingleLineHooks() } }
  /// Reports the selected text range, or nil when multiline editing ends.
  public var onSelection: (@MainActor (NSRange?) -> Void)?
  var onActivate: (@MainActor () -> Void)?
  private var binding: NativeValue<String>
  private let observation = NativeObservation()
  private let lines: ClosedRange<Int>
  private let input: NativeTextField
  fileprivate let placeholder: ContentLabel?
  fileprivate var updating = false
  fileprivate var lineHeight: CGFloat
  #if os(macOS)
    /// Underlying AppKit text field used for single-line and secure input.
    public let field: NSTextField
    fileprivate typealias NativeTextView = NSTextView
    fileprivate let editor: NativeTextView?
    fileprivate let scroll = NSScrollView()
    var multilineCommand: (@MainActor (NSTextView, Selector) -> Bool)?
  #else
    /// Underlying UIKit text field used for single-line and secure input.
    public let field: UITextField
    fileprivate typealias NativeTextView = UITextView
    fileprivate let editor: NativeTextView?
  #endif
  /// Creates a bound editor with a line range. Secure input always occupies one line.
  public init(
    _ prompt: String, text: NativeValue<String>, secure: Bool = false,
    lines: ClosedRange<Int> = 1...1, in context: NativeViewContext
  ) {
    (binding, self.lines) = (text, secure ? 1...1 : lines)
    let font = context.font(.body)
    lineHeight = font.lineHeight
    let single = NativeTextField(prompt, label: prompt, isSecure: secure, verbatim: false)
    single.clearOnDetach = false
    (input, field) = (single, single.textField)
    let multiline = self.lines.upperBound > 1
    placeholder =
      multiline ? contentLabel(prompt, font: font, color: .secondaryText, lines: 1) : nil
    editor = multiline ? Self.makeMultilineEditor() : nil
    super.init(frame: .zero)
    if let editor {
      (editor.font, editor.isEditable, editor.delegate) = (font, context.isEnabled, self)
      editor.describeContent(prompt)
      placeholder?.setInteractionEnabled(false)
      configurePlatformMultiline(editor)
      if let placeholder { addSubview(placeholder) }
    } else {
      (input.font, input.isEnabled) = (font, context.isEnabled)
      input.changed = { [weak self] _ in self?.changed() }
      addSubview(input)
    }
    bind(text)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  /// Switches the mounted editor to another text binding.
  public func bind(_ text: NativeValue<String>) {
    binding = text
    observation.bind({ text.value }, update: { [weak self] value in self?.display(value) })
  }
  /// Names the editable child even when a scroll view contains it.
  public func identifyEditor(_ identifier: String) {
    if let editor { editor.identify(identifier) } else { field.identify(identifier) }
  }
  /// Keeps paths, branch names, and syntax intact while typing.
  public func setVerbatim(uppercase: Bool = false) {
    input.verbatim = true
    applyPlatformVerbatim(uppercase: uppercase)
  }
  /// Updates the editor's typeface and recomputes its line height.
  public func setFont(_ font: NativeFont) {
    if let editor { editor.font = font } else { input.font = font }
    placeholder?.font = font
    lineHeight = font.lineHeight
    invalidateMeasurement()
  }
  /// Enables or disables input in the active editor.
  public func setEditable(_ enabled: Bool) {
    if let editor { editor.isEditable = enabled } else { input.isEnabled = enabled }
  }
  /// Focuses the editor and optionally selects a range in its text.
  public func focus(selection: NSRange? = nil) {
    display(binding.value)
    guard let editor else {
      input.focus()
      return
    }
    editor.focusKeyboard()
    if let selection { editor.applySelection(selection) }
  }
  private func syncSingleLineHooks() {
    guard editor == nil else { return }
    input.submitted =
      keyPressed != nil || onSubmit != nil
      ? { [weak self] in
        guard let self, self.keyPressed?(.accept) != true else { return }
        self.onSubmit?()
      } : nil
    input.escaped = keyPressed != nil ? { [weak self] in _ = self?.keyPressed?(.cancel) } : nil
  }
  private var current: String { editor?.plainText ?? input.value }
  fileprivate var hasMarkedText: Bool { editor?.isComposing ?? input.hasMarkedText }
  private func display(_ value: String) {
    placeholder?.isHidden = !value.isEmpty
    guard value != current, !hasMarkedText else { return }
    updating = true
    defer { updating = false }
    if let editor {
      editor.plainText = value
      invalidateMeasurement()
    } else {
      input.value = value
    }
  }
  fileprivate func changed() {
    guard !updating else { return }
    let value = current
    placeholder?.isHidden = !value.isEmpty
    if editor != nil { invalidateMeasurement() }
    guard !hasMarkedText else { return }
    if binding.value != value {
      binding.value = value
      let accepted = binding.value
      if accepted != value { display(accepted) }
    }
    if let editor { onSelection?(editor.activeSelection) }
  }
  #if os(macOS)
    /// Routes clicks over the empty-state placeholder straight into the multiline editor.
    public override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      if let editor, let placeholder, hit?.isDescendant(of: placeholder) == true { return editor }
      return hit
    }
  #endif
  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? max(160, field.intrinsicContentSize.width)
    guard let editor else {
      return CGSize(
        width: width, height: max(Theme.Control.target, field.intrinsicContentSize.height))
    }
    let maximum = CGFloat(lines.upperBound) * lineHeight + 15
    let minimum = CGFloat(lines.lowerBound) * lineHeight + 15
    return CGSize(
      width: width,
      height: max(
        minimum, min(maximum, measureMultilineHeight(editor, width: width, maximum: maximum))))
  }
  public override func arrange(in rect: CGRect) {
    guard let editor else {
      input.place(in: rect)
      return
    }
    layoutMultiline(editor, in: rect)
    placeholder?.place(
      in: CGRect(
        x: rect.minX + 9, y: rect.minY + 6, width: max(0, rect.width - 18), height: lineHeight))
  }
}
struct SearchField {
  let prompt: String
  @NativeValue var text: String
  var identifier: String?
  var isFocused: NativeValue<Bool>?
  var submit: (@MainActor () -> Void)?
  var escape: (@MainActor () -> Bool)?
  var moveSelection: (@MainActor (Bool) -> Void)?
  init(
    _ prompt: String, text: NativeValue<String>, identifier: String? = nil,
    isFocused: NativeValue<Bool>? = nil, submit: (@MainActor () -> Void)? = nil,
    escape: (@MainActor () -> Bool)? = nil
  ) {
    (self.prompt, _text, self.identifier, self.isFocused, self.submit, self.escape) = (
      prompt, text, identifier, isFocused, submit, escape
    )
  }
  func makeCoordinator() -> Coordinator { Coordinator(self) }
  final class Coordinator: NSObject {
    var field: SearchField
    var focusToken: Int?
    init(_ field: SearchField) { self.field = field }
    func changed(_ text: String) { if field.text != text { field.text = text } }
    func focusChanged(_ focused: Bool) {
      if let isFocused = field.isFocused, isFocused.wrappedValue != focused {
        isFocused.wrappedValue = focused
      }
    }
  }
}
#if os(macOS)
  extension NSTextView {
    fileprivate var plainText: String {
      get { string }
      set { string = newValue }
    }
    fileprivate var isComposing: Bool { hasMarkedText() }
    fileprivate var activeSelection: NSRange { selectedRange() }
    fileprivate func applySelection(_ selection: NSRange) { setSelectedRange(selection) }
  }
  extension ContentField: NSTextViewDelegate {
    private final class MultilineEditor: NSTextView {
      override func mouseDown(with event: NSEvent) {
        if isEditable { (delegate as? ContentField)?.onActivate?() }
        super.mouseDown(with: event)
      }
    }
    fileprivate static func makeMultilineEditor() -> NSTextView { MultilineEditor(frame: .zero) }
    fileprivate func applyPlatformVerbatim(uppercase: Bool) {
      field.allowsEditingTextAttributes = false
      if let editor {
        (
          editor.isAutomaticSpellingCorrectionEnabled, editor.isAutomaticTextReplacementEnabled,
          editor.isContinuousSpellCheckingEnabled
        ) = (false, false, false)
      }
    }
    fileprivate func measureMultilineHeight(
      _ editor: NSTextView, width: CGFloat, maximum: CGFloat
    ) -> CGFloat {
      let measured = editor.attributedString().boundingRect(
        with: CGSize(width: max(1, width - 20), height: maximum),
        options: [.usesLineFragmentOrigin, .usesFontLeading]
      ).height
      return ceil(measured) + 15 + (editor.string.hasSuffix("\n") ? lineHeight : 0)
    }
    fileprivate func layoutMultiline(_ editor: NSTextView, in rect: CGRect) {
      scroll.place(in: rect)
      let width = scroll.contentSize.width
      if editor.frame.width != width {
        editor.setFrameSize(
          CGSize(width: width, height: max(scroll.contentSize.height, editor.frame.height)))
      }
    }
    fileprivate func configurePlatformMultiline(_ editor: NSTextView) {
      (
        editor.isRichText, editor.isAutomaticQuoteSubstitutionEnabled,
        editor.isAutomaticDashSubstitutionEnabled, editor.allowsUndo, editor.isVerticallyResizable,
        editor.isHorizontallyResizable
      ) = (false, false, false, true, true, false)
      (editor.minSize, editor.maxSize, editor.textContainerInset, editor.autoresizingMask) = (
        .zero, CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
        CGSize(width: 3, height: 6), [.width]
      )
      unsafe editor.textContainer?.widthTracksTextView = true
      (
        scroll.hasVerticalScroller, scroll.autohidesScrollers, scroll.borderType,
        scroll.documentView
      ) = (true, true, .bezelBorder, editor)
      addSubview(scroll)
    }
    /// Publishes edits from the multiline editor.
    public func textDidChange(_ notification: Notification) { changed() }
    /// Reports the selection when multiline editing begins.
    public func textDidBeginEditing(_ notification: Notification) {
      onSelection?(editor?.selectedRange())
    }
    /// Forwards selection changes from the multiline editor.
    public func textViewDidChangeSelection(_ notification: Notification) {
      if !updating && !hasMarkedText { onSelection?(editor?.selectedRange()) }
    }
    /// Clears the reported selection when editing ends.
    public func textDidEndEditing(_ notification: Notification) { onSelection?(nil) }
    /// Routes multiline editor commands to the form's key handler.
    public func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
      if !textView.hasMarkedText(), multilineCommand?(textView, selector) == true { return true }
      switch selector {
      case #selector(NSResponder.moveUp(_:)): return keyPressed?(.moveUp) ?? false
      case #selector(NSResponder.moveDown(_:)): return keyPressed?(.moveDown) ?? false
      case #selector(NSResponder.cancelOperation(_:)): return keyPressed?(.cancel) ?? false
      case #selector(NSResponder.insertNewline(_:)):
        if keyPressed?(.accept) == true { return true }
        guard let onSubmit else { return false }
        onSubmit()
        return true
      default: return false
      }
    }
  }
  extension SearchField: NativeControlConfiguration {
    typealias Control = MacSearchField.Field
    func makeControl(context: Context) -> MacSearchField.Field {
      makeTextField(delegate: context.coordinator)
    }
    func makeTextField(delegate: Coordinator) -> MacSearchField.Field {
      let view = MacSearchField.Field()
      (view.placeholderString, view.delegate) = (prompt, delegate)
      view.setContentHuggingPriority(.defaultLow, for: .horizontal)
      view.identify(identifier)
      return view
    }
    func refresh(_ view: MacSearchField.Field, context: Context) {
      update(
        view, coordinator: context.coordinator, enabled: context.environment.isEnabled,
        size: context.environment.controlSize)
    }
    func update(
      _ view: MacSearchField.Field, coordinator: Coordinator, enabled: Bool,
      size: NSControl.ControlSize
    ) {
      coordinator.field = self
      if view.stringValue != text, (view.currentEditor() as? NSTextView)?.hasMarkedText() != true {
        view.stringValue = text
      }
      if view.placeholderString != prompt { view.placeholderString = prompt }
      if view.controlSize != size { view.controlSize = size }
      if view.isEnabled != enabled { view.isEnabled = enabled }
      if isFocused?.wrappedValue == true, view.currentEditor() == nil { view.requestFocus() }
    }
  }
  extension SearchField.Coordinator: NSSearchFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
      if let view = notification.object as? NSSearchField { changed(view.stringValue) }
    }
    func controlTextDidBeginEditing(_ notification: Notification) { focusChanged(true) }
    func controlTextDidEndEditing(_ notification: Notification) { focusChanged(false) }
    func searchFieldDidEndSearching(_ sender: NSSearchField) { changed("") }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool
    {
      guard !textView.hasMarkedText() else { return false }
      switch selector {
      case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
        guard let move = field.moveSelection else { return false }
        move(selector == #selector(NSResponder.moveDown(_:)))
        return true
      case #selector(NSResponder.insertNewline(_:)):
        guard let submit = field.submit else { return false }
        submit()
        return true
      case #selector(NSResponder.cancelOperation(_:)): return field.escape?() ?? false
      default: return false
      }
    }
  }
  struct MacSearchField: NativeControlConfiguration {
    @NativeValue var text: String
    let placeholder: String
    let identifier: String
    var focusOnInsertion = false
    var dismiss: (@MainActor () -> Void)?
    let focusToken: Int
    let submit: @MainActor () -> Void
    final class Field: NSSearchField {
      private var needsKeyboard = false
      func requestFocus() {
        needsKeyboard = true
        focusWhenMounted()
      }
      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusWhenMounted()
      }
      private func focusWhenMounted() {
        guard needsKeyboard, isAttachedToWindow else { return }
        RunLoop.main.perform { [weak self] in
          MainActor.assumeIsolated {
            guard let self, self.needsKeyboard, self.isAttachedToWindow else { return }
            self.needsKeyboard = false
            self.focusKeyboard()
          }
        }
      }
    }
    typealias Coordinator = SearchField.Coordinator
    typealias Control = Field
    func makeCoordinator() -> SearchField.Coordinator { searchField(for: nil).makeCoordinator() }
    func makeControl(context: Context) -> Field {
      let field = searchField(for: nil).makeTextField(delegate: context.coordinator)
      field.sendsSearchStringImmediately = true
      context.coordinator.focusToken = focusOnInsertion ? nil : focusToken
      return field
    }
    func refresh(_ field: Field, context: Context) {
      searchField(for: field).update(
        field, coordinator: context.coordinator, enabled: context.environment.isEnabled,
        size: context.environment.controlSize)
      guard context.coordinator.focusToken != focusToken else { return }
      context.coordinator.focusToken = focusToken
      field.requestFocus()
    }
    private func searchField(for view: Field?) -> SearchField {
      SearchField(
        placeholder, text: $text, identifier: identifier, submit: submit,
        escape: { [weak view] in
          if let dismiss {
            dismiss()
            return true
          }
          guard !text.isEmpty else { return false }
          view?.stringValue = ""
          text = ""
          return true
        })
    }
  }
#else
  extension UITextView {
    fileprivate var plainText: String {
      get { text ?? "" }
      set { text = newValue }
    }
    fileprivate var isComposing: Bool { markedTextRange != nil }
    fileprivate var activeSelection: NSRange { selectedRange }
    fileprivate func applySelection(_ selection: NSRange) { selectedRange = selection }
  }
  extension ContentField: UITextViewDelegate {
    private final class MultilineEditor: UITextView {
      weak var receiver: ContentField?
      override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if let key = presses.first?.key, key.modifierFlags.isEmpty {
          let action: ContentField.Key? =
            switch key.keyCode {
            case .keyboardUpArrow: .moveUp
            case .keyboardDownArrow: .moveDown
            case .keyboardEscape: .cancel
            case .keyboardReturnOrEnter: .accept
            default: nil
            }
          if let action, receiver?.keyPressed?(action) == true { return }
        }
        super.pressesBegan(presses, with: event)
      }
    }
    fileprivate static func makeMultilineEditor() -> UITextView {
      MultilineEditor(frame: .zero, textContainer: nil)
    }
    fileprivate func applyPlatformVerbatim(uppercase: Bool) {
      let caps: UITextAutocapitalizationType = uppercase ? .allCharacters : .none
      field.autocapitalizationType = caps
      if let editor {
        (
          editor.autocorrectionType, editor.autocapitalizationType, editor.spellCheckingType,
          editor.smartDashesType, editor.smartQuotesType
        ) = (.no, caps, .no, .no, .no)
      }
    }
    fileprivate func measureMultilineHeight(
      _ editor: UITextView, width: CGFloat, maximum: CGFloat
    ) -> CGFloat {
      ceil(editor.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    }
    fileprivate func layoutMultiline(_ editor: UITextView, in rect: CGRect) {
      editor.place(in: rect)
    }
    fileprivate func configurePlatformMultiline(_ editor: UITextView) {
      (editor as? MultilineEditor)?.receiver = self
      editor.textContainerInset = UIEdgeInsets(top: 6, left: 4, bottom: 6, right: 4)
      editor.setSurface(
        background: .surfaceFill, border: .separator, borderWidth: 0.5, cornerRadius: 8)
      addSubview(editor)
    }
    /// Publishes edits from the multiline editor.
    public func textViewDidChange(_ textView: UITextView) { changed() }
    /// Reports the selection when multiline editing begins.
    public func textViewDidBeginEditing(_ textView: UITextView) {
      onActivate?()
      onSelection?(textView.selectedRange)
    }
    /// Forwards selection changes from the multiline editor.
    public func textViewDidChangeSelection(_ textView: UITextView) {
      if !updating && !hasMarkedText { onSelection?(textView.selectedRange) }
    }
    /// Clears the reported selection when editing ends.
    public func textViewDidEndEditing(_ textView: UITextView) { onSelection?(nil) }
  }
  extension SearchField: NativeControlConfiguration {
    typealias Control = UISearchTextField
    func makeControl(context: Context) -> UISearchTextField {
      makeTextField(delegate: context.coordinator)
    }
    func makeTextField(delegate: Coordinator) -> UISearchTextField {
      let view = UISearchTextField()
      (view.placeholder, view.autocapitalizationType, view.returnKeyType, view.delegate) = (
        prompt, .none, .search, delegate
      )
      view.addTarget(delegate, action: #selector(Coordinator.edited(_:)), for: .editingChanged)
      view.setContentHuggingPriority(.defaultLow, for: .horizontal)
      view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      view.identify(identifier)
      return view
    }
    func measure(
      _ proposal: ControlSizeLimit, control view: UISearchTextField, context: Context
    ) -> CGSize? {
      let natural = view.intrinsicContentSize
      return CGSize(width: proposal.width ?? natural.width, height: natural.height)
    }
    func refresh(_ view: UISearchTextField, context: Context) {
      update(view, coordinator: context.coordinator, enabled: context.environment.isEnabled)
    }
    func update(_ view: UISearchTextField, coordinator: Coordinator, enabled: Bool) {
      coordinator.field = self
      if view.text != text, view.markedTextRange == nil { view.text = text }
      if view.placeholder != prompt { view.placeholder = prompt }
      if view.isEnabled != enabled { view.isEnabled = enabled }
      guard isFocused?.wrappedValue == true, !view.isFirstResponder else { return }
      Task { @MainActor [weak view] in
        guard let view, !view.isFirstResponder else { return }
        view.becomeFirstResponder()
      }
    }
  }
  extension SearchField.Coordinator: UITextFieldDelegate {
    @objc func edited(_ sender: UISearchTextField) { changed(sender.text ?? "") }
    func textFieldDidBeginEditing(_ textField: UITextField) { focusChanged(true) }
    func textFieldDidEndEditing(_ textField: UITextField) { focusChanged(false) }
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      if textField.markedTextRange != nil {
        textField.unmarkText()
        return false
      }
      if let submit = field.submit { submit() } else { textField.resignFirstResponder() }
      return true
    }
  }
#endif
