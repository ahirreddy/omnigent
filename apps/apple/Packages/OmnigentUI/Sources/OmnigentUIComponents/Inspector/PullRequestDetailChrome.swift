import Foundation
import Observation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The page owns unfinished edits. Only the active section mounts a table and an editor.
final class ReadyRequest: NativeLayoutView {
  @Observable fileprivate final class Drafts {
    var description: PullRequestDescriptionDraft?
    var comment = ""
    var tab = PullRequestDetailTab.summary
  }

  private var drafts = Drafts()
  private let header = NativeSlot(frame: .zero)
  private let tabs = NativeSlot(frame: .zero)
  private let body = NativeSlot(frame: .zero)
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
        leading: Theme.Spacing.medium, bottom: Theme.Spacing.small,
        trailing: Theme.Spacing.medium), views: [tabs])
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
    if changed {
      drafts = Drafts()
      displayed = nil
    }
    self.page = page
    self.extras = extras
    self.open = open
    self.context = context
    let heading = PullRequestDetailHeader(state: page, extras: extras)
    if let current = header.content {
      heading.update(current, in: context)
    } else {
      header.content = heading.makeView(in: context)
    }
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
      let summary = PullRequestSummaryView(state: page, extras: extras, open: open, draft: draft)
      if displayed == .summary, let view = body.content {
        summary.update(view, in: context)
      } else {
        body.content = summary.makeView(in: context)
      }
    case .comments:
      let draft = NativeValue(
        get: { [drafts] in drafts.comment }, set: { [drafts] in drafts.comment = $0 })
      let comments = PullRequestCommentsView(
        state: page, extras: extras, open: open, keptDraft: draft)
      if displayed == .comments, let view = body.content {
        comments.update(view, in: context)
      } else {
        body.content = comments.makeView(in: context)
      }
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

struct PullRequestAccountPicker {
  let title: String
  let accounts: [PullRequestAccountChoice]
  let selected: String?
  let isBusy: Bool
  let choose: @MainActor (String) -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let current = accounts.first { $0.login == selected }
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    row.append(contentLabel(title, font: context.font(.body)))
    let picker = contentMenu(
      current?.title ?? "Choose an account", symbol: "chevron.down",
      iconOnly: false, in: context
    ) {
      accounts.map { account in
        .action(
          .init(
            title: account.title, symbol: account.login == selected ? "checkmark" : nil
          ) {
            if !account.login.isEmpty { choose(account.login) }
          })
      }
    }
    picker.isEnabled = context.isEnabled && !isBusy
    picker.describeContent("\(title), \(current?.title ?? "Choose an account")")
    row.append(picker.named("pr-account"))
    return row
  }
}

// MARK: - PullRequestWriteNotice

struct PullRequestWriteNotice {
  let checkAgain: (@MainActor () -> Void)?
  let acknowledge: @MainActor () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(spacing: 6, insets: .init(Theme.Spacing.medium))
    stack.append(contentLabel("Waiting to confirm a change", font: context.font(.headline)))
    stack.append(
      contentLabel(
        "Refresh to check what the provider saved before making another change.",
        font: context.font(.body)))
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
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
    stack.append(row)
    return stack
  }
}

struct PullRequestErrorBar {
  let message: String
  let dismiss: (@MainActor () -> Void)?

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let line = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(Theme.Spacing.small), alignment: .start)
    line.backdrop = ThemeBackdrop(.card(tint: Theme.failure.opacity(0.08)), in: context)
    line.append(
      contentIcon("exclamationmark.triangle.fill", color: Theme.failure.resolve(in: context)))
    line.append(contentLabel(message, font: context.font(.callout), selectable: true), share: 1)
    if let dismiss {
      line.append(
        ContentAction("Dismiss", symbol: "xmark", iconOnly: true, in: context, action: dismiss))
    }
    return line
  }
}

func requestNotice(
  _ title: String, symbol: String = "arrow.triangle.pull", message: String? = nil,
  action: NativeView? = nil, in context: NativeViewContext
) -> NativeView {
  let stack = NativeStack(spacing: Theme.Spacing.small, alignment: .center)
  stack.append(contentIcon(symbol, size: 34))
  stack.append(contentLabel(title, font: context.font(.headline)))
  if let message {
    stack.append(
      contentLabel(message, font: context.font(.body), color: .secondaryText, selectable: true))
  }
  if let action { stack.append(action) }
  return inspectorCentered(stack)
}

/// The address editor remains in place through failed and in-flight link requests.
final class RequestLinkEntry: NativeSlot {
  @Observable fileprivate final class Address { var value = "" }
  private let address = Address()
  private var extras: PullRequestPanelExtras?
  private var close: (() -> Void)?
  private let validation = NativeObservation()

