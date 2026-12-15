import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@Suite("The tab strip reads the selected chat's status line itself")
@MainActor
struct TabStatusDetailsTests {
  final class Owner {}

  @Test("Readers with the same owner are equal, so the strip does not redraw for a new one")
  func equalByOwner() {
    let owner = Owner()
    let first = TabStatusDetails(owner: owner) { _ in "one" }
    let second = TabStatusDetails(owner: owner) { _ in "two" }
    #expect(first == second)
    #expect(first != TabStatusDetails(owner: Owner()) { _ in nil })
    #expect(second.detail(of: "tab") == "two")
  }

  @Test("Only the visible chat publishes a toolbar when two mounted tabs exchange focus")
  func toolbarFollowsShownChat() throws {
    struct Tab: Identifiable { let id: String }
    let tabs = [Tab(id: "first"), Tab(id: "second")]
    var context = NativeViewContext()
    var published = [String]()
    context.publishConversationToolbar = { published.append($0?.state.header.id ?? "none") }
    func configuration(_ selected: String) -> KeptAliveTabs<Tab> {
      KeptAliveTabs(
        tabs, shownID: selected,
        updateContent: { view, tab, nested in
          (view as? SessionChromeView)?.update(Self.chrome(tab.id), in: nested)
        },
        content: { tab, nested in
          let chrome = SessionChromeView(content: NativeView())
          chrome.update(Self.chrome(tab.id), in: nested)
          return chrome
        })
    }
    let model = configuration("first")
    let host = try #require(model.makeView(in: context) as? NativeLayoutView)
    host.frame = CGRect(x: 0, y: 0, width: 880, height: 600)
    host.arrange(in: host.bounds)
    #expect(published == ["first"])
    configuration("second").update(host, in: context)
    #expect(published == ["first", "second"])
  }

  @Test("The scene passes the selected tab’s toolbar as a single reference")
  func toolbarFitsInOneReference() {
    #expect(MemoryLayout<ConversationToolbarItems?>.size == MemoryLayout<AnyObject?>.size)
  }

  private static func chrome(_ id: String) -> SessionChrome {
    SessionChrome(
      state: ConversationViewState(header: SessionHeader(id: id, title: id)),
      extras: ConversationExtras(), actions: ConversationActions(), mode: .constant(.chat),
      showsInspector: .constant(false), inspectorTab: .constant(.files), fork: .constant(nil))
  }
}
