import Foundation
import Observation
import Testing

@testable import OmnigentPlatform

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
#else
  import UIKit
#endif
#if DEBUG
  import notify
#endif
#if DEBUG && os(macOS)
  import MetricKit
#endif

@MainActor @Suite struct NativeListAndPrimitivesTests {
  private typealias List = NativeListView
  private final class RowBox: NativeLayoutView {
    var boundID: String?
    var lastState: NativeListRowState?
  }
  @MainActor @Observable final class ObservedModel {
    var text: String?
    var selected = false
  }
  private func mount<Section: Hashable, Row: Hashable>(
    _ list: List<Section, Row>, _ wid: CGFloat = 300, _ hgt: CGFloat = 200
  ) {
    list.frame = CGRect(x: 0, y: 0, width: wid, height: hgt)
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
  ) -> List<Section, String> {
    List(
      rowHeight: height, makeRow: { _ in RowBox(frame: .zero) },
      configureRow: { view, id, state in
        if let box = view as? RowBox { (box.boundID, box.lastState) = (id, state) }
      })
  }
  #if os(macOS)
    private func key(
      _ list: List<Int, String>, _ str: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags = []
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
    let diffsOK = [
      (["a", "b"], ["a", "b"], [] as [Int], [] as [Int]),
      (["a", "d"], ["a", "b", "c", "d"], [], [1, 2]),
      (["a", "b", "c", "d"], ["a", "d"], [1, 2], []),
      (["1", "2", "3", "4", "5"], ["5", "1", "2", "6", "4"], [2, 4], [0, 3]),
      ([], ["a", "b"], [], [0, 1]), (["a", "b"], [], [0, 1], []),
    ].allSatisfy { old, new, rem, ins in
      let diff = NativeTableRowDiff(from: old, to: new)
      return diff.removed == IndexSet(rem) && diff.inserted == IndexSet(ins)
        && diff.isEmpty == (rem.isEmpty && ins.isEmpty) && replay(old, new, diff) == new
    }
    let (dupOld, dupNew) = (["a", "b", "a", "c", "b"], ["b", "a", "a", "d", "b"])
    let flat: List<Int, String> = makeList(.fixed(30))
    flat.apply(rows: ["a", "b", "c"])
    mount(flat)
    let firstB = flat.visibleRowView(for: "b") as? RowBox
    flat.apply(rows: ["a", "x", "b"])
    mount(flat)
    let secondB = flat.visibleRowView(for: "b") as? RowBox
    var headers: [String] = []
    let (sec, empty) = (makeList() as List<String, String>, NativeLabel("Empty"))
    (sec.makeHeader, sec.configureHeader, sec.emptyView) = (
      { _ in NativeLabel() }, { _, sid in headers.append(sid) }, empty
    )
    mount(sec)
    let shownEmpty = !empty.isHidden
    sec.apply(sections: [
      .init(id: "s1", header: .title("First"), rows: ["r1", "r2"]),
      .init(id: "s2", header: .custom(reuseID: "c", height: 34), footer: "End", rows: ["r3"]),
    ])
    mount(sec)
    let secHidden =
      empty.isHidden && sec.visibleRowView(for: "r1") != nil
      && sec.visibleRowView(for: "r3") != nil
    #if os(macOS)
      let grp: (Int) -> Bool = {
        sec.tableView.delegate?.tableView?(sec.tableView, isGroupRow: $0) ?? false
      }
      let tblOK =
        flat.tableView.numberOfRows == 3 && sec.tableView.numberOfRows == 6
        && grp(0) && grp(3) && !grp(1)
    #else
      let tblOK =
        flat.tableView.numberOfRows(inSection: 0) == 3
        && sec.tableView.numberOfSections == 2 && sec.tableView.numberOfRows(inSection: 0) == 2
        && sec.tableView.numberOfRows(inSection: 1) == 1
    #endif
    sec.apply(sections: [])
    #expect(
      diffsOK && replay(dupOld, dupNew, NativeTableRowDiff(from: dupOld, to: dupNew)) == dupNew
        && firstB?.boundID == "b" && secondB === firstB && flat.visibleRowView(for: "c") == nil
        && shownEmpty && secHidden && headers.contains("s2") && tblOK && !empty.isHidden)
  }
  @Test func selectionKeyboardRevealAndHeights() {
    var (history, keys): ([Set<String>], [NativeListKey]) = ([], [])
    var acts: [(String, NativeListActivation)] = []
    let list: List<Int, String> = makeList()
    (list.selectionMode, list.activatesOnReturn, list.activatesOnSpace) = (
      .single(allowsEmpty: true), true, true
    )
    (list.canSelect, list.onSelectionChanged, list.onActivate) = (
      { $0 != "skip" }, { history.append($0) }, { acts.append(($0, $1)) }
    )
    list.onKeyDown = { key in
      keys.append(key)
      return key == .escape || key == .down
    }
    list.apply(rows: ["first", "skip", "third"])
    mount(list)
    let isSel = { (list.visibleRowView(for: $0) as? RowBox)?.lastState?.isSelected == true }
    list.setSelection(["first"])
    let initOK = list.selection == ["first"] && history.isEmpty && isSel("first")
    let moved = list.moveSelection(by: 1)
    list.requestFocus()
    let movedOK =
      moved == "third" && list.selection == ["third"] && history == [["third"]]
      && !isSel("first") && isSel("third")
    #if os(macOS)
      for (str, code, mods) in [
        ("\r", UInt16(36), NSEvent.ModifierFlags.command), (" ", 49, []), ("", 125, []),
        ("\u{1b}", 53, []),
      ] { key(list, str, code, mods) }
      list.tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
      let expActs: [NativeListActivation] = [
        .init(trigger: .keyboard, commandModifier: true),
        .init(trigger: .keyboard, commandModifier: false),
      ]
      let keyOK =
        acts.map(\.0) == ["third", "third"] && acts.map(\.1) == expActs
        && keys.suffix(2) == [.down, .escape] && list.selection == ["first"]
    #else
      let keyOK = true
    #endif
    let scr: List<Int, String> = makeList(.fixed(40))
    scr.apply(rows: (0..<50).map(String.init))
    scr.reveal("30", position: .top)
    mount(scr, 260, 120)
    #if os(macOS)
      let revOK =
        abs((scr.scrollView?.contentView.bounds.minY ?? -1) - (scr.rowRect(for: "30")?.minY ?? 0))
        < 1
    #else
      let revOK = scr.rowRect(for: "30") != nil
    #endif
    var expanded = false
    let noScroll = List<Int, String>(
      scrolls: false,
      rowHeight: .measured(estimated: 30) { id, _ in (id == "b" && expanded) ? 90 : 30 },
      makeRow: { _ in RowBox(frame: .zero) }, configureRow: { _, _, _ in })
    noScroll.apply(rows: ["a", "b", "c"])
    mount(noScroll, 240, 200)
    let fit = { noScroll.preferredSize(in: .init(width: 240)).height }
    let beforeH = (fit(), noScroll.rowRect(for: "b")?.height)
    expanded = true
    noScroll.invalidateRowHeights(["b"])
    #if os(macOS)
      let nested = List<Int, String>(scrolls: true, nestedScrolling: true)
      let scrOK =
        noScroll.scrollView == nil && nested.scrollView is NativeInnerScrollView
        && scr.scrollView != nil && !(scr.scrollView is NativeInnerScrollView)
    #else
      let scrOK = true
    #endif
    #expect(
      initOK && movedOK && keyOK && revOK && beforeH == (90, 30) && fit() == 150
        && noScroll.rowRect(for: "b")?.height == 90 && scrOK)
  }
  @Test func viewsStylingMenusAndControls() throws {
    let view = NativeView(frame: CGRect(x: 0, y: 0, width: 80, height: 32))
    view.configureAccessibility(
      id: "demo", label: "Demo", value: "Active", help: "Details", role: .button, isElement: true,
      selected: true)
    view.setSurface(
      background: .surfaceFill, border: .separator, borderWidth: 1, cornerRadius: 8,
      continuous: true)
    view.setOpacity(0.5)
    view.setNeedsRedraw()
    view.setToolTip("Hint")
    var hovers: [Bool] = []
    #if os(macOS)
      let areasBefore = view.trackingAreas.count
      let (firstTrk, trk) = (view.onHover { hovers.append($0) }, view.onHover { hovers.append($0) })
      let addedArea = view.trackingAreas.count == areasBefore + 1
      trk.invalidate()
      let viewOK =
        addedArea && view.trackingAreas.count == areasBefore && view.toolTip == "Hint"
        && view.accessibilityIdentifier() == "demo" && view.accessibilityRole() == .button
        && view.isAccessibilitySelected() && view.layer?.cornerRadius == 8 && view.alphaValue == 0.5
    #else
      let (firstTrk, trk) = (view.onHover { hovers.append($0) }, view.onHover { hovers.append($0) })
      trk.invalidate()
      let viewOK =
        view.accessibilityIdentifier == "demo" && view.layer.cornerRadius == 8
        && view.accessibilityTraits.contains([.button, .selected]) && view.alpha == 0.5
    #endif
    let icon = NativeImage.symbol(
      "gearshape", pointSize: 14, weight: .semibold, tint: .controlAccent)
    let mono = NativeFont.monospaced(size: 13, weight: .medium)
    let items = [
      NativeMenuItem(title: "Open", keyEquivalent: "o"),
      NativeMenuItem(title: "Share", separatorBefore: true, children: [.init(title: "Copy")]),
    ]
    let host = NativeView(frame: .zero)
    host.attachContextMenu { items }
    #if os(macOS)
      let built = NativeMenu.makeNSMenu(items)
      let menu = try #require(host.menu)
      menu.delegate?.menuNeedsUpdate?(menu)
      let menuOK =
        built.items.count == 3 && built.items[0].keyEquivalent == "o"
        && built.items[1].isSeparatorItem && menu.items.count == 3
        && built.items[2].submenu?.items.map(\.title) == ["Copy"]
    #else
      let menuOK = !NativeMenu.makeUIMenu(items).children.isEmpty && !host.interactions.isEmpty
    #endif
    let (mini, reg) = (
      NativeSpinner(size: .mini, spinning: true), NativeSpinner(size: .regular, spinning: false)
    )
    reg.isSpinning = true
    let spinning = reg.isSpinning
    reg.isSpinning = false
    let (search, toggle) = (
      NativeSearchField("Filter", id: "search"), NativeToggle(isOn: true, label: "On", id: "toggle")
    )
    let wasOn = toggle.isOn
    (search.value, toggle.isOn) = ("query", false)
    let picker = NativeChoicePicker(
      items: [
        .init(title: "Light", identifier: "l"),
        .init(title: "Dark", identifier: "d", separatorBefore: true),
      ],
      selectedID: "d", label: "Theme", id: "picker")
    let wasDark = picker.selectedID == "d" && picker.selectedTitle == "Dark"
    picker.selectedID = "l"
    let step = NativeStepper(value: 4, range: 1...10, step: 2, label: "Count", id: "step")
    step.value = 50
    let lbl = NativeLabel("Hello", lines: 2)
    (lbl.attributedText, lbl.maximumNumberOfLines, lbl.textColor) = (
      NSAttributedString(string: "Styled"), 1, .secondaryLabel
    )
    var presses = 0
    let btn = NativeButton("Run", role: .link) { presses += 1 }
    #if os(macOS)
      let btnOK = btn.accessibilityPerformPress()
    #else
      let btnOK = btn.accessibilityActivate()
    #endif
    let blur = NativeBlurSurface(style: .hudWindow, cornerRadius: 12, content: lbl)
    blur.arrange(in: CGRect(x: 0, y: 0, width: 120, height: 40))
    let miniW = mini.intrinsicContentSize.width
    #expect(
      viewOK && !view.isAttachedToWindow && !firstTrk.isHovered && !trk.isHovered && hovers.isEmpty
        && icon != nil && mono.lineHeight > 0 && mono.boldVariant().pointSize == 13
        && NativeFont.monospacedDigit(size: 13).lineHeight > 0 && menuOK && miniW > 0
        && reg.intrinsicContentSize.width >= miniW && spinning && !reg.isSpinning
        && search.value == "query" && !search.hasMarkedText && wasOn && !toggle.isOn && wasDark
        && picker.selectedTitle == "Light" && step.value == 10 && btnOK && presses == 1
        && lbl.attributedText?.string == "Styled" && blur.cornerRadius == 12)
  }
  @Test func observationAndDefaults() async throws {
    func step(_ body: () -> Void) async throws {
      body()
      try await Task.sleep(for: .milliseconds(20))
    }
    var hits = 0
    let defs = NativeDefaultsObservation(.standard) { hits += 1 }
    defer { withExtendedLifetime(defs) {} }
    let note = UserDefaults.didChangeNotification
    NotificationCenter.default.post(name: note, object: UserDefaults.standard)
    let hadMain = hits == 1
    await withCheckedContinuation { cont in
      DispatchQueue.global().async {
        NotificationCenter.default.post(name: note, object: UserDefaults.standard)
        cont.resume()
      }
    }
    let end = ContinuousClock.now + .seconds(1)
    while hits == 1 && ContinuousClock.now < end { await Task.yield() }
    let (draft, draftObs) = (NativeValue.local("Initial"), NativeObservation())
    var (updates, log): ([String], [String]) = ([], [])
    draftObs.bind({ draft.value }, update: { updates.append($0) })
    try await step { draft.value = "Edited" }
    let (obs, mdl) = (NativeObservation(), ObservedModel())
    var vals: [String?] = []
    var reads = 0
    obs.bind(
      {
        reads += 1
        return mdl.text?.lowercased()
      },
      update: {
        vals.append($0)
        _ = mdl.selected
      })
    try await step { mdl.selected = true }
    try await step { (mdl.text, mdl.text) = ("Draft", "Final") }
    try await step { mdl.text = "FINAL" }
    try await step { mdl.text = nil }
    mdl.selected = false
    obs.observe { log.append(mdl.selected ? mdl.text ?? "empty" : "hidden") }
    try await step { mdl.text = "first" }
    try await step { mdl.selected = true }
    try await step { obs.observe { log.append(mdl.selected ? "selected" : "inactive") } }
    try await step {
      mdl.selected = false
      obs.cancel()
    }
    #expect(
      hadMain && hits > 1 && updates == ["Initial", "Edited"] && reads == 4
        && vals == [nil, "final", nil] && log == ["hidden", "first", "selected"])
  }
}
#if os(macOS)
  @MainActor private final class Recorder {
    var values: [String] = []
    var releases = 0
  }
  private struct TestConfiguration: NativeControlConfiguration {
    typealias Control = NSTextField
    typealias Coordinator = Recorder
    let text: String
    let recorder: Recorder
    func makeCoordinator() -> Recorder { recorder }
    func makeControl(context: Context) -> NSTextField { NSTextField(labelWithString: text) }
    func refresh(_ control: NSTextField, context: Context) {
      (control.stringValue, control.isEnabled) = (text, context.environment.isEnabled)
      context.coordinator.values.append(text)
    }
    func measure(_ limit: ControlSizeLimit, control: NSTextField, context: Context) -> CGSize? {
      CGSize(width: limit.width ?? 92, height: 24)
    }
    static func releaseControl(_ control: NSTextField, coordinator: Recorder) {
      coordinator.releases += 1
    }
  }
  @MainActor @Suite(.serialized) struct PlatformShimTests {
    private typealias Ctx = NativeViewContext
    init() {
      SystemSideEffects.install()
      SystemSideEffects.reset()
    }
    private final class CancelTarget: NSObject {
      var calls = 0
      @objc func cancel() { calls += 1 }
    }
    private func withWin(
      _ view: NSView, _ wid: CGFloat = 340, _ hgt: CGFloat = 180,
      _ body: (OffscreenWindow<NSView>) throws -> Void
    ) throws {
      let win = OffscreenWindow(view, width: wid, height: hgt)
      defer { win.close() }
      try body(win)
    }
    @Test func coreShimsAndLifetime() async throws {
      let (first, rep, btn) = (NSTextField(labelWithString: "First"), NSButton(), NSButton())
      let slot = NativeSlot(content: first)
      slot.content = first
      let hadFirst = slot.subviews == [first]
      slot.content = rep
      let hadRep = slot.subviews == [rep]
      slot.content = nil
      btn.identify("act")
      let setID =
        btn.accessibilityIdentifier() == "act" && btn.cell?.accessibilityIdentifier() == "act"
      btn.identify(nil)
      let emptyPB = Pasteboard.string == nil
      let pbOK = ["", "👩‍👩‍👧‍👦", "line\nbreak", "second"].allSatisfy { txt in
        Pasteboard.copy(txt)
        return Pasteboard.string == txt
      }
      let (link, bad) = (
        try #require(URL(string: "https://example.com/a?b=c")),
        try #require(URL(string: "nope://x"))
      )
      try await ExternalURLOpener.open(link)
      let (rec, ctx) = (Recorder(), Ctx())
      let hostOK = autoreleasepool { () -> Bool in
        let host = TestConfiguration(text: "Before", recorder: rec).makeView(in: ctx)
        let editor = host.control
        host.apply(
          TestConfiguration(text: "After", recorder: Recorder()),
          in: ctx.setting(\.isEnabled, false))
        return host.control === editor && !editor.isEnabled && editor.stringValue == "After"
          && host.context.coordinator === rec && rec.values == ["Before", "After"]
          && host.preferredSize(in: .init(width: 145)) == CGSize(width: 145, height: 24)
      }
      let (minSz, bigSz) = (CGSize(width: 100, height: 120), CGSize(width: 720, height: 620))
      var frame = CGRect(x: 1, y: 2, width: 3, height: 4)
      let orig = NativeValue(get: { frame }, set: { frame = $0 }).field(\.origin)
      (frame.size.width, orig.value) = (5, CGPoint(x: 9, y: 7))
      let readOnly = NativeValue.constant(3)
      readOnly.value = 6
      enum Option: NativeContextKey { static let defaultValue = "shared" }
      var child = ctx
      child[Option.self] = "child"
      #expect(
        hadFirst && hadRep && slot.subviews.isEmpty && setID && emptyPB && pbOK
          && btn.cell?.accessibilityIdentifier() != "act"
          && SystemSideEffects.pasteboard.string(forType: .string) == "second"
          && SystemSideEffects.record.openedURLs == [link]
          && PlatformError.cannotOpenURL(bad).description.contains("nope://x") && hostOK
          && rec.releases == 1 && MinimumSizeLayout.size(for: .init(bigSz), minimum: minSz) == bigSz
          && MinimumSizeLayout.size(for: .init(height: 98), minimum: minSz) == minSz
          && frame == CGRect(x: 9, y: 7, width: 5, height: 4) && readOnly.value == 3
          && ctx[Option.self] == "shared" && child[Option.self] == "child")
    }
    @Test func viewsLayoutAndSheets() throws {
      var retries = 0
      try withWin(HostReconnectView(wasAttached: false) { retries += 1 }) {
        try $0.clickControl(at: 0)
      }
      let load = LoadingCaptionView(title: "Loading")
      try withWin(load) { win in
        let cap = try #require(win.allViews.compactMap { $0 as? NSTextField }.first)
        load.title = "History"
        #expect(
          retries == 1 && cap.stringValue == "History" && Ctx(view: load).isDark
            && load.intrinsicContentSize.height > cap.intrinsicContentSize.height)
      }
      let stk = NativeStack(.horizontal, spacing: 4, insets: ContentInsets(5))
      let (first, hid, last) = (NSView(), NSView(), NSView())
      hid.isHidden = true
      stk.append(first, fixed: 20)
      stk.append(hid, fixed: 30)
      stk.append(last, share: 1)
      let box = CGRect(x: 0, y: 0, width: 110, height: 30)
      stk.arrange(in: box)
      let ltrOK = first.frame.minX == 5 && last.frame.width == 76 && last.frame.maxX == 105
      stk.userInterfaceLayoutDirection = .rightToLeft
      stk.arrange(in: box)
      let rtlOK = first.frame.maxX == 105 && last.frame.minX == 5
      hid.isHidden = false
      stk.arrange(in: box)
      let unhidW = last.frame.width
      let add = NSTextField(labelWithString: "A")
      stk.setViews([last, first, add])
      stk.arrange(in: box)
      let wrapped = NSTextField(
        wrappingLabelWithString: String(repeating: "Wrap this sentence. ", count: 20))
      let doc = NativeStack(views: [wrapped])
      let narrow = doc.contentSizeThatFits(width: 140)
      let pane = NativeScrollPane(content: doc, maximumHeight: 64)
      let cappedH = pane.contentSizeThatFits(width: 140).height
      pane.arrange(in: CGRect(x: 0, y: 0, width: 140, height: 64))
      let docH = doc.frame.height
      pane.replaceContent(NSTextField(labelWithString: "Done"))
      #expect(
        unsafe ltrOK && rtlOK && unhidW == 42 && hid.superview == nil && add.superview === stk
          && last.frame.maxX == 105 && first.frame.width == 20
          && first.frame.maxX == last.frame.minX - 4 && add.frame.minX == 5
          && narrow.height > doc.contentSizeThatFits(width: 440).height && cappedH == 64
          && docH >= narrow.height && pane.contentSizeThatFits(width: 140).height < 64
          && doc.superview == nil)
      try withWin(NSView(), 480, 360) { win in
        let tgt = CancelTarget()
        var dismissals = 0
        var presented: Ctx?
        let sheetHandle = Ctx(view: win.host).presentSheet(
          "Details", size: CGSize(width: 320, height: 200), onDismiss: { dismissals += 1 }
        ) { ctx in
          presented = ctx
          ctx.setInteractiveDismissDisabled(true)
          let btn = NSButton(title: "Cancel", target: tgt, action: #selector(CancelTarget.cancel))
          btn.keyEquivalent = "\u{1b}"
          return btn
        }
        let hnd = try #require(sheetHandle)
        defer { hnd.dismiss() }
        let (ctx, pnl) = (try #require(presented), try #require(win.window.attachedSheet))
        let done = try #require(
          pnl.contentView?.subviews.first?.subviews.last?.subviews
            .compactMap { $0 as? NSButton }.first)
        pnl.cancelOperation(nil)
        let locked = tgt.calls == 0 && !done.isEnabled && win.window.attachedSheet === pnl
        ctx.setInteractiveDismissDisabled(false)
        pnl.cancelOperation(nil)
        let unlocked = tgt.calls == 1 && done.isEnabled && win.window.attachedSheet === pnl
        done.performClick(nil)
        hnd.dismiss()
        win.settle(0.35)
        var built = false
        let det = Ctx(view: NSView()).presentSheet("Edit") { _ in
          built = true
          return NSView()
        }
        #expect(
          locked && unlocked && win.window.attachedSheet == nil && dismissals == 1 && det == nil
            && !built)
      }
    }
  }
