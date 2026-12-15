import DeveloperToolsSupport
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The debug gallery of app layouts, individual components and long conversations.
public struct UIGalleryView {
  /// Starts the gallery on its app preview.
  public init() {}
  /// Builds the gallery browser and preview controls.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let root = GalleryBrowser(frame: .zero)
    root.show(in: context)
    return root
  }
  /// Refreshes the preview while keeping the selected page and appearance controls.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? GalleryBrowser)?.show(in: context)
  }
}

private final class GalleryBrowser: NativeSlot {
  private let page = NativeValue.local(GalleryPage.app)
  private let compact = NativeValue.local(false)
  private let mode = NativeValue.local(AppearancePreference.system)

  func show(in context: NativeViewContext) {
    let row = NativeStack(.horizontal, alignment: .fill)
    let column = NativeStack()
    #if os(macOS)
      let pages = NativeStack(
        spacing: 8, insets: .init(12), views: [context.formHeading("UI Gallery")])
      for item in GalleryPage.allCases {
        let button = ContentAction(item.title, symbol: item.systemImage, in: context) { [page] in
          page.value = item
        }
        button.alignment = .left
        pages.append(button)
      }
      row.append(NativeScrollPane(content: pages), fixed: 210)
      row.append(contentDivider(vertical: true))
    #else
      column.append(
        context.formChoice(
          "UI Gallery", selection: page, options: GalleryPage.allCases.map { ($0, $0.title) }))
    #endif
    let toggle = ContentToggle("Compact Width", isOn: compact, in: context)
    toggle.explain("Preview compact width (iPhone, folded Duo)")
    let options = context.formChoice(
      "Appearance", selection: mode,
      options: AppearancePreference.allCases.map { ($0, $0.title) })
    column.append(NativeStack(insets: .init(8), views: [ContentPair(toggle, options)]))
    column.append(contentDivider())
    column.append(
      ObservedContent { [page, compact, mode] in
        let layout: LayoutWidth = compact.value ? .compact : .regular
        var environment = context
        if let scheme = mode.value.colorScheme { environment.colorScheme = scheme }
        let view = GalleryPageView(page: page.value, layout: layout).makeView(in: environment)
        #if os(macOS)
          view.appearance = mode.value.colorScheme.flatMap {
            NSAppearance(named: $0 == .dark ? .darkAqua : .aqua)
          }
        #else
          view.overrideUserInterfaceStyle =
            mode.value.colorScheme.map { $0 == .dark ? .dark : .light } ?? .unspecified
          view.traitOverrides.horizontalSizeClass = compact.value ? .compact : .regular
        #endif
        return compact.value ? ContentColumn(view, maximum: 390) : view
      }, share: 1)
    row.append(column, share: 1)
    content = row
  }
}
/// The gallery's pages.
enum GalleryPage: String, CaseIterable, Identifiable, Hashable {
  case app
  case transcript
  case decisions
  case composer
  case sessionList
  case newSession
  case inspector
  case markdown
  case large

  var id: Self { self }

  var title: String {
    switch self {
    case .app: "App Layout"
    case .transcript: "Transcript"
    case .decisions: "Decisions"
    case .composer: "Composer"
    case .sessionList: "Session List"
    case .newSession: "New Session"
    case .inspector: "Inspector"
    case .markdown: "Markdown"
    case .large: "3,000 Rows"
    }
  }

  var systemImage: String {
    switch self {
    case .app: "macwindow"
    case .transcript: "text.bubble"
    case .decisions: "hand.raised"
    case .composer: "square.and.pencil"
    case .sessionList: "sidebar.left"
    case .newSession: "plus.square"
    case .inspector: "sidebar.right"
    case .markdown: "textformat"
    case .large: "speedometer"
    }
  }
}

