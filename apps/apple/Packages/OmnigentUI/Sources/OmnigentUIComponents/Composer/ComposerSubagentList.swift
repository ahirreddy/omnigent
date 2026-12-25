import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
final class ComposerSubagentListView: NativeLayoutView {
  static let symbol = "person.2"
  let list = NativeListView<Int, String>(style: .plain, scrolls: true)
  private var (children, childrenByID): ([SubagentChild], [String: SubagentChild]) = ([], [:])
  private var open: (@MainActor (String) -> Void)?
  private var (env, initialized) = (NativeViewContext(), false)
  private var canOpen: Bool { env.isEnabled && open != nil }
  override init(frame: CGRect) {
    super.init(frame: frame)
    (list.preserveScrollAnchor, list.maximumHeight, list.showsSeparators) = (true, 380, false)
    (list.contentInsets, list.selectionMode) = (.edges(0, Gap.small), .single(allowsEmpty: true))
    list.tableView.identify("composer-subagent-list")
    list.makeRow = { _ in SubagentRowView() }
    list.configureRow = { [weak self] view, id, state in
      guard let self, let row = view as? SubagentRowView, let child = childrenByID[id] else {
        return
      }
      row.show(child, env: env, enabled: canOpen, selected: state.isSelected)
      row.choose = { [weak self] childID in if let self, canOpen { open?(childID) } }
    }
    list.rowHeight = .measured(estimated: 38) { [weak self] id, _ in
      guard let self, let child = childrenByID[id] else { return 38 }
      return SubagentRowView.height(for: child, in: env)
    }
    #if os(macOS)
      (list.highlightStyle, list.activationPolicy) = (.system, .none)
      (list.activatesOnReturn, list.activatesOnSpace) = (true, true)
      list.allowsInnerControlFocus = true
      list.onActivate = { [weak self] id, act in
        if let self, canOpen, !act.commandModifier { open?(id) }
      }
    #else
      (list.highlightStyle, list.activationPolicy) = (.none, .singleClick)
      list.onActivate = { [weak self] id, _ in
        guard let self, canOpen else { return }
        list.setSelection([])
        open?(id)
      }
      let table = list.tableView
      table.contentInsetAdjustmentBehavior = .never
      (table.isPrefetchingEnabled, table.estimatedRowHeight) = (false, 0)
    #endif
    addSubview(list)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? 360
    let height = list.preferredSize(in: .init(width: width, height: limit.height)).height
    return CGSize(width: width, height: height)
  }
  override func arrange(in rect: CGRect) { list.place(in: rect) }
  func show(
    children next: [SubagentChild], label: String, open nextOpen: (@MainActor (String) -> Void)?,
    environment nextEnv: NativeViewContext
  ) {
    let (prev, isFirst) = (children, !initialized)
    let fontChanged = env.dynamicTypeSize != nextEnv.dynamicTypeSize
    let restyle =
      fontChanged || env.isRightToLeft != nextEnv.isRightToLeft || env.isDark != nextEnv.isDark
      || env.colorSchemeContrast != nextEnv.colorSchemeContrast
      || env.accessibilityReduceMotion != nextEnv.accessibilityReduceMotion
      || (open != nil) != (nextOpen != nil) || env.isEnabled != nextEnv.isEnabled
    let oldSub = prev.keyed(by: \.id, keepFirst: true).mapValues { $0.composerSubtitle != nil }
    (initialized, env, children, open) = (true, nextEnv, next, nextOpen)
    childrenByID = next.keyed(by: \.id, keepFirst: false)
    list.tableView.identify("composer-subagent-list", label: label)
    list.isEnabled = canOpen
    if !canOpen && !list.selection.isEmpty { list.setSelection([]) }
    guard isFirst || restyle || prev != next else { return }
    list.pruneSelection(Set(next.map(\.id)))
    list.apply(rows: next.map(\.id))
    invalidateMeasurement()
    guard !isFirst else { return }
    if fontChanged {
      list.invalidateRowHeights()
      return
    }
    let resized = Set(next.filter { oldSub[$0.id] == ($0.composerSubtitle == nil) }.map(\.id))
    if !resized.isEmpty { list.invalidateRowHeights(resized) }
  }
  #if os(iOS)
    override var keyCommands: [UIKeyCommand]? {
      guard canOpen else { return [] }
      return [
        (UIKeyCommand.inputUpArrow, #selector(previousChild)),
        (UIKeyCommand.inputDownArrow, #selector(nextChild)),
        ("\r", #selector(openSelectedChild)), (" ", #selector(openSelectedChild)),
      ].map { input, action in
        let key = UIKeyCommand(input: input, modifierFlags: [], action: action)
        key.wantsPriorityOverSystemBehavior = true
        return key
      }
    }
    @objc private func previousChild() { _ = list.moveSelection(by: -1) }
    @objc private func nextChild() { _ = list.moveSelection(by: 1) }
    @objc private func openSelectedChild() {
      guard canOpen, let id = children.first(where: { list.selection.contains($0.id) })?.id else {
        return
      }
      list.setSelection([])
      open?(id)
    }
  #endif
}
final class SubagentRowView: ComposerInteractiveRow {
  private let icon = NativeIcon(symbol: ComposerSubagentListView.symbol)
  private let (name, subtitle, status) = (
    NativeLabel("", lines: 1), NativeLabel("", secondary: true, lines: 1), NativeLabel("", lines: 1)
  )
  private let (dot, spinner) = (NativeView(), NativeSpinner(size: .mini, spinning: false))
  private let (dotSlot, spinnerSlot): (SizedContent, SizedContent)
  private let body: NativeStack
  private var (childID, enabled) = ("", true)
  var choose: (@MainActor (String) -> Void)?
  static func height(for child: SubagentChild, in env: NativeViewContext) -> CGFloat {
    let hasSub = child.composerSubtitle != nil
    #if os(macOS)
      return hasSub ? 46 : 31
    #else
      let cap = env.font(.caption1)
      let line =
        ceil(max(env.font(.callout).lineHeight, cap.lineHeight))
        + (child.composerShowsProgress ? 9.5 : 0)
      let toolH = round(NativeFont.monospaced(size: cap.pointSize).lineHeight)
      return line + (hasSub ? Gap.tiny + toolH : 0) + 2 * Gap.small
    #endif
  }
  override init(frame: CGRect) {
    dotSlot = SizedContent(dot, width: 6, height: 6)
    spinnerSlot = SizedContent(spinner, width: 12, height: 12)
    let mark = hRow(0, [dotSlot, spinnerSlot])
    let top = hRow(Gap.small)
    top.append(name, share: 1)
    top.append(hRow(Gap.extraSmall, [mark, status]))
    let insets: ContentInsets = .edges(Gap.small + Gap.extraSmall, Gap.small)
    body = NativeStack.iconRow(
      icon, fixed: 20, vCol(Gap.tiny, [top, subtitle]), spacing: Gap.small, insets: insets,
      alignment: .start)
    super.init(frame: frame)
    icon.scaleDown()
    body.hitTestBehavior = .ignoreAll
    body.setInteractionEnabled(false)
    body.hideFromAccessibilityTree()
    addSubview(body)
    installRowButton(restrictAccessibilityChildren: true)
    onRowActivate = { [weak self] in
      guard let self, enabled, !childID.isEmpty, let choose else { return false }
      choose(childID)
      return true
    }
  }
  func show(_ child: SubagentChild, env: NativeViewContext, enabled: Bool, selected: Bool) {
    let (changed, cap) = (childID != child.id, env.font(.caption1))
    (childID, self.enabled) = (child.id, enabled)
    name.font = env.font(.callout)
    (subtitle.font, status.font) = (.monospaced(size: cap.pointSize), cap)
    (name.value, status.value) = (child.name, child.statusLabel)
    subtitle.value = child.composerSubtitle ?? ""
    subtitle.isHidden = child.composerSubtitle == nil
    let tint = env.tint(child.composerStatusTint)
    status.textColor = tint
    dot.setSurface(background: tint, cornerRadius: 3, continuous: false)
    name.alignRTL(env.isRightToLeft)
    subtitle.alignRTL(env.isRightToLeft)
    status.alignRTL(!env.isRightToLeft)
    let busy = child.composerShowsProgress
    (spinnerSlot.isHidden, dotSlot.isHidden) = (!busy, busy)
    spinner.isSpinning = busy && !env.accessibilityReduceMotion
    spinner.setIndicatorTint(tint)
    setOpacity(enabled ? 1 : 0.5)
    applyRowAccessibility(
      id: child.composerAccessibilityID, label: child.composerAccessibilityLabel,
      help: enabled ? "Opens the sub-agent" : nil, toolTip: child.name, enabled: enabled,
      selected: selected, cancelPress: changed, highlightSelectedBackground: true)
    requestLayout()
  }
  override func arrange(in rect: CGRect) {
    body.place(in: rect)
    placeRowButton(in: rect.insetBy(dx: Gap.small, dy: 0))
  }
}
#if os(macOS)
  typealias MacSubagentRow = SubagentRowView
#endif
