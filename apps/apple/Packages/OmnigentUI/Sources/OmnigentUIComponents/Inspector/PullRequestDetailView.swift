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
  @discardableResult func reuse<View: NativeView>(_ make: () -> View) -> View {
    if let existing = content as? View { return existing }
    let created = make()
    content = created
    return created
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
  let style = NSMutableParagraphStyle()
  style.alignment = rtl ? .right : .left
  style.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
  style.lineBreakMode = wrap ? .byWordWrapping : .byTruncatingTail
  return style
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
    let size = CGSize(width: max(1, width), height: .greatestFiniteMagnitude)
    return ceil(
      boundingRect(with: size, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        .height)
  }
}
func prPadded(_ view: NativeView, _ inset: CGFloat = Space.small, divider: Bool = false)
  -> NativeStack
{
  let padded = NativeStack(insets: .init(inset), views: [view])
  return divider ? NativeStack(views: [padded, contentDivider()]) : padded
}
func prConfigureList<SectionID: Hashable, RowID: Hashable>(
  _ list: NativeListView<SectionID, RowID>, label: String, reuseID: String
) {
  (list.showsSeparators, list.activationPolicy) = (false, .singleClick)
  (list.activatesOnReturn, list.activatesOnSpace) = (true, true)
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
      text, font: weight.map { font(style, weight: $0) } ?? font(style), color: color, lines: lines,
      selectable: selectable)
  }
  func prCap(_ text: String, color: NativeColor = .secondaryText) -> ContentLabel {
    prLabel(text, style: .caption1, color: color)
  }
  func prErr(_ text: String, style: NativeFont.TextStyle = .callout) -> ContentLabel {
    prLabel(text, style: style, color: tint(Theme.failure))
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
    _ label: String, _ symbol: String, help: String? = nil, id: String? = nil, enabled: Bool = true,
    action: @escaping @MainActor () -> Void
  ) -> ContentAction {
    prAction(
      label, symbol: symbol, iconOnly: true, help: help, id: id, enabled: enabled, action: action)
  }
  func prCard(
    _ stack: NativeStack, stroke: ThemeColor? = nil, tint: ThemeColor? = nil,
    radius: CGFloat = Theme.Radius.small
  ) { stack.backdrop = ThemeBackdrop(.card(tint: tint, stroke: stroke), in: self, radius: radius) }
  func prHeading(_ title: String, trailing: NativeView? = nil) -> NativeStack {
    let heading = prLabel(title.uppercased(), style: .caption1, weight: .semibold)
    heading.configureAccessibility(role: .header)
    return NativeStack.spread(heading, [trailing])
  }
  func prStatus(_ status: PullRequestSummary.Status) -> NativeView {
    let icon = PullRequestStatusIcon.self
    return inspectorBadge(
      status.title, symbol: icon.symbol(status), tint: icon.color(status), in: self)
  }
  func prPreview(_ text: String, maxHeight: CGFloat, card: Bool) -> NativeView {
    let empty = text.trimmed.isEmpty
    let body: NativeView =
      empty ? prLabel("Nothing to preview.", style: .body) : MarkdownView(text).makeView(in: self)
    guard card else { return NativeScrollPane(content: prPadded(body), maximumHeight: maxHeight) }
    let box = prPadded(empty ? body : NativeScrollPane(content: body, maximumHeight: maxHeight))
    prCard(box)
    return box
  }
  func prAccount(
    _ title: String, accounts: [PullRequestAccountChoice], selected: String?, busy: Bool,
    choose: @escaping @MainActor (String) -> Void
  ) -> NativeView {
    let current = accounts.first { $0.login == selected }?.title ?? "Choose an account"
    let picker = contentMenu(current, symbol: "chevron.down", iconOnly: false, in: self) {
      accounts.map { account in
        let sym = account.login == selected ? "checkmark" : nil
        return .action(
          .init(title: account.title, symbol: sym) {
            if !account.login.isEmpty { choose(account.login) }
          })
      }
    }
    picker.isEnabled = isEnabled && !busy
    picker.describeContent("\(title), \(current)")
    return hRow([prLabel(title, style: .body, color: .primaryText), picker.named("pr-account")])
  }
  func prWriteNotice(
    checkAgain: (@MainActor () -> Void)?, acknowledge: @escaping @MainActor () -> Void
  ) -> NativeView {
    let row = hRow([checkAgain.map { ContentAction("Refresh", in: self, action: $0) }])
    let msg = "Confirm that you checked the previous change on the provider."
    row.append(
      ContentAction("I checked the provider", in: self) { [weak row] in
        setting(\.presentationAnchor, row).confirm(
          "Allow changes to this pull request again?", message: msg, accept: "Allow Changes",
          action: acknowledge)
      })
    let body = "Refresh to check what the provider saved before making another change."
    return vCol(
      6, insets: .medium,
      [
        prLabel("Waiting to confirm a change", style: .headline, color: .primaryText),
        prLabel(body, style: .body, color: .primaryText), row,
      ])
  }
  func prError(_ message: String, dismiss: (@MainActor () -> Void)? = nil) -> NativeView {
    let line = hRow(insets: .small, alignment: .start)
    prCard(line, tint: Theme.failure.opacity(0.08))
    line.append(contentIcon("exclamationmark.triangle.fill", color: tint(Theme.failure)))
    line.append(prLabel(message, color: .primaryText, selectable: true), share: 1)
    if let dismiss { line.append(prIcon("Dismiss", "xmark", action: dismiss)) }
    return line
  }
  func prNotice(
    _ title: String, symbol: String = "arrow.triangle.pull", message: String? = nil,
    action: NativeView? = nil
  ) -> NativeView {
    let items: [NativeView?] = [
      contentIcon(symbol, size: 34), prLabel(title, style: .headline, color: .primaryText),
      message.map { prLabel($0, style: .body, selectable: true) }, action,
    ]
    return inspectorCentered(vCol(items, alignment: .center))
  }
  func prInlineEditor(
    _ prompt: String, text: NativeValue<String>, id: String, label: String? = nil,
    saveTitle: String, insets: ContentInsets = .zero, onSave: @escaping @MainActor () -> Void,
    onCancel: @escaping @MainActor () -> Void
  ) -> (field: ContentField, save: ContentAction, row: NativeStack) {
    let field = ContentField(prompt, text: text, in: self)
    if let label { field.field.identify(id, label: label) } else { field.field.identify(id) }
    field.onSubmit = onSave
    field.keyPressed = {
      guard $0 == .cancel else { return false }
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
      markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
      ?? AttributedString(text)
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
    let top: [NativeView] = [tools, contentDivider(), link, status, error]
    addSubview(NativeStack.columnFilling(top, fill: detail))
  }
  func show(_ source: PullRequestDetailView, in ctx: NativeViewContext) {
    self.ctx = ctx
    let (extras, actions) = (source.extras, source.extras.actions)
    tools.content = toolbar(source)
    link.configure(extras: extras, in: ctx)
    let offline = "Can’t reach this session’s machine right now. Showing what was loaded before."
    status.content =
      extras.acknowledgeWrite.map {
        ctx.prWriteNotice(checkAgain: actions.refresh, acknowledge: $0)
      }
      ?? (extras.showsLastLoadedDetail ? ctx.prError(offline) : nil)
    error.content =
      extras.acknowledgeWrite == nil
      ? extras.error.map { ctx.prError($0, dismiss: actions.dismissError) } : nil
    updateDetail(source)
  }
  private func toolbar(_ source: PullRequestDetailView) -> NativeView {
    let row = hRow(insets: .toolbar)
    let (extras, actions) = (source.extras, source.extras.actions)
    if let back = actions.showList, source.listCount > 1 {
      let label = "All pull requests (\(source.listCount))"
      row.append(
        ctx.prAction(label, symbol: "chevron.backward", id: "pr-back", action: back), share: 1)
    } else {
      row.appendSpace()
    }
    let page = source.content.link
    let buttons: [NativeView?] = [
      extras.lifecycle, extras.pendingReview,
      actions.refresh.map { ctx.prIcon("Refresh", "arrow.clockwise", action: $0) },
      actions.link.map { _ in
        ctx.prIcon("Link a PR", "plus", help: "Link a pull request to this session", id: "pr-link")
        { [weak self] in self?.link.toggle() }
      },
      page.flatMap { info in
        URL(string: info.url).map { url in
          ctx.prIcon("Open on \(info.providerName)", "safari") { source.open?(url) }
        }
      },
      page.flatMap { info in
        actions.unlink.map { unlink in
          let help = "Unlink this pull request from the session"
          return ctx.prIcon(
            "Unlink PR", "minus.circle", help: help, enabled: !extras.isBusy && ctx.isEnabled
          ) { unlink(info.url) }
        }
      },
    ]
    for view in buttons.compactMap(\.self) { row.append(view) }
    return row
  }
  private func updateDetail(_ source: PullRequestDetailView) {
    let (extras, actions) = (source.extras, source.extras.actions)
    switch source.content {
    case .loading:
      detail.content = inspectorCentered(LoadingCaptionView(title: "Loading pull request…"))
    case .hostRecovery(let title, let message, let retry):
      let sym = retry ? "network.slash" : "arrow.triangle.2.circlepath"
      let act =
        retry ? actions.refresh.map { ContentAction("Check again", in: ctx, action: $0) } : nil
      detail.content = ctx.prNotice(
        title, symbol: sym, message: message, action: act ?? inspectorSpinner())
    case .failed(let message):
      let retry = actions.refresh.map { ContentAction("Try Again", in: ctx, action: $0) }
      detail.content = ctx.prNotice(
        "Couldn't Load the Pull Request", symbol: "exclamationmark.triangle", message: message,
        action: retry)
    case .unavailable(let title, let message, let symbol, let selected):
      let picker =
        extras.accountChoices.isEmpty
        ? nil
        : actions.setAccount.map {
          ctx.prAccount(
            "Account", accounts: extras.accountChoices, selected: selected, busy: extras.isBusy,
            choose: $0)
        }
      let items: [NativeView?] = [
        contentIcon(symbol, size: 34), ctx.prLabel(title, style: .headline, color: .primaryText),
        inlineCode(message), picker,
      ]
      detail.content = inspectorCentered(vCol(items, alignment: .center))
    case .stored(let state): detail.content = stored(state, in: source)
    case .ready(let state):
      detail.reuse(ReadyRequest.init).show(state, extras: extras, open: source.open, in: ctx)
    }
  }
  private func inlineCode(_ message: String) -> NativeView {
    let (text, rendered) = (PullRequestDetailView.inlineCode(message), NSMutableAttributedString())
    for run in text.runs {
      let font =
        run.inlinePresentationIntent?.contains(.code) == true ? Theme.codeFont : ctx.font(.body)
      rendered.append(prText(String(text[run.range].characters), font: font, color: .secondaryText))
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
    let heading = ctx.prLabel(state.title, style: .headline, color: .primaryText, lines: 3)
    let text = NativeStack.spread(heading, [ctx.prLabel(state.numberLabel, style: .body)])
    let button = PressableContent(text, label: "\(state.title), \(state.numberLabel)", in: ctx) {
      if let url = URL(string: state.url) { source.open?(url) }
    }
    button.button.explain("Open on \(state.providerName)")
    let repo = contentLabel(state.repository, font: Theme.codeFont, color: .secondaryText, lines: 1)
    let hint = contentCaption(state.hint, symbol: "server.rack", in: ctx).named("pr-stored-hint")
    return vCol(
      [repo, NativeStack.spread(button, [ctx.prStatus(state.status)]), contentDivider(), hint],
      insets: .medium)
  }
}
struct PullRequestDetailHeader: PRMountable {
  let state: PullRequestDetailViewState
  let extras: PullRequestPanelExtras
  static let maxTitleLength = 256
  func makeHost(in ctx: NativeViewContext) -> RequestHeading { RequestHeading() }
}
final class RequestHeading: NativeSlot, PRViewHost {
  private var (model, ctx) = (nil as PullRequestDetailHeader?, NativeViewContext())
  private var draft: NativeValue<String>?
  private let (observation, title) = (NativeObservation(), NativeSlot())
  private let repository = contentLabel("", font: Theme.codeFont, color: .secondaryText, lines: 1)
  private weak var field: ContentField?
  private weak var saveButton: ContentAction?
  override init(frame: CGRect) {
    super.init(frame: frame)
    repository.lineBreakMode = .byTruncatingMiddle
    content = vCol(Space.extraSmall, insets: .toolbar, [repository, title])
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
    let edit =
      state.canEditDetails && model.extras.actions.editDetails != nil
      ? ctx.prIcon("Edit title", "pencil", id: "pr-edit-title") { [weak self] in self?.edit() }
      : nil
    let label = ctx.prLabel(
      state.title, style: .headline, color: .primaryText, lines: 3, selectable: true)
    title.content = NativeStack.spread(
      label, [ctx.prLabel(state.numberLabel, style: .body), edit, ctx.prStatus(state.status)])
  }
  private func edit() {
    guard let model else { return }
    let draft = NativeValue<String>.local(model.state.title)
    self.draft = draft
    let editor = ctx.prInlineEditor(
      "Pull request title", text: draft.prefixing(PullRequestDetailHeader.maxTitleLength),
      id: "pr-title-field", saveTitle: "Save", onSave: { [weak self] in self?.save() },
      onCancel: { [weak self] in self?.displayTitle() })
    (field, saveButton, title.content) = (editor.field, editor.save, editor.row)
    validate(draft)
  }
  private func validate(_ draft: NativeValue<String>) {
    let busy = model?.extras.isBusy == true
    let (enabled, text) = (ctx.isEnabled && !busy, busy ? "Saving…" : "Save")
    field?.field.isEnabled = enabled
    saveButton?.setPresentation(title: text)
    saveButton?.describeContent(text)
    observation.bind(
      { enabled && !draft.value.trimmedSpaces.isEmpty },
      update: { [weak self] in self?.saveButton?.isEnabled = $0 })
  }
  private func save() {
    guard let draft, let model, !model.extras.isBusy else { return }
    let next = draft.value.trimmed
    guard !next.isEmpty, next != model.state.title, let edit = model.extras.actions.editDetails
    else {
      displayTitle()
      return
    }
    edit(next, nil) { [weak self] saved in
      if saved, self?.draft?.value == draft.value { self?.displayTitle() }
    }
  }
}
final class ReadyRequest: NativeLayoutView {
  @Observable fileprivate final class Drafts {
    var description: PullRequestDescriptionDraft?
    var comment = ""
    var tab = PullRequestDetailTab.summary
  }
  private let (header, tabs, body) = (NativeSlot(), NativeSlot(), NativeSlot())
  private var (drafts, labels) = (Drafts(), [String]())
  private var (page, extras) = (nil as PullRequestDetailViewState?, PullRequestPanelExtras())
  private var (ctx, displayed) = (NativeViewContext(), nil as PullRequestDetailTab?)
  private var open: (@MainActor (URL) -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    let insets = ContentInsets(leading: Space.medium, bottom: Space.small, trailing: Space.medium)
    addSubview(
      NativeStack.columnFilling(
        [header, NativeStack(insets: insets, views: [tabs]), contentDivider()], fill: body))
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
    let titles = items.map { $0.title(page) }
    if labels != titles || changed {
      labels = titles
      let sel = NativeValue(
        { [drafts] in items.firstIndex(of: drafts.tab) ?? 0 },
        { [weak self] idx in
          guard items.indices.contains(idx), let self else { return }
          drafts.tab = items[idx]
          updateBody()
        })
      tabs.content = ContentSegments("Pull request", labels: titles, selection: sel, in: ctx)
    }
    updateBody()
    if showChanges { extras.actions.changesOpened?() }
  }
  private func updateBody() {
    guard let page else { return }
    switch drafts.tab {
    case .summary:
      let draft = NativeValue(
        { [drafts] in drafts.description }, { [drafts] in drafts.description = $0 })
      PullRequestSummaryView(state: page, extras: extras, open: open, draft: draft)
        .mount(in: body, keeping: displayed == .summary, context: ctx)
    case .comments:
      let draft = NativeValue({ [drafts] in drafts.comment }, { [drafts] in drafts.comment = $0 })
      PullRequestCommentsView(state: page, extras: extras, open: open, keptDraft: draft)
        .mount(in: body, keeping: displayed == .comments, context: ctx)
    case .changes:
      let fallback = ctx.prNotice(
        "Changes", symbol: "plus.forwardslash.minus",
        message: "The pull request's changes appear here.")
      body.content = extras.changes?(displayed == .changes ? body.content : nil, ctx) ?? fallback
    }
    displayed = drafts.tab
  }
}
final class RequestLinkEntry: NativeSlot {
  private let (address, validation) = (NativeValue<String>.local(""), NativeObservation())
  private var (extras, ctx) = (nil as PullRequestPanelExtras?, NativeViewContext())
  private var onToggle: (() -> Void)?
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
        extras.provider.linkPlaceholder, text: address, id: "pr-link-url",
        label: "Pull request URL", saveTitle: "Link", insets: .small,
        onSave: { [weak self] in self?.submit() }, onCancel: { [weak self] in self?.setOpen(false) }
      )
      linkButton = editor.save
      content = NativeStack(views: [editor.row, contentDivider()])
    }
    validation.bind(
      { [address, ctx] in ctx.isEnabled && !extras.isBusy && !address.value.trimmedSpaces.isEmpty },
      update: { [weak self] in self?.linkButton?.isEnabled = $0 })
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
  public var isShown: Bool {
    #if os(macOS)
      popover.isShown
    #else
      controller != nil
    #endif
  }
  /// Sets the preferred size as the picker content changes.
  public func resize(_ size: CGSize) {
    #if os(macOS)
      if popover.contentSize != size { popover.contentSize = size }
    #else
      controller?.preferredContentSize = size
    #endif
  }
  /// Dismisses the picker.
  public func close() {
    #if os(macOS)
      popover.close()
    #else
      controller?.dismiss(animated: false)
    #endif
  }
  /// Presents a picker anchored to a button, optionally keeping it compact on a phone.
  public func present(
    _ body: NativeView, size: CGSize, from button: NativeView, compact: Bool = false,
    in context: NativeViewContext
  ) {
    #if os(macOS)
      let host = NSViewController()
      host.view = body
      (popover.contentViewController, popover.contentSize) = (host, size)
      popover.behavior = .transient
      popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
    #else
      let host = UIViewController()
      controller = host
      (host.view, body.backgroundColor) = (body, .systemBackground)
      (host.modalPresentationStyle, host.preferredContentSize) = (.popover, size)
      let presentation = host.popoverPresentationController
      (presentation?.sourceView, presentation?.sourceRect) = (button, button.bounds)
      if compact { presentation?.delegate = self }
      button.containingController?.present(host, animated: !context.accessibilityReduceMotion)
    #endif
  }
}
#if os(iOS)
  extension PullRequestPopover: UIPopoverPresentationControllerDelegate {
    /// Keeps a compact picker in its popover when the available width changes.
    public func adaptivePresentationStyle(
      for controller: UIPresentationController, traitCollection: UITraitCollection
    ) -> UIModalPresentationStyle { .none }
  }
