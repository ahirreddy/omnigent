#if os(iOS)
  import OmnigentViewTesting
  import Observation
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  @Suite(.serialized)
  @MainActor
  struct MobileRewindPickerTests {
    @Observable
    fileprivate final class Model {
      var state = RewindPickerState(
        phase: .loaded,
        prompts: [
          .init(id: "recent", text: "  Fix parser tests  "),
          .init(id: "file", text: "\n"),
        ], older: .available)
      var events: [String] = []
    }

    private func picker(_ model: Model, rtl: Bool = false) -> UIView {
      ComposerTouchHost { view, environment in
        var context = environment
        context.isRightToLeft = rtl
        let picker = RewindPickerSheet(
          state: model.state,
          actions: .init(
            choose: { model.events.append($0) }, loadOlder: { model.events.append("older") },
            dismiss: { model.events.append("dismiss") }))
        if let view {
          picker.update(view, in: context)
          return view
        }
        return picker.makeView(in: context)
      }
    }

    @Test(
      "Rewind search, first match and older-page actions remain reachable on iPhone and iPad",
      arguments: [393, 930])
    func searchAndRetry(width: Int) async throws {
      let model = Model()
      let screen = try InProcessWindow(
        view: picker(model), width: CGFloat(width), height: 780,
        horizontalSizeClass: width < 600 ? .compact : .regular)
      defer { screen.close() }
      await screen.settle()
      let list = try #require(screen.views(UITableView.self).first)
      let search = try #require(screen.views(UISearchBar.self).first)
      #expect(list.numberOfRows(inSection: 0) == 2)
      #expect(try screen.element("rewind-prompt-recent").accessibilityLabel == "Fix parser tests")
      #expect(try screen.element("rewind-prompt-file").accessibilityLabel == "(attachment)")
      try await screen.activate("rewind-prompt-file")
      try await screen.activate("rewind-load-older")
      model.state.older = .loading
      await screen.settle()
      #expect(try !screen.isEnabled("rewind-load-older"))
      list.delegate?.tableView?(list, performPrimaryActionForRowAt: IndexPath(row: 0, section: 1))
      #expect(model.events == ["file", "older"])

      _ = search.searchTextField.becomeFirstResponder()
      search.searchTextField.insertText("missing")
      model.state.older = .failed("Offline")
      await screen.settle()
      #expect(screen.shows("No prompts to rewind to"))
      #expect(try screen.element("rewind-load-older").accessibilityLabel == "Offline — try again")
      #expect(search.searchTextField.isFirstResponder)
      try await screen.activate("rewind-load-older")
      search.searchTextField.selectAll(nil)
      search.searchTextField.insertText("PARSER fix")
      await screen.settle()
      #expect(list.numberOfRows(inSection: 0) == 1)
      search.searchTextField.insertText("\n")
      await screen.settle()
      #expect(model.events == ["file", "older", "older", "recent"])
    }

    @Test(
      "Search survives the initial load, and cancelling a search leaves the picker open",
      arguments: [393, 930])
    func searchPresentation(width: Int) async throws {
      let model = Model()
      model.state.phase = .loading
      let screen = try InProcessWindow(
        view: picker(model), width: CGFloat(width), height: 780,
        horizontalSizeClass: width < 600 ? .compact : .regular)
      defer { screen.close() }
      await screen.settle()
      let item = try #require(
        screen.views(UINavigationBar.self).compactMap(\.topItem).first {
          $0.searchController != nil
        })
      let controller = try #require(item.searchController)
      let field = controller.searchBar.searchTextField
      let table = try #require(screen.views(UITableView.self).first)
      let notice = try #require(table.backgroundView)
      #expect(item.title == "Rewind conversation")
      #expect(screen.shows("Loading prompts\u{2026}"))
      #expect(controller.searchBar.placeholder == "Rewind to a prompt\u{2026}")
      _ = field.becomeFirstResponder()
      await screen.settle()
      field.insertText("par")
      field.setMarkedText("ser", selectedRange: NSRange(location: 3, length: 0))
      let marked = try #require(field.markedTextRange)
      #expect(field.text(in: marked) == "ser")
      model.state.phase = .failed("Offline")
      await screen.settle()
      #expect(screen.shows("Offline"))
      #expect(table.backgroundView === notice && notice.accessibilityLabel == "Offline")
      #expect(table.numberOfSections == 0)
      model.state.phase = .loaded
      await screen.settle()
      #expect(field.isFirstResponder)
      #expect(table.backgroundView == nil)
      #expect(field.text == "parser")
      #expect(field.text(in: try #require(field.markedTextRange)) == "ser")
      field.unmarkText()
      #expect(table.numberOfRows(inSection: 0) == 1)
      #expect(screen.shows("rewind-prompt-recent"))
      controller.isActive = false
      await screen.settle(.milliseconds(400))
      #expect(!controller.isActive)
      #expect(!field.isFirstResponder)
      #expect(table.numberOfRows(inSection: 0) == 2)
      #expect(model.events.isEmpty)
      try await screen.activate("Cancel")
      #expect(model.events == ["dismiss"])
    }

    @Test("Paging keeps the parked row and reused controls open their current prompt")
    func pagingAndReuse() async throws {
      let model = Model()
      model.state.prompts = (0..<200).map { .init(id: "row-\($0)", text: "Prompt \($0)") }
      let screen = try InProcessWindow(
        view: picker(model, rtl: true))
      defer { screen.close() }
      await screen.settle()
      let table = try #require(screen.views(UITableView.self).first)
      let path = IndexPath(row: 108, section: 0)
      table.scrollToRow(at: path, at: .middle, animated: false)
      await screen.settle()
      let offset = table.contentOffset.y
      let cell = try #require(table.cellForRow(at: path))
      model.state.prompts.append(.init(id: "older", text: "Last"))
      await screen.settle()
      #expect(table.contentOffset.y == offset)
      #expect(table.cellForRow(at: path) === cell)
      #expect(cell.accessibilityActivate())
      model.state.prompts[108] = .init(id: "replacement", text: "Updated")
      model.state.older = .none
      await screen.settle()
      #expect(table.contentOffset.y == offset)
      #expect(table.numberOfSections == 1)
      #expect(try screen.element("rewind-prompt-replacement").accessibilityLabel == "Updated")
      table.delegate?.tableView?(table, performPrimaryActionForRowAt: path)
      #expect(model.events == ["row-108", "replacement"])
      let height = table.rowHeight
      screen.window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
      await screen.settle()
      #expect(table.rowHeight > height)
      #expect(table.effectiveUserInterfaceLayoutDirection == .rightToLeft)
    }
  }
#endif
