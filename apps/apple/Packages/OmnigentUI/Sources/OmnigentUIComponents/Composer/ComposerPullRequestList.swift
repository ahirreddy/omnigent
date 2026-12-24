import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct ComposerPullRequestChip {
  let label: String
  let status: PullRequestSummary.Status?
  let preview: [PullRequestSummary]
  let open: (@MainActor () -> Void)?
  var openOne: (@MainActor (String) -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    RequestPreview(self, in: context)
  }

  func mount(in slot: NativeSlot, context: NativeViewContext) {
    if let preview = slot.content as? RequestPreview {
      preview.apply(self, in: context)
    } else {
      slot.content = makeView(in: context)
    }
  }
}

private final class RequestPreview: NativeSlot {
  private var chip: ComposerPullRequestChip
  private var context: NativeViewContext
  private let face = NativeSlot(frame: .zero)
  private let button: PressableContent
  private let popover = PullRequestPopover()
  private weak var preview: ComposerPullRequestPreview.Body?
  private var hovering = false
  private var inside = false
  private var work: Task<Void, Never>?

  init(_ chip: ComposerPullRequestChip, in context: NativeViewContext) {
    self.chip = chip
    self.context = context
    button = PressableContent(face, label: "", in: context) {}
    super.init(frame: .zero)
    button.button.invoke = { [weak self] in
      self?.cancel()
      self?.chip.open?()
    }
    button.button.identify("composer-pull-requests")
    content = ComposerHover(button) { [weak self] in self?.overChip($0) }
    attachmentDidChange = { [weak self] in if !$0 { self?.cancel() } }
    apply(chip, in: context)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func apply(_ next: ComposerPullRequestChip, in values: NativeViewContext) {
    let redraw =
      face.content == nil || next.label != chip.label || next.status != chip.status
      || context.isDark != values.isDark || context.dynamicTypeSize != values.dynamicTypeSize
    chip = next
    context = values
    if redraw {
      let status = next.status ?? .unknown
      face.content = contentCaption(
        next.label, symbol: PullRequestStatusIcon.symbol(status),
        in: values, color: PullRequestStatusIcon.color(status).resolve(in: values))
      button.button.describeContent("Pull requests, \(next.label), \(status.title)")
    }
    button.button.isEnabled = values.isEnabled && next.open != nil
    button.button.explain(next.preview.isEmpty ? "Pull requests: \(next.label)" : nil)
    if next.preview.isEmpty || !values.isEnabled {
      cancel()
    } else if let preview, popover.isShown {
      preview.apply(source, in: values)
      popover.resize(preview.size)
    }
  }

  private func cancel() {
    work?.cancel()
    inside = false
    hovering = false
    if popover.isShown { popover.close() }
  }

  private func overChip(_ inside: Bool) {
    hovering = inside
    update()
  }

  private func update() {
    work?.cancel()
    if hovering, !chip.preview.isEmpty, context.isEnabled, !popover.isShown {
      work = Task { [weak self] in
        try? await Task.sleep(for: Theme.Timing.pause(.milliseconds(350)))
        guard !Task.isCancelled else { return }
        self?.present()
      }
    } else if !hovering && !inside && popover.isShown {
      work = Task { [weak self] in
        // Leave time to cross the gap between the chip and the preview.
        try? await Task.sleep(for: .milliseconds(220))
        if !Task.isCancelled { self?.popover.close() }
      }
    }
  }

  private var source: ComposerPullRequestPreview {
    var select: (@MainActor (String) -> Void)?
    if chip.openOne != nil || chip.open != nil {
      select = { [weak self] url in
        guard let self else { return }
        self.cancel()
        if let open = self.chip.openOne { open(url) } else { self.chip.open?() }
      }
    }
    return ComposerPullRequestPreview(pullRequests: chip.preview, open: select)
  }

  private func present() {
    guard contentIsAttached, !chip.preview.isEmpty, context.isEnabled else { return }
    let body = source.makeView(in: context)
    preview = body
    let tracking = ComposerHover(body) { [weak self] over in
      self?.inside = over
      self?.update()
    }
    tracking.attachmentDidChange = { [weak self] shown in if !shown { self?.inside = false } }
    popover.present(tracking, size: body.size, from: self, in: context)
  }
}

final class ComposerHover: NativeSlot {
  init(_ body: NativeView, changed: @escaping @MainActor (Bool) -> Void) {
    super.init(frame: .zero)
    content = body
    _ = onHover(changed)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}

struct ComposerPullRequestPreview {
  let pullRequests: [PullRequestSummary]
  var open: (@MainActor (String) -> Void)?

