import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

extension NativeViewContext {
  /// The view belongs to a tab that stays built while another tab shows (``KeptAliveTabs``):
  /// it takes no input, publishes no commands or toolbar and leaves its transcript as it was.
  public var isTabContentHidden: Bool {
    get { self[IsTabContentHiddenOption.self] }
    set { self[IsTabContentHiddenOption.self] = newValue }
  }

  private enum IsTabContentHiddenOption: NativeContextKey {
    static let defaultValue: Bool = false
  }
}

/// Where a kept tab goes: out of sight, over the whole content, or in one pane of a split.
nonisolated enum KeptTabPlace: Hashable, Sendable {
  /// Built, and not on screen.
  case hidden
  /// The only tab on screen.
  case whole
  /// One of two tabs side by side; the focused pane's tab publishes commands and toolbar.
  case pane(TabPane, isFocused: Bool)
  case tile(String, isFocused: Bool)

  /// The pane the tab shows in, when the content is split.
  var pane: TabPane? {
    if case .pane(let pane, _) = self { return pane }
    return nil
  }

  /// Whether the tab is the quiet one of two on screen.
  var isUnfocusedPane: Bool {
    if case .tile(_, isFocused: false) = self { return true }
    if case .pane(_, isFocused: false) = self { return true }
    return false
  }
}

/// Keeps native content and its scroll position mounted while tabs change panes or hide.
/// The update callback receives one transition to hidden so it can pause subscriptions.
/// Further changes are delivered together when the tab becomes visible again.
public struct KeptAliveTabs<Item: Identifiable> {
  let items: [Item]
  let place: (Item) -> KeptTabPlace
  let fraction: Double
  let hinge: CGRect?
  let layout: PaneLayout<String>?
  let updateContent: (NativeView, Item, NativeViewContext) -> Void
  let content: (Item, NativeViewContext) -> NativeView

  /// Creates a tab container with retained, updateable content.
  public init(
    _ items: [Item], shownID: Item.ID,
    updateContent: @escaping (NativeView, Item, NativeViewContext) -> Void = { _, _, _ in },
    content: @escaping (Item, NativeViewContext) -> NativeView
  ) {
    self.init(
      items, fraction: 0.5, hinge: nil, place: { $0.id == shownID ? .whole : .hidden },
      updateContent: updateContent, content: content)
  }

  /// Creates tabs whose content is fixed when first mounted.
  public init(
    _ items: [Item], shownID: Item.ID, content: @escaping (Item) -> NativeView
  ) {
    self.init(items, shownID: shownID) { item, _ in content(item) }
  }

  init(
    _ items: [Item], fraction: Double, hinge: CGRect?, layout: PaneLayout<String>? = nil,
    place: @escaping (Item) -> KeptTabPlace,
    updateContent: @escaping (NativeView, Item, NativeViewContext) -> Void = { _, _, _ in },
    content: @escaping (Item, NativeViewContext) -> NativeView
  ) {
    self.items = items
    self.fraction = fraction
    self.hinge = hinge
    self.layout = layout
    self.place = place
    self.updateContent = updateContent
    self.content = content
  }

  /// Builds the container, deferring child construction until the column has a size.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = KeptTabsSurface<Item>()
    view.show(self, in: context)
    return view
  }

  /// Updates visible tabs and reports visibility changes without remounting them.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? KeptTabsSurface<Item>)?.show(self, in: context)
  }
}

/// The slot follows its column. A hidden conversation keeps its last visible viewport.
private final class KeptTabSlot: NativeLayoutView {
  private(set) var content: NativeView?
  private(set) var active = false
  private var lastVisibleSize: CGSize?
  private var lastVisibleWidth: LayoutWidth?
  private var deliveredWidth: LayoutWidth?

  func prepare(_ place: KeptTabPlace, in parent: NativeViewContext) -> NativeViewContext? {
    let hidden = parent.isTabContentHidden || place == .hidden
    let width = hidden ? lastVisibleWidth ?? parent.layoutWidth : parent.layoutWidth
    guard content == nil || !hidden || !isHidden || deliveredWidth != width else { return nil }
    deliveredWidth = width
    let wasActive = active
    active = !hidden && parent.isActiveTabPane && !place.isUnfocusedPane
    if isHidden != hidden {
      isHidden = hidden
      #if os(iOS)
        accessibilityElementsHidden = hidden
      #endif
    }
    clipsToBounds = place != .whole
    var context = parent
    context.presentationAnchor = self
    context.isActiveTabPane = active
    if !active {
      context.titlebarTrailingItems = nil
    } else if !wasActive {
      context.titlebarTrailingItems?(nil)
    }
    context.isTabContentHidden = hidden
    context.hostsConversationToolbar = !parent.hostsSessionChrome
    if hidden {
      context.layoutWidth = width
    } else {
      lastVisibleWidth = parent.layoutWidth
    }
    return context
  }

