import Foundation
import OmnigentPlatform
import Testing

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@MainActor
@Suite("NativeListView")
struct NativeListViewTests {
  private final class RowBox: NativeLayoutView {
    var boundID: String?
    var lastState: NativeListRowState?
    var configureCount = 0
  }

  private func mount<SectionID: Hashable, RowID: Hashable>(
    _ list: NativeListView<SectionID, RowID>, size: CGSize = CGSize(width: 300, height: 200)
  ) {
    list.frame = CGRect(origin: .zero, size: size)
    #if os(macOS)
      list.layoutSubtreeIfNeeded()
      list.tableView.layoutSubtreeIfNeeded()
      if list.tableView.numberOfRows > 0 {
        list.tableView.prepareContent(in: list.tableView.visibleRect)
      }
    #else
      list.layoutIfNeeded()
      list.tableView.layoutIfNeeded()
    #endif
  }

  @Test("Flat updates diff rows and rebind surviving views in place")
  func flatUpdatesAndReuse() {
    var createdCount = 0
    let list = NativeListView<Int, String>(
      rowHeight: .fixed(30),
      makeRow: { _ in
        createdCount += 1
        return RowBox(frame: .zero)
      },
      configureRow: { view, id, state in
        guard let box = view as? RowBox else { return }
        box.boundID = id
        box.lastState = state
        box.configureCount += 1
      })
    mount(list)

    list.apply(rows: ["a", "b", "c"])
    mount(list)
    let firstViewB = list.visibleRowView(for: "b") as? RowBox
    #expect(firstViewB != nil)
    #expect(firstViewB?.boundID == "b")
    let initialCreated = createdCount

    // Insert "x" before "b" and drop "c"; surviving view for "b" stays mounted and reconfigured.
    list.apply(rows: ["a", "x", "b"])
    mount(list)
    let secondViewB = list.visibleRowView(for: "b") as? RowBox
    #expect(secondViewB === firstViewB)
    #expect(secondViewB?.boundID == "b")
    #expect(list.visibleRowView(for: "c") == nil)
    #expect(createdCount <= initialCreated + 1)
    #if os(macOS)
      #expect(list.tableView.numberOfRows == 3)
    #else
      #expect(list.tableView.numberOfRows(inSection: 0) == 3)
    #endif
  }

  @Test("Sectioned updates render headers, custom headers, footers, and empty view")
  func sectionedUpdatesAndEmptyView() {
    var configuredHeaders: [String] = []
    let list = NativeListView<String, String>(
      rowHeight: .fixed(28),
      makeRow: { _ in RowBox(frame: .zero) },
      configureRow: { view, id, state in
        (view as? RowBox)?.boundID = id
        (view as? RowBox)?.lastState = state
      })
    list.makeHeader = { _ in NativeLabel() }
    list.configureHeader = { view, sectionID in
      (view as? NativeLabel)?.value = "Header \(sectionID)"
      configuredHeaders.append(sectionID)
    }
    let placeholder = NativeLabel("Nothing here")
    list.emptyView = placeholder
    mount(list)

    #expect(!placeholder.isHidden)

    list.apply(sections: [
      NativeListSection(id: "s1", header: .title("First"), rows: ["r1", "r2"]),
      NativeListSection(
        id: "s2", header: .custom(reuseID: "custom", height: 34), footer: "End", rows: ["r3"]),
    ])
    mount(list)

    #expect(placeholder.isHidden)
    #expect(configuredHeaders.contains("s2"))
    #expect(list.visibleRowView(for: "r1") != nil)
    #expect(list.visibleRowView(for: "r3") != nil)
    #if os(macOS)
      // 2 headers + 3 rows + 1 footer = 6 flat rows.
      #expect(list.tableView.numberOfRows == 6)
      #expect(list.tableView.delegate?.tableView?(list.tableView, isGroupRow: 0) == true)
      #expect(list.tableView.delegate?.tableView?(list.tableView, isGroupRow: 3) == true)
      #expect(list.tableView.delegate?.tableView?(list.tableView, isGroupRow: 1) == false)
    #else
      #expect(list.tableView.numberOfSections == 2)
      #expect(list.tableView.numberOfRows(inSection: 0) == 2)
      #expect(list.tableView.numberOfRows(inSection: 1) == 1)
    #endif

    list.apply(sections: [])
    #expect(!placeholder.isHidden)
  }