  func makeView(in context: NativeViewContext = .init()) -> Body {
    let body = Body()
    body.apply(self, in: context)
    return body
  }

  /// Keep the table mounted across pushes, reordering and Dynamic Type changes.
  final class Body: NativeSlot {
    private let title = NativeSlot(frame: .zero)
    private let list = NativeSlot(frame: .zero)
    private var textSize: InterfaceTextSize?

    init() {
      super.init(frame: .zero)
      let column = NativeStack(views: [
        NativeStack(
          insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small),
          views: [title]),
        contentDivider(),
      ])
      column.append(list, share: 1)
      content = column
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    var size: CGSize {
      CGSize(width: 360, height: contentSizeThatFits(width: 360).height)
    }

    func apply(_ source: ComposerPullRequestPreview, in context: NativeViewContext = .init()) {
      if textSize != context.dynamicTypeSize {
        textSize = context.dynamicTypeSize
        title.content = contentLabel(
          "Pull requests", font: context.font(.caption1, weight: .medium),
          color: .secondaryText)
      }
      list.mount(
        ComposerPullRequestList(pullRequests: source.pullRequests, open: source.open), in: context)
      invalidateMeasurement()
    }
  }
}

/// The compact two-line face shared by the composer preview's native cells.
final class ComposerPullRequestFace: NativeLayoutView {
  struct Style: Equatable {
    fileprivate let appearance: LinkedPullRequestFace.Appearance
    fileprivate let titleFont: NativeFont
    fileprivate let captionHeight: CGFloat
    fileprivate let titleHeight: CGFloat
    let rtl: Bool

    init(_ environment: NativeViewContext) {
      appearance = .init(environment)
      rtl = environment.layoutDirection == .rightToLeft
      let callout = environment.font(.callout)
      titleFont = .systemFont(
        ofSize: callout.pointSize,
        weight: environment.legibilityWeight == .bold ? .semibold : .medium)
      captionHeight = ceil(appearance.captionFont.lineHeight)
      titleHeight = ceil(titleFont.lineHeight)
    }

    var rowHeight: CGFloat { captionHeight + Theme.Spacing.tiny + titleHeight }
  }

  private let repository = NativeLabel("", lines: 1)
  private let status = NativeLabel("", lines: 1)
  private let title = NativeLabel("", lines: 1)
  private let icon = NativeIcon()
  private var style: Style?
  private var request: PullRequestSummary?
  private var enabled = true
  private var statusWidth: CGFloat = 0

  override init(frame: CGRect) {
    super.init(frame: frame)
    icon.scaleDown()
    for child in [icon, repository, status, title] as [NativeView] {
      child.configureAccessibility(isElement: false)
      addSubview(child)
    }
    hideFromAccessibilityTree()
  }

  #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  #endif

  static func spoken(_ request: PullRequestSummary) -> String {
    "\(request.repo) \(request.numberLabel), \(request.status.title), \(request.title)"
  }

  func show(_ next: PullRequestSummary, style nextStyle: Style, enabled: Bool) {
    let styleChanged = style != nextStyle
    guard request != next || styleChanged || self.enabled != enabled else { return }
    let statusChanged = request?.status != next.status || styleChanged
    if styleChanged { apply(nextStyle) }
    repository.value = "\(next.repo) \(next.numberLabel)"
    status.value = next.status.title
    title.value = next.title
    setOpacity(enabled ? 1 : 0.5)
    if statusChanged {
      let tint = nextStyle.appearance.tint(next.status)
      status.textColor = tint
      icon.show(symbol: PullRequestStatusIcon.symbol(next.status), tintColor: tint)
      statusWidth = ceil(status.intrinsicContentSize.width)
    }
    request = next
    style = nextStyle
    self.enabled = enabled
    requestLayout()
  }

  private func apply(_ nextStyle: Style) {
    repository.font = nextStyle.appearance.captionFont
    status.font = nextStyle.appearance.captionFont
    title.font = nextStyle.titleFont
    title.textColor = nextStyle.appearance.primary
    repository.textColor = nextStyle.appearance.secondary
    let alignment: NSTextAlignment = nextStyle.rtl ? .right : .left
    for label in [repository, status, title] { label.align(alignment) }
  }