  func mount(_ view: NativeView) {
    content = view
    addSubview(view)
  }

  override func arrange(in rect: CGRect) {
    guard let content else { return }
    let minimum = UnmeasuredMinimum.column
    if !isHidden, rect.width > minimum.width, rect.height > minimum.height {
      lastVisibleSize = rect.size
    }
    let size = isHidden ? lastVisibleSize ?? rect.size : rect.size
    let target = CGRect(origin: rect.origin, size: size)
    guard target != content.frame else { return }
    LayoutTally.count(isHidden ? "hidden tab place" : "shown tab place")
    content.place(in: target)
  }
}

final class KeptTabsSurface<Item: Identifiable>: NativeLayoutView {
  private var slots: [Item.ID: KeptTabSlot] = [:]
  private var tabs: KeptAliveTabs<Item>?
  private var context = NativeViewContext()
  private var lastColumnSize: CGSize?
  private var needsRefresh = false

  func show(_ next: KeptAliveTabs<Item>, in context: NativeViewContext, refresh: Bool = true) {
    self.tabs = next
    self.context = context
    if refresh { needsRefresh = true }
    arrange(in: bounds)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    LayoutTally.count("kept tabs measure")
    if limit.width == nil || limit.height == nil, let tabs,
      let shown = tabs.items.first(where: { tabs.place($0) == .whole }),
      let content = slots[shown.id]?.content
    {
      return content.contentSizeThatFits(width: limit.width, height: limit.height)
    }
    return super.preferredSize(in: limit)
  }

  override func arrange(in rect: CGRect) {
    guard let tabs, !rect.isEmpty else { return }
    #if os(macOS)
      guard rect.height > UnmeasuredMinimum.column.height || lastColumnSize != nil else { return }
    #endif
    if rect.height > UnmeasuredMinimum.column.height || lastColumnSize == nil {
      lastColumnSize = rect.size
    }
    LayoutTally.count("kept tabs place")
    if needsRefresh {
      needsRefresh = false
      reconcile(tabs)
    }
    position(tabs, in: rect)
  }

  private func position(_ tabs: KeptAliveTabs<Item>, in rect: CGRect) {
    let panes = TabSplitLayout(width: rect.width, fraction: tabs.fraction, hinge: tabs.hinge)
    let tiles = tabs.layout?.geometry(in: rect).panes
    for item in tabs.items {
      guard let slot = slots[item.id] else { continue }
      switch tabs.place(item) {
      case .whole: slot.place(in: rect)
      case .hidden: slot.place(in: CGRect(origin: rect.origin, size: lastColumnSize ?? rect.size))
      case .pane(let pane, _): slot.place(in: panes.frame(of: pane, in: rect))
      case .tile(let key, _):
        if let tile = tiles?.first(where: { $0.key == key }) { slot.place(in: tile.frame) }
      }
      slot.arrange(in: slot.bounds)
    }
  }

  private func reconcile(_ tabs: KeptAliveTabs<Item>) {
    let kept = Set(tabs.items.map(\.id))
    for (key, slot) in slots where !kept.contains(key) {
      slot.removeFromSuperview()
      slots.removeValue(forKey: key)
    }
    // Quiet the old pane before the new tab publishes its commands.
    let ordered = tabs.items.sorted { tabs.place($0) == .hidden && tabs.place($1) != .hidden }
    for item in ordered {
      let slot = slots[item.id] ?? KeptTabSlot()
      if slots[item.id] == nil {
        slots[item.id] = slot
        addSubview(slot)
      }
      guard let environment = slot.prepare(tabs.place(item), in: context) else { continue }
      if let view = slot.content {
        tabs.updateContent(view, item, environment)
      } else {
        slot.mount(tabs.content(item, environment))
      }
    }
  }
}

// MARK: - SideChatTabView

