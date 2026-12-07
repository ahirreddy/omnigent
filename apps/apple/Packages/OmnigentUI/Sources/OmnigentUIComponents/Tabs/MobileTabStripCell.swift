#if os(iOS)
  import SwiftUI
  import UIKit

  final class MobileTabStripCell: UICollectionViewCell {
    enum Action {
      case select, close
      case mode(SessionViewMode)
    }
    private let select = TouchPrimaryActionButton(type: .custom)
    private var close: TouchPrimaryActionButton?
    private let icon = MobileTabIcon(frame: .zero)
    private let title = UILabel()
    private var decorations: Decorations?
    private var modes: MobileTabModeSwitch?
    var perform: ((String, Action) -> Void)?
    var commands: ((String) -> [TabMenuEntry.Item])?
    private var hovered = false
    private var display: Display?
    private var environment = EnvironmentValues()

    private struct Decorations {
      let pane = UILabel()
      let audio = UIImageView(image: UIImage(systemName: "speaker.wave.2.fill"))
      let status = MobileTabStripMarks(frame: .zero)

      init(in content: UIView) {
        pane.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        pane.textAlignment = .center
        pane.layer.cornerRadius = 3
        pane.clipsToBounds = true
        pane.backgroundColor = .quaternarySystemFill
        audio.contentMode = .scaleAspectFit
        audio.tintColor = .secondaryLabel
        for view in [pane, audio, status] as [UIView] {
          view.isUserInteractionEnabled = false
          view.isAccessibilityElement = false
          content.addSubview(view)
        }
      }

      func show(number: Int?, marks: TabFaceMarks, in environment: EnvironmentValues) {
        pane.text = number.map(String.init)
        pane.isHidden = number == nil
        audio.isHidden = !marks.audio
        status.show(marks.status, environment: environment)
      }
    }

    private struct Display: Equatable {
      let tab: TabItemState
      let selected: Bool
      let shown: Bool
      let offersModes: Bool
      let compact: Bool
      let scheme: ColorScheme
      let contrast: ColorSchemeContrast
      let theme: OmnigentTheme
      let size: DynamicTypeSize
      let motion: Bool
      let active: Bool
      let help: String
    }

    override init(frame: CGRect) {
      super.init(frame: frame)
      select.isPointerInteractionEnabled = true
      select.addTarget(self, action: #selector(openTab), for: .primaryActionTriggered)
      title.lineBreakMode = .byTruncatingTail
      for child in [icon, title] as [UIView] {
        child.isUserInteractionEnabled = false
        child.isAccessibilityElement = false
      }
      for child in [select, icon, title] as [UIView] {
        contentView.addSubview(child)
      }
      contentView.addGestureRecognizer(
        UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
      select.accessibilityCustomActionsBlock = { [weak self] in
        guard let self, let id = display?.tab.id else { return [] }
        return (commands?(id) ?? []).map { entry in
          UIAccessibilityCustomAction(name: entry.title) { [weak self] _ in
            guard self?.display?.tab.id == id else { return false }
            entry.run()
            return true
          }
        }
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func prepareForReuse() {
      super.prepareForReuse()
      display = nil
      hovered = false
      perform = nil
      commands = nil
      accessibilityElements = nil
    }

    @objc private func openTab() { if let id = display?.tab.id { perform?(id, .select) } }
    @objc private func closeTab() { if let id = display?.tab.id { perform?(id, .close) } }
    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
      setHovered(gesture.state == .began || gesture.state == .changed)
    }
    func setHovered(_ inside: Bool) {
      guard hovered != inside else { return }
      hovered = inside
      updateMarks()
    }

    func isAccessory(at point: CGPoint) -> Bool {
      (close.map { !$0.isHidden && $0.frame.contains(point) } == true)
        || modes.map { !$0.isHidden && $0.frame.contains(point) } == true
    }

    func show(
      _ tab: TabItemState, selected: Bool, shown: Bool, offersModes: Bool,
      environment: EnvironmentValues
    ) {
      self.environment = environment
      let live = selected ? environment.tabStatusDetails?.detail(of: tab.id) : nil
      let next = Display(
        tab: tab, selected: selected, shown: shown, offersModes: offersModes,
        compact: environment.usesPhoneTabMenu,
        scheme: environment.colorScheme, contrast: environment.colorSchemeContrast,
        theme: environment.omnigentTheme,
        size: environment.dynamicTypeSize, motion: environment.accessibilityReduceMotion,
        active: environment.appearsActive, help: TabItemView.help(tab, liveStatus: live))
      guard display != next else { return }
      if tab.id != display?.tab.id { hovered = false }
      display = next
      icon.apply(tab, selected: selected, environment: environment)
      title.text = tab.displayTitle
      title.isHidden = tab.isPinned
      let traits = UITraitCollection(
        preferredContentSizeCategory: UIContentSizeCategory(environment.dynamicTypeSize))
      let size = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits).pointSize
      title.font = .systemFont(ofSize: size, weight: selected || shown ? .medium : .regular)
      title.textColor = selected ? .label : .secondaryLabel
      select.toolTip = next.help
      select.accessibilityLabel = TabItemView.accessibilityLabel(tab)
      select.accessibilityValue = TabItemView.accessibilityValue(tab, isVisibleInOtherPane: shown)
      select.accessibilityIdentifier = "tab-\(tab.kind.rawValue)-\(tab.id)"
      select.accessibilityTraits = selected ? [.button, .selected] : [.button]
      showModes(!tab.isPinned && offersModes ? tab.viewMode : nil)
      updateMarks()
    }

    private func showModes(_ mode: SessionViewMode?) {
      icon.isHidden = mode != nil
      guard let mode else {
        modes?.isHidden = true
        return
      }
      let controls = modes ?? MobileTabModeSwitch(frame: .zero)
      if modes == nil {
        contentView.addSubview(controls)
        controls.choose = { [weak self] side in
          guard let self, let id = display?.tab.id else { return }
          perform?(id, .mode(side))
        }
        modes = controls
      }
      controls.isHidden = false
      controls.show(mode, in: environment)
    }

    private func showClose(_ shown: Bool, tab: TabItemState) {
      guard shown else {
        close?.isHidden = true
        return
      }
      let button: TouchPrimaryActionButton
      if let close {
        button = close
      } else {
        button = TouchPrimaryActionButton(type: .system)
        button.isPointerInteractionEnabled = true
        let symbol = UIImage.SymbolConfiguration(pointSize: 10, weight: .bold)
        button.setImage(UIImage(systemName: "xmark", withConfiguration: symbol), for: .normal)
        button.toolTip = TabCloseButton.help
        button.tintColor = .secondaryLabel
        button.addTarget(self, action: #selector(closeTab), for: .primaryActionTriggered)
        contentView.addSubview(button)
        close = button
      }
      button.isHidden = false
      button.accessibilityIdentifier = TabCloseButton.identifier(tab.id)
      button.accessibilityLabel = TabCloseButton.label(tab.displayTitle)
    }

    private func updateMarks() {
      guard let display else { return }
      let marks = TabFaceMarks(tab: display.tab, selected: display.selected, hovered: hovered)
      if decorations == nil, display.tab.paneNumber != nil || marks.audio || marks.status != .none {
        decorations = Decorations(in: contentView)
      }
      decorations?.show(number: display.tab.paneNumber, marks: marks, in: environment)
      showClose(marks.close && !display.compact, tab: display.tab)
      let surface =
        display.compact
        ? UIColor.secondarySystemFill : UIColor(ThemeColor.surface.resolve(in: environment))
      select.backgroundColor = hovered ? UIColor(ThemeColor.hover.resolve(in: environment)) : .clear
      contentView.backgroundColor =
        display.selected ? surface : display.shown ? surface.withAlphaComponent(0.5) : .clear
      select.layer.cornerRadius = display.compact ? TabMetrics.height / 2 : Theme.Radius.small
      contentView.layer.cornerRadius = select.layer.cornerRadius
      let border = UIColor(ThemeColor.border.resolve(in: environment))
      contentView.layer.borderColor =
        (display.shown ? border.withAlphaComponent(0.6) : border).cgColor
      contentView.layer.borderWidth = display.selected || display.shown ? 0.5 : 0
      var elements: [UIView] = [select]
      if let modes, !modes.isHidden { elements += modes.accessibilityButtons }
      if let close, !close.isHidden { elements.append(close) }
      accessibilityElements = elements
      setNeedsLayout()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let display else { return }
      let pinned = display.tab.isPinned
      let full = contentView.bounds
      select.frame = full
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      func frame(_ leading: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
        CGRect(
          x: rtl ? full.width - leading - width : leading, y: (full.height - height) / 2,
          width: width, height: height)
      }
      let iconSize = Theme.Control.icon
      let pane = decorations?.pane
      let paneWidth: CGFloat =
        pane.flatMap { $0.isHidden ? nil : max(14, $0.intrinsicContentSize.width + 6) } ?? 0
      let gap = Theme.Spacing.small - 2
      let margin = Theme.Spacing.small + 2
      var leading =
        pinned
        ? max(0, (full.width - iconSize - paneWidth - (paneWidth == 0 ? 0 : gap)) / 2) : margin
      if let pane, !pane.isHidden {
        pane.frame = frame(leading, paneWidth, 15)
        leading += paneWidth + gap
      }
      if let modes, !modes.isHidden {
        let width = TabViewModeSwitch.side.width * 2 + 2
        modes.frame = frame(leading, width, TabViewModeSwitch.side.height + 2)
        leading += width + gap
      } else {
        icon.frame = frame(leading, iconSize, iconSize)
        leading += iconSize + gap
      }
      var trailing = full.width - margin
      if let close, !close.isHidden {
        close.frame = frame(
          full.width - TabMetrics.touchTarget, TabMetrics.touchTarget, full.height)
        trailing = min(trailing, full.width - TabMetrics.touchTarget)
      }
      if let decorations {
        for mark in [decorations.status, decorations.audio] as [UIView] where !mark.isHidden {
          trailing -= 12
          mark.frame = frame(trailing, 12, 12)
          trailing -= Theme.Spacing.extraSmall
        }
      }
      title.frame = frame(leading, max(0, trailing - leading), full.height)
    }
  }
#endif
