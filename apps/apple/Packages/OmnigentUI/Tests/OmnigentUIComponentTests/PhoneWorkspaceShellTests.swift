#if os(iOS)
  import Observation
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  @MainActor
  @Suite("Workspace navigation across phone displays", .serialized)
  struct PhoneWorkspaceShellTests {
    @MainActor @Observable final class Display {
      var posture: HingePosture = .closed
      var size = CGSize(width: 375, height: 680)
      let toggle = SidebarToggle()
    }

    private struct DraftField: UIViewRepresentable {
      func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.accessibilityIdentifier = "workspace-draft"
        return field
      }

      func updateUIView(_ field: UITextField, context: Context) {}

      func sizeThatFits(
        _ proposal: ProposedViewSize, uiView: UITextField, context: Context
      ) -> CGSize? {
        proposal.width.map { CGSize(width: $0, height: 44) }
      }
    }

    private struct Workspace: View {
      let display: Display

      var body: some View {
        AppShell(
          sidebar: SidebarSamples.empty, selection: .constant(.session("example")),
          searchText: .constant(""), actions: SidebarActions(sessions: SessionListActions())
        ) { _ in
          DraftField()
        }
        .environment(\.sidebarToggle, display.toggle)
        .environment(\.hingePosture, display.posture)
        .transaction { $0.disablesAnimations = true }
        .frame(width: display.size.width, height: display.size.height)
      }
    }

    @MainActor @Observable final class RestoredChats {
      let tabs = ["first", "second"].map { TabItemState(id: $0, kind: .chat, title: $0) }
      var selected = "second"
    }

    private struct ChatWorkspace: View {
      let chats: RestoredChats

      var body: some View {
        AppShell(
          sidebar: SidebarSamples.empty, selection: .constant(.session(chats.selected)),
          searchText: .constant(""), actions: SidebarActions(sessions: SessionListActions()),
          tabs: (TabsState(tabs: chats.tabs, selectedID: chats.selected), TabActions())
        ) { _ in
          KeptAliveTabs(chats.tabs, shownID: chats.selected) { tab in
            ConversationScreen(
              state: ConversationViewState(header: SessionHeader(id: tab.id, title: tab.title)),
              composer: ComposerViewState(), draft: ComposerDraft(.constant(tab.title)),
              showsInspector: .constant(false), mode: .constant(.chat),
              actions: ConversationActions(), composerActions: ComposerActions(send: {})
            ) { EmptyView() }
          }
        }
        .environment(\.hingePosture, .fullyOpen)
      }
    }

    @Test("Restoring the workspace mounts the selected chat and can switch to another draft")
    func restoredChatEditors() async throws {
      let chats = RestoredChats()
      let window = try InProcessWindow(ChatWorkspace(chats: chats), width: 669, height: 951)
      defer { window.close() }
      window.window.windowScene = try #require(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      window.window.makeKeyAndVisible()
      for id in ["second", "first", "second"] {
        chats.selected = id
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
      arguments: [LayoutDirection.leftToRight, .rightToLeft])
    func draftSurvivesLayoutChanges(direction: LayoutDirection) async throws {
      let display = Display()
      let window = try InProcessWindow(
        Workspace(display: display).environment(\.layoutDirection, direction),
        width: 960, height: 960)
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