/// A side question opened from the transcript into its own tab.
nonisolated public struct SideChatTabState: Hashable, Sendable {
  /// Where the side chat stands.
  public enum Phase: Hashable, Sendable {
    /// The conversation is still loading.
    case loading
    /// The question and its answer.
    case loaded(question: String, answer: String?)
    /// The transcript no longer has the row.
    case unavailable
  }

  /// The question and answer, or why they are missing.
  public var phase: Phase
  /// The session the side chat belongs to.
  public var sessionTitle: String

  /// Creates the state.
  /// - Parameters:
  ///   - phase: The content.
  ///   - sessionTitle: The owning session's title.
  public init(phase: Phase, sessionTitle: String) {
    self.phase = phase
    self.sessionTitle = sessionTitle
  }
}

/// A side question and its answer as a page, with a way back to the conversation.
public struct SideChatTabView {
  private let state: SideChatTabState
  private let openConversation: @MainActor () -> Void

  /// Creates the view.
  /// - Parameters:
  ///   - state: The side chat.
  ///   - openConversation: Shows the owning conversation.
  public init(state: SideChatTabState, openConversation: @escaping @MainActor () -> Void) {
    self.state = state
    self.openConversation = openConversation
  }

  /// Creates the side question and answer page.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = SideChatSurface()
    update(view, in: context)
    return view
  }

  /// Refreshes the current question, answer and origin action.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? SideChatSurface)?.show(state, in: context, open: openConversation)
  }
}

/// A read-only question and answer. Refreshing the tab keeps its scroll position.
private final class SideChatSurface: NativeLayoutView {
  private let canvas = ThemeBackdrop(.canvas, in: .init())
  private let scroll = NativeScrollPane(content: NativeView())
  private var presentation: Presentation?
  private var open: (@MainActor () -> Void)?

  private struct Presentation: Equatable {
    let state: SideChatTabState
    let palette: NativeColor
    let font: NativeFont
    let dark: Bool
    let insets: ContentInsets
    let maximum: CGFloat
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(canvas)
    addSubview(scroll)
    identify("sidechat-tab")
  }

  func show(
    _ state: SideChatTabState, in context: NativeViewContext, open: @escaping @MainActor () -> Void
  ) {
    self.open = open
    canvas.configure(.canvas, in: context)
    let column = SideChatColumn(in: context, padding: Theme.Spacing.section)
    let next = Presentation(
      state: state, palette: context.controlAccent, font: context.font(.body),
      dark: context.isDark, insets: column.insets, maximum: column.maximum)
    guard presentation != next else { return }
    presentation = next
    _ = countsRenders("sidechat")
    let content: NativeView
    switch state.phase {
    case .loading:
      content = LoadingCaptionView(title: "Loading the side chat\u{2026}")
      scroll.centersShortContent = true
    case .unavailable:
      let stack = NativeStack(
        .vertical, spacing: Theme.Spacing.small, insets: .init(16), alignment: .center)
      stack.append(contentIcon(TabKind.sideChat.systemImage, size: 28))
      stack.append(
        contentLabel("Side Chat Unavailable", font: context.font(.title2, weight: .semibold)))
      stack.append(
        contentLabel(
          "This side question is no longer in the conversation's transcript.",
          font: context.font(.callout), color: .secondaryText))
      stack.append(ContentAction("Open Conversation", in: context) { [weak self] in self?.open?() })
      content = stack
      scroll.centersShortContent = true
    case .loaded(let question, let answer):
      content = column.wrap(
        answerView(state.sessionTitle, question: question, answer: answer, in: context))
      scroll.centersShortContent = false
    }
    scroll.replaceContent(content)
  }

  private func answerView(
    _ title: String, question: String, answer: String?, in context: NativeViewContext
  ) -> NativeView {
    let stack = NativeStack(.vertical, spacing: Theme.Spacing.large, alignment: .start)
    let origin = ContentAction(
      "From \(title)", symbol: "arrow.turn.up.left", in: context
    ) { [weak self] in
      self?.open?()
    }
    origin.explain("Open the conversation")
    stack.append(origin.named("sidechat-tab-origin"))
    stack.append(
      contentLabel(question, font: context.font(.title2, weight: .semibold), selectable: true))
    if let answer {
      stack.append(SideAnswerMarkdown(answer: answer).makeView(in: context))
    } else {
      stack.append(contentLabel("No answer yet.", font: context.font(.body), color: .secondaryText))
    }
    return stack
  }
}

/// A folded display uses the conversation's own reading column.
struct SideChatColumn {
  let maximum: CGFloat
  let insets: ContentInsets

