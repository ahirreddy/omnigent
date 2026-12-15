#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents

  extension MacSidebarNavigationTests {
    @Test(
      "Narrow headings preserve their titles and move secondary actions into the menu",
      arguments: [false, true])
    func headingWidths(rightToLeft: Bool) throws {
      _ = NSApplication.shared
      let cell = MacSidebarHeadingCell(frame: .zero)
      var environment = NativeViewContext()
      environment.layoutDirection = rightToLeft ? .rightToLeft : .leftToRight
      var selected = false
      var source = MacSidebarHeadingSource(title: "Sessions", expansion: .constant(true))
      source.controls = [
        .init(id: "new", title: "New session", symbol: "plus", press: {}),
        .init(
          id: "select", title: "Select sessions", symbol: "checklist", press: { selected = true }),
        .init(
          id: "display", title: "Display", symbol: "line.3.horizontal.decrease",
          menu: { _ in
            NSMenu.sidebarMenu("Display")
          }),
      ]
      cell.show(source, environment: environment, fontSize: 12)
      let title = try #require(cell.subviews.compactMap { $0 as? NSTextField }.first)
      func buttons(at width: CGFloat) -> [MacSidebarHeadingButton] {
        cell.setFrameSize(NSSize(width: width, height: 28))
        cell.layoutSubtreeIfNeeded()
        return (cell.accessibilityChildren() as? [MacSidebarHeadingButton]) ?? []
      }
      let narrow = buttons(at: 143)
      #expect(
        narrow.map { $0.accessibilityIdentifier() } == [
          "sidebar-more-Sessions", "sidebar-disclosure-Sessions",
        ])
      #expect(title.frame.width >= ceil(title.intrinsicContentSize.width) + 4)
      let more = try #require(narrow.first)
      #expect(
        rightToLeft ? more.frame.maxX <= title.frame.minX : title.frame.maxX <= more.frame.minX)
      let menu = try #require(more.menu(for: NSEvent()))
      #expect(menu.items.map(\.title) == ["New session", "Select sessions", "Display"])
      #expect(menu.items.last?.submenu?.title == "Display")
      try runItem("Select sessions", in: menu)
      #expect(selected)
      #expect(
        buttons(at: 185).map { $0.accessibilityIdentifier() } == [
          "new", "sidebar-more-Sessions", "sidebar-disclosure-Sessions",
        ])
      #expect(
        buttons(at: 320).map { $0.accessibilityIdentifier() } == [
          "new", "select", "display", "sidebar-disclosure-Sessions",
        ])
      #expect(more.isHidden)
      #expect(buttons(at: 143).first === more)
    }
  }
#endif
