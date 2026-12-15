#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  @MainActor
  @Suite("Mobile sidebar section headings")
  struct MobileSidebarHeadingTests {
    @Test(
      "Compact headings put controls in an overflow menu and restore the same buttons",
      arguments: [false, true])
    func responsiveControls(rtl: Bool) throws {
      let cell = MobileSidebarHeadingCell(style: .default, reuseIdentifier: nil)
      var expanded = true
      let expansion = NativeValue(get: { expanded }, set: { expanded = $0 })
      var selection = 0
      var source = SidebarHeadingSource(title: "Sessions", expansion: expansion)
      source.controls = [
        .init(id: "new", title: "New session", symbol: "plus", press: {}),
        .init(
          id: "select", title: "Select sessions", symbol: "checklist", press: { selection += 1 }),
        .init(
          id: "display", title: "Display", symbol: "ellipsis",
          menu: { DisplayMenu(options: .init(), set: { _ in }).sectionMenu(locale: $0) }),
      ]
      var values = NativeViewContext()
      values.layoutDirection = rtl ? .rightToLeft : .leftToRight
      cell.show(source, account: nil, environment: values)
      let line = try #require(cell.contentView.subviews.first as? UIStackView)
      func layout(_ width: CGFloat) {
        cell.frame = CGRect(x: 0, y: 0, width: width, height: 52)
        cell.layoutIfNeeded()
      }
      func button(_ id: String) throws -> UIButton {
        try #require(
          (line.arrangedSubviews + cell.actions.arrangedSubviews).first {
            $0.accessibilityIdentifier == id
          } as? UIButton)
      }
      layout(400)
      let title = try button("sidebar-disclosure-Sessions")
      let select = try button("select")
      #expect(!select.isHidden && title.accessibilityTraits.contains(.header))
      #expect(
        rtl
          ? title.frame.minX >= cell.actions.frame.maxX
          : title.frame.maxX <= cell.actions.frame.minX)
      title.sendActions(for: .primaryActionTriggered)
      #expect(!expanded)
      layout(140)
      let more = try button("sidebar-more-Sessions")
      #expect(select.isHidden && !more.isHidden && more.showsMenuAsPrimaryAction)
      let items = cell.actions.menuItems(for: "sidebar-more-Sessions")
      #expect(items.map(\.title) == ["New session", "Select sessions", "Display"])
      more.sendAction(try #require(items[1] as? UIAction))
      #expect(selection == 1)
      layout(460)
      #expect(try button("select") === select && !select.isHidden && more.isHidden)
    }

    @Test("Native choices retain filters and saved views and reject actions after account changes")
    func displayMenu() throws {
      var state = SidebarSamples.empty
      state.showsSharedScope = false
      state.savedViews = [
        .init(id: "saved", name: "My view", display: state.display, filters: .init())
      ]
      var chosen: SessionDisplayOptions?
      var applied: [String] = []
      var actions = SidebarActions(sessions: .init())
      actions.savedViews = .init(
        choose: { _ in }, save: {}, apply: { applied.append($0) }, delete: { _ in })
      var source = SidebarHeadingSource(title: "Sessions", expansion: .constant(true))
      source.controls = [
        .init(
          id: "display", title: "Display", symbol: "ellipsis",
          menu: { locale in
            DisplayMenu(state: state, actions: actions, set: { chosen = $0 }).sectionMenu(
              locale: locale)
          })
      ]
      let cell = MobileSidebarHeadingCell(style: .default, reuseIdentifier: nil)
      cell.show(source, account: "first", environment: .init())
      let menus = cell.actions.menuItems(for: "display").compactMap { $0 as? UIMenu }
      func menu(_ name: String) throws -> UIMenu { try #require(menus.first { $0.title == name }) }
      let button = UIButton()
      let grouping = try menu("Grouping")
      let action = try #require(grouping.children.first { $0.title == "Status" } as? UIAction)
      button.sendAction(action)
      #expect(chosen?.groupBy == .status)
      #expect(try !menu("Display").children.contains { $0.title == SessionShowScope.shared.title })
      let clear = try #require(try menu("Filters").children.last as? UIAction)
      #expect(clear.attributes.contains(.disabled))
      let apply = try #require(try menu("Saved Views").children.first as? UIAction)
      button.sendAction(apply)
      cell.show(source, account: "second", environment: .init())
      button.sendAction(apply)
      #expect(applied == ["saved"])
    }

    @Test("Phone navigation keeps its controls and calls only the current page's actions")
    func phoneHeader() throws {
      var state = SidebarSamples.empty
      state.projects = [.init(id: "folder", name: "Work", sessionIds: [])]
      var actions = SidebarActions(sessions: .init())
      actions.createProject = { _, _, _ in }
      var events: [String] = []
      let header = MobilePhoneSidebarHeaderView()
      func show(_ page: PhoneSidebarSection, rtl: Bool = false) {
        var environment = NativeViewContext()
        environment.layoutDirection = rtl ? .rightToLeft : .leftToRight
        let sidebar = SidebarView(
          state: state, selection: .constant(nil), searchText: .constant(""), actions: actions
        ).phoneNavigation(.constant(page), close: { events.append("close \(page)") })
        header.show(
          .init(sidebar: sidebar, page: page, back: { events.append("back \(page)") }),
          environment: environment)
        header.frame.size = header.size(width: 320)
        header.layoutIfNeeded()
      }
      func button(_ id: String) throws -> UIButton {
        try #require(header.subviews.first { $0.accessibilityIdentifier == id } as? UIButton)
      }
      show(.home)
      let back = try button("phone-sidebar-back")
      let close = try button("phone-sidebar-close")
      let home = try #require(header.subviews.first { $0 is MobileSidebarHeaderView })
      #expect(back.isHidden && !home.isHidden && home.frame.maxX < close.frame.minX)
      show(.projects)
      let tools = try #require(
        header.subviews.compactMap { $0 as? MobileSidebarHeadingActions }.first)
      let ids = tools.arrangedSubviews.filter { !$0.isHidden }.compactMap(\.accessibilityIdentifier)
      #expect(ids == ["sidebar-new-project", "project-list-actions"])
      #expect(!back.isHidden && home.isHidden && tools.frame.maxX <= close.frame.minX)
      back.sendActions(for: .primaryActionTriggered)
      show(.allSessions, rtl: true)
      #expect(try button("phone-sidebar-back") === back && tools.isHidden)
      #expect(close.frame.maxX <= back.frame.minX)
      close.sendActions(for: .primaryActionTriggered)
      back.sendActions(for: .primaryActionTriggered)
      #expect(events == ["back projects", "close allSessions", "back allSessions"])
    }

    @Test("A collapsed section exposes the hidden activity until the cell is reused")
    func hiddenMarker() async throws {
      let controller = UIViewController()
      let cell = MobileSidebarHeadingCell(style: .default, reuseIdentifier: nil)
      cell.frame = CGRect(x: 0, y: 0, width: 330, height: 52)
      controller.view.addSubview(cell)
      let window = try InProcessWindow(controller: controller, width: 330, height: 130)
      defer { window.close() }
      var session = SessionSummary(id: "one", title: "One", updatedAt: 1)
      session.attention = .needsYou
      var source = SidebarHeadingSource(title: "Pinned", expansion: .constant(false))
      source.marker = .init(
        sessions: [session], state: .init(list: .init(sessions: [session])), live: nil)
      cell.show(source, account: nil, environment: .init())
      await window.settle()
      let badge = try #require(window.views(MobileProjectActivityButton.self).first)
      #expect(!badge.isHidden && badge.accessibilityLabel == "Needs you")
      cell.show(
        .init(title: "Grids", expansion: .constant(false)), account: nil, environment: .init())
      #expect(badge.isHidden)
    }

    @Test("Only the originating account and section accept a delayed sidebar drop")
    func dropIdentity() {
      var received: [SidebarDragItem] = []
      var source = SidebarHeadingSource(title: "Pinned", expansion: .constant(false))
      source.drop = {
        received.append($0)
        return true
      }
      let cell = MobileSidebarHeadingCell(style: .default, reuseIdentifier: nil)
      cell.show(source, account: "first", environment: .init())
      let item = SidebarDragItem.session("one")
      cell.accept("external", title: "Pinned", account: "first")
      cell.accept(item.payload, title: "Sessions", account: "first")
      cell.accept(item.payload, title: "Pinned", account: "other")
      cell.accept(item.payload, title: "Pinned", account: "first")
      cell.prepareForReuse()
      cell.accept(item.payload, title: "Pinned", account: "first")
      #expect(received == [item])
    }
  }
#endif