  init(in context: NativeViewContext, padding: CGFloat = 0) {
    if context.hasDeviceHinge {
      let gutter = TranscriptColumnInsets(layoutWidth: context.layoutWidth, hasHinge: true)
      maximum = context.transcriptAppearance.contentWidth.maxWidth
      insets = ContentInsets(
        top: padding, leading: gutter.leading, bottom: padding, trailing: gutter.trailing)
    } else {
      maximum = Theme.transcriptWidth
      insets = ContentInsets(padding)
    }
  }

  func wrap(_ content: NativeView) -> NativeView {
    ContentColumn(content, maximum: maximum, insets: insets)
  }
}

// MARK: - PendingSideChatView

/// The side chat's words, shared by a new side chat and a started one (web `SideChatPane`).
nonisolated public enum SideChatCopy {
  /// The empty state's heading.
  public static let title = "Side chat"
  /// The empty state's line.
  public static let detail = "Ask a question here without affecting the main conversation."
  /// The composer's placeholder.
  public static let placeholder = "Ask a side question\u{2026}"
  /// The agent is taking long to start a side chat it was asked for.
  public static let stillStarting =
    "Still waiting for the agent to start the side chat. It opens here when it does."
}

/// A side chat with nothing in it yet: what it is for, under the side chat icon.
struct SideChatIntro {
  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.small,
      insets: .init(horizontal: 0, vertical: Theme.Spacing.section * 2), alignment: .center)
    stack.append(contentIcon(TabKind.sideChat.systemImage, size: 28))
    stack.append(contentLabel(SideChatCopy.title, font: context.font(.title2, weight: .semibold)))
    stack.append(
      contentLabel(SideChatCopy.detail, font: context.font(.callout), color: .secondaryText))
    return stack.named("sidechat-empty")
  }
}

struct SideChatAsked {
  let question: String
  var isLate = false

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.medium,
      insets: .init(
        horizontal: context.hasDeviceHinge ? 0 : Theme.Spacing.large, vertical: Theme.Spacing.large)
    )
    stack.append(
      MessageRowView(
        row: Row(id: "sidechat-asked", role: .user, text: question),
        decoration: MessageDecoration()
      ).makeView(in: context))
    stack.append(
      TurnStatusRow.make(
        glyph: TypingIndicator.makeView(in: context),
        label: contentLabel(
          isLate ? SideChatCopy.stillStarting : "Starting the side chat\u{2026}",
          font: context.font(.callout), color: .secondaryText)
      ).named("sidechat-starting"))
    return stack
  }
}

/// The model and effort a new side chat starts on, chosen in its composer before the first
/// message (web `SideChatSettings` on a pending tab).
public struct PendingSideChatSettings {
  /// The menus, from the session it forks, with the choice made here.
  public var configuration: ComposerConfiguration
  /// Choose a model (`nil` keeps the session's).
  public var selectModel: @MainActor (String?) -> Void
  /// Choose an effort (`nil` keeps the session's).
  public var selectEffort: @MainActor (String?) -> Void

  /// Creates the settings.
  /// - Parameters:
  ///   - configuration: The menus.
  ///   - selectModel: Choose a model.
  ///   - selectEffort: Choose an effort.
  public init(
    configuration: ComposerConfiguration, selectModel: @escaping @MainActor (String?) -> Void,
    selectEffort: @escaping @MainActor (String?) -> Void
  ) {
    self.configuration = configuration
    self.selectModel = selectModel
    self.selectEffort = selectEffort
  }
}

/// A new side chat before its first message: no session exists yet, so it has only a draft. The
/// first send creates the side chat (web pending side-chat tab).
public struct PendingSideChatView {
  @NativeValue private var draft: String
  private let parent: CreatingSession
  private let isStarting: Bool
  private let failure: String?
  private let asked: String?
  private let isLate: Bool
  private let send: @MainActor () -> Void
  private let dismissFailure: @MainActor () -> Void
  private let openParent: @MainActor (String) -> Void
  private let settings: PendingSideChatSettings?

