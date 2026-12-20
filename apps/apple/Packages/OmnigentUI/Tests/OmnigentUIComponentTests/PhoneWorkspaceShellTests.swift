#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  @MainActor
  @Suite("Workspace navigation across phone displays", .serialized)
  struct PhoneWorkspaceShellTests {
    @Test("Opening the keyboard on a portrait Duo keeps its horizontal header")
    func keyboardLeavesOrientationAlone() {
      let display = UIView(frame: CGRect(x: 0, y: 0, width: 669, height: 951))
      let panes = WorkspaceColumns(columns: ShellColumns(.all))
      display.addSubview(panes)
      var context = NativeViewContext()
      context.hingePosture = .fullyOpen
      panes.frame = CGRect(x: 0, y: 0, width: 669, height: 510)
      panes.prepare(in: context)
      #expect(!panes.detailContext(context).usesVerticalSessionToolbar)
      display.frame.size = CGSize(width: 951, height: 669)
      panes.frame.size = CGSize(width: 951, height: 390)
      panes.prepare(in: context)
      #expect(panes.detailContext(context).usesVerticalSessionToolbar)
      context.hingePosture = .closed
      panes.frame.size = CGSize(width: 466, height: 236)
      panes.prepare(in: context)
      #expect(!panes.detailContext(context).usesVerticalSessionToolbar)
      #expect(panes.detailContext(context).usesCompactHeightComposer)
      panes.frame.size.height = 432
      panes.prepare(in: context)
      #expect(!panes.detailContext(context).usesCompactHeightComposer)
    }

    @Test("A pending request shares the short input row without covering the draft")
    func reviewSharesComposer() {
      let review = UILabel()
      review.text = "Review"
      let dock = NativeSlot(content: review)
      let composer = NativeSlot(content: UITextField())
      let row = MobileConversationInput(dock: dock, composer: composer)
      let rect = CGRect(x: 0, y: 0, width: 568, height: 60)
      row.inline = true
      for direction in [UISemanticContentAttribute.forceLeftToRight, .forceRightToLeft] {
        row.semanticContentAttribute = direction
        row.arrange(in: rect)
        #expect(dock.frame.width >= 44)
        #expect(composer.frame.width >= rect.width * 2 / 3)
        #expect(dock.frame.union(composer.frame) == rect)
        #expect(dock.frame.width + composer.frame.width == rect.width)
        #expect((dock.frame.minX == 0) == (direction == .forceLeftToRight))
      }
      row.inline = false
      row.arrange(in: rect)
      #expect(dock.frame.width == rect.width)
      #expect(composer.frame.width == rect.width)
      #expect(composer.frame.minY == dock.frame.maxY)
    }

    private final class Display: NativeLayoutView {
      let toggle = SidebarToggle()
      var posture = HingePosture.closed { didSet { show() } }
      var size = CGSize(width: 375, height: 680) { didSet { requestLayout() } }
      private let direction: InterfaceDirection
      private let workspace = NativeSlot(frame: .zero)

      init(_ direction: InterfaceDirection) {
        self.direction = direction
        super.init(frame: .zero)
        addSubview(workspace)
        show()
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { nil }

      private func show() {
        let input = AppShell(
          sidebar: SidebarSamples.empty, selection: .constant(.session("example")),
          searchText: .constant(""), actions: SidebarActions(sessions: SessionListActions())
        ) { _, _ in
          let field = UITextField()
          field.accessibilityIdentifier = "workspace-draft"
          return field
        }
        var context = NativeViewContext(view: self)
        context.sidebarToggle = toggle
        context.layoutDirection = direction
        context.hingePosture = posture
        if let current = workspace.content {
          input.update(current, in: context)
        } else {
          workspace.content = input.makeView(in: context)
        }
      }

      override func arrange(in rect: CGRect) {
        workspace.place(in: CGRect(origin: .zero, size: size))
      }
    }

    private func chatWorkspace(_ id: String) -> AppShell {
      let tabs = ["first", "second"].map { TabItemState(id: $0, kind: .chat, title: $0) }
      let pages = KeptAliveTabs(tabs, shownID: id) { tab, context in
        ConversationScreen(
          state: ConversationViewState(header: SessionHeader(id: tab.id, title: tab.title)),
          composer: ComposerViewState(), draft: ComposerDraft(.constant(tab.title)),
          showsInspector: .constant(false), mode: .constant(.chat),
          actions: ConversationActions(), composerActions: ComposerActions(send: {})
        ) { _ in UIView() }.makeView(in: context)
      }
      return AppShell(
        sidebar: SidebarSamples.empty, selection: .constant(.session(id)),
        searchText: .constant(""), actions: SidebarActions(sessions: SessionListActions()),
        tabs: (TabsState(tabs: tabs, selectedID: id), TabActions()),
        updateDetail: { view, _, context in pages.update(view, in: context) },
        detail: { _, context in pages.makeView(in: context) })
    }

    @Test("Restoring the workspace mounts the selected chat and can switch to another draft")
    func restoredChatEditors() async throws {
      var context = NativeViewContext()
      context.hingePosture = .fullyOpen
      let workspace = chatWorkspace("second").makeView(in: context)
      let window = try InProcessWindow(view: workspace, width: 669, height: 951)
      defer { window.close() }
      window.window.windowScene = try #require(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      window.window.makeKeyAndVisible()
      for id in ["second", "first", "second"] {
        chatWorkspace(id).update(workspace, in: context)
        await window.settle(.milliseconds(350))
        let editor = try #require(
          window.views(UITextView.self).first {
            $0.accessibilityIdentifier == "composer-input" && $0.text == id
          })
        let center = editor.convert(
          CGPoint(x: editor.bounds.midX, y: editor.bounds.midY), to: window.window)
        let target = window.window.hitTest(center, with: nil)
        #expect(target?.isDescendant(of: editor) == true)
      }
    }

    @Test(
      "The native draft survives folded, portrait, and landscape workspace layouts",
      arguments: [InterfaceDirection.leftToRight, .rightToLeft])
    func draftSurvivesLayoutChanges(direction: InterfaceDirection) async throws {
      let display = Display(direction)
      let window = try InProcessWindow(view: display, width: 960, height: 960)
      defer { window.close() }
      window.window.windowScene = try #require(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      window.window.makeKeyAndVisible()
      await window.settle()
      let draft = try #require(
        window.views(UITextField.self).first { $0.accessibilityIdentifier == "workspace-draft" })
      let backdrop = try #require(window.views(PhoneSidebarBackdrop.Button.self).first)
      #expect(!backdrop.isEnabled && !backdrop.isAccessibilityElement)
      #expect(draft.becomeFirstResponder())
      await window.settle(.milliseconds(350))
      draft.text = "Unsent draft"
      let foldedWidth = draft.bounds.width
      let foldedOrigin = draft.convert(draft.bounds, to: window.window).minX
      display.toggle()
      await window.settle(.milliseconds(350))
      let revealedOrigin = draft.convert(draft.bounds, to: window.window).minX
      let travel = revealedOrigin - foldedOrigin
      #expect((direction == .leftToRight ? travel : -travel) > foldedWidth / 2)
      #expect(
        backdrop.effectiveUserInterfaceLayoutDirection
          == (direction == .leftToRight ? UIUserInterfaceLayoutDirection.leftToRight : .rightToLeft)
      )
      #expect(backdrop.isAccessibilityElement && backdrop.accessibilityActivate())
      await window.settle(.milliseconds(350))

      display.posture = .fullyOpen
      display.size = CGSize(width: 669, height: 951)
      await window.settle(.milliseconds(350))
      let portraitWidth = draft.bounds.width
      #expect(portraitWidth > foldedWidth)
      display.toggle()
      await window.settle(.milliseconds(350))
      #expect(abs(draft.bounds.width - portraitWidth) < 1)
      #expect(backdrop.isEnabled)

      display.size = CGSize(width: 951, height: 669)
      await window.settle(.milliseconds(350))
      let columnsWidth = draft.bounds.width
      display.toggle()
      await window.settle(.milliseconds(350))
      #expect(draft.bounds.width - columnsWidth > 200)
      #expect(window.views(PhoneSidebarBackdrop.Button.self).first === backdrop)
      #expect(!backdrop.isAccessibilityElement && !backdrop.accessibilityActivate())
      #expect(window.views(UITextField.self).contains { $0 === draft } && draft.isFirstResponder)
      #expect(draft.text == "Unsent draft")
    }
  }
#endif
