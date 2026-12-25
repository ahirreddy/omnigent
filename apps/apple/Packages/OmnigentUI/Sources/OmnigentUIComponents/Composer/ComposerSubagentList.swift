import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct ComposerSubagentList: NativeControlConfiguration {
  static let symbol = "person.2"
  let children: [SubagentChild]
  let label: String
  let open: (@MainActor (String) -> Void)?

  typealias Coordinator = Void
  typealias Control = ComposerSubagentListView

  func makeControl(context: Context) -> ComposerSubagentListView {
    ComposerSubagentListView(frame: .zero)
  }

  func refresh(_ view: ComposerSubagentListView, context: Context) {
    view.show(self, environment: context.environment)
  }

  func measure(
    _ proposal: ControlSizeLimit, control view: ComposerSubagentListView, context: Context
  ) -> CGSize? {
    let width = proposal.width ?? 360
    return CGSize(
      width: width,
      height: view.preferredSize(in: .init(width: width, height: proposal.height)).height)
  }
}

final class ComposerSubagentListView: NativeLayoutView {
  let list: NativeListView<Int, String>
  private var children: [SubagentChild] = []
  private var childrenByID: [String: SubagentChild] = [:]
  private var open: (@MainActor (String) -> Void)?
  private var environment = NativeViewContext()
  private var metrics = SubagentRowView.Metrics(NativeViewContext())
  private var initialized = false
  private var canOpen: Bool { environment.isEnabled && open != nil }