  override func arrange(in rect: CGRect) {
    guard let style else { return }
    let width = rect.width
    let top = max(0, floor((rect.height - style.rowHeight) / 2))
    let iconWidth = min(width, max(16, style.appearance.captionFont.pointSize))
    let leading = min(width, iconWidth + Theme.Spacing.small)
    let textWidth = width - leading
    let statusWidth = min(self.statusWidth, textWidth)
    func frame(_ start: CGFloat, _ offset: CGFloat, _ itemWidth: CGFloat, _ height: CGFloat)
      -> CGRect
    {
      CGRect(
        x: style.rtl ? width - start - itemWidth : start, y: top + offset, width: itemWidth,
        height: height)
    }
    icon.frame = frame(0, 0, iconWidth, max(iconWidth, style.captionHeight))
    repository.frame = frame(
      leading, 0, max(0, textWidth - statusWidth - Theme.Spacing.small), style.captionHeight)
    status.frame = frame(width - statusWidth, 0, statusWidth, style.captionHeight)
    title.frame = frame(
      leading, style.captionHeight + Theme.Spacing.tiny, textWidth, style.titleHeight)
  }
}

struct ComposerPullRequestList: NativeControlConfiguration {
  let pullRequests: [PullRequestSummary]
  let open: (@MainActor (String) -> Void)?

  typealias Coordinator = Void
  typealias Control = ComposerPullRequestListView

  func makeControl(context: Context) -> ComposerPullRequestListView {
    ComposerPullRequestListView(frame: .zero)
  }

  func refresh(_ view: ComposerPullRequestListView, context: Context) {
    view.update(
      pullRequests, open: context.environment.isEnabled ? open : nil,
      environment: context.environment)
  }

  func measure(
    _ proposal: ControlSizeLimit, control view: ComposerPullRequestListView, context: Context
  ) -> CGSize? {
    let width = proposal.width ?? 360
    let measured = view.preferredSize(in: .init(width: width, height: proposal.height))
    return CGSize(width: width, height: measured.height)
  }
}

final class ComposerPullRequestListView: NativeLayoutView {
  private static let maximumPreviewHeight: CGFloat = 320

  let list: NativeListView<Int, String>
  private var requests: [PullRequestSummary] = []
  private var requestsByID: [String: PullRequestSummary] = [:]
  private var open: (@MainActor (String) -> Void)?
  private var style: ComposerPullRequestFace.Style?
  private var locale = Locale.current
  private var currentRowHeight: CGFloat = 0

  override init(frame: CGRect) {
    let list = NativeListView<Int, String>(style: .plain, scrolls: true)
    self.list = list
    super.init(frame: frame)
    list.preserveScrollAnchor = true
    list.maximumHeight = Self.maximumPreviewHeight
    list.showsSeparators = false
    list.highlightStyle = .system
    #if os(macOS)
      list.contentInsets = ContentInsets(
        top: Theme.Spacing.medium, leading: 0,
        bottom: Theme.Spacing.medium - Theme.Spacing.small, trailing: 0)
      list.selectionMode = .single(allowsEmpty: true)
      list.activationPolicy = .none
      list.activatesOnReturn = true
      list.activatesOnSpace = true
      list.typeSelectString = { [weak self] id in self?.requestsByID[id]?.title }
    #else
      list.contentInsets = ContentInsets(horizontal: 0, vertical: Theme.Spacing.medium)
      list.selectionMode = .none
      list.activationPolicy = .singleClick
      list.tableView.contentInsetAdjustmentBehavior = .never
      list.tableView.alwaysBounceVertical = false
    #endif
    list.makeRow = { _ in ComposerPullRequestRowView(frame: .zero) }
    list.configureRow = { [weak self] view, id, _ in
      guard let self, let cell = view as? ComposerPullRequestRowView else { return }
      self.bind(cell, id: id)
    }
    list.onActivate = { [weak self] id, activation in
      guard let self else { return }
      if activation.trigger == .keyboard && activation.commandModifier { return }
      _ = self.choose(id)
    }
    list.tableView.identify("composer-pull-request-preview")
    addSubview(list)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    list.preferredSize(in: limit)
  }

  override func arrange(in rect: CGRect) {
    let capped = min(rect.height, Self.maximumPreviewHeight)
    list.place(in: CGRect(origin: rect.origin, size: CGSize(width: rect.width, height: capped)))
  }