  func show(
    linking: Bool, extras: PullRequestPanelExtras, in context: NativeViewContext,
    close: @escaping () -> Void
  ) {
    self.extras = extras
    self.close = close
    guard linking && extras.actions.link != nil else {
      validation.cancel()
      content = nil
      address.value = ""
      return
    }
    let button: ContentAction
    if let current = linkButton {
      button = current
    } else {
      let field = ContentField(
        extras.provider.linkPlaceholder,
        text: NativeValue(
          get: { [address] in address.value }, set: { [address] in address.value = $0 }),
        in: context)
      field.field.identify("pr-link-url")
      field.field.describeContent("Pull request URL")
      field.onSubmit = { [weak self] in self?.submit() }
      field.keyPressed = { [weak self] key in
        guard key == .cancel else { return false }
        self?.close?()
        return true
      }
      field.focusWhenShown()
      let line = NativeStack(
        .horizontal, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.small))
      line.append(field, share: 1)
      button = ContentAction("Link", in: context) { [weak self] in self?.submit() }
      linkButton = button
      line.append(button)
      line.append(ContentAction("Cancel", in: context) { [weak self] in self?.close?() })
      content = NativeStack(views: [line, contentDivider()])
    }
    validation.bind { [address] in
      context.isEnabled && !extras.isBusy
        && !address.value.trimmingCharacters(in: .whitespaces).isEmpty
    } update: { [weak button] in
      button?.isEnabled = $0
    }
  }

  private weak var linkButton: ContentAction?

  private func submit() {
    guard let extras, !extras.isBusy, let link = extras.actions.link,
      !address.value.trimmingCharacters(in: .whitespaces).isEmpty
    else { return }
    link(address.value) { [weak self] linked in
      if linked { self?.close?() }
    }
  }
}

// MARK: - PullRequestPopover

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
      let controller = NSViewController()
      controller.view = body
      popover.contentViewController = controller
      popover.contentSize = size
      popover.behavior = .transient
      popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
    #else
      let controller = UIViewController()
      self.controller = controller
      controller.view = body
      body.backgroundColor = .systemBackground
      controller.modalPresentationStyle = .popover
      controller.preferredContentSize = size
      controller.popoverPresentationController?.sourceView = button
      controller.popoverPresentationController?.sourceRect = button.bounds
      if compact { controller.popoverPresentationController?.delegate = self }
      button.containingController?.present(controller, animated: !context.accessibilityReduceMotion)
    #endif
  }
}

#if os(iOS)
  extension PullRequestPopover: UIPopoverPresentationControllerDelegate {
    /// Keeps a compact picker in its popover when the available width changes.
    public func adaptivePresentationStyle(
      for controller: UIPresentationController,
      traitCollection: UITraitCollection
    ) -> UIModalPresentationStyle {
      .none
    }
  }
#endif

// MARK: - PullRequestWatch

/// Runs one watcher while the owning view is attached, foregrounded and on the active tab.
public final class VisibleActivity: NSObject {
  private var watch: (@MainActor (Bool) async -> Void)?
  private var running: Task<Void, Never>?
  private var wasHidden = false
  private var visible = false
  private var backgrounded = false
  #if os(iOS)
    private weak var scene: UIWindowScene?
  #endif

  public override convenience init() {
    self.init(notifications: .default)
  }

  init(notifications center: NotificationCenter) {
    super.init()
    #if os(macOS)
      backgrounded = NSApplication.shared.isHidden
      center.addObserver(
        self, selector: #selector(hide), name: NSApplication.didHideNotification, object: nil)
      center.addObserver(
        self, selector: #selector(show), name: NSApplication.didUnhideNotification, object: nil)
    #else
      center.addObserver(
        self, selector: #selector(hide), name: UIScene.didEnterBackgroundNotification, object: nil)
      center.addObserver(
        self, selector: #selector(show), name: UIScene.willEnterForegroundNotification, object: nil)
    #endif
  }

  isolated deinit { running?.cancel() }

  /// Reconciles the watcher with the view’s attachment, tab visibility and foreground state.
  public func update(
    _ next: (@MainActor (Bool) async -> Void)?, attached: Bool, in context: NativeViewContext
  ) {
    watch = next
    visible = attached && !context.isTabContentHidden
    #if os(iOS)
      if let windowScene = context.presentationAnchor?.window?.windowScene, scene !== windowScene {
        scene = windowScene
        backgrounded = windowScene.activationState == .background
      }
    #endif
    if !attached && running == nil && !wasHidden { return }
    apply()
  }

  @objc private func hide(_ note: Notification) {
    #if os(iOS)
      guard let scene, note.object as? UIWindowScene === scene else { return }
    #endif
    backgrounded = true
    apply()
  }

  @objc private func show(_ note: Notification) {
    #if os(iOS)
      guard let scene, note.object as? UIWindowScene === scene else { return }
    #endif
    backgrounded = false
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
    running = Task {
      guard !Task.isCancelled else { return }
      await watch(resumed)
    }
  }
}

// MARK: - RequestCardList

/// Editing a local comment should survive inserting replies farther up the thread.
final class RequestCardList<Card: NativeView>: NativeSlot {
  private let stack = NativeStack(spacing: Theme.Spacing.small)
  private var ids: [String] = []
  private var cards: [String: Card] = [:]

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
    for model in models {
      if let card = cards[model.id] { update(card, model) }
    }
  }
}
