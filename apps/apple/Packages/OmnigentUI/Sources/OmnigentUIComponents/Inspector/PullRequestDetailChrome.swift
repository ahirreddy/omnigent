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
  func show(_ model: Model, in context: NativeViewContext)
}

protocol PRMountable {
  associatedtype Host: PRViewHost where Host.Model == Self
  func makeHost(in context: NativeViewContext) -> Host
}

extension PRMountable {
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = makeHost(in: context)
    view.show(self, in: context)
    return view
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? Host)?.show(self, in: context)
  }
  func mount(in slot: NativeSlot, keeping: Bool = true, context: NativeViewContext) {
    if keeping, let existing = slot.content as? Host {
      existing.show(self, in: context)
    } else {
      slot.content = makeView(in: context)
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
  let paragraph = NSMutableParagraphStyle()
  paragraph.alignment = rtl ? .right : .left
  paragraph.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
  paragraph.lineBreakMode = wrap ? .byWordWrapping : .byTruncatingTail
  return paragraph
}

func prText(
  _ string: String, font: NativeFont, color: NativeColor, paragraph: NSParagraphStyle? = nil
) -> NSAttributedString {
  var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
  if let paragraph { attributes[.paragraphStyle] = paragraph }
  return NSAttributedString(string: string, attributes: attributes)
}

extension NSAttributedString {
  func prHeight(for width: CGFloat) -> CGFloat {
    let box = CGSize(width: max(1, width), height: .greatestFiniteMagnitude)
    let opts: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
    return ceil(boundingRect(with: box, options: opts, context: nil).height)
  }
}

func prRow(
  spacing: CGFloat = Theme.Spacing.small, insets: ContentInsets = .zero,
  alignment: NativeStack.Alignment = .center, _ views: [NativeView] = []
) -> NativeStack {
  NativeStack(.horizontal, spacing: spacing, insets: insets, alignment: alignment, views: views)
}

func prPadded(
  _ view: NativeView, _ inset: CGFloat = Theme.Spacing.small, divider: Bool = false
) -> NativeStack {
  let padded = NativeStack(insets: .init(inset), views: [view])
  return divider ? NativeStack(views: [padded, contentDivider()]) : padded
}

func prLabel(
  _ text: String, style: NativeFont.TextStyle = .callout, weight: NativeFontWeight? = nil,
  color: NativeColor = .secondaryText, lines: Int = 0, selectable: Bool = false,
  in context: NativeViewContext
) -> ContentLabel {
  let font = weight.map { context.font(style, weight: $0) } ?? context.font(style)
  return contentLabel(text, font: font, color: color, lines: lines, selectable: selectable)
}

func prAction(
  _ title: String, symbol: String? = nil, iconOnly: Bool = false, label: String? = nil,
  help: String? = nil, id: String? = nil, enabled: Bool = true, in context: NativeViewContext,
  action: @escaping @MainActor () -> Void
) -> ContentAction {
  let button = ContentAction(
    title, symbol: symbol, iconOnly: iconOnly, in: context, action: action)
  if let label { button.describeContent(label) }
  if let help { button.explain(help) }
  if let id { button.identify(id) }
  if !enabled { button.isEnabled = false }
  return button
}

func prIconAction(
  _ label: String, symbol: String, help: String? = nil, id: String? = nil, enabled: Bool = true,
  in context: NativeViewContext, action: @escaping @MainActor () -> Void
) -> ContentAction {
  prAction(
    label, symbol: symbol, iconOnly: true, help: help, id: id, enabled: enabled, in: context,
    action: action)
}

func prCard(
  _ stack: NativeStack, stroke: ThemeColor? = nil, tint: ThemeColor? = nil,
  radius: CGFloat = Theme.Radius.small, in context: NativeViewContext
) {
  stack.backdrop = ThemeBackdrop(.card(tint: tint, stroke: stroke), in: context, radius: radius)
}

func prMarkdownPreview(
  _ text: String, maxHeight: CGFloat, card: Bool, in context: NativeViewContext
) -> NativeView {
  let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  let body: NativeView =
    empty
    ? prLabel("Nothing to preview.", style: .body, in: context)
    : MarkdownView(text).makeView(in: context)
  if card {
    let box = prPadded(empty ? body : NativeScrollPane(content: body, maximumHeight: maxHeight))
    prCard(box, in: context)
    return box
  }
  return NativeScrollPane(content: prPadded(body), maximumHeight: maxHeight)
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

func prStatusChip(_ status: PullRequestSummary.Status, in context: NativeViewContext) -> NativeView
{
  inspectorBadge(
    status.title, symbol: PullRequestStatusIcon.symbol(status),
    tint: PullRequestStatusIcon.color(status), in: context)
}

func prAccountPicker(
  title: String, accounts: [PullRequestAccountChoice], selected: String?, isBusy: Bool,
  in context: NativeViewContext, choose: @escaping @MainActor (String) -> Void
) -> NativeView {
  let current = accounts.first { $0.login == selected }?.title ?? "Choose an account"
  let picker = contentMenu(current, symbol: "chevron.down", iconOnly: false, in: context) {
    accounts.map { account in
      .action(
        .init(title: account.title, symbol: account.login == selected ? "checkmark" : nil) {
          if !account.login.isEmpty { choose(account.login) }
        })
    }
  }
  picker.isEnabled = context.isEnabled && !isBusy
  picker.describeContent("\(title), \(current)")
  return prRow([
    prLabel(title, style: .body, color: .primaryText, in: context), picker.named("pr-account"),
  ])
}

func prWriteNotice(
  checkAgain: (@MainActor () -> Void)?, acknowledge: @escaping @MainActor () -> Void,
  in context: NativeViewContext
) -> NativeView {
  let row = prRow()
  if let checkAgain { row.append(ContentAction("Refresh", in: context, action: checkAgain)) }
  row.append(
    ContentAction("I checked the provider", in: context) { [weak row] in
      var anchor = context
      anchor.presentationAnchor = row
      anchor.confirm(
        "Allow changes to this pull request again?",
        message: "Confirm that you checked the previous change on the provider.",
        accept: "Allow Changes", action: acknowledge)
    })
  return NativeStack(
    spacing: 6, insets: .init(Theme.Spacing.medium),
    views: [
      prLabel("Waiting to confirm a change", style: .headline, color: .primaryText, in: context),
      prLabel(
        "Refresh to check what the provider saved before making another change.",
        style: .body, color: .primaryText, in: context), row,
    ])
}

func prErrorBar(
  _ message: String, dismiss: (@MainActor () -> Void)?, in context: NativeViewContext
) -> NativeView {
  let line = prRow(insets: .init(Theme.Spacing.small), alignment: .start)
  prCard(line, tint: Theme.failure.opacity(0.08), in: context)
  line.append(
    contentIcon("exclamationmark.triangle.fill", color: Theme.failure.resolve(in: context)))
  line.append(prLabel(message, color: .primaryText, selectable: true, in: context), share: 1)
  if let dismiss {
    line.append(prIconAction("Dismiss", symbol: "xmark", in: context, action: dismiss))
  }
  return line
}

func requestNotice(
  _ title: String, symbol: String = "arrow.triangle.pull", message: String? = nil,
  action: NativeView? = nil, in context: NativeViewContext
) -> NativeView {
  let stack = NativeStack(
    spacing: Theme.Spacing.small, alignment: .center,
    views: [
      contentIcon(symbol, size: 34),
      prLabel(title, style: .headline, color: .primaryText, in: context),
    ])
  if let message { stack.append(prLabel(message, style: .body, selectable: true, in: context)) }
  if let action { stack.append(action) }
  return inspectorCentered(stack)
}

final class ReadyRequest: NativeLayoutView {
  @Observable fileprivate final class Drafts {
    var description: PullRequestDescriptionDraft?
    var comment = ""
    var tab = PullRequestDetailTab.summary
  }
  private var drafts = Drafts()
  private let header = NativeSlot()
  private let tabs = NativeSlot()
  private let body = NativeSlot()
  private var labels: [String] = []
  private var page: PullRequestDetailViewState?
  private var extras = PullRequestPanelExtras()
  private var open: (@MainActor (URL) -> Void)?
  private var context = NativeViewContext()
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
    open: (@MainActor (URL) -> Void)?, in context: NativeViewContext
  ) {
    let changed = self.page?.url != page.url
    let showChanges = extras.opensChanges && (!self.extras.opensChanges || changed)
    if changed { (drafts, displayed) = (Drafts(), nil) }
    (self.page, self.extras, self.open, self.context) = (page, extras, open, context)
    PullRequestDetailHeader(state: page, extras: extras).mount(in: header, context: context)
    if showChanges { drafts.tab = .changes }
    let items = PullRequestDetailTab.allCases
    let titles = items.map { $0.title(page) }
    if labels != titles || changed {
      labels = titles
      let binding = NativeValue(
        get: { [drafts] in items.firstIndex(of: drafts.tab) ?? 0 },
        set: { [weak self] index in
          guard items.indices.contains(index), let self else { return }
          self.drafts.tab = items[index]
          self.updateBody()
        })
      tabs.content = ContentSegments(
        "Pull request", labels: titles, selection: binding, in: context)
    }
    updateBody()
    if showChanges { extras.actions.changesOpened?() }
  }

  private func updateBody() {
    guard let page else { return }
    switch drafts.tab {
    case .summary:
      let draft = NativeValue(
        get: { [drafts] in drafts.description }, set: { [drafts] in drafts.description = $0 })
      PullRequestSummaryView(state: page, extras: extras, open: open, draft: draft)
        .mount(in: body, keeping: displayed == .summary, context: context)
    case .comments:
      let draft = NativeValue(
        get: { [drafts] in drafts.comment }, set: { [drafts] in drafts.comment = $0 })
      PullRequestCommentsView(state: page, extras: extras, open: open, keptDraft: draft)
        .mount(in: body, keeping: displayed == .comments, context: context)
    case .changes:
      body.content =
        extras.changes?(displayed == .changes ? body.content : nil, context)
        ?? requestNotice(
          "Changes", symbol: "plus.forwardslash.minus",
          message: "The pull request's changes appear here.", in: context)
    }
    displayed = drafts.tab
  }
}

final class RequestLinkEntry: NativeSlot {
  @Observable fileprivate final class Address {
    var value = ""
  }
  private let address = Address()
  private var extras: PullRequestPanelExtras?
  private var context = NativeViewContext()
  private var onToggle: (() -> Void)?
  private let validation = NativeObservation()
  private weak var linkButton: ContentAction?
  private(set) var isOpen = false

  func configure(
    extras: PullRequestPanelExtras, in context: NativeViewContext, onToggle: (() -> Void)? = nil
  ) {
    (self.extras, self.context, self.onToggle) = (extras, context, onToggle)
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
      let field = ContentField(
        extras.provider.linkPlaceholder,
        text: NativeValue(
          get: { [address] in address.value }, set: { [address] in address.value = $0 }),
        in: context)
      field.field.identify("pr-link-url", label: "Pull request URL")
      field.onSubmit = { [weak self] in self?.submit() }
      field.keyPressed = { [weak self] key in
        guard key == .cancel else { return false }
        self?.setOpen(false)
        return true
      }
      field.focusWhenShown()
      let button = ContentAction("Link", in: context) { [weak self] in self?.submit() }
      linkButton = button
      let line = prRow(insets: .init(Theme.Spacing.small))
      line.append(field, share: 1)
      line.append(button)
      line.append(ContentAction("Cancel", in: context) { [weak self] in self?.setOpen(false) })
      content = NativeStack(views: [line, contentDivider()])
    }
    validation.bind { [address, context] in
      context.isEnabled && !extras.isBusy
        && !address.value.trimmingCharacters(in: .whitespaces).isEmpty
    } update: { [weak self] isEnabled in
      self?.linkButton?.isEnabled = isEnabled
    }
  }

  private func submit() {
    guard let extras, !extras.isBusy, let link = extras.actions.link,
      !address.value.trimmingCharacters(in: .whitespaces).isEmpty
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
  private var wasHidden = false
  private var visible = false
  private var backgrounded = false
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
  private let stack = NativeStack(spacing: Theme.Spacing.small)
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
      in context: NativeViewContext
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
    private func syncScene(in context: NativeViewContext) {}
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
      in context: NativeViewContext
    ) {
      let controller = UIViewController()
      self.controller = controller
      controller.view = body
      body.backgroundColor = .systemBackground
      (controller.modalPresentationStyle, controller.preferredContentSize) = (.popover, size)
      controller.popoverPresentationController?.sourceView = button
      controller.popoverPresentationController?.sourceRect = button.bounds
      if compact { controller.popoverPresentationController?.delegate = self }
      button.containingController?.present(controller, animated: !context.accessibilityReduceMotion)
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
    private func syncScene(in context: NativeViewContext) {
      if let windowScene = context.presentationAnchor?.window?.windowScene, scene !== windowScene {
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

  extension ContentButton {
    func setImageOnly(_ imageOnly: Bool) {}
  }

  extension ContentAction {
    func setTrailingImageTitle(_ title: String) {
      (configuration?.title, configuration?.imagePlacement) = (title, .trailing)
    }
    func setFilledTint(_ tint: NativeColor) {
      (configuration?.background.backgroundColor, configuration?.baseForegroundColor) = (
        tint, .white
      )
    }
  }
#endif