  /// Creates the view.
  /// - Parameters:
  ///   - draft: The first message.
  ///   - parent: The session the side chat forks.
  ///   - isStarting: The side chat is being created.
  ///   - failure: Why creating it failed; the draft is kept.
  ///   - asked: The first message, once the session's own agent was asked to fork the side
  ///     chat for it and until it reports the fork.
  ///   - isLate: The agent is taking long to report that fork.
  ///   - send: Creates the side chat with the draft as its first message.
  ///   - dismissFailure: Hides the failure.
  ///   - openParent: Shows the parent's chat.
  ///   - settings: The model and effort it starts on; `nil` where the agent forks it itself.
  public init(
    draft: NativeValue<String>, parent: CreatingSession, isStarting: Bool, failure: String?,
    asked: String? = nil, isLate: Bool = false,
    send: @escaping @MainActor () -> Void, dismissFailure: @escaping @MainActor () -> Void,
    openParent: @escaping @MainActor (String) -> Void, settings: PendingSideChatSettings? = nil
  ) {
    _draft = draft
    self.parent = parent
    self.isStarting = isStarting
    self.failure = failure
    self.asked = asked
    self.isLate = isLate
    self.send = send
    self.dismissFailure = dismissFailure
    self.openParent = openParent
    self.settings = settings
  }

  /// Creates the first-message composer and its origin link.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let page = PendingSideChatSurface()
    update(page, in: context)
    return page
  }

  /// Updates delivery and model choices without replacing the editor.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let page = view as? PendingSideChatSurface else { return }
    let composer = TranscriptComposer(
      draft: ComposerDraft($draft), state: composerState,
      actions: ComposerActions(
        send: send, selectModel: settings?.selectModel, selectEffort: settings?.selectEffort,
        dismissDeliveryError: dismissFailure),
      focusRequest: 1, hasTextChanged: { _ in })
    page.show(
      origin: SessionOriginBar(relation: .sideChatOf, origin: parent, open: openParent),
      composer: composer, question: asked, late: isLate, in: context)
  }

  private var composerState: ComposerViewState {
    let delivery: DeliveryState =
      if isStarting { .sending } else if let failure { .failed(message: failure) } else { .idle }
    var state = ComposerViewState(
      delivery: delivery, acceptsAttachments: false, placeholder: SideChatCopy.placeholder)
    state.configuration = settings?.configuration
    return state
  }
}

private final class PendingSideChatSurface: NativeLayoutView {
  private let canvas = ThemeBackdrop(.canvas, in: .init())
  private let header = NativeSlot()
  private let composer = NativeSlot()
  private let scroll = NativeScrollPane(content: NativeView())
  private var scrollToQuestion = false
  private var question: String?

  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("sidechat-pending")
    addSubview(canvas)
    addSubview(header)
    addSubview(scroll)
    addSubview(composer)
  }

  func show(
    origin: SessionOriginBar, composer source: TranscriptComposer,
    question: String?, late: Bool, in context: NativeViewContext
  ) {
    canvas.configure(.canvas, in: context)
    header.content = origin.makeView(in: context)
    if let current = composer.content {
      source.update(current, in: context)
    } else {
      composer.content = source.makeView(in: context)
    }
    let column = SideChatColumn(in: context)
    if let question {
      let asked = SideChatAsked(question: question, isLate: late).makeView(in: context)
      scroll.replaceContent(column.wrap(asked))
      if self.question != question { scrollToQuestion = true }
    } else {
      scroll.replaceContent(column.wrap(SideChatIntro().makeView(in: context)))
    }
    self.question = question
    scroll.centersShortContent = question == nil
    requestLayout()
  }

  override func arrange(in rect: CGRect) {
    canvas.place(in: rect)
    let top = min(rect.height, header.contentSizeThatFits(width: rect.width).height)
    let bottom = min(rect.height - top, composer.contentSizeThatFits(width: rect.width).height)
    header.place(in: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: top))
    composer.place(
      in: CGRect(x: rect.minX, y: rect.maxY - bottom, width: rect.width, height: bottom))
    scroll.place(
      in: CGRect(
        x: rect.minX, y: rect.minY + top, width: rect.width, height: rect.height - top - bottom))
    if scrollToQuestion, !scroll.bounds.isEmpty {
      scrollToQuestion = false
      scroll.arrange(in: scroll.bounds)
      #if os(macOS)
        scroll.content.scrollToVisible(
          CGRect(x: 0, y: scroll.content.bounds.maxY - 1, width: 1, height: 1))
      #else
        let top = max(0, scroll.scrollView.contentSize.height - scroll.bounds.height)
        scroll.scrollView.setContentOffset(CGPoint(x: 0, y: top), animated: false)
      #endif
    }
  }
}