#endif
#if DEBUG && os(macOS)
  private final class FakeMetricPayload: MXMetricPayload {
    var reads = 0
    override func jsonRepresentation() -> Data {
      reads += 1
      return Data("{}".utf8)
    }
  }
#endif
@Suite(.serialized) struct PerformanceAndRelayTests {
  private static let at60: TimeInterval = 1.0 / 60
  private static let at120: TimeInterval = 1.0 / 120
  private struct SignpostFailure: Error {}
  private func stats(_ samples: (TimeInterval, TimeInterval)...) -> FrameStats {
    var out = FrameStats()
    for (ivl, exp) in samples { out.record(interval: ivl, expected: exp) }
    return out
  }
  private func loopStats(_ durs: [TimeInterval]) -> RunLoopPassStats {
    var out = RunLoopPassStats()
    for dur in durs { out.record(dur) }
    return out
  }
  #if DEBUG
    @MainActor private func waitUntil(seconds: TimeInterval = 1.5, _ cond: () -> Bool) async -> Bool
    {
      let end = Date().addingTimeInterval(seconds)
      while !cond(), Date() < end {
        guard (try? await Task.sleep(for: .milliseconds(5))) != nil else { return cond() }
      }
      return cond()
    }
  #endif
  @Test func metricsAndSignposts() {
    var (steady, empty) = (FrameStats(), FrameStats())
    for _ in 0..<60 { steady.record(interval: Self.at60, expected: Self.at60) }
    for bad in [0, -1, .nan, -.infinity] as [TimeInterval] {
      empty.record(interval: bad, expected: Self.at60)
      empty.record(interval: Self.at60, expected: bad)
    }
    let jit = stats((Self.at60 + 0.0005, Self.at60), (Self.at120 + 0.0005, Self.at120))
    let hit = stats((Self.at60, Self.at60), (0.05, Self.at60))
    let expFrame =
      "fps=30.0 frames=2 hitch=500.0ms/s dropped=2 >8.3ms=2 >16.7ms=1 >33ms=1"
      + " worst=50.0ms refresh=16.7ms"
    var edge = stats((1.0 / 30 + FrameStats.tolerance, 1))
    let atBound = edge.over33ms == 0
    edge.record(interval: 1.0 / 30 + FrameStats.tolerance + 1e-9, expected: 1)
    let loop = loopStats([0.002, 0.004, 0.009, 0.020, 0.001, -1.0])
    let ranked = loopStats((1...20).map { Double($0) / 1_000 })
    let expLoop =
      "loop.passes=2 loop.busy=12.0ms loop.p50=2.0ms loop.p95=10.0ms loop.p99=10.0ms"
      + " loop.>8.3ms=1 loop.>16.7ms=0 loop.worst=10.0ms"
    let log = PerformanceSignposts.transcript
    let val = PerformanceSignposts.measure(log, "out") {
      PerformanceSignposts.measure(log, "in") { 7 }
    }
    #expect(throws: SignpostFailure.self) {
      try PerformanceSignposts.measure(log, "throws") { throw SignpostFailure() }
    }
    #expect(
      steady.frames == 60 && abs(steady.framesPerSecond - 60) < 0.01 && steady.hitchTime == 0
        && steady.dropped == 0 && steady.over16ms == 0 && steady.over8ms == 60 && jit.over16ms == 0
        && jit.over8ms == 1 && jit.hitchTime == 0 && jit.refresh == Self.at120 && hit.dropped == 2
        && abs(hit.hitchTime - Self.at60 * 2) < 1e-9 && hit.over16ms == 1 && hit.over33ms == 1
        && abs(hit.worst - 0.05) < 1e-9 && hit.summary == expFrame && empty == FrameStats()
        && empty.framesPerSecond == 0 && empty.hitchRatio == 0 && atBound && edge.over33ms == 1
        && stats((1.5, 1)).hitchTime == 0 && stats((1.5000001, 1)).dropped == 1
        && stats((1, .infinity)).dropped == 0 && RunLoopPassStats().percentile(0.5) == 0
        && loop.passes == 5 && loop.over8ms == 2 && loop.over16ms == 1 && loop.worst == 0.020
        && abs(loop.busy - 0.036) < 1e-9 && loopStats([0.002, 0.010]).summary == expLoop
        && ranked.percentile(0) == 0.001 && ranked.percentile(0.5) == 0.010
        && ranked.percentile(0.95) == 0.019 && ranked.percentile(1) == 0.020 && val == 7
        && PerformanceSignposts.subsystem == "ai.omnigent.performance"
        && PerformanceSignposts.measure(log, "after") { true })
  }
  @Test func phoneRelayPairingAndValidation() throws {
    typealias Link = PhoneRelayLink
    let defKey = Data(repeating: 0x4a, count: 32)
    func parse(_ raw: String) throws -> URL {
      guard let url = URL(string: raw) else { throw Link.LinkError.invalidLink }
      return url
    }
    func make(
      _ raw: String = "https://server.example/team?o=12345", host: String = "mac.local",
      port: UInt16 = 4433, shared: Bool = false, nearby: UUID? = nil
    ) throws -> Link {
      try Link(
        serverURL: try parse(raw), host: host, port: port, key: defKey, sharesAccount: shared,
        nearbyID: nearby)
    }
    let link = try make()
    let scan = try Link(scanned: link.qrText)
    let (keyOne, keyTwo) = try (Link.generateKey(), Link.generateKey())
    _ = scan.tlsOptions()
    let pick = Link.preferredLANAddress
    let host = try #require(pick(["127.0.0.1", "192.0.2.2", "192.168.10.2", "fd12::2"]))
    let svc = UUID()
    let offer = try make(host: host, port: 4321, shared: true, nearby: svc)
    let lan = try make(host: host, port: 4321, shared: true)
    let (scanOffer, scanLAN) = try (Link(scanned: offer.qrText), Link(scanned: lan.qrText))
    #expect(
      scan == link && scan.serverURL.path == "/team" && scan.serverURL.query == "o=12345"
        && !String(describing: scan).contains(link.qrText)
        && !String(reflecting: scan).contains(defKey.base64EncodedString()) && keyOne.count == 32
        && keyTwo != keyOne && host == "192.168.10.2"
        && pick(["fe80::1", "fd12::2"]) == "fd12::2"
        && pick(["mac.local", "2001:db8::1"]) == nil && scanOffer == offer
        && scanOffer.nearbyID == svc && scanLAN == lan && scanLAN.nearbyID == nil && lan != offer)
    #expect(throws: Link.LinkError.invalidLink) { try make(nearby: svc) }
    #expect(throws: Link.LinkError.self) {
      try Link(
        serverURL: try parse("https://server.example/team"), host: "mac.local", port: 443,
        key: Data())
    }
    for peer in ["192.168.10.2", "10.0.0.4", "172.31.20.5", "fd12::2", "Desk-1.local"] {
      let valid = try make(host: peer, port: 1234)
      #expect(try Link(scanned: valid.qrText) == valid)
    }
    for peer in [
      "127.0.0.1", "0.0.0.0", "2001:db8::1", "host.example", "foo..local", "sneaky.local/path",
      "-a.local", "fd00::1%en0",
    ] { #expect(throws: Link.LinkError.self) { try make(host: peer, port: 1234) } }
    for badHost in [
      "localhost", "127.0.0.1", "127.1", "2130706433", "0177.0.0.1", "0x7f.0x1", "[::1]",
      "[::ffff:127.0.0.1]", "server", "server.LOCAL", "v4.localhost", "localhost.localdomain",
      "server.local.", "server..example",
    ] {
      #expect(try !Link.supportsUpstream(parse("https://" + badHost)))
      #expect(throws: Link.LinkError.unsupportedServer) {
        try make("https://" + badHost, port: 443)
      }
    }
    let badTails = ["/?code=a", "/#f", "/?o=", "/?o=a", "/?o=1&code=a", "/?o=1&o=2"]
    for raw in ["http://server.example", "https://u@server.example"]
      + badTails.map({ "https://server.example" + $0 })
    { #expect(throws: Link.LinkError.self) { try make(raw, port: 443) } }
    for raw in ["omnigent:pair?v=1", Link.qrPrefix + "?", String(repeating: "A", count: 2049)] {
      #expect(throws: Link.LinkError.self) { try Link(scanned: raw) }
    }
    for (raw, exp) in [
      ("https://SERVER.example:443/a", "https://server.example"),
      ("wss://server.example/ws", "https://server.example"),
      ("wss://[fd00::1]:8443/live", "https://[fd00::1]:8443"), ("http://server.example", nil),
    ] { #expect(try Link.origin(for: parse(raw)) == exp) }
  }
  #if DEBUG
    @MainActor @Test func notificationsCommandsMonitorsAndHooks() async throws {
      let (one, two) = (
        "ai.omnigent.tests.\(UUID().uuidString)", "ai.omnigent.tests.\(UUID().uuidString)"
      )
      var (hits1, twin, hits2) = (0, 0, 0)
      let tok1 = DarwinNotifications.observe(one) { hits1 += 1 }
      let tok2 = DarwinNotifications.observe(one) { twin += 1 }
      let tok3 = DarwinNotifications.observe(two) { hits2 += 1 }
      defer { for tok in [tok2, tok3] { DarwinNotifications.cancel(tok) } }
      _ = unsafe notify_post(two)
      let hitTwo = await waitUntil { hits2 == 1 }
      _ = unsafe notify_post(one)
      let hitBoth = await waitUntil { hits1 == 1 && twin == 1 }
      for token in [tok1, tok1, -1, .max] { DarwinNotifications.cancel(token) }
      _ = unsafe notify_post(one)
      let hitTwin = await waitUntil { twin == 2 }
      let ovf = String(repeating: "9", count: 40)
      let cmds = PerfCommandFile.commands(in: "1 begin\r\n \n\(ovf) ovf\n-3 neg\nbad\n2  sp \n")
      let temp = FileManager.default.temporaryDirectory.appending(path: "Perf-\(UUID().uuidString)")
      let missingMod = PerfCommandFile.modified(temp) == nil
      try Data("1 begin\n".utf8).write(to: temp)
      defer { try? FileManager.default.removeItem(at: temp) }
      let mod = try #require(PerfCommandFile.modified(temp))
      #expect(
        tok1 != tok3 && hitTwo && hitBoth && hitTwin && hits1 == 1
          && cmds.map(\.sequence) == [1, -3, 2] && cmds.map(\.name) == ["begin", "neg", "sp"]
          && PerfCommandFile.commands(in: "").isEmpty && missingMod
          && abs(mod.timeIntervalSinceNow) < 60)
      #if os(macOS)
        let (mon, frame) = (FrameMonitor(), 1.0 / 60)
        mon.start(with: nil)
        mon.recordFrame(timestamp: 100, expected: frame)
        let zeroDur = mon.second.duration
        mon.recordFrame(timestamp: 100 + frame, expected: frame)
        let posDur = mon.second.duration
        mon.recordFrame(timestamp: 100 + frame + 1.1, expected: frame)
        let (log, met) = (MetricKitLog(), FakeMetricPayload())
        log.didReceive([met])
        _ = NSApplication.shared
        let name = "omnigent-hook-\(UUID().uuidString)"
        var heard: [String] = []
        let host = PerformanceHooks([name]) { heard.append($0) }
        let win = NSWindow(
          contentRect: CGRect(x: 0, y: 0, width: 20, height: 20), styleMask: [.borderless],
          backing: .buffered, defer: false)
        (win.isReleasedWhenClosed, win.contentView) = (false, host)
        host.layoutSubtreeIfNeeded()
        _ = unsafe notify_post("ai.omnigent.perf.\(name)")
        let gotFirst = await waitUntil { heard == [name] }
        win.contentView = nil
        _ = unsafe notify_post("ai.omnigent.perf.\(name)")
        _ = await waitUntil(seconds: 0.1) { false }
        #expect(
          mon.link == nil && zeroDur == 0 && posDur > 0 && mon.second.duration == 0
            && FrameMonitor.subsystem == "ai.omnigent.perf" && met.reads == 1
            && MetricKitLog.logLine("m", Data("{\"a\":1}".utf8)) == "m {\"a\":1}"
            && MetricKitLog.logLine("d", Data([0xFF, 0xFE])) == nil && gotFirst && heard == [name])
      #endif
    }
  #endif
}
