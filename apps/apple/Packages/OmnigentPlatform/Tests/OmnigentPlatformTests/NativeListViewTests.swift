import Foundation
import OmnigentPlatform
import Testing

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@MainActor @Suite struct NativeListViewTests {
  private final class RowBox: NativeLayoutView {
    var boundID: String?
    var lastState: NativeListRowState?
  }
  private func mount<Section: Hashable, Row: Hashable>(
    _ list: NativeListView<Section, Row>, _ width: CGFloat = 300, _ height: CGFloat = 200
  ) {
    list.frame = CGRect(x: 0, y: 0, width: width, height: height)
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
  private func makeList<Section: Hashable>(
    _ height: NativeListRowHeight<String> = .fixed(28)
  ) -> NativeListView<Section, String> {
    NativeListView(
      rowHeight: height, makeRow: { _ in RowBox(frame: .zero) },
      configureRow: { view, id, state in
        (view as? RowBox)?.boundID = id
        (view as? RowBox)?.lastState = state
      })
  }
  #if os(macOS)
    private func key(
      _ list: NativeListView<Int, String>, _ str: String, _ code: UInt16,
      _ mods: NSEvent.ModifierFlags = []
    ) {
      let evt = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: 0,
        context: nil, characters: str, charactersIgnoringModifiers: str, isARepeat: false,
        keyCode: code)
      if let evt { list.tableView.keyDown(with: evt) }
    }
  #endif

  @Test func diffsFlatSectionedAndEmpty() {
    func replay(_ old: [String], _ new: [String], _ diff: NativeTableRowDiff) -> [String] {
      var out = old
      for idx in diff.removed.reversed() { out.remove(at: idx) }
      for idx in diff.inserted { out.insert(new[idx], at: idx) }
      return out
    }
    func checkDiff(_ old: [String], _ new: [String], _ rem: [Int], _ ins: [Int]) {
      let diff = NativeTableRowDiff(from: old, to: new)
      #expect(diff.removed == IndexSet(rem) && diff.inserted == IndexSet(ins))
      #expect(diff.isEmpty == (rem.isEmpty && ins.isEmpty) && replay(old, new, diff) == new)
    }
    checkDiff(["a", "b"], ["a", "b"], [], [])
    checkDiff(["a", "d"], ["a", "b", "c", "d"], [], [1, 2])
    checkDiff(["a", "b", "c", "d"], ["a", "d"], [1, 2], [])
    checkDiff(["1", "2", "3", "4", "5"], ["5", "1", "2", "6", "4"], [2, 4], [0, 3])
    checkDiff([], ["a", "b"], [], [0, 1])
    checkDiff(["a", "b"], [], [0, 1], [])
    let (dupOld, dupNew) = (["a", "b", "a", "c", "b"], ["b", "a", "a", "d", "b"])
    #expect(replay(dupOld, dupNew, NativeTableRowDiff(from: dupOld, to: dupNew)) == dupNew)
    let flat: NativeListView<Int, String> = makeList(.fixed(30))
    flat.apply(rows: ["a", "b", "c"])
    mount(flat)
    let firstB = flat.visibleRowView(for: "b") as? RowBox
    flat.apply(rows: ["a", "x", "b"])
    mount(flat)
    let secondB = flat.visibleRowView(for: "b") as? RowBox
    #expect(firstB?.boundID == "b" && secondB === firstB && flat.visibleRowView(for: "c") == nil)
    #if os(macOS)
      #expect(flat.tableView.numberOfRows == 3)
    #else
      #expect(flat.tableView.numberOfRows(inSection: 0) == 3)
    #endif
    var headers: [String] = []
    let sec: NativeListView<String, String> = makeList()
    (sec.makeHeader, sec.configureHeader) = (
      { _ in NativeLabel() }, { _, sid in headers.append(sid) }
    )
    let empty = NativeLabel("Empty")
    sec.emptyView = empty
    mount(sec)
    let shownEmpty = !empty.isHidden
    sec.apply(sections: [
      NativeListSection(id: "s1", header: .title("First"), rows: ["r1", "r2"]),
      NativeListSection(
        id: "s2", header: .custom(reuseID: "c", height: 34), footer: "End", rows: ["r3"]),
    ])
    mount(sec)
    let hidEmpty = empty.isHidden
    #expect(shownEmpty && hidEmpty && headers.contains("s2"))
    #expect(sec.visibleRowView(for: "r1") != nil && sec.visibleRowView(for: "r3") != nil)
    #if os(macOS)
      let grp: (Int) -> Bool = {
        sec.tableView.delegate?.tableView?(sec.tableView, isGroupRow: $0) ?? false
      }
      #expect(sec.tableView.numberOfRows == 6 && grp(0) && grp(3) && !grp(1))
    #else
      #expect(sec.tableView.numberOfSections == 2 && sec.tableView.numberOfRows(inSection: 0) == 2)
      #expect(sec.tableView.numberOfRows(inSection: 1) == 1)
    #endif
    sec.apply(sections: [])
    #expect(!empty.isHidden)
  }

  @Test func selectionKeyboardRevealAndHeights() {
    var history: [Set<String>] = []
    var acts: [(String, NativeListActivation)] = []
    var keys: [NativeListKey] = []
    let list: NativeListView<Int, String> = makeList()
    list.selectionMode = .single(allowsEmpty: true)
    (list.canSelect, list.onSelectionChanged) = ({ $0 != "skip" }, { history.append($0) })
    (list.activatesOnReturn, list.activatesOnSpace, list.onActivate) = (
      true, true, { acts.append(($0, $1)) }
    )
    list.onKeyDown = { key in
      keys.append(key)
      return key == .escape || key == .down
    }
    list.apply(rows: ["first", "skip", "third"])
    mount(list)
    let isSel: (String) -> Bool = {
      (list.visibleRowView(for: $0) as? RowBox)?.lastState?.isSelected == true
    }
    list.setSelection(["first"])
    let initOK = list.selection == ["first"] && history.isEmpty && isSel("first")
    let moved = list.moveSelection(by: 1)
    list.requestFocus()
    #expect(initOK && moved == "third" && list.selection == ["third"] && history == [["third"]])
    #expect(!isSel("first") && isSel("third"))
    #if os(macOS)
      key(list, "\r", 36, [.command])
      key(list, " ", 49)
      key(list, "", 125)
      key(list, "\u{1b}", 53)
      list.tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
      let expActs: [NativeListActivation] = [
        .init(trigger: .keyboard, commandModifier: true),
        .init(trigger: .keyboard, commandModifier: false),
      ]
      #expect(acts.map(\.0) == ["third", "third"] && acts.map(\.1) == expActs)
      #expect(keys.suffix(2) == [.down, .escape] && list.selection == ["first"])
    #endif
    let scr: NativeListView<Int, String> = makeList(.fixed(40))
    scr.apply(rows: (0..<50).map(String.init))
    scr.reveal("30", position: .top)
    mount(scr, 260, 120)
    #if os(macOS)
      let yPos = scr.scrollView?.contentView.bounds.minY ?? -1
      #expect(abs(yPos - (scr.rowRect(for: "30")?.minY ?? 0)) < 1)
    #else
      #expect(scr.rowRect(for: "30") != nil)
    #endif
    var expanded = false
    let noScroll = NativeListView<Int, String>(
      scrolls: false,
      rowHeight: .measured(estimated: 30) { id, _ in (id == "b" && expanded) ? 90 : 30 },
      makeRow: { _ in RowBox(frame: .zero) }, configureRow: { _, _, _ in })
    noScroll.apply(rows: ["a", "b", "c"])
    mount(noScroll, 240, 200)
    let fit: () -> CGFloat = { noScroll.preferredSize(in: .init(width: 240)).height }
    let beforeH = (fit(), noScroll.rowRect(for: "b")?.height)
    expanded = true
    noScroll.invalidateRowHeights(["b"])
    #expect(beforeH == (90, 30) && fit() == 150 && noScroll.rowRect(for: "b")?.height == 90)
    #if os(macOS)
      let nested = NativeListView<Int, String>(scrolls: true, nestedScrolling: true)
      #expect(noScroll.scrollView == nil && nested.scrollView is NativeInnerScrollView)
      #expect(scr.scrollView != nil && !(scr.scrollView is NativeInnerScrollView))
    #endif
  }
}