struct GalleryPageView {
  let page: GalleryPage
  let layout: LayoutWidth
  func makeView(in context: NativeViewContext) -> NativeView {
    let environment = context.setting(\.layoutWidth, layout)
    switch page {
    case .app: return GalleryAppLayout().makeView(in: environment)
    case .sessionList: return GallerySessionList().makeView(in: environment)
    case .newSession: return GalleryNewSession().makeView(in: environment)
    case .large:
      return GalleryConversation(state: PreviewData.largeConversation(count: 3000)).makeView(
        in: environment)
    case .transcript, .decisions, .composer, .inspector, .markdown:
      let page = GalleryPageContent(page: page).makeView(in: environment)
      return NativeScrollPane(
        content: ContentColumn(page, maximum: 820, insets: .init(layout == .compact ? 12 : 24)))
    }
  }
}

/// Unscrolled content for a component page and its rendering tests.
struct GalleryPageContent {
  let page: GalleryPage
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    switch page {
    case .transcript: return GalleryTranscript().makeView(in: context)
    case .decisions: return GalleryDecisions().makeView(in: context)
    case .composer: return GalleryComposer().makeView(in: context)
    case .inspector:
      let page = SessionInspectorView(
        state: PreviewData.conversation, actions: GalleryActions.conversation)
      return SizedContent(page.makeView(in: context), height: 1560)
    case .markdown: return MarkdownView(PreviewData.assistantMarkdown).makeView(in: context)
    case .app, .sessionList, .newSession, .large:
      return GalleryPageView(page: page, layout: context.layoutWidth).makeView(in: context)
    }
  }
}

/// Every transcript item laid out eagerly with its folds open.
struct GalleryTranscript {
  var state = PreviewData.shellConversation

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let environment = context.setting(\.conversationActions, GalleryActions.conversation)
    let list = NativeStack(spacing: Theme.Spacing.row)
    if let todos = state.section("todos") {
      list.append(PlanCard(section: todos).makeView(in: environment))
    }
    for segment in TranscriptView.segments(for: state) {
      switch segment {
      case .item(let item):
        list.append(
          TranscriptItemView(item: item, decorations: decorations(item)).makeView(in: environment))
      case .worked(_, _, let items, _):
        let fold = WorkedFold(items: items, isLive: true, duration: 106, decorations: [:])
        list.append(fold.makeView(in: environment))
      }
    }
    list.append(WorkingIndicator(isBlocked: false).makeView(in: environment))
    let error = ErrorBanner(
      message: "Lost connection to the server. Reconnecting in 4 seconds.", dismiss: {}, retry: {})
    list.append(error.makeView(in: environment))
    return list
  }

  private func decorations(_ item: TranscriptItem) -> [String: MessageDecoration] {
    guard case .message(let row) = item else { return [:] }
    return [row.id: MessageDecoration(timestamp: state.timestamps[row.id], showsActions: true)]
  }
}

struct GalleryDecisions {
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let list = NativeStack(spacing: 18)
    for card in PreviewData.decisions {
      let sample = DecisionCardView(
        card: card, phase: card.answered ? .answered(summary: "Approved") : .pending,
        respond: { _ in }, validate: { PreviewData.validate(card, $0) })
      list.append(sample.makeView(in: context))
    }
    let sending = DecisionCardView(card: PreviewData.choice, phase: .resolving, respond: { _ in })
    let failed = DecisionCardView(
      card: PreviewData.approval,
      phase: .failed(message: "Could not send your response: the server returned 503. Try again."),
      respond: { _ in })
    let locked = DecisionCardView(card: PreviewData.codexCommand, isReadOnly: true, respond: nil)
    for (name, card) in [("Sending", sending), ("Send failed", failed), ("Read only", locked)] {
      list.append(catalogSample(name, view: card.makeView(in: context), in: context))
    }
    return list
  }
}

struct GalleryComposer {
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let list = NativeStack(spacing: 18)
    for sample in PreviewData.composerStates {
      let editor = ComposerView(
        draft: .local(sample.draft), state: sample.state, actions: GalleryActions.composer)
      list.append(catalogSample(sample.title, view: editor.makeView(in: context), in: context))
    }
    return list
  }
}

struct GallerySessionList {
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let selection = NativeValue<SidebarDestination?>.local(.session(PreviewData.sessionID))
    let search = NativeValue.local("")
    let state = NativeValue.local(PreviewData.sidebar)
    return ObservedContent {
      SidebarView(
        state: state.value, selection: selection, searchText: search,
        actions: GalleryActions.sidebar { state.value.display = $0 }
      ).makeView(in: context)
    }
  }
}

