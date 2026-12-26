import CoreGraphics
import Foundation
public import OmnigentPlatform
import QuartzCore

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
/// Toolbar control that opens the live Arrange Panes layout editor.
public struct PaneArrangerButton {
  let (layout, focused, available, closeTitle): (PaneLayout<String>, String, [TabItemState], LocalizedStringResource)
  let (title, select, apply): ((String) -> String, (String) -> Void, (PaneLayout<String>, String) -> Void)
  let (split, insert, hide, closeTab): (((String, TerminalSplitAxis) -> Void)?, ((String, String, TabPaneEdge) -> Void)?, ((String) -> Void)?, ((String) -> Void)?)
  /// Creates the layout control for the currently visible panes.
  public init(
    layout: PaneLayout<String>, focused: String, title: @escaping (String) -> String,
    select: @escaping (String) -> Void, apply: @escaping (PaneLayout<String>, String) -> Void,
    split: ((String, TerminalSplitAxis) -> Void)? = nil, available: [TabItemState] = [],
    insert: ((String, String, TabPaneEdge) -> Void)? = nil, hide: ((String) -> Void)? = nil,
    closeTitle: LocalizedStringResource = "Close Tab", closeTab: ((String) -> Void)? = nil
  ) {
    (self.layout, self.focused, self.available, self.closeTitle) = (layout, focused, available, closeTitle)
    (self.title, self.select, self.apply, self.split, self.insert, self.hide, self.closeTab) = (title, select, apply, split, insert, hide, closeTab)
  }
  /// Creates the layout button and its window-bound editor anchor.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let anchor = PaneArrangementAnchor().tabWith { $0.show(self, in: context) }
    return ContentAction("Layout", symbol: "rectangle.3.group", iconOnly: true, in: context) { [weak anchor] in anchor?.open() }.tabWith {
      $0.explain("Arrange Panes")
      $0.identify("arrange-panes")
      $0.addSubview(anchor)
    }
  }
  /// Updates the open editor when panes change.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    view.subviews.compactMap { $0 as? PaneArrangementAnchor }.first?.show(self, in: context)
    (view as? ContentAction)?.isEnabled = context.isEnabled
  }
}
final class PaneArrangementAnchor: NativeSlot {
  private var (source, ctx): (PaneArrangerButton?, TabCtx) = (nil, .init())
  #if os(iOS)
    private var (sheet, afterDismiss): (NativeSheet?, (() -> Void)?) = (nil, nil)
    private weak var editor: BoundControl<MobilePaneLayoutEditor>?
  #endif
  func show(_ model: PaneArrangerButton?, in context: TabCtx) {
    (source, ctx, ctx.presentationAnchor) = (model, context, self)
    #if os(macOS)
      if content != nil { if model == nil { content = nil } else { open() } }
    #else
      if let model { editor?.apply(makeEditor(model), in: context) } else { sheet?.dismiss() }
    #endif
  }
  func open() {
    #if os(macOS)
      guard let source else { return }
      mount(MacAttachedPanel<MacSheetPanel>(
        make: { dismiss in
          let view = PaneEditorView().tabWith { $0.dismiss = dismiss }
          return MacSheetPanel(view, size: NSSize(width: 530, height: 445), defaultButton: view.done, firstResponder: view.done, id: "arrange-panes-sheet")
        }, update: { ($0.contentView as? PaneEditorView)?.show(source, in: $1) }, dismissed: { [weak self] in self?.content = nil }), in: ctx)
    #else
      guard let source, sheet == nil else { return }
      sheet = ctx.presentSheet("Arrange Panes", showsDone: false, onDismiss: { [weak self] in
        guard let self else { return }
        let act = afterDismiss
        (sheet, afterDismiss) = (nil, nil)
        act?()
      }) { env in
        let view = makeEditor(source).makeView(in: env)
        editor = view
        return view
      }
    #endif
  }
  #if os(iOS)
    private func makeEditor(_ src: PaneArrangerButton) -> MobilePaneLayoutEditor {
      MobilePaneLayoutEditor(source: src) { [weak self] after in
        self?.afterDismiss = after
        self?.sheet?.dismiss()
      }
    }
  #endif
}
struct PaneArrangementPreview: NativeControlConfiguration {
  let (layout, focused, title, select, move): (PaneLayout<String>, String, (String) -> String, (String) -> Void, (String, String, TabPaneEdge?) -> Void)
  typealias Control = PanePreviewView
  typealias Coordinator = Void
  func makeControl(context: Context) -> Control { Control() }
  func refresh(_ view: Control, context: Context) { view.show(self, in: context.environment) }
}
final class PanePreviewView: NativeLayoutView {
  private var (tree, measured, frames): (PaneLayout<String>?, CGRect?, [PaneGeometry<String>.Pane]) = (nil, nil, [])
  private(set) var buttons: [String: PanePreviewButton] = [:]
  private let highlight = CALayer()
  private(set) var highlightedRegion: CGRect?
  private var (select, move): (((String) -> Void)?, ((String, String, TabPaneEdge?) -> Void)?) = (nil, nil)
  override init(frame: CGRect) {
    super.init(frame: frame)
    (highlight.cornerRadius, highlight.isHidden, highlight.zPosition) = (5, true, 1)
    addSublayer(highlight)
  }
  override func preferredSize(in lim: ControlSizeLimit) -> CGSize { CGSize(width: lim.width ?? 490, height: max(110, lim.height ?? 156)) }
  func show(_ preview: PaneArrangementPreview, in env: TabCtx) {
    (select, move) = (preview.select, preview.move)
    let keys = preview.layout.keys
    if tree != preview.layout {
      endDrag()
      (tree, measured) = (preview.layout, nil)
      tabPrune(in: &buttons, keep: Set(keys))
      for key in keys { _ = tabSync(in: &buttons, key) { PanePreviewButton(key: key, owner: self) } }
      setAccessibleElements(keys.compactMap { buttons[$0] })
      placeButtons()
    }
    let style = PanePreviewButton.Style(env)
    highlight.backgroundColor = style.accent.cgColor.copy(alpha: 0.26)
    for (idx, key) in keys.enumerated() {
      buttons[key]?.show(title: preview.title(key), number: keys.count > 1 ? idx + 1 : nil, selected: key == preview.focused, style: style)
    }
  }
  func activate(_ key: String) { if buttons[key] != nil { select?(key) } }
  func drag(_ src: String, to loc: CGPoint, commit: Bool) {
    placeButtons()
    guard buttons[src] != nil, let hit = TabTileDrop.find(in: frames, at: loc), hit.id != src else {
      endDrag()
      return
    }
    if commit {
      endDrag()
      move?(src, hit.id, hit.isCenter ? nil : hit.edge)
    } else { setHighlight(hit.highlight) }
  }
  func endDrag() { setHighlight(nil) }
  private func setHighlight(_ region: CGRect?) {
    guard highlightedRegion != region else { return }
    highlightedRegion = region
    withoutLayerAnimations {
      if let region { highlight.frame = tabLayerFrame(region) }
      highlight.isHidden = region == nil
    }
  }
  private func placeButtons() {
    guard measured != bounds, let tree else { return }
    (measured, frames) = (bounds, tree.geometry(in: bounds).panes)
    endDrag()
    for pane in frames {
      let box = pane.frame
      buttons[pane.key]?.place(in: box.insetBy(dx: min(2, box.width / 2), dy: min(2, box.height / 2)))
    }
  }
  override func arrange(in rect: CGRect) { placeButtons() }
}
final class PanePreviewButton: ContentButton {
  let key: String
  private weak var owner: PanePreviewView?
  private var last: Key?
  #if os(macOS)
    private var (pressedAt, dragging): (CGPoint?, Bool) = (nil, false)
  #endif
  init(key: String, owner: PanePreviewView) {
    (self.key, self.owner) = (key, owner)
    super.init(frame: .zero)
    identify("arrange-pane-\(key)")
    #if os(macOS)
      (wantsLayer, isBordered, alignment, target, action) = (true, false, .center, self, #selector(activate))
      cell?.wraps = true
    #else
      addTarget(self, action: #selector(activate), for: .primaryActionTriggered)
      addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(pan(_:))))
      titleLabel?.numberOfLines = 2
      titleLabel?.textAlignment = .center
    #endif
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  @objc private func activate() { owner?.activate(key) }
  struct Style: Equatable {
    let (primary, secondary, accent, badgeFill): (NativeColor, NativeColor, NativeColor, NativeColor)
    let (fontSize, badgeSize, bold, locale): (CGFloat, CGFloat, Bool, Locale)
    init(_ env: TabCtx) {
      (primary, secondary, accent, badgeFill) = (
        NativeColor.primaryText.resolved(in: env), NativeColor.secondaryText.resolved(in: env),
        NativeColor.systemAccent.resolved(in: env), NativeColor.secondaryText.applyingOpacity(0.12).resolved(in: env))
      (fontSize, badgeSize, bold, locale) = (env.font(.callout).pointSize, env.font(.caption2).pointSize, env.legibilityWeight == .bold, env.locale)
    }
  }
  private struct Key: Equatable { let (title, num, sel, style): (String, Int?, Bool, Style) }
  func show(title: String, number: Int?, selected: Bool, style: Style) {
    let next = Key(title: title, num: number, sel: selected, style: style)
    guard next != last else { return }
    last = next
    let tone = selected ? style.accent : style.secondary
    setSurface(background: tone.withAlphaComponent(selected ? 0.13 : 0.09), border: tone.withAlphaComponent(selected ? 1 : 0.35), borderWidth: 1, cornerRadius: 5, continuous: false)
    configureAccessibility(label: number.map { "\(style.locale.loc("Pane \($0)")), \(title)" } ?? title, role: .button, selected: selected)
    let text = NSMutableAttributedString(string: "")
    if let number {
      text.append(NSAttributedString(string: " \(number) ", attributes: [.font: NativeFont.monospacedDigit(size: style.badgeSize, weight: .semibold), .foregroundColor: style.primary, .backgroundColor: style.badgeFill]))
      text.append(NSAttributedString(string: " "))
    }
    text.append(NSAttributedString(string: title, attributes: [.foregroundColor: style.primary, .font: NativeFont.systemFont(ofSize: style.fontSize, weight: selected || style.bold ? .semibold : .regular)]))
    setAttributedLabel(text)
    setToolTip(title)
  }
  #if os(macOS)
    override func mouseDown(with event: NSEvent) {
      (pressedAt, dragging) = (event.locationInWindow, false)
      highlight(true)
    }
    override func mouseDragged(with event: NSEvent) {
      guard let start = pressedAt, let owner else { return }
      let pos = event.locationInWindow
      if !dragging && hypot(pos.x - start.x, pos.y - start.y) >= 4 {
        dragging = true
        highlight(false)
      }
      if dragging { owner.drag(key, to: owner.convert(pos, from: nil), commit: false) }
    }
    override func mouseUp(with event: NSEvent) {
      guard pressedAt != nil, let owner else { return }
      pressedAt = nil
      highlight(false)
      let pos = event.locationInWindow
      if dragging {
        dragging = false
        owner.drag(key, to: owner.convert(pos, from: nil), commit: true)
      } else if bounds.contains(convert(pos, from: nil)) { activate() }
    }
    override func cancelOperation(_ sender: Any?) {
      (pressedAt, dragging) = (nil, false)
      highlight(false)
      owner?.endDrag()
    }
  #else
    @objc private func pan(_ rec: UIPanGestureRecognizer) {
      guard let owner else { return }
      switch rec.state {
      case .began, .changed: owner.drag(key, to: rec.location(in: owner), commit: false)
      case .ended: owner.drag(key, to: rec.location(in: owner), commit: true)
      default: owner.endDrag()
      }
    }
  #endif
}
final class PaneEditorView: NativeLayoutView {
  private static let (swapID, newTabID) = ("\u{0}swap", "\u{0}new-tab")
  private static func row() -> NativeStack { .init(.horizontal, spacing: 8, alignment: .center) }
  private static func wrap() -> NativeWrapRow { .init(spacing: 8) }
  private static func lbl(_ style: NativeFont.TextStyle, _ lines: Int = 0) -> NativeLabel { .init(font: .preferredFont(forTextStyle: style), lines: lines) }
  private static func btn(_ id: String, _ sym: String? = nil) -> NativeButton { .init("", symbol: sym, id: id) }
  var dismiss: (((() -> Void)?) -> Void)?
  private var (source, env, moveSrc, placement, partner, placeSig, openSig): (PaneArrangerButton?, TabCtx, String?, TabPaneEdge?, String?, String?, String?) = (nil, .init(), nil, nil, nil, nil, nil)
  let done = NativeButton("", role: .primary, id: "arrange-done")
  private let heading = NativeLabel(font: NativeFont.preferredFont(forTextStyle: .title2).boldVariant())
  private let (selected, info, moveLbl, openLbl) = (lbl(.headline, 1), lbl(.callout), lbl(.body), lbl(.body))
  private let (preview, presetsRow, opsRow, splitRow) = (PanePreviewView(), wrap(), wrap(), wrap())
  private let (moveRow, cancelRow, openRow, selStack, sep) = (row(), row(), row(), NativeStack(.vertical, spacing: 8), NativeRule(.horizontal))
  private let root = NativeStack(.vertical, spacing: 14, insets: .init(20))
  private let (move, hide, close, cancel) = (btn("arrange-move"), btn("arrange-hide"), btn("arrange-close-pane"), btn("arrange-cancel-move"))
  private let (right, down) = (btn("arrange-split-right", "rectangle.split.2x1"), btn("arrange-split-down", "rectangle.split.1x2"))
  private let (placePick, openPick) = (NativeChoicePicker(id: "arrange-placement"), NativeChoicePicker(id: platformValue(mac: "arrange-partner", ios: "arrange-split-partner")))
  private var presetBtns: [PaneArrangement: NativeButton] = [:]
  override init(frame: CGRect) {
    super.init(frame: frame)
    (heading.isHeading, selected.isHeading) = (true, true)
    done.onPress = { [weak self] in self?.dismiss?(nil) }
    hide.onPress = { [weak self] in if let src = self?.source { src.hide?(src.focused) } }
    right.onPress = { [weak self] in self?.addSplit(.right) }
    down.onPress = { [weak self] in self?.addSplit(.below) }
    close.onPress = { [weak self] in if let self, let src = source, let act = src.closeTab { dismiss? { act(src.focused) } } }
    move.onPress = { [weak self] in
      guard let self else { return }
      (moveSrc, placement) = (source?.focused, nil)
      refresh()
      tabAnnounceLayout(placePick)
    }
    cancel.onPress = { [weak self] in
      guard let self else { return }
      moveSrc = nil
      refresh()
      tabAnnounceLayout(move)
    }
    placePick.onSelect = { [weak self] chosen in
      self?.placement = chosen == Self.swapID ? nil : TabPaneEdge(rawValue: chosen)
      self?.refresh()
    }
    openPick.onSelect = { [weak self] chosen in
      guard let self else { return }
      partner = chosen == Self.newTabID ? nil : (source?.available.contains { $0.id == chosen } == true ? chosen : partner)
      refresh()
    }
    let presets = PaneArrangement.allCases.map { preset -> NativeButton in
      let btn = NativeButton("", symbol: preset.symbol, id: "arrange-preset-\(preset.rawValue)") { [weak self] in
        guard let self, let src = source else { return }
        moveSrc = nil
        src.apply(src.layout.arranged(preset), src.focused)
        refresh()
      }
      presetBtns[preset] = btn
      return btn
    }
    TabPlatform.stylePaneEditorActionButtons(presets + [move, hide, close, cancel, right, down])
    presetsRow.setViews(presets)
    opsRow.setViews([move, hide, close])
    splitRow.setViews([right, down])
    let header = Self.row()
    header.append(heading, share: 1)
    header.append(done)
    moveRow.setViews([moveLbl, placePick])
    moveRow.appendSpace()
    cancelRow.append(info, share: 1)
    cancelRow.append(cancel)
    selStack.setViews([selected, opsRow])
    openRow.setViews([openLbl, openPick])
    openRow.appendSpace()
    root.setViews([header, presetsRow])
    root.append(preview, share: 1)
    for sub in [moveRow, cancelRow, selStack, sep, openRow, splitRow] as [NativeView] { root.append(sub) }
    addSubview(root)
  }
  override func preferredSize(in lim: ControlSizeLimit) -> CGSize { root.preferredSize(in: lim) }
  override func arrange(in rect: CGRect) { root.place(in: rect) }
  func show(_ source: PaneArrangerButton, in env: TabCtx) {
    (self.source, self.env) = (source, env)
    tabSetRTL(env.isRightToLeft)
    setInteractionEnabled(env.isEnabled)
    if let moveSrc, !source.layout.keys.contains(moveSrc) { self.moveSrc = nil }
    if let partner, !source.available.contains(where: { $0.id == partner }) { self.partner = nil }
    refresh()
  }
  private func refresh() {
    guard let src = source else { return }
    let (loc, cnt, moving, focusName) = (env.locale, src.layout.keys.count, moveSrc != nil, src.title(src.focused))
    heading.value = loc.loc("Arrange Panes")
    tabWindowTitle(heading.value)
    for (btn, res) in [(done, "Done" as LocalizedStringResource), (move, "Move or Swap…"), (hide, "Hide Pane"), (close, src.closeTitle), (cancel, "Cancel Move"), (right, "Split Right"), (down, "Split Down")] {
      btn.setTitle(loc.locRes(res))
    }
    presetsRow.isHidden = cnt < 2
    for (preset, btn) in presetBtns {
      btn.setTitle(loc.locText(preset.rawValue))
      btn.isHidden = preset == .grid && cnt < 3
    }
    (selStack.isHidden, selected.value) = (moving, focusName)
    selected.setToolTip(focusName)
    hide.setHelp(loc.loc("Keep this tab open in the tab strip"))
    close.setHelp(focusName)
    (move.isHidden, hide.isHidden, close.isHidden, moveRow.isHidden, cancelRow.isHidden) = (cnt < 2, cnt < 2 || src.hide == nil, src.closeTab == nil, !moving, !moving)
    opsRow.isHidden = move.isHidden && hide.isHidden && close.isHidden
    if let moveSrc {
      let prompt = loc.loc("Move \(src.title(moveSrc))")
      moveLbl.value = prompt
      syncPicker(placePick, &placeSig, [(Self.swapID, loc.loc("Swap positions"))] + TabPaneEdge.allCases.map { ($0.rawValue, loc.locText($0.label)) }, placement?.rawValue ?? Self.swapID, prompt)
    }
    info.value = loc.loc("Choose a destination pane in the layout.")
    let hideSplits = moving || src.split == nil
    (splitRow.isHidden, sep.isHidden, openRow.isHidden, openLbl.value) = (hideSplits, hideSplits, hideSplits || src.available.isEmpty || src.insert == nil, loc.loc("Open in split"))
    if !openRow.isHidden {
      syncPicker(openPick, &openSig, [(Self.newTabID, loc.loc("New Tab"))] + src.available.map { ($0.id, $0.displayTitle) }, partner ?? Self.newTabID, openLbl.value)
      openPick.isEnabled = env.isEnabled
    }
    preview.show(PaneArrangementPreview(layout: src.layout, focused: moveSrc ?? src.focused, title: src.title, select: { [weak self] in self?.pickPane($0) }, move: { [weak self] in self?.applyMove($0, to: $1, edge: $2) }), in: env)
    invalidateMeasurement()
  }
  private func pickPane(_ id: String) {
    if let moveSrc { if moveSrc != id { applyMove(moveSrc, to: id, edge: placement) } } else { source?.select(id) }
  }
  private func syncPicker(_ pick: NativeChoicePicker, _ sig: inout String?, _ opts: [(id: String, title: String)], _ sel: String, _ lbl: String) {
    let next = opts.map { "\($0.id)\u{1F}\($0.title)" }.joined(separator: "\u{1E}")
    if sig != next {
      (sig, pick.items) = (next, opts.map { NativeMenuItem(title: $0.title, identifier: $0.id) })
    }
    pick.selectedID = sel
    pick.configureAccessibility(label: lbl, value: pick.selectedTitle)
  }
  private func addSplit(_ edge: TabPaneEdge) {
    guard let src = source else { return }
    let chosen = partner
    partner = nil
    if let chosen, src.available.contains(where: { $0.id == chosen }), let ins = src.insert { ins(chosen, src.focused, edge) } else { src.split?(src.focused, edge.axis) }
    refresh()
  }
  private func applyMove(_ id: String, to target: String, edge: TabPaneEdge?) {
    guard let src = source else { return }
    moveSrc = nil
    src.apply(src.layout.moving(id, to: target, edge: edge), id)
    refresh()
  }
}
#if os(iOS)
  struct MobilePaneLayoutEditor: NativeControlConfiguration {
    let (source, dismiss): (PaneArrangerButton, (((() -> Void)?) -> Void))
    typealias Control = MobilePaneEditorController
    typealias Coordinator = Void
    func makeControl(context: Context) -> Control { Control() }
    func refresh(_ ctrl: Control, context: Context) { ctrl.show(self, in: context.environment) }
  }
  final class MobilePaneEditorController: UIViewController {
    private let editor = PaneEditorView()
    private lazy var scroll = NativeScrollPane(content: editor)
    private var config: MobilePaneLayoutEditor?
    override var canBecomeFirstResponder: Bool { true }
    override func viewDidLoad() {
      super.viewDidLoad()
      (view.backgroundColor, scroll.scrollView.alwaysBounceVertical) = (.systemBackground, false)
      scroll.scrollView.identify("arrange-scroll")
      view.addSubview(scroll)
      for key in [UIKeyCommand.inputEscape, "\r"] { addKeyCommand(UIKeyCommand(input: key, modifierFlags: [], action: #selector(dismissKey(_:)))) }
    }
    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      scroll.place(in: view.safeAreaLayoutGuide.layoutFrame)
    }
    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      becomeFirstResponder()
    }
    func show(_ next: MobilePaneLayoutEditor, in env: TabCtx) {
      loadViewIfNeeded()
      (config, editor.dismiss) = (next, next.dismiss)
      editor.show(next.source, in: env)
    }
    @objc private func dismissKey(_ cmd: UIKeyCommand) { config?.dismiss(nil) }
    override func accessibilityPerformEscape() -> Bool {
      config?.dismiss(nil)
      return true
    }
  }
#endif
