#if os(macOS) && DEBUG
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  private struct OpenTab: Identifiable {
    let id: String
  }

  private final class ConversationSize: NativeSlot {
    var measured: ((CGSize) -> Void)?

    override func arrange(in rect: CGRect) {
      measured?(rect.size)
      super.arrange(in: rect)
    }
  }

  @MainActor
  private final class OpenTabs {
    private(set) var sizes: [String: [CGSize]] = [:]
    private let mount = NativeSlot(frame: .zero)
    private var ids: [OpenTab] = []
    private var context = NativeViewContext()

    func open(_ id: String) {
      ids.append(OpenTab(id: id))
      let pages = KeptAliveTabs(ids, shownID: id) { [weak self] tab, context in
        let conversation = LiveConversation(
          ConversationViewState(
            header: TranscriptFixture.header, rows: TranscriptFixture.turns(400)))
        let host = TableTranscriptHost(conversation: conversation, actions: ConversationActions())
        let view = ConversationSize(content: host.makeView(in: context))
        view.measured = { [weak self] size in
          guard let self, sizes[tab.id]?.last != size else { return }
          sizes[tab.id, default: []].append(size)
        }
        return view
      }
      if let content = mount.content {
        pages.update(content, in: context)
      } else {
        mount.content = pages.makeView(in: context)
      }
    }

    func shell(in context: NativeViewContext) -> NSView {
      AppShell(
        sidebar: SidebarSamples.empty, selection: .constant(nil), searchText: .constant(""),
        actions: SidebarActions(sessions: SessionListActions())
      ) { _, context in
        self.context = context
        self.open("first")
        return self.mount
      }.makeView(in: context)
    }
  }

  /// The split view lays its detail column out at a placeholder before the column's size. A
  /// conversation built then builds rows at the placeholder's width and again at the column's.
  @Suite("A conversation in a window that opens", .serialized)
  @MainActor
  struct AppShellConversationMountTests {
    @Test("It is built at the column's size, with the rows a tab opened later builds")
    func opensAtTheColumnsSize() async throws {
      let tabs = OpenTabs()
      var opened: OffscreenWindow<NSView>?
      let windowOpening = RenderTally.recording {
        let window = transcriptScreen(
          tabs.shell(in:), width: 1200, height: 800)
        window.settle(0.5)
        opened = window
      }
      let window = try #require(opened)
      defer { window.close() }
      try await letTasksRun(window, milliseconds: 300)

      // A tab opened in the settled window is laid out once, at the column's size.
      let tabOpening = RenderTally.recording {
        tabs.open("second")
        window.settle(0.5)
      }
      let column = try #require(tabs.sizes["second"]?.last)
      #expect(tabs.sizes["second"] == [column])
      let firstSizes = tabs.sizes["first", default: []]
      #expect(firstSizes.last == column)
      #expect(firstSizes.allSatisfy { $0.width > UnmeasuredMinimum.column.width }, "\(firstSizes)")
      let screenOfRows = tabOpening["row", default: 0]
      #expect(screenOfRows > 0)
      #expect(windowOpening["row", default: 0] <= screenOfRows)
    }
  }
#endif