struct GalleryNewSession {
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    NewSessionPage(
      draft: .local(""), composer: PreviewData.startComposer, actions: GalleryActions.composer
    ).makeView(in: context)
  }
}

struct GalleryConversation {
  let state: ConversationViewState
  var composer = PreviewData.composerRunning

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    ConversationScreen(
      state: state, composer: composer, draft: .local(""), showsInspector: .local(false),
      actions: GalleryActions.conversation, composerActions: GalleryActions.composer
    ).makeView(in: context)
  }
}

struct GalleryAppLayout {
  var inlineInspector = false

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let state = PreviewData.shellConversation
    if context.layoutWidth == .compact {
      return GalleryConversation(state: state, composer: PreviewData.sessionComposer).makeView(
        in: context)
    }
    let columns = NativeStack(.horizontal, alignment: .fill)
    let sidebar = SidebarView(
      state: PreviewData.sidebar, selection: .local(.session(PreviewData.sessionID)),
      searchText: .local(""), actions: GalleryActions.sidebar { _ in })
    columns.append(sidebar.makeView(in: context), fixed: 300)
    columns.append(contentDivider(vertical: true))
    let chat = ConversationScreen(
      state: state, composer: PreviewData.sessionComposer, draft: .local(""),
      showsInspector: inlineInspector ? .constant(false) : .local(true),
      actions: GalleryActions.conversation,
      composerActions: GalleryActions.composer)
    columns.append(chat.makeView(in: context), share: 1)
    if inlineInspector {
      columns.append(contentDivider(vertical: true))
      let panel = WorkspaceInspector(
        state: state, actions: GalleryActions.conversation, slots: WorkspaceSlots(),
        tab: .local(.changes))
      columns.append(panel.makeView(in: context), fixed: 340)
    }
    return columns
  }
}
/// No-op actions for the gallery and previews.
enum GalleryActions {
  static let conversation = ConversationActions(
    loadOlder: {}, openSession: { _ in }, openAttachment: { _ in }, openURL: { _ in },
    respond: { _, _ in }, validateForm: PreviewData.validate, dismissError: {}, retry: {})

  static let composer = ComposerActions(
    send: {}, interrupt: {}, addAttachments: { _ in }, removeAttachment: { _ in },
    selectModel: { _ in }, selectEffort: { _ in }, selectAgent: { _ in },
    acknowledgeUncertainDelivery: {}, dismissDeliveryError: {})

  static func sidebar(setDisplay: @escaping @MainActor (SessionDisplayOptions) -> Void)
    -> SidebarActions
  {
    SidebarActions(
      sessions: sessionList(), setDisplay: setDisplay,
      setQuickFilter: { _ in },
      switchServer: { _ in }, addServer: {}, openServerSettings: {})
  }

  static func sessionList() -> SessionListActions {
    SessionListActions(
      setPinned: { _, _ in }, setArchived: { _, _ in },
      rename: { _, _ in }, setUnread: { _, _ in }, openInNewWindow: { _ in },
      webURL: { URL(string: "https://omnigent.example.com/c/\($0.id)") }, newSession: {})
  }
}

#Preview("Gallery") { UIGalleryView().makeView() }

#Preview("Transcript", traits: .fixedLayout(width: 760, height: 900)) {
  NativeScrollPane(content: catalogStack([GalleryTranscript().makeView()]))
}

#Preview("Decisions", traits: .fixedLayout(width: 700, height: 900)) {
  NativeScrollPane(content: catalogStack([GalleryDecisions().makeView()]))
}

#Preview("Composer", traits: .fixedLayout(width: 700, height: 800)) {
  NativeScrollPane(content: catalogStack([GalleryComposer().makeView()]))
}

#Preview("Session list", traits: .fixedLayout(width: 300, height: 700)) {
  GallerySessionList().makeView()
}

#Preview("Conversation, compact", traits: .fixedLayout(width: 390, height: 844)) {
  GalleryConversation(state: PreviewData.conversation).makeView(
    in: NativeViewContext().setting(\.layoutWidth, .compact))
}
