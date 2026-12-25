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

  func makeView(in context: NativeViewContext) -> NativeView { RequestPreview(self, in: context) }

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
    (self.chip, self.context) = (chip, context)
    button = PressableContent(face, label: "", in: context) {}
    super.init(frame: .zero)
    button.button.invoke = { [weak self] in
      self?.cancel()
      self?.chip.open?()
    }
    button.button.identify("composer-pull-requests")
    content = ComposerHover(button) { [weak self] in
      self?.hovering = $0
      self?.update()
    }
    attachmentDidChange = { [weak self] in if !$0 { self?.cancel() } }
    apply(chip, in: context)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func apply(_ next: ComposerPullRequestChip, in values: NativeViewContext) {
    let redraw =
      face.content == nil || next.label != chip.label || next.status != chip.status
      || context.isDark != values.isDark || context.dynamicTypeSize != values.dynamicTypeSize
    (chip, context) = (next, values)
    if redraw {
      let status = next.status ?? .unknown
      face.content = contentCaption(
        next.label, symbol: PullRequestStatusIcon.symbol(status), in: values,
        color: PullRequestStatusIcon.color(status).resolve(in: values))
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
    (inside, hovering) = (false, false)
    if popover.isShown { popover.close() }
  }

  private func update() {
    work?.cancel()
    if hovering, !chip.preview.isEmpty, context.isEnabled, !popover.isShown {
      work = Task { [weak self] in
        try? await Task.sleep(for: Theme.Timing.pause(.milliseconds(350)))
        if !Task.isCancelled { self?.present() }
      }
    } else if !hovering && !inside && popover.isShown {
      work = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(220))
        if !Task.isCancelled { self?.popover.close() }
      }
    }
  }

  private var source: ComposerPullRequestPreview {
    let select: (@MainActor (String) -> Void)?
    if chip.openOne != nil || chip.open != nil {
      select = { [weak self] url in
        guard let self else { return }
        cancel()
        if let open = chip.openOne { open(url) } else { chip.open?() }
      }
    } else { select = nil }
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

  final class Body: NativeSlot {
    private let title = NativeSlot(frame: .zero)
    private let list = ComposerPullRequestListView(frame: .zero)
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

    var size: CGSize { CGSize(width: 360, height: contentSizeThatFits(width: 360).height) }

    func apply(_ source: ComposerPullRequestPreview, in context: NativeViewContext = .init()) {
      if textSize != context.dynamicTypeSize {
        textSize = context.dynamicTypeSize
        title.content = contentLabel(
          "Pull requests", font: context.font(.caption1, weight: .medium), color: .secondaryText)
      }
      list.update(
        source.pullRequests, open: context.isEnabled ? source.open : nil, environment: context)
      invalidateMeasurement()
    }
  }
}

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
      titleFont = .systemFont(
        ofSize: environment.font(.callout).pointSize,
        weight: environment.legibilityWeight == .bold ? .semibold : .medium)
      (captionHeight, titleHeight) = (
        ceil(appearance.captionFont.lineHeight), ceil(titleFont.lineHeight)
      )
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
    hitTestBehavior = .ignoreAll
    icon.scaleDown()
    for child in [icon, repository, status, title] as [NativeView] {
      child.configureAccessibility(isElement: false)
      addSubview(child)
    }
    hideFromAccessibilityTree()
  }

  static func spoken(_ request: PullRequestSummary) -> String {
    "\(request.repo) \(request.numberLabel), \(request.status.title), \(request.title)"
  }

  func show(_ next: PullRequestSummary, style nextStyle: Style, enabled: Bool) {
    let styleChanged = style != nextStyle
    guard request != next || styleChanged || self.enabled != enabled else { return }
    let statusChanged = request?.status != next.status || styleChanged
    if styleChanged {
      (repository.font, status.font, title.font) = (
        nextStyle.appearance.captionFont, nextStyle.appearance.captionFont, nextStyle.titleFont
      )
      (title.textColor, repository.textColor) = (
        nextStyle.appearance.primary, nextStyle.appearance.secondary
      )
      let alignment: NSTextAlignment = nextStyle.rtl ? .right : .left
      for label in [repository, status, title] { label.align(alignment) }
    }
    (repository.value, status.value, title.value) = (
      "\(next.repo) \(next.numberLabel)", next.status.title, next.title
    )
    setOpacity(enabled ? 1 : 0.5)
    if statusChanged {
      let tint = nextStyle.appearance.tint(next.status)
      status.textColor = tint
      icon.show(symbol: PullRequestStatusIcon.symbol(next.status), tintColor: tint)
      statusWidth = ceil(status.intrinsicContentSize.width)
    }
    (request, style, self.enabled) = (next, nextStyle, enabled)
    requestLayout()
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
    (list.preserveScrollAnchor, list.maximumHeight, list.showsSeparators, list.highlightStyle) = (
      true, Self.maximumPreviewHeight, false, .system
    )
    #if os(macOS)
      list.contentInsets = ContentInsets(
        top: Theme.Spacing.medium, leading: 0, bottom: Theme.Spacing.medium - Theme.Spacing.small,
        trailing: 0)
      (list.selectionMode, list.activationPolicy, list.activatesOnReturn, list.activatesOnSpace) = (
        .single(allowsEmpty: true), .none, true, true
      )
      list.typeSelectString = { [weak self] id in self?.requestsByID[id]?.title }
    #else
      list.contentInsets = ContentInsets(horizontal: 0, vertical: Theme.Spacing.medium)
      (list.selectionMode, list.activationPolicy) = (.none, .singleClick)
      (list.tableView.contentInsetAdjustmentBehavior, list.tableView.alwaysBounceVertical) = (
        .never, false
      )
    #endif
    list.makeRow = { _ in ComposerPullRequestRowView(frame: .zero) }
    list.configureRow = { [weak self] view, id, _ in
      guard let self, let cell = view as? ComposerPullRequestRowView, let style,
        let request = requestsByID[id]
      else { return }
      cell.show(request, style: style, enabled: open != nil, locale: locale) { [weak self] in
        self?.choose(id) ?? false
      }
    }
    list.onActivate = { [weak self] id, activation in
      if !(activation.trigger == .keyboard && activation.commandModifier) { _ = self?.choose(id) }
    }
    list.tableView.identify("composer-pull-request-preview")
    addSubview(list)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { list.preferredSize(in: limit) }

  override func arrange(in rect: CGRect) {
    list.place(
      x: rect.minX, y: rect.minY, width: rect.width,
      height: min(rect.height, Self.maximumPreviewHeight))
  }

  func update(
    _ next: [PullRequestSummary], open: (@MainActor (String) -> Void)?,
    environment: NativeViewContext
  ) {
    let (nextStyle, nextLocale, isFirst) = (
      ComposerPullRequestFace.Style(environment), environment.locale, style == nil
    )
    let (changed, localeChanged) = (requests != next, locale != nextLocale)
    let restyle = style != nextStyle || localeChanged || (self.open == nil) != (open == nil)
    self.open = open
    (style, locale, requests) = (nextStyle, nextLocale, next)
    requestsByID = Dictionary(next.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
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

  @discardableResult
  private func choose(_ id: String) -> Bool {
    guard let open, let request = requestsByID[id] else { return false }
    open(request.url)
    return true
  }
}

final class ComposerPullRequestRowView: ComposerInteractiveRow {
  let face = ComposerPullRequestFace(frame: .zero)

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(face)
    installRowButton()
  }

  func show(
    _ request: PullRequestSummary, style: ComposerPullRequestFace.Style, enabled: Bool,
    locale: Locale, activate: @escaping () -> Bool
  ) {
    face.show(request, style: style, enabled: enabled)
    onRowActivate = activate
    applyRowAccessibility(
      id: "composer-pr-\(request.id)", label: ComposerPullRequestFace.spoken(request),
      help: String(localized: "Shows this pull request in the Pull Requests tab", locale: locale),
      enabled: enabled)
  }

  override func arrange(in rect: CGRect) {
    let insetX = min(Theme.Spacing.medium, rect.width / 2)
    let frame = CGRect(
      x: insetX, y: 0, width: max(0, rect.width - 2 * insetX),
      height: max(0, rect.height - ComposerPlatform.prRowBottomGap))
    face.place(in: frame)
    placeRowButton(in: frame)
  }
}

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
    (self.id, self.label, self.detail, self.body) = (id, label, detail, body)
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

struct ComposerReviewChips {
  let comments: [ComposerReviewComment]
  let open: (@MainActor (String) -> Void)?
  let delete: (@MainActor (String) -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    composerChipStrip(comments, in: context) { comment in
      let button = ContentAction(comment.label, symbol: "text.bubble", in: context) {
        open?(comment.id)
      }
      button.explain("\(comment.detail)\n\(comment.body)")
      button.describeContent("Open local review comment \(comment.label)")
      let remove: NativeView? = delete.map { action in
        let control = ContentAction(
          "Delete local review comment \(comment.label)", symbol: "xmark.circle.fill",
          iconOnly: true, in: context
        ) { action(comment.id) }
        control.explain("Delete comment")
        return control
      }
      return (
        id: "composer-review-comment-\(comment.id)",
        body: [(button, min(214, button.contentSizeThatFits().width))], remove: remove
      )
    }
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
    let (text, previous) = (next.quotes.map(\.text), enabled)
    (enabled, actions) = (next.isEnabled && context.isEnabled, next.actions)
    if text != quotes || previous != enabled || canRemove != (actions.remove != nil)
      || canEdit != (actions.editLead != nil)
      || (fields[0] == nil && actions.editLead != nil && next.quotes.first?.before.isEmpty == false)
    {
      (quotes, canRemove, canEdit) = (text, actions.remove != nil, actions.editLead != nil)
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
        ) { [weak self] text in self?.actions.editLead?(index, text) }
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
          ContentAction("Remove quote", symbol: "xmark", iconOnly: true, in: context) {
            [weak self] in self?.actions.remove?(index)
          }.named("composer-quote-remove-\(index)"))
      }
      line.describeContent("Quote: \(quote.text)")
      column.append(line.named("composer-quote-\(index)"))
    }
    content = column
  }
}
