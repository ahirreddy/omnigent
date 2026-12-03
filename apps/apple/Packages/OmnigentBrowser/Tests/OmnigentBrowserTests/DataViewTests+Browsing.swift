#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
  import Testing

  @testable import OmnigentBrowser

  extension DataViewTests {
    @Test("settings choose a search engine, a custom template and the bookmarks bar")
    func settings() async throws {
      let fixture = try TabFixture()
      let settings = fixture.environment.settings
      let screen = OffscreenWindow(
        Form { BrowserSettingsView(environment: fixture.environment) }, width: 520, height: 360)
      defer { screen.close() }
      await screen.catchUp()

      let popup = try #require(screen.allViews.compactMap { $0 as? NSPopUpButton }.first)
      let menu = try #require(popup.menu)
      menu.delegate?.menuNeedsUpdate?(menu)
      #expect(menu.items.map(\.title) == BrowserSearchEngine.builtIn.map(\.name) + ["Custom"])
      popup.selectItem(withTitle: "Custom")
      #expect(popup.sendAction(popup.action, to: popup.target))
      await screen.catchUp()
      #expect(settings.searchEngineID == "custom")
      let warning = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first {
          $0.stringValue.hasPrefix("Use an http(s) URL")
        })
      #expect(!warning.isHiddenOrHasHiddenAncestor)

      let field = try #require(screen.fields.first)
      #expect(field.cell?.accessibilityIdentifier() == "settings.browser.searchTemplate")
      try screen.focusField()
      try screen.type("https://s.example/?q=%s")
      await screen.catchUp()
      #expect(settings.customSearchTemplate == "https://s.example/?q=%s")
      #expect(warning.isHiddenOrHasHiddenAncestor)

      let editor = try #require(screen.window.firstResponder as? NSTextView)
      let selected = NSRange(location: 3, length: 5)
      editor.setSelectedRange(selected)
      settings.agentDevTools.toggle()
      await screen.catchUp()
      #expect(screen.window.firstResponder === editor)
      #expect(editor.selectedRange() == selected)
      try verifySwitches(in: screen, settings: settings)

      try screen.clickDrawnButton(at: 0)
      await screen.letSheetSettle()
      #expect(screen.hasSheet)
      #expect(screen.nothingOnScreen)
    }
    @Test(
      "search reveals the engine in a narrow right-to-left form and repeated edits keep its focus")
    func settingsReveal() async throws {
      let fixture = try TabFixture()
      let request = SettingsRowRequest(anchor: "settings.browser.searchEngine")
      let screen = OffscreenWindow(
        Form {
          Text("Other settings").frame(height: 680)
          BrowserSettingsView(environment: fixture.environment)
        }.formStyle(.grouped)
          .modifier(
            SettingsRowScroller(
              request: .constant(request), markStyle: AnyShapeStyle(Color.accentColor))
          )
          .environment(\.layoutDirection, .rightToLeft),
        width: 375, height: 270)
      defer { screen.close() }
      await screen.catchUp()
      let popup = try #require(screen.allViews.compactMap { $0 as? NSPopUpButton }.first)
      let cell = try #require(popup.cell)
      #expect(cell.accessibilityIdentifier() == "settings.browser.searchEngine")
      #expect(cell.accessibilityLabel() == "Search engine")
      #expect(popup.accessibilityLabel() == "Search engine")
      #expect(screen.window.firstResponder === popup)
      #expect(!popup.visibleRect.isEmpty)
      let row = try #require(unsafe popup.superview)
      #expect(popup.frame.midX < row.bounds.midX)
      fixture.environment.settings.showsBookmarksBar.toggle()
      await screen.catchUp()
      #expect(screen.window.firstResponder === popup)
    }
    private func verifySwitches<Content: View>(
      in screen: OffscreenWindow<Content>, settings: BrowserSettings
    ) throws {
      for (identifier, preference) in [
        ("bookmarksBar", \.showsBookmarksBar), ("agentDevTools", \.agentDevTools),
        ("advancedAgentTools", \BrowserSettings.advancedAgentTools),
      ] {
        let toggle = try #require(
          screen.allViews.compactMap { $0 as? NSSwitch }.first {
            $0.accessibilityIdentifier() == "settings.browser." + identifier
          })
        let before = settings[keyPath: preference]
        #expect(toggle.accessibilityLabel()?.isEmpty == false)
        if identifier == "agentDevTools" {
          _ = toggle.accessibilityPerformPress()
          let row = try #require(unsafe toggle.superview)
          let detail = try #require(toggle.accessibilityHelp())
          let title = try #require(toggle.accessibilityLabel())
          let label = NSMutableAttributedString(
            string: title + "\n",
            attributes: [
              .font: NSFont.preferredFont(forTextStyle: .body)
            ])
          label.append(
            NSAttributedString(
              string: detail,
              attributes: [
                .font: NSFont.preferredFont(forTextStyle: .subheadline)
              ]))
          let space = CGSize(
            width: row.bounds.width - toggle.frame.width - 10,
            height: .greatestFiniteMagnitude)
          let required = label.boundingRect(
            with: space, options: [.usesLineFragmentOrigin, .usesFontLeading])
          #expect(row.bounds.height >= ceil(required.height))
        } else {
          try screen.click(toggle)
        }
        #expect(settings[keyPath: preference] != before)
      }

    }
  }
#endif
