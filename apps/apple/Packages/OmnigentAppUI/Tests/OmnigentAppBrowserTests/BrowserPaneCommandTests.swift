#if os(macOS)
  import OmnigentUIComponents
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentAppBrowser
  @testable import OmnigentBrowser

  @MainActor
  private final class BrowserCommands {
    var tab: BrowserTabModel?
    var sheet: Binding<BrowserTabSheet?>?
  }

  private struct BrowserMenuProbe: View {
    let commands: BrowserCommands
    @FocusedValue(\.browserTab) private var tab
    @FocusedValue(\.browserTabSheet) private var sheet

    var body: some View {
      commands.tab = tab
      commands.sheet = sheet
      return Color.clear.frame(width: 1, height: 1)
    }
  }

  @MainActor @Observable
  private final class PaneSelection {
    var pane = 0
    var hidden: Int?
  }

  @MainActor
  struct BrowserPaneCommandTests {
    @Test(
      "Browser commands and sheets follow the visible selected pane while both pages stay mounted")
    func followsPane() async throws {
      let fixture = try BrowserTabHostTests.Fixture()
      defer { fixture.removeDefaults() }
      let host = fixture.host
      let pages = [host.makePage(url: nil), host.makePage(url: nil)]
      let first = try #require(host.models[pages[0].id])
      let second = try #require(host.models[pages[1].id])
      let selection = PaneSelection()
      let commands = BrowserCommands()
      let screen = OffscreenWindow(
        HStack {
          ForEach(pages.indices, id: \.self) { index in
            host.content(for: pages[index].id, restoring: pages[index].state, navigation: nil) {}
              .environment(\.isActiveTabPane, selection.pane == index)
              .environment(\.isTabContentHidden, selection.hidden == index)
          }
          TextField("Chat", text: .constant(""))
          BrowserMenuProbe(commands: commands)
        }, width: 1000, height: 450)
      defer { screen.close() }

      #expect(await screen.waitUntil { commands.tab === first && commands.sheet != nil })
      let firstPage = try #require(first.tab)
      let secondPage = try #require(second.tab)
      selection.pane = 1
      #expect(await screen.waitUntil { commands.tab === second && commands.sheet != nil })
      commands.tab?.toggleMute()
      #expect(second.isMuted)
      #expect(!first.isMuted)

      selection.pane = 2
      #expect(await screen.waitUntil { commands.tab == nil && commands.sheet == nil })
      selection.hidden = 0
      selection.pane = 0
      await screen.settleTasks()
      #expect(commands.tab == nil && commands.sheet == nil)
      selection.hidden = nil
      #expect(await screen.waitUntil { commands.tab === first && commands.sheet != nil })
      #expect(first.tab === firstPage)
      #expect(second.tab === secondPage)
    }
  }
#endif
