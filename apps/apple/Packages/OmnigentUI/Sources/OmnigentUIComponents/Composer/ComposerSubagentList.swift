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
    let measured = view.preferredSize(in: .init(width: width, height: proposal.height))
    return CGSize(width: width, height: measured.height)
  }
}

final class ComposerSubagentListView: NativeLayoutView {
  private static let maximumHeightLimit: CGFloat = 380

  let list: NativeListView<Int, String>
  private var children: [SubagentChild] = []
  private var childrenByID: [String: SubagentChild] = [:]
  private var open: (@MainActor (String) -> Void)?
  private var environment = NativeViewContext()
  private var metrics = SubagentRowView.Metrics(NativeViewContext())
  private var initialized = false

  private var canOpen: Bool { environment.isEnabled && open != nil }

  override init(frame: CGRect) {
    let list = NativeListView<Int, String>(style: .plain, scrolls: true)
    self.list = list
    super.init(frame: frame)
    list.preserveScrollAnchor = true
    list.maximumHeight = Self.maximumHeightLimit
    list.contentInsets = ContentInsets(horizontal: 0, vertical: Theme.Spacing.small)
    list.selectionMode = .single(allowsEmpty: true)
    list.showsSeparators = false
    list.tableView.identify("composer-subagent-list")
    list.makeRow = { _ in SubagentRowView(frame: .zero) }
    list.configureRow = { [weak self] view, id, state in
      guard let self, let row = view as? SubagentRowView, let child = self.childrenByID[id] else {
        return
      }
      row.show(
        child, metrics: self.metrics, environment: self.environment, enabled: self.canOpen,
        selected: state.isSelected)
      row.choose = { [weak self] childID in
        guard let self, self.canOpen else { return }
        self.open?(childID)
      }
    }
    list.rowHeight = .measured(estimated: 38) { [weak self] id, _ in
      guard let self, let child = self.childrenByID[id] else { return 38 }
      return self.metrics.height(for: child)
    }
    #if os(macOS)
      list.highlightStyle = .system
      list.activationPolicy = .none
      list.activatesOnReturn = true
      list.activatesOnSpace = true
      list.allowsInnerControlFocus = true
      list.onActivate = { [weak self] id, activation in
        guard let self, self.canOpen, !activation.commandModifier else { return }
        self.open?(id)
      }
    #else
      list.highlightStyle = .none
      list.activationPolicy = .singleClick
      list.onActivate = { [weak self] id, _ in
        guard let self, self.canOpen else { return }
        self.list.setSelection([])
        self.open?(id)
      }
      list.tableView.contentInsetAdjustmentBehavior = .never
      list.tableView.isPrefetchingEnabled = false
      list.tableView.estimatedRowHeight = 0
    #endif
    addSubview(list)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    list.preferredSize(in: limit)
  }

  override func arrange(in rect: CGRect) {
    list.place(in: rect)
  }