  override init(frame: CGRect) {
    list = NativeListView<Int, String>(style: .plain, scrolls: true)
    super.init(frame: frame)
    (list.preserveScrollAnchor, list.maximumHeight, list.showsSeparators) = (true, 380, false)
    list.contentInsets = ContentInsets(horizontal: 0, vertical: Theme.Spacing.small)
    list.selectionMode = .single(allowsEmpty: true)
    list.tableView.identify("composer-subagent-list")
    list.makeRow = { _ in SubagentRowView(frame: .zero) }
    list.configureRow = { [weak self] view, id, state in
      guard let self, let row = view as? SubagentRowView, let child = childrenByID[id] else {
        return
      }
      row.show(
        child, metrics: metrics, environment: environment, enabled: canOpen,
        selected: state.isSelected)
      row.choose = { [weak self] childID in
        guard let self, canOpen else { return }
        open?(childID)
      }
    }
    list.rowHeight = .measured(estimated: 38) { [weak self] id, _ in
      guard let self, let child = childrenByID[id] else { return 38 }
      return metrics.height(for: child)
    }
    #if os(macOS)
      (list.highlightStyle, list.activationPolicy) = (.system, .none)
      (list.activatesOnReturn, list.activatesOnSpace, list.allowsInnerControlFocus) = (
        true, true, true
      )
      list.onActivate = { [weak self] id, activation in
        guard let self, canOpen, !activation.commandModifier else { return }
        open?(id)
      }
    #else
      (list.highlightStyle, list.activationPolicy) = (.none, .singleClick)
      list.onActivate = { [weak self] id, _ in
        guard let self, canOpen else { return }
        list.setSelection([])
        open?(id)
      }
      list.tableView.contentInsetAdjustmentBehavior = .never
      list.tableView.isPrefetchingEnabled = false
      list.tableView.estimatedRowHeight = 0
    #endif
    addSubview(list)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { list.preferredSize(in: limit) }
  override func arrange(in rect: CGRect) { list.place(in: rect) }

  func show(_ next: ComposerSubagentList, environment nextEnvironment: NativeViewContext) {
    let previous = children
    let oldHeights = Dictionary(
      previous.map { ($0.id, metrics.height(for: $0)) }, uniquingKeysWith: { first, _ in first })
    let nextMetrics = SubagentRowView.Metrics(nextEnvironment)
    let metricsChanged = metrics != nextMetrics
    let restyle =
      metricsChanged || environment.layoutDirection != nextEnvironment.layoutDirection
      || environment.colorScheme != nextEnvironment.colorScheme
      || environment.colorSchemeContrast != nextEnvironment.colorSchemeContrast
      || environment.accessibilityReduceMotion != nextEnvironment.accessibilityReduceMotion
      || (open != nil) != (next.open != nil) || environment.isEnabled != nextEnvironment.isEnabled

    let isFirst = !initialized
    (initialized, metrics, environment, children) = (true, nextMetrics, nextEnvironment, next.children)
    open = next.open
    childrenByID = Dictionary(
      next.children.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
    list.tableView.identify("composer-subagent-list", label: next.label)
    list.isEnabled = canOpen
    if !canOpen && !list.selection.isEmpty { list.setSelection([]) }
    guard isFirst || restyle || previous != next.children else { return }

    let keptSelection = list.selection.intersection(Set(next.children.map(\.id)))
    if keptSelection != list.selection { list.setSelection(keptSelection) }
    list.apply(rows: next.children.map(\.id))
    guard !isFirst else { return }
    if metricsChanged {
      list.invalidateRowHeights()
      return
    }
    let resized = Set(
      next.children.compactMap { child in
        oldHeights[child.id].flatMap { $0 != metrics.height(for: child) ? child.id : nil }
      })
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
  struct Metrics: Equatable {
    let name: NativeFont
    let status: NativeFont
    let tool: NativeFont

    init(_ environment: NativeViewContext) {
      name = environment.font(.callout)
      status = environment.font(.caption1)
      tool = .monospaced(size: status.pointSize)
    }

    func firstLine(busy: Bool) -> CGFloat {
      ComposerPlatform.subagentFirstLine(name: name, status: status, busy: busy)
    }

    func height(for child: SubagentChild) -> CGFloat {
      ComposerPlatform.subagentHeight(
        hasSubtitle: child.composerSubtitle != nil, busy: child.composerShowsProgress,
        firstLine: firstLine(busy: child.composerShowsProgress), tool: tool)
    }
  }

  private let icon = NativeIcon(symbol: ComposerSubagentList.symbol)
  private let name = NativeLabel("", lines: 1)
  private let subtitle = NativeLabel("", secondary: true, lines: 1)
  private let status = NativeLabel("", lines: 1)
  private let dot = NativeView(frame: .zero)
  private let spinner = NativeSpinner(size: .mini, spinning: false)
  private var metrics = Metrics(NativeViewContext())
  private var childID = ""
  private var rtl = false
  private var enabled = true
  var choose: (@MainActor (String) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    icon.scaleDown()
    for view in [icon, name, subtitle, status, dot, spinner] as [NativeView] {
      view.configureAccessibility(isElement: false)
      addSubview(view)
    }
    installRowButton(restrictAccessibilityChildren: true)
    onRowActivate = { [weak self] in
      guard let self, enabled, !childID.isEmpty, let choose else { return false }
      choose(childID)
      return true
    }
  }

  func show(
    _ child: SubagentChild, metrics: Metrics, environment: NativeViewContext, enabled: Bool,
    selected: Bool
  ) {
    let changed = childID != child.id
    (self.metrics, childID, self.enabled) = (metrics, child.id, enabled)
    (name.font, subtitle.font, status.font) = (metrics.name, metrics.tool, metrics.status)
    (name.value, subtitle.value, subtitle.isHidden, status.value) = (
      child.name, child.composerSubtitle ?? "", child.composerSubtitle == nil, child.statusLabel
    )
    let tint = child.composerStatusTint.resolve(in: environment)
    status.textColor = tint
    dot.setSurface(background: tint, cornerRadius: 3, continuous: false)
    rtl = environment.layoutDirection == .rightToLeft
    name.align(rtl ? .right : .left)
    subtitle.align(rtl ? .right : .left)
    status.align(rtl ? .left : .right)
    let busy = child.composerShowsProgress
    (spinner.isHidden, dot.isHidden) = (!busy, busy)
    spinner.isSpinning = busy && !environment.accessibilityReduceMotion
    spinner.setIndicatorTint(tint)
    setOpacity(enabled ? 1 : 0.5)
    applyRowAccessibility(
      id: child.composerAccessibilityID, label: child.composerAccessibilityLabel,
      help: enabled ? "Opens the sub-agent" : nil, toolTip: child.name, enabled: enabled,
      selected: selected, cancelPress: changed, highlightSelectedBackground: true)
    requestLayout()
  }

  override func arrange(in rect: CGRect) {
    let width = rect.width
    func placed(_ leading: CGFloat, _ top: CGFloat, _ itemWidth: CGFloat, _ height: CGFloat)
      -> CGRect
    {
      CGRect(
        x: rtl ? width - leading - itemWidth : leading, y: top, width: itemWidth, height: height)
    }
    let edge = Theme.Spacing.small + Theme.Spacing.extraSmall
    let leading = edge + 20 + Theme.Spacing.small
    let trailingEdge = max(leading, width - edge)
    let statusSize = status.intrinsicContentSize
    let markWidth: CGFloat = dot.isHidden ? 12 : 6
    let statusWidth = min(
      ceil(statusSize.width),
      max(0, trailingEdge - leading - markWidth - Theme.Spacing.extraSmall))
    let statusStart = trailingEdge - statusWidth
    let markStart = statusStart - Theme.Spacing.extraSmall - markWidth
    let nameWidth = max(0, markStart - Theme.Spacing.small - leading)
    let markFrame: CGRect
    #if os(macOS)
      icon.place(in: placed(edge, 8, 20, 15))
      name.place(in: placed(leading, 8, nameWidth, 16))
      subtitle.place(in: placed(leading, 25, max(0, trailingEdge - leading), 13))
      status.place(in: placed(statusStart, 9, statusWidth, 14))
      markFrame = placed(markStart, 8 + (15 - markWidth) / 2, markWidth, markWidth)
      placeRowButton(in: rect.insetBy(dx: Theme.Spacing.small, dy: 0))
    #else
      let line = metrics.firstLine(busy: dot.isHidden)
      let nameHeight = ceil(metrics.name.lineHeight)
      let nameTop = Theme.Spacing.small + line - nameHeight
      let statusY = nameTop + metrics.name.ascender - metrics.status.ascender
      name.place(in: placed(leading, nameTop, nameWidth, nameHeight))
      icon.place(in: placed(edge, Theme.Spacing.small, 20, nameHeight))
      subtitle.place(
        in: placed(
          leading, Theme.Spacing.small + line + Theme.Spacing.tiny,
          max(0, trailingEdge - leading), ceil(metrics.tool.lineHeight)))
      status.place(in: placed(statusStart, statusY, statusWidth, statusSize.height))
      markFrame = placed(
        markStart, statusY + (statusSize.height - markWidth) / 2, markWidth, markWidth)
    #endif
    dot.place(in: markFrame)
    spinner.place(in: markFrame)
  }
}

#if os(macOS)
  typealias MacSubagentRow = SubagentRowView
#endif
