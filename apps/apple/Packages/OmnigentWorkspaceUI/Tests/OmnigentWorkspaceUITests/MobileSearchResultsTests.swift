#if os(iOS)
  import OmnigentViewTesting
  import Testing
  import UIKit
  @testable import OmnigentWorkspaceUI

  @MainActor
  @Suite("Mobile workspace search results", .serialized)
  struct MobileSearchResultsTests {
    private let source = SampleWorkspaceDataSource()

    private func results(prefix: String) -> ContentSearchResult {
      ContentSearchResult(
        files: (0..<8).map { section in
          let path = "\(prefix)/folder-\(section)/file.swift"
          return ContentSearchFile(
            path: path,
            matches: (1...16).map { line in
              ContentMatch(
                path: path, line: UInt64(line), column: 4, text: "🧭 needle \(line)",
                match: TextRange(start: 3, end: 9))
            })
        })
    }

    private func checkHighlight(_ cell: MobileSearchMatchCell, rtl: Bool) throws {
      #expect(cell.effectiveUserInterfaceLayoutDirection == (rtl ? .rightToLeft : .leftToRight))
      #expect((cell.preview.frame.minX < 15) == rtl)
      #expect(cell.accessibilityTraits.contains(.button))
      #expect(cell.accessibilityLabel == "Line 9: 🧭 needle 9")
      let preview = try #require(cell.preview.attributedText)
      var range = NSRange()
      let background = unsafe preview.attribute(.backgroundColor, at: 3, effectiveRange: &range)
      #expect(background != nil)
      #expect(range == NSRange(location: 3, length: 6))
    }

    private func checkMatchMenu(_ table: UITableView, at target: IndexPath, path: String) throws {
      let controller = try #require(table.delegate as? MobileSearchController)
      let config = try #require(
        controller.tableView(table, contextMenuConfigurationForRowAt: target, point: .zero))
      #expect(config.identifier as? String == path)
    }

    private func checkHeader(_ header: MobileSearchFileHeader, path: String) throws
      -> UIContextMenuInteraction
    {
      #expect(header.accessibilityLabel == path)
      #expect(header.accessibilityTraits.contains(.header))
      let interaction = try #require(
        header.interactions.compactMap { $0 as? UIContextMenuInteraction }.first)
      #expect(
        header.contextMenuInteraction(interaction, configurationForMenuAtLocation: .zero)?
          .identifier as? String == path)
      return interaction
    }

    private func mentionAction(_ element: UIView) throws -> UIAccessibilityCustomAction {
      try #require(element.accessibilityCustomActions?.first { $0.name == "Mention in Message" })
    }

    @Test("A directory's leading command is available to both path menus and VoiceOver")
    func directoryCommand() throws {
      var chosen = false
      let menu = PathMenu(
        path: "src", source: source, actions: .none, isFile: false,
        leadingCommands: [.init(title: "Show Folder as Tree Root") { chosen = true }])
      #expect(menu.commandGroups.first?.map(\.title) == ["Show Folder as Tree Root"])
      let accessible = try #require(menu.mobileAccessibilityActions.first)
      #expect(accessible.name == "Show Folder as Tree Root")
      #expect(accessible.actionHandler?(accessible) == true)
      #expect(chosen)
    }

    @Test(
      "A match keeps its Unicode highlight and file actions when reused", arguments: [393, 930])
    func reuse(width: Int) async throws {
      let first = results(prefix: "first")
      let next = results(prefix: "updated")
      let model = ContentSearchModel(source: source)
      model.restore(first)
      var opened: [ContentMatch] = []
      var mentions: [String] = []
      let view = ContentSearchPanel(
        model: model, source: source, actions: WorkspaceActions(mention: { mentions.append($0) }),
        onOpen: { opened.append($0) }
      ).makeView()
      view.semanticContentAttribute = width > 600 ? .forceRightToLeft : .forceLeftToRight
      let screen = try InProcessWindow(
        view: view, width: CGFloat(width), height: 450,
        horizontalSizeClass: width < 600 ? .compact : .regular)
      defer { screen.close() }
      await screen.settle()
      let table = try #require(screen.views(UITableView.self).first)
      let target = IndexPath(row: 8, section: 7)
      let match = first.files[target.section].matches[target.row]
      model.selection = match.id
      await screen.settle()
      let cell = try #require(table.cellForRow(at: target) as? MobileSearchMatchCell)
      try checkHighlight(cell, rtl: width > 600)
      #expect(cell.accessibilityActivate())
      #expect(opened == [match])
      try checkMatchMenu(table, at: target, path: match.path)
      let header = try #require(
        table.headerView(forSection: target.section) as? MobileSearchFileHeader)
      let interaction = try checkHeader(header, path: match.path)
      let originalMention = try mentionAction(cell)
      let offset = table.contentOffset
      model.restore(next)
      let replacement = next.files[target.section].matches[target.row]
      model.selection = replacement.id
      await screen.settle()
      #expect(table.cellForRow(at: target) === cell)
      #expect(table.contentOffset == offset)
      #expect(cell.accessibilityActivate())
      #expect(opened == [match, replacement])
      #expect(
        header.contextMenuInteraction(interaction, configurationForMenuAtLocation: .zero)?
          .identifier as? String == replacement.path)
      let mention = try mentionAction(header)
      #expect(originalMention.actionHandler?(originalMention) == true)
      #expect(mention.actionHandler?(mention) == true)
      #expect(mentions == [match.path, replacement.path])
    }

    @Test("External selection respects query focus, arrows cross sections and Return opens once")
    func navigation() async throws {
      let data = results(prefix: "project")
      let model = ContentSearchModel(source: source)
      model.restore(data)
      var opened: [ContentMatch] = []
      let view = ContentSearchPanel(
        model: model, source: source, actions: .none, onOpen: { opened.append($0) }
      ).makeView()
      let screen = try InProcessWindow(view: view)
      defer { screen.close() }
      await screen.settle()
      let table = try #require(screen.views(UITableView.self).first)
      let controller = try #require(table.delegate as? MobileSearchController)
      let initial = try #require(table.indexPathForSelectedRow)
      #expect(initial == IndexPath(row: 0, section: 0))
      #expect(table.indexPathsForVisibleRows?.contains(initial) == true)
      let query = try #require(screen.views(UITextField.self).first)
      #expect(query.becomeFirstResponder())
      model.selection = data.files[2].matches[15].id
      await screen.settle()
      #expect(query.isFirstResponder)
      let selected = IndexPath(row: 15, section: 2)
      #expect(table.indexPathForSelectedRow == selected)
      let cell = try #require(table.cellForRow(at: selected))
      #expect(cell.accessibilityTraits.contains(.selected))
      #expect(controller.becomeFirstResponder())
      await screen.settle()
      #expect(controller.isFirstResponder)
      func press(_ input: String) throws {
        let command = try #require(controller.keyCommands.first { $0.input == input })
        let action = try #require(command.action)
        #expect(UIApplication.shared.sendAction(action, to: nil, from: command, for: nil))
      }
      try press(UIKeyCommand.inputDownArrow)
      #expect(model.selection == data.files[3].matches[0].id)
      try press(UIKeyCommand.inputUpArrow)
      #expect(opened.isEmpty)
      try press("\r")
      #expect(opened == [data.files[2].matches[15]])
      let tapped = IndexPath(row: 3, section: 2)
      controller.tableView(table, didSelectRowAt: tapped)
      #expect(model.selection == data.files[2].matches[3].id)
      #expect(opened.last == data.files[2].matches[3])
    }
  }
#endif
