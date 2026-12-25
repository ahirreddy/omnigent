import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
extension NativeViewContext {
  /// Whether this view belongs to a kept-alive hidden tab.
  public var isTabContentHidden: Bool {
    get { self[HiddenKey.self] }
    set { self[HiddenKey.self] = newValue }
  }
  private enum HiddenKey: NativeContextKey { static let defaultValue = false }
}
nonisolated enum KeptTabPlace: Hashable, Sendable {
  case hidden, whole
  case pane(TabPane, isFocused: Bool)
  case tile(String, isFocused: Bool)
  var pane: TabPane? { if case .pane(let pane, _) = self { pane } else { nil } }
  var isUnfocusedPane: Bool {
    if case .tile(_, false) = self { return true }
    if case .pane(_, false) = self { return true }
    return false
  }
}
struct KeptAliveTabs<Item: Identifiable> {
  let (items, fraction, hinge, layout): ([Item], Double, CGRect?, PaneLayout<String>?)
  let place: (Item) -> KeptTabPlace
  let updateContent: (NativeView, Item, NativeViewContext) -> Void
  let content: (Item, NativeViewContext) -> NativeView
  init(
    _ items: [Item], shownID: Item.ID,
    updateContent: @escaping (NativeView, Item, NativeViewContext) -> Void = { _, _, _ in },
    content: @escaping (Item, NativeViewContext) -> NativeView
  ) {
    self.init(
      items, fraction: 0.5, hinge: nil, place: { $0.id == shownID ? .whole : .hidden },
      updateContent: updateContent, content: content)
  }
  init(_ items: [Item], shownID: Item.ID, content: @escaping (Item) -> NativeView) {
    self.init(items, shownID: shownID) { item, _ in content(item) }
  }
  init(
    _ items: [Item], fraction: Double, hinge: CGRect?, layout: PaneLayout<String>? = nil,
    place: @escaping (Item) -> KeptTabPlace,
    updateContent: @escaping (NativeView, Item, NativeViewContext) -> Void = { _, _, _ in },
    content: @escaping (Item, NativeViewContext) -> NativeView
  ) {
    (self.items, self.fraction, self.hinge, self.layout) = (items, fraction, hinge, layout)
    (self.place, self.updateContent, self.content) = (place, updateContent, content)
  }
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    KeptTabsSurface<Item>().tabWith { $0.show(self, in: context) }
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? KeptTabsSurface<Item>)?.show(self, in: context)
  }
}
private final class KeptTabSlot: NativeLayoutView {
  var content: NativeView?
  private var (active, lastSize): (Bool, CGSize?) = (false, nil)
  private var (lastWidth, deliveredWidth): (LayoutWidth?, LayoutWidth?) = (nil, nil)
  func prepare(_ place: KeptTabPlace, in parent: TabCtx) -> TabCtx? {
    let hidden = parent.isTabContentHidden || place == .hidden
    let wid = hidden ? lastWidth ?? parent.layoutWidth : parent.layoutWidth
    guard content == nil || !hidden || !isHidden || deliveredWidth != wid else { return nil }
    let wasActive = active
    (deliveredWidth, clipsToBounds) = (wid, place != .whole)
    active = !hidden && parent.isActiveTabPane && !place.isUnfocusedPane
    if isHidden != hidden {
      isHidden = hidden
      tabHideA11y(hidden)
    }
    var ctx = parent
    (ctx.presentationAnchor, ctx.isActiveTabPane, ctx.isTabContentHidden) = (self, active, hidden)
    ctx.hostsConversationToolbar = !parent.hostsSessionChrome
    if !active {
      ctx.titlebarTrailingItems = nil
    } else if !wasActive {
      ctx.titlebarTrailingItems?(nil)
    }
    if hidden { ctx.layoutWidth = wid } else { lastWidth = parent.layoutWidth }
    return ctx
  }
  override func arrange(in rect: CGRect) {
    guard let content else { return }
    let minS = UnmeasuredMinimum.column
    if !isHidden, rect.width > minS.width, rect.height > minS.height { lastSize = rect.size }
    let box = CGRect(origin: rect.origin, size: isHidden ? lastSize ?? rect.size : rect.size)
    guard box != content.frame else { return }
    LayoutTally.count(isHidden ? "hidden tab place" : "shown tab place")
    content.place(in: box)
  }
}
final class KeptTabsSurface<Item: Identifiable>: NativeLayoutView {
  private var (slots, tabs): ([Item.ID: KeptTabSlot], KeptAliveTabs<Item>?) = ([:], nil)
  private var (ctx, lastSize, needsRefresh): (TabCtx, CGSize?, Bool) = (.init(), nil, false)
  func show(_ next: KeptAliveTabs<Item>, in context: TabCtx, refresh: Bool = true) {
    (tabs, ctx) = (next, context)
    if refresh { needsRefresh = true }
    arrange(in: bounds)
  }
  override func preferredSize(in lim: ControlSizeLimit) -> CGSize {
    LayoutTally.count("kept tabs measure")
    if lim.width == nil || lim.height == nil, let tabs,
      let shown = tabs.items.first(where: { tabs.place($0) == .whole }),
      let content = slots[shown.id]?.content
    {
      return content.contentSizeThatFits(width: lim.width, height: lim.height)
    }
    return super.preferredSize(in: lim)
  }
  override func arrange(in rect: CGRect) {
    guard let tabs, !rect.isEmpty else { return }
    #if os(macOS)
      guard rect.height > UnmeasuredMinimum.column.height || lastSize != nil else { return }
    #endif
    if rect.height > UnmeasuredMinimum.column.height || lastSize == nil { lastSize = rect.size }
    LayoutTally.count("kept tabs place")
    if needsRefresh {
      needsRefresh = false
      let keep = Set(tabs.items.map(\.id))
      var dropped: [KeptTabSlot] = []
      for key in Array(slots.keys) where !keep.contains(key) {
        if let old = slots.removeValue(forKey: key) { dropped.append(old) }
      }
      for old in dropped { old.removeFromSuperview() }
      for item in tabs.items.sorted(by: { tabs.place($0) == .hidden && tabs.place($1) != .hidden })
      {
        let slot: KeptTabSlot
        if let existing = slots[item.id] {
          slot = existing
        } else {
          let created = KeptTabSlot()
          slots[item.id] = created
          addSubview(created)
          slot = created
        }
        guard let env = slot.prepare(tabs.place(item), in: ctx) else { continue }
        if let view = slot.content {
          tabs.updateContent(view, item, env)
        } else {
          let view = tabs.content(item, env)
          slot.content = view
          slot.addSubview(view)
        }
      }
    }
    let panes = TabSplitLayout(width: rect.width, fraction: tabs.fraction, hinge: tabs.hinge)
    let tiles = tabs.layout?.geometry(in: rect).panes
    for item in tabs.items {
      guard let slot = slots[item.id] else { continue }
      switch tabs.place(item) {
      case .whole: slot.place(in: rect)
      case .hidden: slot.place(in: CGRect(origin: rect.origin, size: lastSize ?? rect.size))
      case .pane(let pane, _): slot.place(in: panes.frame(of: pane, in: rect))
      case .tile(let key, _):
        if let tile = tiles?.first(where: { $0.key == key }) { slot.place(in: tile.frame) }
      }
      slot.arrange(in: slot.bounds)
    }
  }
}
private func sideChatColumnSpec(in ctx: TabCtx, pad: CGFloat = 0) -> (
  max: CGFloat, insets: ContentInsets
) {
  guard ctx.hasDeviceHinge else { return (Theme.transcriptWidth, ContentInsets(pad)) }
  let gut = TranscriptColumnInsets(layoutWidth: ctx.layoutWidth, hasHinge: true)
  return (
    ctx.transcriptAppearance.contentWidth.maxWidth,
    ContentInsets(top: pad, leading: gut.leading, bottom: pad, trailing: gut.trailing)
  )
}
/// State of a side-question tab opened from a transcript.
nonisolated public struct SideChatTabState: Hashable, Sendable {
  /// Loading or display phase of the side question.
  public enum Phase: Hashable, Sendable {
    /// Conversation transcript is still loading.
    case loading
    /// Question and optional answer text.
    case loaded(question: String, answer: String?)
    /// Referenced row is no longer in the transcript.
    case unavailable
  }
  /// Current phase for the side chat.
  public var phase: Phase
  /// Parent session title.
  public var sessionTitle: String
  /// Creates the side chat tab state.
  public init(phase: Phase, sessionTitle: String) {
    (self.phase, self.sessionTitle) = (phase, sessionTitle)
  }
}
/// Read-only side question and answer page with a link back to the session.
public struct SideChatTabView {
  private let (state, openConversation): (SideChatTabState, @MainActor () -> Void)
  /// Creates the side chat view.
  public init(state: SideChatTabState, openConversation: @escaping @MainActor () -> Void) {
    (self.state, self.openConversation) = (state, openConversation)
  }
  /// Creates the side question and answer page.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    SideChatSurface().tabWith { update($0, in: context) }
  }
  /// Refreshes the question, answer, and origin action.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? SideChatSurface)?.show(state, in: context, open: openConversation)
  }
}
private final class SideChatSurface: NativeLayoutView {
  private let canvas = ThemeBackdrop(.canvas, in: .init())
  private let scroll = NativeScrollPane(content: NativeView())
  private var (pres, open): (Presentation?, (@MainActor () -> Void)?) = (nil, nil)
  private struct Presentation: Equatable {
    let (state, palette, font): (SideChatTabState, NativeColor, NativeFont)
    let (dark, insets, maximum): (Bool, ContentInsets, CGFloat)
  }
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubviews([canvas, scroll])
    identify("sidechat-tab")
  }
  func show(_ state: SideChatTabState, in ctx: TabCtx, open: @escaping @MainActor () -> Void) {
    self.open = open
    canvas.configure(.canvas, in: ctx)
    let col = sideChatColumnSpec(in: ctx, pad: Space.section)
    let next = Presentation(
      state: state, palette: ctx.controlAccent, font: ctx.font(.body), dark: ctx.isDark,
      insets: col.insets, maximum: col.max)
    guard pres != next else { return }
    pres = next
    _ = countsRenders("sidechat")
    let (content, center): (NativeView, Bool)
    switch state.phase {
    case .loading:
      (content, center) = (LoadingCaptionView(title: "Loading the side chat\u{2026}"), true)
    case .unavailable:
      let msg = "This side question is no longer in the conversation's transcript."
      content = NativeStack(
        .vertical, spacing: Space.small, insets: .init(16), alignment: .center,
        views: [
          contentIcon(TabKind.sideChat.systemImage, size: 28),
          contentLabel("Side Chat Unavailable", font: ctx.font(.title2, weight: .semibold)),
          contentLabel(msg, font: ctx.font(.callout), color: .secondaryText),
          ContentAction("Open Conversation", in: ctx) { [weak self] in self?.open?() },
        ])
      center = true
    case .loaded(let question, let answer):
      let origin = ContentAction(
        "From \(state.sessionTitle)", symbol: "arrow.turn.up.left", in: ctx
      ) {
        [weak self] in self?.open?()
      }.tabWith { $0.explain("Open the conversation") }
      let body =
        answer.map { SideAnswerMarkdown(answer: $0).makeView(in: ctx) }
        ?? contentLabel("No answer yet.", font: ctx.font(.body), color: .secondaryText)
      let heading = contentLabel(
        question, font: ctx.font(.title2, weight: .semibold), selectable: true)
      let stack = NativeStack(
        .vertical, spacing: Space.large, alignment: .start,
        views: [origin.named("sidechat-tab-origin"), heading, body])
      (content, center) = (ContentColumn(stack, maximum: col.max, insets: col.insets), false)
    }
    scroll.centersShortContent = center
    scroll.replaceContent(content)
  }
}
/// Shared copy for side-chat empty and pending states.
nonisolated public enum SideChatCopy {
  /// Empty-state heading.
  public static let title = "Side chat"
  /// Empty-state detail text.
  public static let detail = "Ask a question here without affecting the main conversation."
  /// Composer placeholder text.
  public static let placeholder = "Ask a side question\u{2026}"
  /// Message shown while waiting for a slow side-chat start.
  public static let stillStarting =
    "Still waiting for the agent to start the side chat. It opens here when it does."
}
struct SideChatIntro {
  func makeView(in ctx: TabCtx) -> NativeView {
    NativeStack(
      .vertical, spacing: Space.small,
      insets: .init(horizontal: 0, vertical: Space.section * 2), alignment: .center,
      views: [
        contentIcon(TabKind.sideChat.systemImage, size: 28),
        contentLabel(SideChatCopy.title, font: ctx.font(.title2, weight: .semibold)),
        contentLabel(SideChatCopy.detail, font: ctx.font(.callout), color: .secondaryText),
      ]
    ).named("sidechat-empty")
  }
}
/// Model and effort choices configured on a pending side-chat tab.
public struct PendingSideChatSettings {
  /// Configuration choices inherited from the parent session.
  public var configuration: ComposerConfiguration
  /// Selects a model (`nil` keeps the session default).
  public var selectModel: @MainActor (String?) -> Void
  /// Selects an effort level (`nil` keeps the session default).
  public var selectEffort: @MainActor (String?) -> Void
  /// Creates the pending side chat settings.
  public init(
    configuration: ComposerConfiguration, selectModel: @escaping @MainActor (String?) -> Void,
    selectEffort: @escaping @MainActor (String?) -> Void
  ) {
    self.configuration = configuration
    (self.selectModel, self.selectEffort) = (selectModel, selectEffort)
  }
}
/// New side-chat tab prior to sending its first message.
public struct PendingSideChatView {
  @NativeValue private var draft: String
  private let (parent, isStarting, isLate): (CreatingSession, Bool, Bool)
  private let (failure, asked, settings): (String?, String?, PendingSideChatSettings?)
  private let send: @MainActor () -> Void
  private let dismissFailure: @MainActor () -> Void
  private let openParent: @MainActor (String) -> Void
  /// Creates the pending side chat view.
  public init(
    draft: NativeValue<String>, parent: CreatingSession, isStarting: Bool, failure: String?,
    asked: String? = nil, isLate: Bool = false, send: @escaping @MainActor () -> Void,
    dismissFailure: @escaping @MainActor () -> Void,
    openParent: @escaping @MainActor (String) -> Void, settings: PendingSideChatSettings? = nil
  ) {
    _draft = draft
    (self.parent, self.isStarting, self.failure) = (parent, isStarting, failure)
    (self.asked, self.isLate, self.settings) = (asked, isLate, settings)
    (self.send, self.dismissFailure, self.openParent) = (send, dismissFailure, openParent)
  }
  /// Creates the first-message composer and its origin link.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    PendingSideChatSurface().tabWith { update($0, in: context) }
  }
  /// Updates delivery and model choices without replacing the editor.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let page = view as? PendingSideChatSurface else { return }
    var state = ComposerViewState(
      delivery: isStarting ? .sending : (failure.map { .failed(message: $0) } ?? .idle),
      acceptsAttachments: false, placeholder: SideChatCopy.placeholder)
    state.configuration = settings?.configuration
    let acts = ComposerActions(
      send: send, selectModel: settings?.selectModel, selectEffort: settings?.selectEffort,
      dismissDeliveryError: dismissFailure)
    let cmp = TranscriptComposer(
      draft: ComposerDraft($draft), state: state, actions: acts, focusRequest: 1,
      hasTextChanged: { _ in })
    let bar = SessionOriginBar(relation: .sideChatOf, origin: parent, open: openParent)
    page.show(origin: bar, composer: cmp, question: asked, late: isLate, in: context)
  }
}
private final class PendingSideChatSurface: NativeLayoutView {
  private let canvas = ThemeBackdrop(.canvas, in: .init())
  private let (header, composer) = (NativeSlot(), NativeSlot())
  private let scroll = NativeScrollPane(content: NativeView())
  private var (scrollToQuestion, question): (Bool, String?) = (false, nil)
  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("sidechat-pending")
    addSubviews([canvas, header, scroll, composer])
  }
  func show(
    origin: SessionOriginBar, composer src: TranscriptComposer, question: String?, late: Bool,
    in ctx: TabCtx
  ) {
    canvas.configure(.canvas, in: ctx)
    header.content = origin.makeView(in: ctx)
    if let cur = composer.content {
      src.update(cur, in: ctx)
    } else {
      composer.content = src.makeView(in: ctx)
    }
    let body: NativeView
    if let question {
      let ins = ContentInsets(
        horizontal: ctx.hasDeviceHinge ? 0 : Space.large, vertical: Space.large)
      let msg = late ? SideChatCopy.stillStarting : "Starting the side chat\u{2026}"
      let askedRow = MessageRowView(
        row: Row(id: "sidechat-asked", role: .user, text: question), decoration: .init()
      ).makeView(in: ctx)
      let status = TurnStatusRow.make(
        glyph: TypingIndicator.makeView(in: ctx),
        label: contentLabel(msg, font: ctx.font(.callout), color: .secondaryText)
      ).named("sidechat-starting")
      body = NativeStack(.vertical, spacing: Space.medium, insets: ins, views: [askedRow, status])
    } else {
      body = SideChatIntro().makeView(in: ctx)
    }
    let col = sideChatColumnSpec(in: ctx)
    scroll.replaceContent(ContentColumn(body, maximum: col.max, insets: col.insets))
    if question != nil, self.question != question { scrollToQuestion = true }
    (self.question, scroll.centersShortContent) = (question, question == nil)
    requestLayout()
  }
  override func arrange(in rect: CGRect) {
    canvas.place(in: rect)
    let top = min(rect.height, header.contentSizeThatFits(width: rect.width).height)
    let bot = min(rect.height - top, composer.contentSizeThatFits(width: rect.width).height)
    header.place(x: rect.minX, y: rect.minY, width: rect.width, height: top)
    composer.place(x: rect.minX, y: rect.maxY - bot, width: rect.width, height: bot)
    scroll.place(
      x: rect.minX, y: rect.minY + top, width: rect.width, height: rect.height - top - bot)
    if scrollToQuestion, !scroll.bounds.isEmpty {
      scrollToQuestion = false
      scroll.arrange(in: scroll.bounds)
      scroll.move(to: .greatestFiniteMagnitude)
    }
  }
}
