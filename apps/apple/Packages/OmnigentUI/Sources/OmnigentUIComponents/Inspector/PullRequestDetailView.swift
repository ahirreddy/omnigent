import Foundation
import Observation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

protocol PRViewHost: NativeView {
  associatedtype Model
  func show(_ model: Model, in ctx: NativeViewContext)
}
protocol PRMountable {
  associatedtype Host: PRViewHost where Host.Model == Self
  func makeHost(in ctx: NativeViewContext) -> Host
}
extension PRMountable {
  func makeView(in ctx: NativeViewContext = .init()) -> NativeView {
    let view = makeHost(in: ctx)
    view.show(self, in: ctx)
    return view
  }
  func update(_ view: NativeView, in ctx: NativeViewContext) {
    (view as? Host)?.show(self, in: ctx)
  }
  func mount(in slot: NativeSlot, keeping: Bool = true, context ctx: NativeViewContext) {
    if keeping, let existing = slot.content as? Host {
      existing.show(self, in: ctx)
    } else {
      slot.content = makeView(in: ctx)
    }
  }
}
extension NativeSlot {
  @discardableResult
  func reuse<View: NativeView>(_ make: () -> View) -> View {
    if let existing = content as? View { return existing }
    let created = make()
    content = created
    return created
  }
  func reuse<View: NativeView>(_ make: () -> View, _ update: (View) -> Void) {
    if let existing = content as? View { update(existing) } else { content = make() }
  }
  func mountOrUpdate(keeping: Bool = true, make: () -> NativeView, update: (NativeView) -> Void) {
    if keeping, let current = content { update(current) } else { content = make() }
  }
}
class PullRequestPressableRow: InspectorMeasuredRow {
  func performAccessibilityPress() -> Bool { false }
  #if os(macOS)
    override func accessibilityPerformPress() -> Bool { performAccessibilityPress() }
  #else
    override func accessibilityActivate() -> Bool { performAccessibilityPress() }
  #endif
}
func prParagraph(rtl: Bool, wrap: Bool = false) -> NSParagraphStyle {
  let p = NSMutableParagraphStyle()
  p.alignment = rtl ? .right : .left
  p.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
  p.lineBreakMode = wrap ? .byWordWrapping : .byTruncatingTail
  return p
}
func prText(
  _ string: String, font: NativeFont, color: NativeColor, paragraph: NSParagraphStyle? = nil
) -> NSAttributedString {
  var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
  if let paragraph { attrs[.paragraphStyle] = paragraph }
  return NSAttributedString(string: string, attributes: attrs)
}
extension NSAttributedString {
  func prHeight(for width: CGFloat) -> CGFloat {
    ceil(
      boundingRect(
        with: CGSize(width: max(1, width), height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil
      ).height)
  }
}
func prRow(
  spacing: CGFloat = Theme.Spacing.small, insets: ContentInsets = .zero,
  alignment: NativeStack.Alignment = .center, _ views: [NativeView] = []
) -> NativeStack {
  NativeStack(.horizontal, spacing: spacing, insets: insets, alignment: alignment, views: views)
}
func prCol(
  spacing: CGFloat = Theme.Spacing.small, insets: ContentInsets = .zero,
  alignment: NativeStack.Alignment = .fill, _ views: [NativeView] = []
) -> NativeStack {
  NativeStack(spacing: spacing, insets: insets, alignment: alignment, views: views)
}
func prPadded(
  _ view: NativeView, _ inset: CGFloat = Theme.Spacing.small, divider: Bool = false
) -> NativeStack {
  let padded = NativeStack(insets: .init(inset), views: [view])
  return divider ? NativeStack(views: [padded, contentDivider()]) : padded
}
func prConfigureList<SectionID: Hashable, RowID: Hashable>(
  _ list: NativeListView<SectionID, RowID>, label: String, reuseID: String
) {
  (list.showsSeparators, list.activationPolicy, list.activatesOnReturn, list.activatesOnSpace) = (
    false, .singleClick, true, true
  )
  list.selectionMode = platformValue(mac: .single(allowsEmpty: true), ios: .none)
  list.tableView.configureAccessibility(label: label)
  list.reuseID = { _ in reuseID }
}
extension NativeViewContext {
  func prLabel(
    _ text: String, style: NativeFont.TextStyle = .callout, weight: NativeFontWeight? = nil,
    color: NativeColor = .secondaryText, lines: Int = 0, selectable: Bool = false
  ) -> ContentLabel {
    contentLabel(
      text, font: weight.map { font(style, weight: $0) } ?? font(style), color: color,
      lines: lines, selectable: selectable)
  }
  func prAction(
    _ title: String, symbol: String? = nil, iconOnly: Bool = false, label: String? = nil,
    help: String? = nil, id: String? = nil, enabled: Bool = true,
    action: @escaping @MainActor () -> Void
  ) -> ContentAction {
    let btn = ContentAction(title, symbol: symbol, iconOnly: iconOnly, in: self, action: action)
    if let label { btn.describeContent(label) }
    if let help { btn.explain(help) }
    if let id { btn.identify(id) }
    if !enabled { btn.isEnabled = false }
    return btn
  }
  func prIcon(
    _ label: String, _ symbol: String, help: String? = nil, id: String? = nil,
    enabled: Bool = true, action: @escaping @MainActor () -> Void
  ) -> ContentAction {
    prAction(
      label, symbol: symbol, iconOnly: true, help: help, id: id, enabled: enabled, action: action)
  }
  func prCard(
    _ stack: NativeStack, stroke: ThemeColor? = nil, tint: ThemeColor? = nil,
    radius: CGFloat = Theme.Radius.small
  ) {
    stack.backdrop = ThemeBackdrop(.card(tint: tint, stroke: stroke), in: self, radius: radius)
  }
  func prHeading(_ title: String, trailing: NativeView? = nil) -> NativeStack {
    let heading = prLabel(title.uppercased(), style: .caption1, weight: .semibold)
    heading.configureAccessibility(role: .header)
    return NativeStack.spread(heading, [trailing])
  }
  func prStatus(_ status: PullRequestSummary.Status) -> NativeView {
    inspectorBadge(
      status.title, symbol: PullRequestStatusIcon.symbol(status),
      tint: PullRequestStatusIcon.color(status), in: self)
  }
  func prPreview(_ text: String, maxHeight: CGFloat, card: Bool) -> NativeView {
    let empty = text.trimmed.isEmpty
    let body: NativeView =
      empty ? prLabel("Nothing to preview.", style: .body) : MarkdownView(text).makeView(in: self)
    if card {
      let box = prPadded(empty ? body : NativeScrollPane(content: body, maximumHeight: maxHeight))
      prCard(box)
      return box
    }
    return NativeScrollPane(content: prPadded(body), maximumHeight: maxHeight)
  }
  func prAccount(
    _ title: String, accounts: [PullRequestAccountChoice], selected: String?, busy: Bool,
    choose: @escaping @MainActor (String) -> Void
  ) -> NativeView {
    let current = accounts.first { $0.login == selected }?.title ?? "Choose an account"
    let picker = contentMenu(current, symbol: "chevron.down", iconOnly: false, in: self) {
      accounts.map { account in
        .action(
          .init(title: account.title, symbol: account.login == selected ? "checkmark" : nil) {
            if !account.login.isEmpty { choose(account.login) }
          })
      }
    }
    picker.isEnabled = isEnabled && !busy
    picker.describeContent("\(title), \(current)")
    return prRow([prLabel(title, style: .body, color: .primaryText), picker.named("pr-account")])
  }
  func prWriteNotice(
    checkAgain: (@MainActor () -> Void)?, acknowledge: @escaping @MainActor () -> Void
  ) -> NativeView {
    let row = prRow()
    if let checkAgain { row.append(ContentAction("Refresh", in: self, action: checkAgain)) }
    row.append(
      ContentAction("I checked the provider", in: self) { [weak row] in
        setting(\.presentationAnchor, row).confirm(
          "Allow changes to this pull request again?",
          message: "Confirm that you checked the previous change on the provider.",
          accept: "Allow Changes", action: acknowledge)
      })
    return prCol(
      spacing: 6, insets: .init(Theme.Spacing.medium),
      [
        prLabel("Waiting to confirm a change", style: .headline, color: .primaryText),
        prLabel(
          "Refresh to check what the provider saved before making another change.",
          style: .body, color: .primaryText), row,
      ])
  }
  func prError(_ message: String, dismiss: (@MainActor () -> Void)? = nil) -> NativeView {
    let line = prRow(insets: .init(Theme.Spacing.small), alignment: .start)
    prCard(line, tint: Theme.failure.opacity(0.08))
    line.append(
      contentIcon("exclamationmark.triangle.fill", color: Theme.failure.resolve(in: self)))
    line.append(prLabel(message, color: .primaryText, selectable: true), share: 1)
    if let dismiss { line.append(prIcon("Dismiss", "xmark", action: dismiss)) }
    return line
  }
  func prNotice(
    _ title: String, symbol: String = "arrow.triangle.pull", message: String? = nil,
    action: NativeView? = nil
  ) -> NativeView {
    let stack = prCol(
      alignment: .center,
      [contentIcon(symbol, size: 34), prLabel(title, style: .headline, color: .primaryText)])
    if let message { stack.append(prLabel(message, style: .body, selectable: true)) }
    if let action { stack.append(action) }
    return inspectorCentered(stack)
  }
  func prInlineEditor(
    _ prompt: String, text: NativeValue<String>, id: String, label: String? = nil,
    saveTitle: String, insets: ContentInsets = .zero, onSave: @escaping @MainActor () -> Void,
    onCancel: @escaping @MainActor () -> Void
  ) -> (field: ContentField, save: ContentAction, row: NativeStack) {
    let field = ContentField(prompt, text: text, in: self)
    if let label { field.field.identify(id, label: label) } else { field.field.identify(id) }
    field.onSubmit = onSave
    field.keyPressed = { key in
      guard key == .cancel else { return false }
      onCancel()
      return true
    }
    field.focusWhenShown()
    let save = ContentAction(saveTitle, in: self, action: onSave)
    let cancel = ContentAction("Cancel", in: self, action: onCancel)
    return (field, save, NativeStack.spread(field, [save, cancel], insets: insets))
  }
}
struct PullRequestDetailView: PRMountable {
  let content: PullRequestDetailContent
  let extras: PullRequestPanelExtras
  let listCount: Int
  let open: (@MainActor (URL) -> Void)?
  func makeHost(in ctx: NativeViewContext) -> RequestDetailContent { RequestDetailContent() }
  static func inlineCode(_ text: String) -> AttributedString {
    (try? AttributedString(
      markdown: text,
      options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
  }
}
enum PullRequestDetailTab: String, CaseIterable, Identifiable {
  case summary, comments, changes
  var id: String { rawValue }
  func title(_ state: PullRequestDetailViewState) -> String {
    switch self {
    case .summary: "Summary"
    case .comments:
      state.comments.isEmpty
        ? "Comments" : "Comments \(state.comments.count)\(state.commentsPartial ? "+" : "")"
    case .changes: state.fileCount.map { "Changes \($0)" } ?? "Changes"
    }
  }
}
final class RequestDetailContent: NativeLayoutView, PRViewHost {
  private let (tools, link, status) = (NativeSlot(), RequestLinkEntry(), NativeSlot())
  private let (error, detail) = (NativeSlot(), NativeSlot())
  private var ctx = NativeViewContext()
  override init(frame: CGRect) {
    super.init(frame: frame)
    let column = NativeStack(views: [tools, contentDivider(), link, status, error])
    column.append(detail, share: 1)
    addSubview(column)
  }
  func show(_ source: PullRequestDetailView, in ctx: NativeViewContext) {
    self.ctx = ctx
    let (extras, actions) = (source.extras, source.extras.actions)
    tools.content = toolbar(source)
    link.configure(extras: extras, in: ctx)
    if let ack = extras.acknowledgeWrite {
      status.content = ctx.prWriteNotice(checkAgain: actions.refresh, acknowledge: ack)
    } else if extras.showsLastLoadedDetail {
      status.content = ctx.prError(
        "Can’t reach this session’s machine right now. Showing what was loaded before.")
    } else {
      status.content = nil
    }
    error.content =
      extras.acknowledgeWrite == nil
      ? extras.error.map { ctx.prError($0, dismiss: actions.dismissError) } : nil
    updateDetail(source)
  }
  private func toolbar(_ source: PullRequestDetailView) -> NativeView {
    let row = prRow(insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small))
    let (extras, actions) = (source.extras, source.extras.actions)
    if let back = actions.showList, source.listCount > 1 {
      row.append(
        ctx.prAction(
          "All pull requests (\(source.listCount))", symbol: "chevron.backward", id: "pr-back",
          action: back), share: 1)
    } else {
      row.appendSpace()
    }
    for view in [extras.lifecycle, extras.pendingReview].compactMap(\.self) { row.append(view) }
    if let refresh = actions.refresh {
      row.append(ctx.prIcon("Refresh", "arrow.clockwise", action: refresh))
    }
    if actions.link != nil {
      row.append(
        ctx.prIcon(
          "Link a PR", "plus", help: "Link a pull request to this session", id: "pr-link"
        ) { [weak self] in self?.link.toggle() })
    }
    if let page = source.content.link {
      if let url = URL(string: page.url) {
        row.append(ctx.prIcon("Open on \(page.providerName)", "safari") { source.open?(url) })
      }
      if let unlink = actions.unlink {
        row.append(
          ctx.prIcon(
            "Unlink PR", "minus.circle", help: "Unlink this pull request from the session",
            enabled: !extras.isBusy && ctx.isEnabled
          ) { unlink(page.url) })
      }
    }
    return row
  }
  private func updateDetail(_ source: PullRequestDetailView) {
    let (extras, actions) = (source.extras, source.extras.actions)
    switch source.content {
    case .loading:
      detail.content = inspectorCentered(LoadingCaptionView(title: "Loading pull request…"))
    case .hostRecovery(let title, let message, let retry):
      let action =
        retry ? actions.refresh.map { ContentAction("Check again", in: ctx, action: $0) } : nil
      detail.content = ctx.prNotice(
        title, symbol: retry ? "network.slash" : "arrow.triangle.2.circlepath",
        message: message, action: action ?? inspectorSpinner())
    case .failed(let message):
      detail.content = ctx.prNotice(
        "Couldn't Load the Pull Request", symbol: "exclamationmark.triangle", message: message,
        action: actions.refresh.map { ContentAction("Try Again", in: ctx, action: $0) })
    case .unavailable(let title, let message, let symbol, let selectedAccount):
      let stack = prCol(
        alignment: .center,
        [
          contentIcon(symbol, size: 34), ctx.prLabel(title, style: .headline, color: .primaryText),
          inlineCode(message),
        ])
      if !extras.accountChoices.isEmpty, let choose = actions.setAccount {
        stack.append(
          ctx.prAccount(
            "Account", accounts: extras.accountChoices, selected: selectedAccount,
            busy: extras.isBusy, choose: choose))
      }
      detail.content = inspectorCentered(stack)
    case .stored(let state): detail.content = stored(state, in: source)
    case .ready(let state):
      detail.reuse { ReadyRequest() }.show(state, extras: extras, open: source.open, in: ctx)
    }
  }
  private func inlineCode(_ message: String) -> NativeView {
    let text = PullRequestDetailView.inlineCode(message)
    let rendered = NSMutableAttributedString()
    for run in text.runs {
      rendered.append(
        prText(
          String(text[run.range].characters),
          font: run.inlinePresentationIntent?.contains(.code) == true
            ? Theme.codeFont : ctx.font(.body), color: .secondaryText))
    }
    let label = contentLabel("", font: ctx.font(.body), selectable: true)
    #if os(macOS)
      label.attributedStringValue = rendered
    #else
      label.attributedText = rendered
    #endif
    return label
  }
  private func stored(_ state: PullRequestStoredViewState, in source: PullRequestDetailView)
    -> NativeView
  {
    let text = NativeStack.spread(
      ctx.prLabel(state.title, style: .headline, color: .primaryText, lines: 3),
      [ctx.prLabel(state.numberLabel, style: .body)])
    let button = PressableContent(text, label: "\(state.title), \(state.numberLabel)", in: ctx) {
      if let url = URL(string: state.url) { source.open?(url) }
    }
    button.button.explain("Open on \(state.providerName)")
    return prCol(
      insets: .init(Theme.Spacing.medium),
      [
        contentLabel(state.repository, font: Theme.codeFont, color: .secondaryText, lines: 1),
        NativeStack.spread(button, [ctx.prStatus(state.status)]), contentDivider(),
        contentCaption(state.hint, symbol: "server.rack", in: ctx).named("pr-stored-hint"),
      ])
  }
}
struct PullRequestDetailHeader: PRMountable {
  let state: PullRequestDetailViewState
  let extras: PullRequestPanelExtras
  static let maxTitleLength = 256
  func makeHost(in ctx: NativeViewContext) -> RequestHeading { RequestHeading() }
}
final class RequestHeading: NativeSlot, PRViewHost {
  @Observable fileprivate final class Draft { var title = "" }
  private var model: PullRequestDetailHeader?
  private var ctx = NativeViewContext()
  private var draft: Draft?
  private let observation = NativeObservation()
  private let repository = contentLabel("", font: Theme.codeFont, color: .secondaryText, lines: 1)
  private let title = NativeSlot()
  private weak var field: ContentField?
  private weak var saveButton: ContentAction?
  override init(frame: CGRect) {
    super.init(frame: frame)
    repository.lineBreakMode = .byTruncatingMiddle
    content = prCol(
      spacing: Theme.Spacing.extraSmall,
      insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small),
      [repository, title])
  }
  func show(_ next: PullRequestDetailHeader, in ctx: NativeViewContext) {
    if model?.state.url != next.state.url || !next.state.canEditDetails
      || next.extras.actions.editDetails == nil
    {
      draft = nil
    }
    (self.ctx, model) = (ctx, next)
    repository.setContent(next.state.context)
    repository.explain(next.state.context)
    if let draft { validate(draft) } else { displayTitle() }
    invalidateMeasurement()
  }
  private func displayTitle() {
    guard let model else { return }
    let state = model.state
    draft = nil
    observation.cancel()
    title.content = NativeStack.spread(
      ctx.prLabel(state.title, style: .headline, color: .primaryText, lines: 3, selectable: true),
      [
        ctx.prLabel(state.numberLabel, style: .body),
        state.canEditDetails && model.extras.actions.editDetails != nil
          ? ctx.prIcon("Edit title", "pencil", id: "pr-edit-title") { [weak self] in self?.edit() }
          : nil, ctx.prStatus(state.status),
      ])
  }
  private func edit() {
    guard let model else { return }
    let draft = Draft()
    draft.title = model.state.title
    self.draft = draft
    let editor = ctx.prInlineEditor(
      "Pull request title",
      text: NativeValue(
        { draft.title }, { draft.title = String($0.prefix(PullRequestDetailHeader.maxTitleLength)) }
      ), id: "pr-title-field", saveTitle: "Save",
      onSave: { [weak self] in self?.save() }, onCancel: { [weak self] in self?.displayTitle() })
    (field, saveButton) = (editor.field, editor.save)
    validate(draft)
    title.content = editor.row
  }
  private func validate(_ draft: Draft) {
    let busy = model?.extras.isBusy == true
    let enabled = ctx.isEnabled && !busy
    field?.field.isEnabled = enabled
    let text = busy ? "Saving…" : "Save"
    saveButton?.setPresentation(title: text)
    saveButton?.describeContent(text)
    observation.bind {
      enabled && !draft.title.trimmedSpaces.isEmpty
    } update: { [weak self] in
      self?.saveButton?.isEnabled = $0
    }
  }
  private func save() {
    guard let draft, let model, !model.extras.isBusy else { return }
    let next = draft.title.trimmed
    guard !next.isEmpty, next != model.state.title, let edit = model.extras.actions.editDetails
    else {
      displayTitle()
      return
    }
    edit(next, nil) { [weak self] saved in
      if saved, self?.draft === draft { self?.displayTitle() }
    }
  }
}
final class ReadyRequest: NativeLayoutView {
  @Observable fileprivate final class Drafts {
    var description: PullRequestDescriptionDraft?
    var comment = ""
    var tab = PullRequestDetailTab.summary
  }
  private var drafts = Drafts()
  private let (header, tabs, body) = (NativeSlot(), NativeSlot(), NativeSlot())
  private var labels: [String] = []
  private var page: PullRequestDetailViewState?
  private var extras = PullRequestPanelExtras()
  private var open: (@MainActor (URL) -> Void)?
  private var ctx = NativeViewContext()
  private var displayed: PullRequestDetailTab?
  override init(frame: CGRect) {
    super.init(frame: frame)
    let strip = NativeStack(
      insets: .init(
        leading: Theme.Spacing.medium, bottom: Theme.Spacing.small, trailing: Theme.Spacing.medium),
      views: [tabs])
    let stack = NativeStack(views: [header, strip, contentDivider()])
    stack.append(body, share: 1)
    addSubview(stack)
  }
  func show(
    _ page: PullRequestDetailViewState, extras: PullRequestPanelExtras,
    open: (@MainActor (URL) -> Void)?, in ctx: NativeViewContext
  ) {
    let changed = self.page?.url != page.url
    let showChanges = extras.opensChanges && (!self.extras.opensChanges || changed)
    if changed { (drafts, displayed) = (Drafts(), nil) }
    (self.page, self.extras, self.open, self.ctx) = (page, extras, open, ctx)
    PullRequestDetailHeader(state: page, extras: extras).mount(in: header, context: ctx)
    if showChanges { drafts.tab = .changes }
    let items = PullRequestDetailTab.allCases
    let titles = PullRequestDetailTab.allCases.map { $0.title(page) }
    if labels != titles || changed {
      labels = titles
      tabs.content = ContentSegments(
        "Pull request", labels: titles,
        selection: NativeValue({ [drafts] in items.firstIndex(of: drafts.tab) ?? 0 }) {
          [weak self] index in
          guard items.indices.contains(index), let self else { return }
          self.drafts.tab = items[index]
          self.updateBody()
        }, in: ctx)
    }
    updateBody()
    if showChanges { extras.actions.changesOpened?() }
  }
  private func updateBody() {
    guard let page else { return }
    switch drafts.tab {
    case .summary:
      PullRequestSummaryView(
        state: page, extras: extras, open: open,
        draft: NativeValue(
          { [drafts] in drafts.description }, { [drafts] in drafts.description = $0 })
      ).mount(in: body, keeping: displayed == .summary, context: ctx)
    case .comments:
      PullRequestCommentsView(
        state: page, extras: extras, open: open,
        keptDraft: NativeValue({ [drafts] in drafts.comment }, { [drafts] in drafts.comment = $0 })
      ).mount(in: body, keeping: displayed == .comments, context: ctx)
    case .changes:
      body.content =
        extras.changes?(displayed == .changes ? body.content : nil, ctx)
        ?? ctx.prNotice(
          "Changes", symbol: "plus.forwardslash.minus",
          message: "The pull request's changes appear here.")
    }
    displayed = drafts.tab
  }
}
final class RequestLinkEntry: NativeSlot {
  @Observable fileprivate final class Address { var value = "" }
  private let address = Address()
  private var extras: PullRequestPanelExtras?
  private var ctx = NativeViewContext()
  private var onToggle: (() -> Void)?
  private let validation = NativeObservation()
  private weak var linkButton: ContentAction?
  private(set) var isOpen = false
  func configure(
    extras: PullRequestPanelExtras, in ctx: NativeViewContext, onToggle: (() -> Void)? = nil
  ) {
    (self.extras, self.ctx, self.onToggle) = (extras, ctx, onToggle)
    render()
  }
  func setOpen(_ next: Bool) {
    isOpen = next
    render()
    onToggle?()
  }
  func toggle() { setOpen(!isOpen) }
  private func render() {
    guard isOpen, let extras, extras.actions.link != nil else {
      validation.cancel()
      (content, address.value) = (nil, "")
      return
    }
    if linkButton == nil {
      let editor = ctx.prInlineEditor(
        extras.provider.linkPlaceholder,
        text: NativeValue({ [address] in address.value }, { [address] in address.value = $0 }),
        id: "pr-link-url", label: "Pull request URL", saveTitle: "Link",
        insets: .init(Theme.Spacing.small), onSave: { [weak self] in self?.submit() },
        onCancel: { [weak self] in self?.setOpen(false) })
      linkButton = editor.save
      content = NativeStack(views: [editor.row, contentDivider()])
    }
    validation.bind { [address, ctx] in
      ctx.isEnabled && !extras.isBusy && !address.value.trimmedSpaces.isEmpty
    } update: { [weak self] in
      self?.linkButton?.isEnabled = $0
    }
  }
  private func submit() {
    guard let extras, !extras.isBusy, let link = extras.actions.link,
      !address.value.trimmedSpaces.isEmpty
    else { return }
    link(address.value) { [weak self] linked in if linked { self?.setOpen(false) } }
  }
}
/// Holds a native picker open while the provider refreshes its contents.
public final class PullRequestPopover: NSObject {
  #if os(macOS)
    private let popover = NSPopover()
  #else
    private weak var controller: UIViewController?
  #endif
  /// Whether the picker is currently presented.
  public var isShown: Bool { popoverIsShown }
  /// Sets the preferred size as the picker content changes.
  public func resize(_ size: CGSize) { resizePopover(size) }
  /// Dismisses the picker.
  public func close() { closePopover() }
  /// Presents a picker anchored to a button, optionally keeping it compact on a phone.
  public func present(
    _ body: NativeView, size: CGSize, from button: NativeView, compact: Bool = false,
    in context: NativeViewContext
  ) { presentPopover(body, size: size, from: button, compact: compact, in: context) }
}
/// Runs one watcher while the owning view is attached, foregrounded and on the active tab.
public final class VisibleActivity: NSObject {
  private var watch: (@MainActor (Bool) async -> Void)?
  private var running: Task<Void, Never>?
  private var (wasHidden, visible, backgrounded) = (false, false, false)
  private weak var scene: AnyObject?
  /// Creates an activity watcher observing default application lifecycle notifications.
  public override convenience init() { self.init(notifications: .default) }
  init(notifications center: NotificationCenter) {
    super.init()
    observeBackground(in: center)
  }
  isolated deinit { running?.cancel() }
  /// Reconciles the watcher with the view’s attachment, tab visibility and foreground state.
  public func update(
    _ next: (@MainActor (Bool) async -> Void)?, attached: Bool, in context: NativeViewContext
  ) {
    (watch, visible) = (next, attached && !context.isTabContentHidden)
    syncScene(in: context)
    if !attached && running == nil && !wasHidden { return }
    apply()
  }
  @objc private func hide(_ note: Notification) { setBackgrounded(true, for: note) }
  @objc private func show(_ note: Notification) { setBackgrounded(false, for: note) }
  private func setBackgrounded(_ value: Bool, for note: Notification) {
    guard matchesScene(note) else { return }
    backgrounded = value
    apply()
  }
  private func apply() {
    guard let watch, visible, !backgrounded else {
      wasHidden = watch != nil && (wasHidden || running != nil || backgrounded)
      running?.cancel()
      running = nil
      return
    }
    guard running == nil else { return }
    let resumed = wasHidden
    wasHidden = false
    running = Task { if !Task.isCancelled { await watch(resumed) } }
  }
}
final class RequestCardList<Card: NativeView>: NativeSlot {
  private let stack = prCol()
  private var ids: [String] = []
  private var cards: [String: Card] = [:]
  override init(frame: CGRect) {
    super.init(frame: frame)
    content = stack
  }
  func show<Model: Identifiable>(
    _ models: [Model], make: () -> Card, update: (Card, Model) -> Void
  ) where Model.ID == String {
    let next = models.map(\.id)
    if ids != next {
      ids = next
      let keep = Set(next)
      cards = cards.filter { keep.contains($0.key) }
      stack.reset()
      for id in next {
        let card = cards[id] ?? make()
        cards[id] = card
        stack.append(card)
      }
    }
    for model in models { if let card = cards[model.id] { update(card, model) } }
  }
}
#if os(macOS)
  extension PullRequestPopover {
    private var popoverIsShown: Bool { popover.isShown }
    private func resizePopover(_ size: CGSize) {
      if popover.contentSize != size { popover.contentSize = size }
    }
    private func closePopover() { popover.close() }
    private func presentPopover(
      _ body: NativeView, size: CGSize, from button: NativeView, compact: Bool,
      in ctx: NativeViewContext
    ) {
      let controller = NSViewController()
      controller.view = body
      (popover.contentViewController, popover.contentSize, popover.behavior) = (
        controller, size, .transient
      )
      popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
    }
  }
  extension VisibleActivity {
    private func observeBackground(in center: NotificationCenter) {
      backgrounded = NSApplication.shared.isHidden
      for (sel, name) in [
        (#selector(hide), NSApplication.didHideNotification),
        (#selector(show), NSApplication.didUnhideNotification),
      ] { center.addObserver(self, selector: sel, name: name, object: nil) }
    }
    private func syncScene(in ctx: NativeViewContext) {}
    private func matchesScene(_ note: Notification) -> Bool { true }
  }
  extension NativeView {
    func setAccessibilityActive(_ enabled: Bool) { setAccessibilityEnabled(enabled) }
    var isCompactHorizontalSizeClass: Bool { false }
    func onHorizontalSizeClassChange(_ handler: @escaping @MainActor () -> Void) {}
  }
  extension ContentButton {
    func setImageOnly(_ imageOnly: Bool) { imagePosition = imageOnly ? .imageOnly : .noImage }
  }
  extension ContentAction {
    func setTrailingImageTitle(_ title: String) {
      (self.title, imagePosition) = (title, .imageTrailing)
    }
    func setFilledTint(_ tint: NativeColor) {
      (isBordered, bezelColor, contentTintColor) = (true, tint, nil)
    }
  }
#else
  extension PullRequestPopover: UIPopoverPresentationControllerDelegate {
    private var popoverIsShown: Bool { controller != nil }
    private func resizePopover(_ size: CGSize) { controller?.preferredContentSize = size }
    private func closePopover() { controller?.dismiss(animated: false) }
    private func presentPopover(
      _ body: NativeView, size: CGSize, from button: NativeView, compact: Bool,
      in ctx: NativeViewContext
    ) {
      let controller = UIViewController()
      self.controller = controller
      controller.view = body
      body.backgroundColor = .systemBackground
      (controller.modalPresentationStyle, controller.preferredContentSize) = (.popover, size)
      controller.popoverPresentationController?.sourceView = button
      controller.popoverPresentationController?.sourceRect = button.bounds
      if compact { controller.popoverPresentationController?.delegate = self }
      button.containingController?.present(controller, animated: !ctx.accessibilityReduceMotion)
    }
    /// Keeps a compact picker in its popover when the available width changes.
    public func adaptivePresentationStyle(
      for controller: UIPresentationController, traitCollection: UITraitCollection
    ) -> UIModalPresentationStyle { .none }
  }
  extension VisibleActivity {
    private func observeBackground(in center: NotificationCenter) {
      for (sel, name) in [
        (#selector(hide), UIScene.didEnterBackgroundNotification),
        (#selector(show), UIScene.willEnterForegroundNotification),
      ] { center.addObserver(self, selector: sel, name: name, object: nil) }
    }
    private func syncScene(in ctx: NativeViewContext) {
      if let windowScene = ctx.presentationAnchor?.window?.windowScene, scene !== windowScene {
        (scene, backgrounded) = (windowScene, windowScene.activationState == .background)
      }
    }
    private func matchesScene(_ note: Notification) -> Bool {
      guard let scene, let noteScene = note.object as? UIWindowScene else { return false }
      return noteScene === scene
    }
  }
  extension NativeView {
    func setAccessibilityActive(_ enabled: Bool) {
      if enabled {
        accessibilityTraits.remove(.notEnabled)
      } else {
        accessibilityTraits.insert(.notEnabled)
      }
    }
    var isCompactHorizontalSizeClass: Bool { traitCollection.horizontalSizeClass == .compact }
    func onHorizontalSizeClassChange(_ handler: @escaping @MainActor () -> Void) {
      registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (_: NativeView, _) in handler() }
    }
  }
  extension ContentButton { func setImageOnly(_ imageOnly: Bool) {} }
  extension ContentAction {
    func setTrailingImageTitle(_ title: String) {
      configuration?.title = title
      configuration?.imagePlacement = .trailing
    }
    func setFilledTint(_ tint: NativeColor) {
      configuration?.background.backgroundColor = tint
      configuration?.baseForegroundColor = .white
    }
  }
#endif