  func update(
    _ next: [PullRequestSummary], open: (@MainActor (String) -> Void)?,
    environment: NativeViewContext
  ) {
    let nextStyle = ComposerPullRequestFace.Style(environment)
    let nextLocale = environment.locale
    let old = requests
    let changed = old != next
    let localeChanged = locale != nextLocale
    let restyle = style != nextStyle || localeChanged || (self.open == nil) != (open == nil)
    let isFirst = style == nil
    self.open = open
    style = nextStyle
    locale = nextLocale
    requests = next
    requestsByID = Dictionary(
      next.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
    if isFirst || localeChanged {
      list.tableView.identify(
        "composer-pull-request-preview",
        label: String(localized: "Pull requests", locale: nextLocale))
    }
    let nextRowHeight = max(Theme.Control.target, nextStyle.rowHeight + Theme.Spacing.small)
    let resized = currentRowHeight != nextRowHeight
    if resized {
      currentRowHeight = nextRowHeight
      list.rowHeight = .fixed(nextRowHeight)
    }
    list.isEnabled = open != nil
    guard isFirst || changed || restyle || resized else { return }
    list.apply(rows: next.map(\.id))
    if resized && !isFirst { list.invalidateRowHeights() }
  }

  private func bind(_ cell: ComposerPullRequestRowView, id: String) {
    guard let style, let request = requestsByID[id] else { return }
    cell.show(request, style: style, enabled: open != nil, locale: locale) { [weak self] in
      self?.choose(id) ?? false
    }
  }

  @discardableResult
  private func choose(_ id: String) -> Bool {
    guard let open, let request = requestsByID[id] else { return false }
    open(request.url)
    return true
  }
}

final class ComposerPullRequestRowView: NativeLayoutView {
  let face = ComposerPullRequestFace(frame: .zero)
  #if os(macOS)
    let button = MacPressButton()
  #endif
  fileprivate var activate: (() -> Bool)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(face)
    configurePlatformRow()
  }

  func show(
    _ request: PullRequestSummary, style: ComposerPullRequestFace.Style, enabled: Bool,
    locale: Locale, activate: @escaping () -> Bool
  ) {
    face.show(request, style: style, enabled: enabled)
    self.activate = activate
    applyPlatformRow(
      id: "composer-pr-\(request.id)", spoken: ComposerPullRequestFace.spoken(request),
      help: String(localized: "Shows this pull request in the Pull Requests tab", locale: locale),
      enabled: enabled)
  }

  override func arrange(in rect: CGRect) { arrangePlatformRow(in: rect) }

  #if os(iOS)
    override func accessibilityActivate() -> Bool { activate?() ?? false }
  #endif
}

#if os(macOS)
  extension ComposerPullRequestRowView {
    fileprivate func configurePlatformRow() {
      button.isBordered = false
      button.title = ""
      button.target = self
      button.action = #selector(pressButton)
      addSubview(button)
    }

    fileprivate func applyPlatformRow(id: String, spoken: String, help: String, enabled: Bool) {
      button.isEnabled = enabled
      button.configureAccessibility(id: id, label: spoken, help: help)
    }

    fileprivate func arrangePlatformRow(in rect: CGRect) {
      let frame = CGRect(
        x: Theme.Spacing.medium, y: 0, width: max(0, rect.width - 2 * Theme.Spacing.medium),
        height: max(0, rect.height - Theme.Spacing.small))
      face.place(in: frame)
      button.place(in: frame)
    }

    @objc private func pressButton() { _ = activate?() }
  }
#else
  extension ComposerPullRequestRowView {
    fileprivate func configurePlatformRow() { isAccessibilityElement = true }

    fileprivate func applyPlatformRow(id: String, spoken: String, help: String, enabled: Bool) {
      configureAccessibility(id: id, label: spoken, help: help)
      accessibilityTraits = enabled ? .button : [.button, .notEnabled]
    }

