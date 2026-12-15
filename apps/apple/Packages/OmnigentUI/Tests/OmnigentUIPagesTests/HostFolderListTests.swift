import OmnigentPlatform
import OmnigentViewTesting
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

@MainActor
@Suite("Host folder table")
struct HostFolderListTests {
  private func page(_ count: Int) -> FolderBrowserPage {
    FolderBrowserPage(
      .init(
        path: "/", parent: nil,
        folders: (0..<count).map {
          FolderListing.Entry(path: "/folder-\($0)", name: "folder-\($0)")
        }))
  }

  #if os(macOS)
    @Test func nativeFolderSelection() async throws {
      let contents = page(1_000)
      var selected: String?
      var opened: [String] = []
      func list(_ contents: FolderBrowserPage, prefix: String) -> HostFolderList {
        HostFolderList(
          page: contents, select: { selected = $0 }, open: { opened.append(prefix + $0) })
      }
      let root = list(contents, prefix: "first").makeView()
      let screen = OffscreenWindow(root, width: 400, height: 300)
      defer { screen.close() }
      let table = try #require(screen.allViews.compactMap { $0 as? NSTableView }.first)
      let first = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: false))
      #expect(table.numberOfRows == 1_000)
      let mounted = screen.allViews.filter { $0 is NSTableCellView }.count
      #expect(mounted > 0 && mounted < 40)
      root.apply(list(contents, prefix: "latest"), in: .init())
      await screen.settleTasks()
      #expect(table.view(atColumn: 0, row: 0, makeIfNecessary: false) === first)
      func point(_ row: Int) -> CGPoint {
        let rect = table.convert(table.rect(ofRow: row), to: screen.activeWindow.contentView)
        return CGPoint(x: rect.midX, y: rect.midY)
      }
      try screen.click(point(0))
      #expect(selected == "/folder-0" && opened.isEmpty)
      try screen.press(keyCode: 125, characters: "\u{F701}", modifiers: [.function, .numericPad])
      #expect(selected == "/folder-1")
      table.scrollRowToVisible(999)
      screen.settle()
      try screen.click(point(999), clickCount: 2)
      #expect(selected == "/folder-999" && opened == ["latest/folder-999"])
      root.apply(list(page(2), prefix: ""), in: .init())
      await screen.settleTasks()
      #expect(table.numberOfRows == 2 && table.selectedRow == -1)
    }
  #elseif os(iOS)
    @Test func touchFolderSelection() async throws {
      let contents = page(1_000)
      var selected: String?
      var opened: [String] = []
      func list(_ contents: FolderBrowserPage, prefix: String) -> HostFolderList {
        HostFolderList(
          page: contents, select: { selected = $0 }, open: { opened.append(prefix + $0) })
      }
      let controller = MobileFolderTable(style: .plain)
      controller.update(list(contents, prefix: "first"))
      let screen = try InProcessWindow(controller: controller, height: 320)
      defer { screen.close() }
      await screen.settle()
      let table = try #require(controller.tableView)
      let path = IndexPath(row: 999, section: 0)
      #expect(table.numberOfRows(inSection: 0) == 1_000)
      #expect(!table.visibleCells.isEmpty && table.visibleCells.count < 40)
      table.scrollToRow(at: path, at: .bottom, animated: false)
      table.layoutIfNeeded()
      let last = try #require(table.cellForRow(at: path))
      #expect(last.accessibilityIdentifier == "folder-browser-row-folder-999")
      controller.update(list(contents, prefix: "latest"))
      #expect(table.cellForRow(at: path) === last)
      table.selectRow(at: path, animated: false, scrollPosition: .none)
      table.delegate?.tableView?(table, didSelectRowAt: path)
      #expect(selected == "/folder-999" && opened.isEmpty)
      table.delegate?.tableView?(table, performPrimaryActionForRowAt: path)
      #expect(opened == ["latest/folder-999"])
      controller.update(list(page(2), prefix: ""))
      #expect(table.numberOfRows(inSection: 0) == 2 && table.indexPathForSelectedRow == nil)
    }
  #endif
}