  func show(_ next: ComposerSubagentList, environment nextEnvironment: NativeViewContext) {
    let previous = children
    let oldHeights = Dictionary(
      previous.map { ($0.id, metrics.height(for: $0)) }, uniquingKeysWith: { first, _ in first })
    let nextMetrics = SubagentRowView.Metrics(nextEnvironment)
    let metricsChanged = metrics != nextMetrics
    let restyle =
      metricsChanged
      || environment.layoutDirection != nextEnvironment.layoutDirection
      || environment.colorScheme != nextEnvironment.colorScheme
      || environment.colorSchemeContrast != nextEnvironment.colorSchemeContrast
      || environment.accessibilityReduceMotion != nextEnvironment.accessibilityReduceMotion
      || (open != nil) != (next.open != nil) || environment.isEnabled != nextEnvironment.isEnabled

    let isFirst = !initialized
    initialized = true
    metrics = nextMetrics
    environment = nextEnvironment
    open = next.open
    children = next.children
    childrenByID = Dictionary(
      next.children.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
    list.tableView.identify("composer-subagent-list", label: next.label)
    list.isEnabled = canOpen
    if !canOpen && !list.selection.isEmpty { list.setSelection([]) }

    guard isFirst || restyle || previous != next.children else { return }

    let validIDs = Set(next.children.map(\.id))
    let keptSelection = list.selection.intersection(validIDs)
    if keptSelection != list.selection { list.setSelection(keptSelection) }

    list.apply(rows: next.children.map(\.id))

    guard !isFirst else { return }
    if metricsChanged {
      list.invalidateRowHeights()
      return
    }
    var resized = Set<String>()
    for child in next.children {
      if let oldHeight = oldHeights[child.id], oldHeight != metrics.height(for: child) {
        resized.insert(child.id)
      }
    }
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

final class SubagentRowView: NativeLayoutView {
  struct Metrics: Equatable {
    let name: NativeFont
    let status: NativeFont
    let tool: NativeFont

    init(_ environment: NativeViewContext) {
      name = environment.font(.callout)
      status = environment.font(.caption1)
      tool = .monospaced(size: status.pointSize)
    }
  }

  #if os(macOS)
    let button = MacPressButton()
  #endif
  fileprivate let icon = NativeIcon(symbol: SubagentRows.symbol)
  fileprivate let name = NativeLabel("", lines: 1)
  fileprivate let subtitle = NativeLabel("", secondary: true, lines: 1)
  fileprivate let status = NativeLabel("", lines: 1)
  fileprivate let dot = NativeView(frame: .zero)
  fileprivate let spinner = NativeSpinner(size: .mini, spinning: false)
  fileprivate var metrics = Metrics(NativeViewContext())
  fileprivate var childID = ""
  fileprivate var rtl = false
  fileprivate var enabled = true
  var choose: (@MainActor (String) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    icon.scaleDown()
    for view in [icon, name, subtitle, status, dot, spinner] as [NativeView] {
      view.configureAccessibility(isElement: false)
      addSubview(view)
    }
    configurePlatformRow()
  }

  func show(
    _ child: SubagentChild, metrics: Metrics, environment: NativeViewContext, enabled: Bool,
    selected: Bool
  ) {
    let changed = childID != child.id
    self.metrics = metrics
    childID = child.id
    self.enabled = enabled
    name.font = metrics.name
    subtitle.font = metrics.tool
    status.font = metrics.status
    name.value = child.name
    subtitle.value = child.composerSubtitle ?? ""
    subtitle.isHidden = child.composerSubtitle == nil
    status.value = child.statusLabel
    let tint = child.composerStatusTint.resolve(in: environment)
    status.textColor = tint
    dot.setSurface(background: tint, cornerRadius: 3, continuous: false)
    rtl = environment.layoutDirection == .rightToLeft
    name.align(rtl ? .right : .left)
    subtitle.align(rtl ? .right : .left)
    status.align(rtl ? .left : .right)
    let busy = child.composerShowsProgress
    spinner.isHidden = !busy
    dot.isHidden = busy
    spinner.isSpinning = busy && !environment.accessibilityReduceMotion
    spinner.setIndicatorTint(tint)
    setOpacity(enabled ? 1 : 0.5)
    applyPlatformRow(
      child, changed: changed, enabled: enabled, selected: selected,
      help: enabled ? "Opens the sub-agent" : nil)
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
    arrangePlatformRow(
      in: rect, edge: edge, leading: leading, trailingEdge: trailingEdge,
      statusSize: statusSize, statusStart: statusStart, statusWidth: statusWidth,
      markStart: markStart, markWidth: markWidth, placed: placed)
  }

  #if os(iOS)
    override func accessibilityActivate() -> Bool {
      guard enabled, !childID.isEmpty, let choose else { return false }
      choose(childID)
      return true
    }
  #endif
}

#if os(macOS)
  typealias MacSubagentRow = SubagentRowView

  extension SubagentRowView.Metrics {
    func firstLine(busy: Bool) -> CGFloat { 15 }
    func height(for child: SubagentChild) -> CGFloat { child.composerSubtitle == nil ? 31 : 46 }
  }

  extension SubagentRowView {
    fileprivate func configurePlatformRow() {
      button.isBordered = false
      button.title = ""
      button.target = self
      button.action = #selector(activate)
      addSubview(button)
      setAccessibilityChildren([button])
    }

    fileprivate func applyPlatformRow(
      _ child: SubagentChild, changed: Bool, enabled: Bool, selected: Bool, help: String?
    ) {
      if changed { button.cancelPress() }
      button.isEnabled = enabled
      button.setToolTip(child.name)
      button.configureAccessibility(
        id: child.composerAccessibilityID, label: child.composerAccessibilityLabel, help: help)
    }

    fileprivate func arrangePlatformRow(
      in rect: CGRect, edge: CGFloat, leading: CGFloat, trailingEdge: CGFloat,
      statusSize: CGSize, statusStart: CGFloat, statusWidth: CGFloat,
      markStart: CGFloat, markWidth: CGFloat,
      placed: (CGFloat, CGFloat, CGFloat, CGFloat) -> CGRect
    ) {
      icon.place(in: placed(edge, 8, 20, 15))
      name.place(in: placed(leading, 8, max(0, markStart - Theme.Spacing.small - leading), 16))
      subtitle.place(in: placed(leading, 25, max(0, trailingEdge - leading), 13))
      status.place(in: placed(statusStart, 9, statusWidth, 14))
      let markFrame = placed(markStart, 8 + (15 - markWidth) / 2, markWidth, markWidth)
      dot.place(in: markFrame)
      spinner.place(in: markFrame)
      button.place(in: rect.insetBy(dx: Theme.Spacing.small, dy: 0))
    }

    @objc private func activate() { choose?(childID) }
  }
#else
  extension SubagentRowView.Metrics {
    func firstLine(busy: Bool) -> CGFloat {
      ceil(max(name.lineHeight, status.lineHeight)) + (busy ? 9.5 : 0)
    }

    func height(for child: SubagentChild) -> CGFloat {
      let subtitle =
        child.composerSubtitle == nil ? 0 : Theme.Spacing.tiny + round(tool.lineHeight)
      return firstLine(busy: child.composerShowsProgress) + subtitle + 2 * Theme.Spacing.small
    }
  }

  extension SubagentRowView {
    fileprivate func configurePlatformRow() { isAccessibilityElement = true }

    fileprivate func applyPlatformRow(
      _ child: SubagentChild, changed: Bool, enabled: Bool, selected: Bool, help: String?
    ) {
      setSurface(background: selected ? .tertiarySystemFill : .clear)
      setToolTip(child.name)
      configureAccessibility(
        id: child.composerAccessibilityID, label: child.composerAccessibilityLabel, help: help,
        role: .button, selected: selected)
      if enabled {
        accessibilityTraits.remove(.notEnabled)
      } else {
        accessibilityTraits.insert(.notEnabled)
      }
    }

    fileprivate func arrangePlatformRow(
      in rect: CGRect, edge: CGFloat, leading: CGFloat, trailingEdge: CGFloat,
      statusSize: CGSize, statusStart: CGFloat, statusWidth: CGFloat,
      markStart: CGFloat, markWidth: CGFloat,
      placed: (CGFloat, CGFloat, CGFloat, CGFloat) -> CGRect
    ) {
      let line = metrics.firstLine(busy: dot.isHidden)
      let nameHeight = ceil(metrics.name.lineHeight)
      let nameTop = Theme.Spacing.small + line - nameHeight
      let statusY = nameTop + metrics.name.ascender - metrics.status.ascender
      let markY = statusY + statusSize.height / 2
      name.place(
        in: placed(leading, nameTop, max(0, markStart - Theme.Spacing.small - leading), nameHeight))
      icon.place(in: placed(edge, Theme.Spacing.small, 20, nameHeight))
      subtitle.place(
        in: placed(
          leading, Theme.Spacing.small + line + Theme.Spacing.tiny,
          max(0, trailingEdge - leading), ceil(metrics.tool.lineHeight)))
      status.place(in: placed(statusStart, statusY, statusWidth, statusSize.height))
      let markFrame = placed(markStart, markY - markWidth / 2, markWidth, markWidth)
      dot.place(in: markFrame)
      spinner.place(in: markFrame)
    }
  }
#endif