  @Test("Selection guards programmatic updates and moveSelection skips disabled rows")
  func selectionAndMovement() {
    var callbackHistory: [Set<String>] = []
    let list = NativeListView<Int, String>(
      rowHeight: .fixed(28),
      makeRow: { _ in RowBox(frame: .zero) },
      configureRow: { view, id, state in
        (view as? RowBox)?.boundID = id
        (view as? RowBox)?.lastState = state
      })
    list.selectionMode = .single(allowsEmpty: true)
    list.canSelect = { $0 != "skip" }
    list.onSelectionChanged = { callbackHistory.append($0) }
    list.apply(rows: ["first", "skip", "third"])
    mount(list)

    // Programmatic setSelection must not trigger onSelectionChanged.
    list.setSelection(["first"])
    #expect(list.selection == ["first"])
    #expect(callbackHistory.isEmpty)
    #expect((list.visibleRowView(for: "first") as? RowBox)?.lastState?.isSelected == true)

    // Moving forward skips "skip" and selects "third".
    let moved = list.moveSelection(by: 1)
    #expect(moved == "third")
    #expect(list.selection == ["third"])
    #expect(callbackHistory == [["third"]])
    #expect((list.visibleRowView(for: "first") as? RowBox)?.lastState?.isSelected == false)
    #expect((list.visibleRowView(for: "third") as? RowBox)?.lastState?.isSelected == true)

    #if os(macOS)
      // Simulated user selection change fires onSelectionChanged.
      list.tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
      #expect(list.selection == ["first"])
      #expect(callbackHistory.last == ["first"])
    #endif
  }

  @Test("Keyboard Return and Space activation respect flags and enabled state")
  func keyboardActivation() {
    var activations: [(String, NativeListActivation)] = []
    let list = NativeListView<Int, String>(
      rowHeight: .fixed(28),
      makeRow: { _ in RowBox(frame: .zero) },
      configureRow: { _, _, _ in })
    list.selectionMode = .single(allowsEmpty: true)
    list.activatesOnReturn = true
    list.activatesOnSpace = true
    list.onActivate = { activations.append(($0, $1)) }
    list.apply(rows: ["alpha", "beta"])
    mount(list)
    list.setSelection(["beta"])

    #if os(macOS)
      if let returnEvent = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
        windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
        isARepeat: false, keyCode: 36)
      {
        list.tableView.keyDown(with: returnEvent)
      }
      if let spaceEvent = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: 0, context: nil, characters: " ", charactersIgnoringModifiers: " ",
        isARepeat: false, keyCode: 49)
      {
        list.tableView.keyDown(with: spaceEvent)
      }
      #expect(activations.count == 2)
      #expect(activations[0].0 == "beta")
      #expect(activations[0].1 == NativeListActivation(trigger: .keyboard, commandModifier: true))
      #expect(activations[1].0 == "beta")
      #expect(activations[1].1 == NativeListActivation(trigger: .keyboard, commandModifier: false))

      list.isEnabled = false
      if let disabledEvent = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
        isARepeat: false, keyCode: 36)
      {
        list.tableView.keyDown(with: disabledEvent)
      }
      #expect(activations.count == 2)
    #endif
  }

  @Test("Deferred reveal executes once the viewport receives a non-zero height")
  func deferredRevealAndScrollPositions() {
    let list = NativeListView<Int, Int>(
      rowHeight: .fixed(40),
      makeRow: { _ in NativeView(frame: .zero) },
      configureRow: { _, _, _ in })
    list.apply(rows: Array(0..<50))

    // Zero height initially: reveal is deferred until layout gives the list non-zero height.
    list.reveal(30, position: .top)
    mount(list, size: CGSize(width: 260, height: 120))

    #if os(macOS)
      let visibleY = list.scrollView?.contentView.bounds.minY ?? 0
      let targetY = list.rowRect(for: 30)?.minY ?? 0
      #expect(abs(visibleY - targetY) < 1)

      list.scrollToTop()
      #expect((list.scrollView?.contentView.bounds.minY ?? -1) <= 1)

      list.scrollToBottom()
      let bottomY = list.scrollView?.contentView.bounds.minY ?? 0
      #expect(bottomY > targetY)
    #else
      #expect(list.rowRect(for: 30) != nil)
    #endif
  }

  @Test("Measured row heights respond to invalidateRowHeights and non-scrolling measurement")
  func measuredHeightInvalidation() {
    var expanded = false
    let list = NativeListView<Int, String>(
      scrolls: false,
      rowHeight: .measured(estimated: 30) { id, _ in
        (id == "b" && expanded) ? 90 : 30
      },
      makeRow: { _ in RowBox(frame: .zero) },
      configureRow: { _, _, _ in })
    list.apply(rows: ["a", "b", "c"])
    mount(list, size: CGSize(width: 240, height: 200))

    #if os(macOS)
      #expect(list.scrollView == nil)
    #endif
    #expect(list.preferredSize(in: .init(width: 240)).height == 90)
    #expect(list.rowRect(for: "b")?.height == 30)

    expanded = true
    list.invalidateRowHeights(["b"])
    #expect(list.preferredSize(in: .init(width: 240)).height == 150)
    #expect(list.rowRect(for: "b")?.height == 90)
  }

  #if os(macOS)
    @Test("Nested scrolling installs NativeInnerScrollView")
    func nestedScrollingUsesInnerScrollView() {
      let nested = NativeListView<Int, String>(scrolls: true, nestedScrolling: true)
      #expect(nested.scrollView is NativeInnerScrollView)

      let standard = NativeListView<Int, String>(scrolls: true, nestedScrolling: false)
      #expect(standard.scrollView != nil)
      #expect(!(standard.scrollView is NativeInnerScrollView))
    }
  #endif
}
