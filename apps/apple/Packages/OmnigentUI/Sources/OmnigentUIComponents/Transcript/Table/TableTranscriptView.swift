#if os(macOS) || os(iOS)
  import Observation
  import SwiftUI

  #if os(macOS)
    import AppKit
  #else
    import UIKit
  #endif

  #if os(macOS)
    /// The list's AppKit side.
    typealias TranscriptListController = TranscriptTableController
  #else
    /// The list's UIKit side.
    typealias TranscriptListController = TranscriptCollectionController
  #endif

  /// The reusable AppKit and UIKit transcript, including navigation, paging and scroll overlays.
  struct TableTranscriptView: View {
    let state: ConversationViewState
    let liveRows: LiveTranscriptRows?
    let actions: ConversationActions
    let scrollToLatestRequest: Int

    @State private var controller = TranscriptListController()
    @State private var layout = TranscriptLayoutMemo()
    @State private var environmentRelay = TranscriptEnvironmentRelay()
    @State private var pacer = TranscriptRowsPacer()
    @State private var pill = TranscriptTablePill()
    @State private var rail = TurnRailModel()
    @State private var keys = TranscriptTableKeys()
    @Environment(\.transcriptAppearance) private var appearance
    @Environment(\.transcriptFocus) private var focus
    @Environment(\.transcriptReadingPlace) private var readingPlace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.hasDeviceHinge) private var hasHinge

    var body: some View {
      let actions = environmentRelay.publish(self.actions)
      wireController()
      return TranscriptTableRowsContent(
        content: TranscriptTableInputs(
          state: state, liveRows: liveRows, pacer: pacer, layout: layout, controller: controller,
          actions: actions, rail: rail, keys: keys, isCLI: appearance.isCLI)
      )
      .modifier(
        TranscriptEnvironment(
          relay: environmentRelay, publications: environmentRelay.publications, scroll: nil)
      )
      .environment(\.transcriptDisclosures, controller.disclosures)
      #if os(macOS)
        .environment(\.transcriptTableViewport, controller.tableViewport)
        // The rows scroll under the bars around them, which the scroll view insets them by.
        .ignoresSafeArea(.container, edges: .vertical)
      #else
        // On iPhone and iPad they scroll under the keyboard too.
        .ignoresSafeArea(edges: .vertical)
      #endif
      .onGeometryChange(for: EdgeInsets.self) {
        // The phone pane already stops at the side controls. Only its vertical edges scroll
        // under system UI, the keyboard and the composer.
        let edges = $0.safeAreaInsets
        return hasHinge
          ? EdgeInsets(top: edges.top, leading: 0, bottom: edges.bottom, trailing: 0) : edges
      } action: { insets in
        controller.setInsets(insets)
      }
      .transcriptPlanBar(appearance.isCLI ? nil : state.section("todos"))
      .onChange(of: scrollToLatestRequest) { _, _ in jumpToLatest() }
      .onChange(of: TranscriptSends(state)) { previous, latest in
        if latest.hasNewSend(since: previous) { jumpToLatest() }
      }
      // A read can start and finish between renders.
      .onChange(of: HistoryRead(isLoading: state.isLoadingHistory, ended: state.historyReads)) {
        if !$1.isLoading { controller.olderHistoryEnded() }
      }
      .task(id: state.header.id) { pacer.release() }
      #if os(macOS)
        .overlay { TableMessageKeys(keys: keys, controller: controller) }
        .accessibilityAction(named: "Jump to the first message") { controller.jumpToTop() }
        .transcriptSelectionPopup(
          reply: actions.replyWithSelection, ask: actions.askInSideChat,
          feed: controller.scrollFeed)
      #endif
      .modifier(
        TurnRailOverlay(
          model: rail,
          jump: { [controller, focus] id in
            focus?.flash(id)
            #if os(macOS)
              controller.show(id, at: .top, animated: true)
            #else
              controller.show(id, at: .top)
            #endif
          },
          preview: { id in
            let shown = pacer.state(state, reading: liveRows)
            if controller.state?.header.id == shown.header.id,
              controller.state?.revision == shown.revision
            {
              return controller.model.responsePreview(after: id)
            }
            return TurnRailModel.responsePreview(after: id, in: layout.entries(for: shown))
          },
          loadOlder: { controller.requestOlder() })
      )
      .background { if appearance.isCLI { CLICanvas() } }
      .cliPalette()
      .accessibilityIdentifier("transcript-\(state.header.id)")
      #if os(iOS)
        .modifier(jumpToTopControl)
      #endif
      #if os(iOS)
        .overlay {
          MobileTranscriptNavigation(
            pill: pill, keys: keys, previous: { controller.step(.previous) },
            next: { controller.step(.next) }, latest: jumpToLatest)
        }
      #else
        .overlay {
          MacTranscriptNavigation(
            model: pill, feed: controller.scrollFeed,
            hasMoreHistory: state.hasMoreHistory && actions.loadOlder != nil,
            isLoading: state.isLoadingHistory, first: { controller.jumpToTop() },
            latest: jumpToLatest)
        }
      #endif
      .countsRenders("transcript")
    }

    /// Goes to the latest row as the reader asks: the Mac's table eases there, and the
    /// collection view animates a jump as it judges.
    private func jumpToLatest() {
      #if os(macOS)
        controller.jumpToLatest(animated: true)
      #else
        controller.jumpToLatest()
      #endif
    }

    private var jumpToTopControl: JumpToTopReveal {
      JumpToTopReveal(
        hasMoreHistory: state.hasMoreHistory && actions.loadOlder != nil,
        isLoading: state.isLoadingHistory, jump: { controller.jumpToTop() },
        feed: controller.scrollFeed)
    }

    /// Hands the controller the callbacks that reach this view's state.
    private func wireController() {
      controller.readingPlace = readingPlace
      controller.linkedMessageID = { [focus, session = state.header.id] in
        focus?.messageID(in: session)
      }
      #if os(macOS)
        controller.animatesJumps = Theme.Motion.isEnabled && !reduceMotion
      #endif
      controller.sourceTopRow = { [liveRows, state] in
        (liveRows?.read().rows ?? state.rows).first?.id
      }
      controller.holdRows = { [pacer] in pacer.hold() }
      controller.releaseRows = { [pacer] in pacer.release() }
      controller.showPill = { [pill] in if pill.pill != $0 { pill.pill = $0 } }
      controller.visibleRowsChanged = { [rail] rows, visible in
        guard rail.turns.count >= 2 else { return }
        rail.setActive(in: rows, visible: visible)
      }
    }
  }

  /// What the Jump to latest pill shows, read by the pill alone: a reader going past the end
  /// and back shows and hides it without the transcript, its rows and cells updating.
  @MainActor
  @Observable
  final class TranscriptTablePill {
    var pill = TranscriptFollow.Pill()
  }

  /// Whether the transcript has a second user message to move between, read by the message
  /// keys alone.
  @MainActor
  @Observable
  final class TranscriptTableKeys {
    var hasUserMessages = false
    struct Displayed: Equatable {
      let session: String
      let revision: UInt64
    }
    var focusedRevision: Displayed?
  }

  #if os(macOS)
    /// The previous and next message keys (``MessageNavigationKeys``) over the table.
    private struct TableMessageKeys: View {
      let keys: TranscriptTableKeys
      let controller: TranscriptTableController

      var body: some View {
        Color.clear
          .allowsHitTesting(false)
          .modifier(
            MessageNavigationKeys(
              isEnabled: keys.hasUserMessages, previous: { controller.step(.previous) },
              next: { controller.step(.next) }))
      }
    }
  #endif

  private struct TranscriptTableRowsContent: View {
    let content: TranscriptTableInputs
    @Environment(\.accessibilityEnabled) private var isReadByAssistiveClient

    var body: some View {
      TranscriptTableList(content: content)
        .background {
          TranscriptTableEnvironmentFeed(controller: content.controller).frame(width: 0, height: 0)
          TranscriptTableFocusWatch(content: content).frame(width: 0, height: 0)
        }
        #if os(macOS)
          .onChange(of: isReadByAssistiveClient, initial: true) { _, isRead in
            content.controller.setReadByAssistiveClient(isRead)
          }
        #endif
        .modifier(TableShownWatch(list: content))
        .countsRenders("rows")
    }
  }

  /// Only a pending message link needs the SwiftUI navigation modifier to observe live rows.
  private struct TranscriptTableFocusWatch: View {
    let content: TranscriptTableInputs
    @Environment(\.transcriptFocus) private var focus

    var body: some View {
      if focus?.messageID(in: content.state.header.id) != nil {
        let state = displayedState
        let rows = content.rows(for: state)
        Color.clear.modifier(
          TranscriptMessageFocus(
            state: state, pages: content.actions.loadOlder != nil,
            locate: content.locator(for: state, rows: rows),
            readRows: { [liveRows = content.liveRows, state = content.state] in
              liveRows?.read() ?? (rows: state.rows, revision: state.revision)
            },
            loadOlder: { [actions = content.actions] in actions.loadOlder?() },
            show: { [controller = content.controller] in controller.show($0, at: .center) })
        )
        .id(state.header.id)
      }
    }

    /// A link can arrive while a newer history page is still waiting for the native list.
    private var displayedState: ConversationViewState {
      _ = content.keys.focusedRevision
      var state = content.state
      if let displayed = content.controller.state, displayed.header.id == state.header.id {
        state.rows = displayed.rows
        state.revision = displayed.revision
      } else {
        state.rows = []
        state.revision = 0
      }
      return state
    }
  }

  /// Tells the controller when the tab hides and shows, without the row list reading it.
  private struct TableShownWatch: ViewModifier {
    let list: TranscriptTableInputs
    @Environment(\.isTabContentHidden) private var isHidden

    func body(content: Content) -> some View {
      content.onChange(of: isHidden, initial: true) { _, isHidden in
        list.setShown(!isHidden)
      }
    }
  }

  /// Hands the cells the transcript's environment when it changes. On its own, apart from the
  /// rows, so new rows do not hand every cell on screen the same environment again.
  private struct TranscriptTableEnvironmentFeed {
    let controller: TranscriptListController
    @Environment(\.layoutWidth) private var layoutWidth
    @AppStorage(codeBlockWordWrapKey) private var wrapsCode = true
    #if os(iOS)
      @Environment(\.locale) private var locale
    #endif

    func cellEnvironment(_ source: EnvironmentValues) -> EnvironmentValues {
      var values = source
      values.layoutWidth = layoutWidth
      #if os(iOS)
        values.locale = locale
      #endif
      return values
    }
  }

  private struct TranscriptTableList {
    let content: TranscriptTableInputs

    func makeCoordinator() -> TranscriptTableUpdates {
      TranscriptTableUpdates(controller: content.controller)
    }
  }

  #if os(macOS)
    extension TranscriptTableEnvironmentFeed: NSViewRepresentable {
      func makeNSView(context: Context) -> NSView { NSView() }

      func updateNSView(_ view: NSView, context: Context) {
        // A hidden tab's cells keep the environment they were shown in: neither hiding nor
        // showing the tab again renders them. A new environment always would, as its closures
        // compare unequal.
        let preference = $wrapsCode
        controller.environment.saveToolCodeWrap = { preference.wrappedValue = $0 }
        if controller.environment.toolCodeWraps != wrapsCode {
          controller.environment.toolCodeWraps = wrapsCode
        }
        if context.environment.isTabContentHidden {
          context.coordinator.skippedWhileHidden = true
          return
        }
        if context.coordinator.skippedWhileHidden {
          context.coordinator.skippedWhileHidden = false
          if controller.environment.values?.layoutWidth == layoutWidth { return }
        }
        controller.environment.values = cellEnvironment(context.environment)
      }

      func makeCoordinator() -> Coordinator { Coordinator() }

      final class Coordinator {
        /// The tab hid since the cells last took the environment.
        var skippedWhileHidden = false
      }
    }

    extension TranscriptTableList: NSViewRepresentable {
      static func dismantleNSView(_ view: NSScrollView, coordinator: TranscriptTableUpdates) {
        coordinator.controller.saveReadingPlace()
        coordinator.detach()
      }

      func makeNSView(context: Context) -> NSScrollView { content.controller.scrollView }

      /// It fills a size it is offered, with no layout of the scroll view's own; anything else
      /// asks the scroll view as before.
      func sizeThatFits(
        _ proposal: ProposedViewSize, nsView: NSScrollView, context: Context
      ) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height, width.isFinite,
          height.isFinite
        else { return nil }
        return CGSize(width: width, height: height)
      }

      func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.update(content, environment: context.environment)
      }
    }
  #else
    extension TranscriptTableEnvironmentFeed: UIViewRepresentable {
      func makeUIView(context: Context) -> UIView { UIView() }

      func updateUIView(_ view: UIView, context: Context) {
        let preference = $wrapsCode
        controller.textStyle.setCodeWrap = { preference.wrappedValue = $0 }
        controller.environmentChanged(cellEnvironment(context.environment), wrapsCode: wrapsCode)
      }
    }

    extension TranscriptTableList: UIViewRepresentable {
      static func dismantleUIView(_ view: UICollectionView, coordinator: TranscriptTableUpdates) {
        coordinator.controller.dismissQuote()
        coordinator.controller.saveReadingPlace()
        coordinator.detach()
      }

      func makeUIView(context: Context) -> UICollectionView { content.controller.collectionView }

      func updateUIView(_ view: UICollectionView, context: Context) {
        context.coordinator.update(content, environment: context.environment)
      }
    }
  #endif
#endif
