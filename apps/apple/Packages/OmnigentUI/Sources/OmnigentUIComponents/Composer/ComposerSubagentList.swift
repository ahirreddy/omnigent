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
  private var initialized = false
  #if os(iOS)
    private var metrics = MobileComposerSubagentCell.Metrics(traits: .current)
    private var colors: [ThemeColor: UIColor] = [:]
    private lazy var navigationKeys = [
      (UIKeyCommand.inputUpArrow, #selector(previousChild)),
      (UIKeyCommand.inputDownArrow, #selector(nextChild)),
      ("\r", #selector(openSelectedChild)), (" ", #selector(openSelectedChild)),
    ].map { input, action in
      let key = UIKeyCommand(input: input, modifierFlags: [], action: action)
      key.wantsPriorityOverSystemBehavior = true
      return key
    }
  #endif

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
    #if os(macOS)
      list.highlightStyle = .system
      list.activationPolicy = .none
      list.activatesOnReturn = true
      list.activatesOnSpace = true
      list.allowsInnerControlFocus = true
      list.makeRow = { _ in MacSubagentRow() }
      list.configureRow = { [weak self] view, id, _ in
        guard let self, let cell = view as? MacSubagentRow else { return }
        self.configureMacRow(cell, id: id)
      }
      list.rowHeight = .measured(estimated: 31) { [weak self] id, _ in
        guard let self, let child = self.childrenByID[id] else { return 31 }
        return MacSubagentRow.height(for: child)
      }
      list.onActivate = { [weak self] id, activation in
        guard let self, self.canOpen, !activation.commandModifier else { return }
        self.open?(id)
      }
    #else
      list.highlightStyle = .none
      list.activationPolicy = .singleClick
      list.makeUIKitCell = { _, key in
        MobileComposerSubagentCell(style: .default, reuseIdentifier: key)
      }
      list.configureUIKitCell = { [weak self] cell, id, _ in
        guard let self, let row = cell as? MobileComposerSubagentCell else { return }
        self.configureTouchRow(row, id: id)
      }
      list.rowHeight = .measured(estimated: 46) { [weak self] id, _ in
        guard let self, let child = self.childrenByID[id] else { return 46 }
        return self.metrics.height(for: child)
      }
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

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    list.preferredSize(in: limit)
  }

  override func arrange(in rect: CGRect) {
    list.place(in: rect)
  }

  func show(_ next: ComposerSubagentList, environment nextEnvironment: NativeViewContext) {
    let previous = children
    let oldHeights = Dictionary(
      previous.map { ($0.id, rowHeight(for: $0)) }, uniquingKeysWith: { first, _ in first })
    #if os(macOS)
      let restyle =
        environment.layoutDirection != nextEnvironment.layoutDirection
        || environment.colorScheme != nextEnvironment.colorScheme
        || environment.colorSchemeContrast != nextEnvironment.colorSchemeContrast
        || environment.accessibilityReduceMotion != nextEnvironment.accessibilityReduceMotion
        || (open != nil) != (next.open != nil) || environment.isEnabled != nextEnvironment.isEnabled
    #else
      let traits = UITraitCollection(
        preferredContentSizeCategory: nextEnvironment.dynamicTypeSize.category)
      let nextMetrics = MobileComposerSubagentCell.Metrics(traits: traits)
      let nextPalette = Dictionary(
        uniqueKeysWithValues: [ThemeColor.attention, .failure, .secondary].map {
          ($0, $0.resolve(in: nextEnvironment))
        })
      let metricsChanged = metrics != nextMetrics
      let restyle =
        metricsChanged || colors != nextPalette || (open != nil) != (next.open != nil)
        || environment.isEnabled != nextEnvironment.isEnabled
      metrics = nextMetrics
      colors = nextPalette
    #endif

    let isFirst = !initialized
    initialized = true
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
    #if os(iOS)
      if metricsChanged {
        list.invalidateRowHeights()
        return
      }
    #endif
    var resized = Set<String>()
    for child in next.children {
      if let oldHeight = oldHeights[child.id], oldHeight != rowHeight(for: child) {
        resized.insert(child.id)
      }
    }
    if !resized.isEmpty { list.invalidateRowHeights(resized) }
  }

  private func rowHeight(for child: SubagentChild) -> CGFloat {
    #if os(macOS)
      MacSubagentRow.height(for: child)
    #else
      metrics.height(for: child)
    #endif
  }

  #if os(macOS)
    private func configureMacRow(_ cell: MacSubagentRow, id: String) {
      guard let child = childrenByID[id] else { return }
      cell.show(child, environment: environment, enabled: canOpen)
      cell.choose = { [weak self] childID in self?.open?(childID) }
    }
  #else
    private func configureTouchRow(_ cell: MobileComposerSubagentCell, id: String) {
      guard let child = childrenByID[id] else { return }
      cell.show(
        child, metrics: metrics, tint: colors[child.composerStatusTint] ?? .secondaryLabel,
        enabled: canOpen)
      cell.activate = { [weak self] childID in
        guard let self, self.canOpen else { return }
        self.open?(childID)
      }
    }

    override var keyCommands: [UIKeyCommand]? {
      guard canOpen else { return [] }
      return navigationKeys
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

#if os(macOS)
  final class MacSubagentRow: NSTableCellView {
    let button = MacPressButton()
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let mark = NSView()
    private let progress = NSProgressIndicator()
    private var childID = ""
    private var rtl = false
    private var animates = false
    var choose: ((String) -> Void)?
    override var isFlipped: Bool { true }

    static func height(for child: SubagentChild) -> CGFloat {
      child.composerSubtitle == nil ? 31 : 46
    }

    init() {
      super.init(frame: .zero)
      icon.image = NSImage(systemSymbolName: SubagentRows.symbol, accessibilityDescription: nil)
      icon.contentTintColor = .secondaryLabelColor
      icon.imageScaling = .scaleProportionallyDown
      name.font = .preferredFont(forTextStyle: .callout)
      subtitle.font = .monospacedSystemFont(
        ofSize: NSFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .regular)
      subtitle.textColor = .secondaryLabelColor
      status.font = .preferredFont(forTextStyle: .caption1)
      for field in [name, subtitle, status] {
        field.maximumNumberOfLines = 1
        field.lineBreakMode = .byTruncatingTail
      }
      progress.style = .spinning
      progress.controlSize = .mini
      progress.isDisplayedWhenStopped = true
      mark.wantsLayer = true
      mark.layer?.cornerRadius = 3
      for view in [icon, name, subtitle, status, mark, progress] {
        view.setAccessibilityElement(false)
        addSubview(view)
      }
      button.isBordered = false
      button.title = ""
      button.target = self
      button.action = #selector(activate)
      addSubview(button)
      setAccessibilityElement(false)
      setAccessibilityChildren([button])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ child: SubagentChild, environment: NativeViewContext, enabled: Bool) {
      if childID != child.id { button.cancelPress() }
      childID = child.id
      name.stringValue = child.name
      subtitle.stringValue = child.composerSubtitle ?? ""
      subtitle.isHidden = child.composerSubtitle == nil
      status.stringValue = child.statusLabel
      let tint = child.composerStatusTint.resolve(in: environment)
      status.textColor = tint
      mark.layer?.backgroundColor = tint.cgColor
      rtl = environment.layoutDirection == .rightToLeft
      name.alignment = rtl ? .right : .left
      subtitle.alignment = name.alignment
      status.alignment = rtl ? .left : .right
      progress.isHidden = !child.composerShowsProgress
      mark.isHidden = child.composerShowsProgress
      updateAnimation(child.composerShowsProgress && !environment.accessibilityReduceMotion)
      button.isEnabled = enabled
      button.toolTip = child.name
      button.setAccessibilityLabel(child.composerAccessibilityLabel)
      button.setAccessibilityHelp(enabled ? "Opens the sub-agent" : nil)
      button.setAccessibilityIdentifier(child.composerAccessibilityID)
      alphaValue = enabled ? 1 : 0.5
      needsLayout = true
    }

    private func updateAnimation(_ next: Bool) {
      guard animates != next else { return }
      animates = next
      if next { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      button.cancelPress()
      updateAnimation(false)
    }

    @objc private func activate() { choose?(childID) }

    override func layout() {
      super.layout()
      let inset = Theme.Spacing.small + Theme.Spacing.extraSmall
      let textStart = inset + 20 + Theme.Spacing.small
      let trailing = max(textStart, bounds.width - inset)
      let statusWidth = min(
        ceil(status.intrinsicContentSize.width), max(0, trailing - textStart - 20))
      let statusStart = trailing - statusWidth
      let markWidth: CGFloat = progress.isHidden ? 6 : 12
      let markStart = statusStart - Theme.Spacing.extraSmall - markWidth
      func rect(_ leading: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat) -> NSRect {
        NSRect(
          x: rtl ? bounds.width - leading - width : leading, y: top, width: width, height: height)
      }
      icon.frame = rect(inset, 8, 20, 15)
      name.frame = rect(textStart, 8, max(0, markStart - Theme.Spacing.small - textStart), 16)
      subtitle.frame = rect(textStart, 25, max(0, trailing - textStart), 13)
      status.frame = rect(statusStart, 9, statusWidth, 14)
      let symbolFrame = rect(markStart, 8 + (15 - markWidth) / 2, markWidth, markWidth)
      mark.frame = symbolFrame
      progress.frame = symbolFrame
      button.frame = bounds.insetBy(dx: Theme.Spacing.small, dy: 0)
    }
  }
#endif

#if os(iOS)
  final class MobileComposerSubagentCell: UITableViewCell {
    struct Metrics: Equatable {
      let name: UIFont
      let status: UIFont
      let tool: UIFont

      init(traits: UITraitCollection) {
        name = .preferredFont(forTextStyle: .callout, compatibleWith: traits)
        status = .preferredFont(forTextStyle: .caption1, compatibleWith: traits)
        tool = .monospacedSystemFont(ofSize: status.pointSize, weight: .regular)
      }

      func firstLine(busy: Bool) -> CGFloat {
        // The progress indicator sits on the status text's first baseline.
        ceil(max(name.lineHeight, status.lineHeight)) + (busy ? 9.5 : 0)
      }

      func height(for child: SubagentChild) -> CGFloat {
        let subtitle =
          child.composerSubtitle == nil ? 0 : Theme.Spacing.tiny + round(tool.lineHeight)
        return firstLine(busy: child.composerShowsProgress) + subtitle + 2 * Theme.Spacing.small
      }
    }

    private let symbol = UIImageView(image: UIImage(systemName: SubagentRows.symbol))
    private let name = UILabel()
    private let subtitle = UILabel()
    private let status = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let dot = UIView()
    private let tooltip = UIToolTipInteraction(defaultToolTip: "")
    private var metrics = Metrics(traits: .current)
    private var childID: String?
    var activate: (@MainActor (String) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      backgroundConfiguration = .clear()
      isAccessibilityElement = true
      addInteraction(tooltip)
      symbol.tintColor = .secondaryLabel
      symbol.contentMode = .scaleAspectFit
      subtitle.textColor = .secondaryLabel
      name.lineBreakMode = .byTruncatingTail
      dot.layer.cornerRadius = 3
      spinner.transform = CGAffineTransform(scaleX: 0.65, y: 0.65)
      for view in [symbol, name, subtitle, status, dot, spinner] { contentView.addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    func show(_ child: SubagentChild, metrics: Metrics, tint: UIColor, enabled: Bool) {
      self.metrics = metrics
      childID = child.id
      name.font = metrics.name
      subtitle.font = metrics.tool
      status.font = metrics.status
      name.text = child.name
      subtitle.text = child.composerSubtitle
      subtitle.isHidden = child.composerSubtitle == nil
      status.text = child.statusLabel
      status.textColor = tint
      dot.backgroundColor = tint
      dot.isHidden = child.composerShowsProgress
      spinner.color = tint
      if child.composerShowsProgress { spinner.startAnimating() } else { spinner.stopAnimating() }
      contentView.alpha = enabled ? 1 : 0.5
      tooltip.defaultToolTip = child.name
      accessibilityIdentifier = child.composerAccessibilityID
      accessibilityLabel = child.composerAccessibilityLabel
      accessibilityHint = enabled ? "Opens the sub-agent" : nil
      accessibilityTraits = enabled ? [.button] : [.button, .notEnabled]
      if isSelected { accessibilityTraits.insert(.selected) }
      setNeedsLayout()
    }

    override func setSelected(_ selected: Bool, animated: Bool) {
      let changed = selected != isSelected
      super.setSelected(selected, animated: animated)
      guard changed else { return }
      var background = UIBackgroundConfiguration.clear()
      if selected {
        background.backgroundColor = .tertiarySystemFill
        accessibilityTraits.insert(.selected)
      } else {
        accessibilityTraits.remove(.selected)
      }
      backgroundConfiguration = background
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let width = contentView.bounds.width
      let mirrored = effectiveUserInterfaceLayoutDirection == .rightToLeft
      func frame(_ leading: CGFloat, _ top: CGFloat, _ itemWidth: CGFloat, _ height: CGFloat)
        -> CGRect
      {
        CGRect(
          x: mirrored ? width - leading - itemWidth : leading, y: top, width: itemWidth,
          height: height)
      }
      let edge = Theme.Spacing.small + Theme.Spacing.extraSmall
      let leading = edge + 20 + Theme.Spacing.small
      let line = metrics.firstLine(busy: dot.isHidden)
      let nameTop = Theme.Spacing.small + line - ceil(metrics.name.lineHeight)
      let size = status.intrinsicContentSize
      let markWidth: CGFloat = dot.isHidden ? 16 : 6
      let statusWidth = min(
        size.width, max(0, width - leading - edge - markWidth - Theme.Spacing.extraSmall))
      let trailing = width - edge - statusWidth
      let markX = trailing - Theme.Spacing.extraSmall - markWidth
      let statusY = nameTop + metrics.name.ascender - metrics.status.ascender
      let markY = statusY + size.height / 2
      name.frame = frame(
        leading, nameTop, max(0, markX - Theme.Spacing.small - leading),
        ceil(metrics.name.lineHeight))
      symbol.frame = frame(edge, Theme.Spacing.small, 20, ceil(metrics.name.lineHeight))
      subtitle.frame = frame(
        leading, Theme.Spacing.small + line + Theme.Spacing.tiny,
        max(0, width - leading - edge), ceil(metrics.tool.lineHeight))
      status.frame = frame(trailing, statusY, statusWidth, size.height)
      let mark = frame(markX, markY - markWidth / 2, markWidth, markWidth)
      dot.frame = mark
      spinner.center = CGPoint(x: mark.midX, y: mark.midY)
    }

    override func accessibilityActivate() -> Bool {
      guard let childID, !accessibilityTraits.contains(.notEnabled), let activate else {
        return false
      }
      activate(childID)
      return true
    }
  }
#endif