    fileprivate func arrangePlatformRow(in rect: CGRect) {
      face.place(in: rect.insetBy(dx: min(Theme.Spacing.medium, rect.width / 2), dy: 0))
    }
  }
#endif

/// A local review comment attached to the draft.
nonisolated public struct ComposerReviewComment: Hashable, Sendable, Identifiable {
  /// The comment's id.
  public var id: String
  /// "src/a.rs:3–5 (new)".
  public var label: String
  /// "src/a.rs · New line 3–5".
  public var detail: String
  /// The comment.
  public var body: String

  /// Creates a chip.
  public init(id: String, label: String, detail: String, body: String) {
    self.id = id
    self.label = label
    self.detail = detail
    self.body = body
  }

  /// Creates a chip for a comment on `lines` of one side of `path`.
  public static func make(
    id: String, path: String, old: Bool, lines: ClosedRange<UInt64>, body: String
  ) -> Self {
    let line =
      lines.lowerBound == lines.upperBound
      ? "\(lines.upperBound)" : "\(lines.lowerBound)\u{2013}\(lines.upperBound)"
    return Self(
      id: id, label: "\(path):\(line) (\(old ? "old" : "new"))",
      detail: "\(path) \u{00B7} \(old ? "Old" : "New") line \(line)", body: body)
  }
}

/// The attached local review comments: each opens its comment in the pull request's Changes
/// tab, shows the comment on hover, and deletes it with its ×.
struct ComposerReviewChips {
  let comments: [ComposerReviewComment]
  let open: (@MainActor (String) -> Void)?
  let delete: (@MainActor (String) -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    let list = NativeStack(
      .horizontal, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.tiny))
    for comment in comments {
      let chip = NativeStack(
        .horizontal, spacing: Theme.Spacing.extraSmall,
        insets: .init(horizontal: Theme.Spacing.small, vertical: Theme.Spacing.extraSmall))
      chip.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
      let button = ContentAction(comment.label, symbol: "text.bubble", in: context) {
        open?(comment.id)
      }
      button.explain("\(comment.detail)\n\(comment.body)")
      button.describeContent("Open local review comment \(comment.label)")
      chip.append(button, fixed: min(214, button.contentSizeThatFits().width))
      if let delete {
        let remove = ContentAction(
          "Delete local review comment \(comment.label)", symbol: "xmark.circle.fill",
          iconOnly: true, in: context
        ) { delete(comment.id) }
        remove.explain("Delete comment")
        chip.append(remove)
      }
      list.append(chip.named("composer-review-comment-\(comment.id)"))
    }
    return NativeScrollPane(content: list, axis: .horizontal)
  }
}

struct QuoteBlocks {
  let quotes: [ComposerQuote]
  let actions: ComposerQuoteActions
  var isEnabled = true

  func makeView(in context: NativeViewContext) -> NativeView {
    let list = QuotedDraft(frame: .zero)
    list.refresh(self, in: context)
    return list
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? QuotedDraft)?.refresh(self, in: context)
  }
}

private final class QuotedDraft: NativeSlot {
  private var fields: [Int: ContentField] = [:]
  private var quotes: [String] = []
  private var canRemove = false
  private var canEdit = false
  private var enabled = false
  private var actions = ComposerQuoteActions()

  func refresh(_ next: QuoteBlocks, in context: NativeViewContext) {
    let text = next.quotes.map(\.text)
    let previous = enabled
    enabled = next.isEnabled && context.isEnabled
    actions = next.actions
    if text != quotes || previous != enabled || canRemove != (actions.remove != nil)
      || canEdit != (actions.editLead != nil)
      || (fields[0] == nil && actions.editLead != nil && next.quotes.first?.before.isEmpty == false)
    {
      quotes = text
      canRemove = actions.remove != nil
      canEdit = actions.editLead != nil
      rebuild(next, in: context.setting(\.isEnabled, enabled))
    }
    for (index, field) in fields {
      field.update(value: next.quotes[index].before) { [weak self] text in
        self?.actions.editLead?(index, text)
      }
    }
  }

  private func rebuild(_ model: QuoteBlocks, in context: NativeViewContext) {
    fields.removeAll()
    let column = NativeStack(spacing: Theme.Spacing.extraSmall)
    for (index, quote) in model.quotes.enumerated() {
      if canEdit && (!quote.before.isEmpty || index > 0) {
        let field = ContentField(
          "Text before quote \(index + 1)", value: quote.before, lines: 1...6, in: context
        ) { [weak self] text in
          self?.actions.editLead?(index, text)
        }
        fields[index] = field
        column.append(field.named("composer-quote-lead-\(index)"))
      }
      let line = NativeStack(
        .horizontal, spacing: Theme.Spacing.small,
        insets: .init(horizontal: Theme.Spacing.small, vertical: Theme.Spacing.extraSmall),
        alignment: .fill)
      line.backdrop = ThemeBackdrop(.card(tint: .hover), in: context, radius: Theme.Radius.small)
      line.append(
        ThemeBackdrop(.card(tint: .accent.opacity(0.6)), in: context, radius: 1), fixed: 2)
      let preview = contentLabel(
        quote.text, font: context.font(.callout), color: .secondaryText, lines: 2)
      preview.explain(quote.text)
      line.append(preview, share: 1)
      if canRemove {
        line.append(
          ContentAction(
            "Remove quote", symbol: "xmark", iconOnly: true, in: context,
            action: { [weak self] in
              self?.actions.remove?(index)
            }
          ).named("composer-quote-remove-\(index)"))
      }
      line.describeContent("Quote: \(quote.text)")
      column.append(line.named("composer-quote-\(index)"))
    }
    content = column
  }
}
