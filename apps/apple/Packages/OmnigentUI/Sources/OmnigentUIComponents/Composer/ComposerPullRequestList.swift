import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
enum PullRequestStatusIcon {
  private static let specs: [PullRequestSummary.Status: (symbol: String, color: ThemeColor)] = [
    .merged: ("arrow.triangle.merge", .prPurple), .closed: ("xmark.circle", .prRed),
    .conflicts: ("arrow.left.arrow.right.circle", .prRed), .failing: ("xmark.circle.fill", .prRed),
    .ready: ("checkmark.circle.fill", .prGreen), .running: ("circle.dotted.circle", .prAmber),
    .draft: ("circle.dashed", .secondary), .open: ("arrow.triangle.pull", .prGreen),
  ]
  static func symbol(_ status: PullRequestSummary.Status) -> String {
    specs[status]?.symbol ?? "arrow.triangle.pull"
  }
  static func color(_ status: PullRequestSummary.Status) -> ThemeColor {
    specs[status]?.color ?? .secondary
  }
}
final class ComposerPullRequestChipView: NativeSlot {
  private let iconOnlyBadge: Bool
  private var (label, status): (String, PullRequestSummary.Status?) = ("", nil)
  private var preview: [PullRequestSummary] = []
  private var open: (@MainActor () -> Void)?
  private var openOne: (@MainActor (String) -> Void)?
  private var ctx: NativeViewContext
  private let (face, popover) = (NativeSlot(), PullRequestPopover())
  private let button: PressableContent
  private weak var body: ComposerPullRequestPreview.Body?
  private var (hovering, inside, work): (Bool, Bool, Task<Void, Never>?) = (false, false, nil)
  init(in ctx: NativeViewContext, identifier: String = "composer-pull-requests", iconOnlyBadge: Bool = false) {
    self.iconOnlyBadge = iconOnlyBadge
    self.ctx = ctx
    button = PressableContent(face, label: "", in: ctx) {}
    super.init(frame: .zero)
    button.button.identify(identifier)
    button.button.invoke = { [weak self] in
      self?.cancel()
      self?.open?()
    }
    content = ComposerHover(button) { [weak self] in
      self?.hovering = $0
      self?.updateHover()
    }
    attachmentDidChange = { [weak self] in if !$0 { self?.cancel() } }
  }
  func apply(
    label nextLabel: String, status nextStatus: PullRequestSummary.Status?,
    preview nextPreview: [PullRequestSummary], open nextOpen: (@MainActor () -> Void)?,
    openOne nextOpenOne: (@MainActor (String) -> Void)?, in values: NativeViewContext
  ) {
    let nextCount = Self.badgeCount(previewCount: nextPreview.count, label: nextLabel)
    let prevCount = Self.badgeCount(previewCount: preview.count, label: label)
    let redraw =
      face.content == nil || nextLabel != label || nextStatus != status
      || (iconOnlyBadge && nextCount != prevCount)
      || ctx.isDark != values.isDark || ctx.dynamicTypeSize != values.dynamicTypeSize
    (label, status, preview) = (nextLabel, nextStatus, nextPreview)
    (open, openOne, ctx) = (nextOpen, nextOpenOne, values)
    if redraw {
      let resolved = nextStatus ?? .unknown
      let color = values.tint(PullRequestStatusIcon.color(resolved))
      #if os(macOS)
        if iconOnlyBadge {
          face.content = MacPullRequestBadgeView(count: nextCount, color: color)
        } else {
          face.content = values.note(nextLabel, PullRequestStatusIcon.symbol(resolved), color: color)
        }
      #else
        face.content = values.note(nextLabel, PullRequestStatusIcon.symbol(resolved), color: color)
      #endif
      button.button.describeContent("Pull requests, \(nextLabel), \(resolved.title)")
    }
    button.button.isEnabled = values.isEnabled && nextOpen != nil
    button.button.explain(nextPreview.isEmpty ? "Pull requests: \(nextLabel)" : nil)
    if nextPreview.isEmpty || !values.isEnabled {
      cancel()
    } else if let body, popover.isShown {
      body.apply(source, in: values)
      popover.resize(body.size)
    }
  }
  private static func badgeCount(previewCount: Int, label: String) -> Int {
    if previewCount > 0 { return previewCount }
    let digits = label.prefix(while: \.isNumber)
    if let parsed = Int(digits), parsed > 0 { return parsed }
    return 1
  }
  private func cancel() {
    work?.cancel()
    (inside, hovering) = (false, false)
    if popover.isShown { popover.close() }
  }
  private func updateHover() {
    work?.cancel()
    let shouldOpen = hovering && !preview.isEmpty && ctx.isEnabled && !popover.isShown
    let shouldClose = !hovering && !inside && popover.isShown
    guard shouldOpen || shouldClose else { return }
    let delay: Duration = shouldOpen ? Theme.Timing.pause(.milliseconds(350)) : .milliseconds(220)
    work = Task { [weak self] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled else { return }
      if shouldOpen { self?.present() } else { self?.popover.close() }
    }
  }
  private var source: ComposerPullRequestPreview {
    let select: (@MainActor (String) -> Void)? =
      openOne == nil && open == nil
      ? nil
      : { @MainActor [weak self] url in
        guard let self else { return }
        cancel()
        if let openOne { openOne(url) } else { open?() }
      }
    return ComposerPullRequestPreview(pullRequests: preview, open: select)
  }
  private func present() {
    guard contentIsAttached, !preview.isEmpty, ctx.isEnabled else { return }
    let view = source.makeView(in: ctx)
    body = view
    let tracking = ComposerHover(view) { [weak self] over in
      self?.inside = over
      self?.updateHover()
    }
    tracking.attachmentDidChange = { [weak self] shown in if !shown { self?.inside = false } }
    if !popover.present(tracking, size: view.size, from: self, in: ctx) { body = nil }
  }
}
final class ComposerHover: NativeSlot {
  init(_ body: NativeView, changed: @escaping @MainActor (Bool) -> Void) {
    super.init(frame: .zero)
    content = body
    _ = onHover(changed)
  }
}
struct ComposerPullRequestPreview {
  let pullRequests: [PullRequestSummary]
  var open: (@MainActor (String) -> Void)?
  func makeView(in ctx: NativeViewContext = .init()) -> Body {
    let body = Body()
    body.apply(self, in: ctx)
    return body
  }
  final class Body: NativeSlot {
    private let (title, list) = (
      NativeSlot(), NativeListView<Int, String>(style: .plain, scrolls: true)
    )
    private var requests: [PullRequestSummary] = []
    private var requestsByID: [String: PullRequestSummary] = [:]
    private var open: (@MainActor (String) -> Void)?
    private var ctx = NativeViewContext()
    private var (rowHeight, initialized) = (CGFloat(0), false)
    init() {
      super.init(frame: .zero)
      (list.preserveScrollAnchor, list.maximumHeight) = (true, 320)
      (list.showsSeparators, list.highlightStyle) = (false, .system)
      #if os(macOS)
        list.contentInsets = .init(
          top: Gap.medium, leading: 0, bottom: Gap.medium - Gap.small, trailing: 0)
        (list.selectionMode, list.activationPolicy) = (.single(allowsEmpty: true), .none)
        (list.activatesOnReturn, list.activatesOnSpace) = (true, true)
        list.typeSelectString = { [weak self] id in self?.requestsByID[id]?.title }
      #else
        list.contentInsets = .edges(0, Gap.medium)
        (list.selectionMode, list.activationPolicy) = (.none, .singleClick)
        list.tableView.contentInsetAdjustmentBehavior = .never
        list.tableView.alwaysBounceVertical = false
      #endif
      list.makeRow = { _ in ComposerPullRequestRowView() }
      list.configureRow = { [weak self] view, id, _ in
        guard let self, let cell = view as? ComposerPullRequestRowView, let req = requestsByID[id]
        else { return }
        cell.show(req, in: ctx, enabled: open != nil) { [weak self] in self?.choose(id) ?? false }
      }
      list.onActivate = { [weak self] id, act in
        if !(act.trigger == .keyboard && act.commandModifier) { _ = self?.choose(id) }
      }
      list.tableView.identify("composer-pull-request-preview")
      let head = NativeStack(insets: .edges(Gap.medium, Gap.small), views: [title])
      let column = vCol(0, [head, contentDivider()])
      column.append(list, share: 1)
      content = column
    }
    var size: CGSize { CGSize(width: 360, height: contentSizeThatFits(width: 360).height) }
    func apply(_ source: ComposerPullRequestPreview, in nextCtx: NativeViewContext = .init()) {
      let next = source.pullRequests
      let (nextOpen, first) = (nextCtx.isEnabled ? source.open : nil, !initialized)
      let localeChanged = first || ctx.locale != nextCtx.locale
      if first || ctx.dynamicTypeSize != nextCtx.dynamicTypeSize {
        title.content = nextCtx.text(
          "Pull requests", style: .caption1, weight: .medium, color: .secondaryText)
      }
      let captionFont = nextCtx.font(.caption1)
      let weight: NativeFont.Weight = nextCtx.legibilityWeight == .bold ? .semibold : .medium
      let titleFont: NativeFont = .systemFont(
        ofSize: nextCtx.font(.callout).pointSize, weight: weight)
      let nextH = max(
        Theme.Control.target,
        ceil(captionFont.lineHeight) + Gap.tiny + ceil(titleFont.lineHeight) + Gap.small)
      let resized = rowHeight != nextH
      if resized { (rowHeight, list.rowHeight) = (nextH, .fixed(nextH)) }
      let changed =
        first || requests != next || resized || localeChanged || (open == nil) != (nextOpen == nil)
        || ctx.isDark != nextCtx.isDark || ctx.isRightToLeft != nextCtx.isRightToLeft
        || ctx.legibilityWeight != nextCtx.legibilityWeight
      (initialized, open, ctx, requests) = (true, nextOpen, nextCtx, next)
      requestsByID = next.keyed(by: \.id, keepFirst: false)
      if localeChanged {
        let label = nextCtx.locale.loc("Pull requests")
        list.tableView.identify("composer-pull-request-preview", label: label)
      }
      list.isEnabled = nextOpen != nil
      if changed {
        list.apply(rows: next.map(\.id))
        if resized && !first { list.invalidateRowHeights() }
      }
      invalidateMeasurement()
    }
    @discardableResult private func choose(_ id: String) -> Bool {
      guard let open, let req = requestsByID[id] else { return false }
      open(req.url)
      return true
    }
  }
}
private final class ComposerPullRequestRowView: ComposerInteractiveRow {
  private let (repository, status) = (NativeLabel("", lines: 1), NativeLabel("", lines: 1))
  private let (title, icon) = (NativeLabel("", lines: 1), NativeIcon())
  private let body: NativeStack
  override init(frame: CGRect) {
    let top = NativeStack.spread(repository, [status], spacing: Gap.small)
    body = NativeStack.iconRow(
      icon, fixed: 16, vCol(Gap.tiny, [top, title]), spacing: Gap.small, alignment: .center)
    super.init(frame: frame)
    icon.scaleDown()
    body.hitTestBehavior = .ignoreAll
    body.setInteractionEnabled(false)
    body.hideFromAccessibilityTree()
    addSubview(body)
    installRowButton(restrictAccessibilityChildren: true)
  }
  func show(
    _ next: PullRequestSummary, in ctx: NativeViewContext, enabled: Bool,
    activate: @escaping () -> Bool
  ) {
    onRowActivate = activate
    let help = String(
      localized: "Shows this pull request in the Pull Requests tab", locale: ctx.locale)
    let spoken = "\(next.repo) \(next.numberLabel), \(next.status.title), \(next.title)"
    applyRowAccessibility(id: "composer-pr-\(next.id)", label: spoken, help: help, enabled: enabled)
    let captionFont = ctx.font(.caption1)
    let weight: NativeFont.Weight = ctx.legibilityWeight == .bold ? .semibold : .medium
    let titleFont: NativeFont = .systemFont(ofSize: ctx.font(.callout).pointSize, weight: weight)
    (repository.font, status.font, title.font) = (captionFont, captionFont, titleFont)
    let tint = ctx.tint(PullRequestStatusIcon.color(next.status))
    title.textColor = ctx.tint(.primary)
    (repository.textColor, status.textColor) = (ctx.tint(Theme.secondary), tint)
    repository.value = "\(next.repo) \(next.numberLabel)"
    (status.value, title.value) = (next.status.title, next.title)
    for label in [repository, status, title] { label.alignRTL(ctx.isRightToLeft) }
    icon.show(symbol: PullRequestStatusIcon.symbol(next.status), tintColor: tint)
    body.setOpacity(enabled ? 1 : 0.5)
    requestLayout()
  }
  override func arrange(in rect: CGRect) {
    let insetX = min(Gap.medium, rect.width / 2)
    let gap: CGFloat = platformValue(mac: Gap.small, ios: 0)
    let box = CGRect(
      x: insetX, y: 0, width: max(0, rect.width - 2 * insetX), height: max(0, rect.height - gap))
    body.place(in: box)
    placeRowButton(in: box)
  }
}
final class QuotedDraft: NativeSlot {
  private var (fields, quotes): ([Int: ContentField], [String]) = ([:], [])
  private var (canRemove, canEdit, enabled) = (false, false, false)
  private var actions = ComposerQuoteActions()
  func refresh(
    quotes nextQuotes: [ComposerQuote], actions nextActions: ComposerQuoteActions, isEnabled: Bool,
    in ctx: NativeViewContext
  ) {
    let (text, prev) = (nextQuotes.map(\.text), enabled)
    (enabled, actions) = (isEnabled && ctx.isEnabled, nextActions)
    let needsLead =
      fields[0] == nil && actions.editLead != nil && nextQuotes.first?.before.isEmpty == false
    if text != quotes || prev != enabled || canRemove != (actions.remove != nil)
      || canEdit != (actions.editLead != nil) || needsLead
    {
      (quotes, canRemove, canEdit) = (text, actions.remove != nil, actions.editLead != nil)
      rebuild(nextQuotes, in: ctx.setting(\.isEnabled, enabled))
    }
    for (idx, field) in fields {
      field.update(value: nextQuotes[idx].before) { [weak self] in self?.actions.editLead?(idx, $0)
      }
    }
  }
  private func rebuild(_ list: [ComposerQuote], in ctx: NativeViewContext) {
    fields.removeAll()
    let column = vCol(Gap.extraSmall)
    for (idx, quote) in list.enumerated() {
      if canEdit && (!quote.before.isEmpty || idx > 0) {
        let field = ContentField(
          "Text before quote \(idx + 1)", value: quote.before, lines: 1...6, in: ctx
        ) { [weak self] in self?.actions.editLead?(idx, $0) }
        fields[idx] = field
        column.append(field.named("composer-quote-lead-\(idx)"))
      }
      let bar = ThemeBackdrop(.card(tint: .accent.opacity(0.6)), in: ctx, radius: 1)
      let preview = ctx.muted(quote.text, lines: 2).composerMeta(help: quote.text)
      let remove =
        canRemove
        ? ctx.button(
          "Remove quote", symbol: "xmark", iconOnly: true, id: "composer-quote-remove-\(idx)"
        ) { [weak self] in self?.actions.remove?(idx) } : nil
      let line = NativeStack.iconRow(
        bar, fixed: 2, preview, trailing: [remove], spacing: Gap.small,
        insets: .edges(Gap.small, Gap.extraSmall), alignment: .fill
      ).backdropCard(ctx, tint: .hover, radius: Theme.Radius.small)
      column.append(line.composerMeta(id: "composer-quote-\(idx)", label: "Quote: \(quote.text)"))
    }
    content = column
  }
}
#if os(macOS)
  private final class MacPullRequestBadgeView: NativeLayoutView {
    private let icon: NativeIcon
    private let badgeBg = NSView()
    private let countLabel: NativeLabel
    private let badgeWidth: CGFloat
    init(count: Int, color: NSColor) {
      let text = count > 99 ? "99+" : String(count)
      icon = NativeIcon(symbol: "arrow.triangle.pull", pointSize: 13.5, tintColor: color)
      icon.symbolConfiguration = .init(pointSize: 13.5, weight: .medium)
      countLabel = NativeLabel(
        text, font: .monospacedDigit(size: 8.5, weight: .bold), lines: 1)
      countLabel.textColor = color
      countLabel.align(.center)
      let textW = ceil(countLabel.contentSizeThatFits().width)
      badgeWidth = max(10, textW + 4)
      super.init(frame: .zero)
      badgeBg.wantsLayer = true
      badgeBg.layer?.cornerRadius = 3.5
      addSubviews([icon, badgeBg, countLabel])
      applyBacking()
    }
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      applyBacking()
    }
    private func applyBacking() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        badgeBg.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.88).cgColor
      }
    }
    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      CGSize(width: max(WorkspaceToolbarIcon.side, badgeWidth + 14), height: WorkspaceToolbarIcon.side)
    }
    override func arrange(in rect: CGRect) {
      icon.place(x: rect.minX + 1.5, y: rect.minY + 2, width: 16, height: 16)
      let badgeH: CGFloat = 11
      let badgeRect = CGRect(x: rect.maxX - badgeWidth, y: rect.maxY - badgeH - 0.5, width: badgeWidth, height: badgeH)
      badgeBg.frame = badgeRect
      countLabel.place(in: badgeRect)
    }
  }
#endif