#endif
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
    #if os(macOS)
      backgrounded = NSApplication.shared.isHidden
      let names = [NSApplication.didHideNotification, NSApplication.didUnhideNotification]
    #else
      let names = [UIScene.didEnterBackgroundNotification, UIScene.willEnterForegroundNotification]
    #endif
    center.addObserver(self, selector: #selector(hide), name: names[0], object: nil)
    center.addObserver(self, selector: #selector(show), name: names[1], object: nil)
  }
  isolated deinit { running?.cancel() }
  /// Reconciles the watcher with the view’s attachment, tab visibility and foreground state.
  public func update(
    _ next: (@MainActor (Bool) async -> Void)?, attached: Bool, in context: NativeViewContext
  ) {
    (watch, visible) = (next, attached && !context.isTabContentHidden)
    #if os(iOS)
      if let windowScene = context.presentationAnchor?.window?.windowScene, scene !== windowScene {
        (scene, backgrounded) = (windowScene, windowScene.activationState == .background)
      }
    #endif
    if !attached && running == nil && !wasHidden { return }
    apply()
  }
  @objc private func hide(_ note: Notification) { setBackgrounded(true, for: note) }
  @objc private func show(_ note: Notification) { setBackgrounded(false, for: note) }
  private func setBackgrounded(_ value: Bool, for note: Notification) {
    #if os(iOS)
      guard let scene, (note.object as? UIWindowScene) === scene else { return }
    #endif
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
  private let stack = vCol()
  private var (ids, cards): ([String], [String: Card]) = ([], [:])
  override init(frame: CGRect) {
    super.init(frame: frame)
    content = stack
  }
  func show<Model: Identifiable>(_ models: [Model], make: () -> Card, update: (Card, Model) -> Void)
  where Model.ID == String {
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
      (configuration?.title, configuration?.imagePlacement) = (title, .trailing)
    }
    func setFilledTint(_ tint: NativeColor) {
      configuration?.background.backgroundColor = tint
      configuration?.baseForegroundColor = .white
    }
  }
#endif
