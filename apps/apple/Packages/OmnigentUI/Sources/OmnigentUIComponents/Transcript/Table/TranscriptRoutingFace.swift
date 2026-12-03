#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

#if os(macOS) || os(iOS)
  import SwiftUI

  /// The native controls shared by standalone routing cards and reopened tool groups.
  final class TranscriptRoutingFace: LoopingPlatformView {
    private let heading = RoutingText.label()
    private(set) var tasks: [TranscriptRoutingTask] = []
    private(set) var unavailable: RoutingParagraph?
    private var rtl = false
    private var lastTasks: [SmartRoutingPlan.Task] = []
    private var styleSerial = -1
    private var judging = false
    private var disclosureSymbol = ""
    var toggleRaw: (() -> Void)?
    #if os(macOS)
      private let icon = NSImageView()
      let toggle = MacPressButton(frame: .zero)
      private let progress = NSProgressIndicator()
      override var isFlipped: Bool { true }
    #else
      private let icon = UIImageView()
      let toggle = UIButton(type: .system)
      private let progress = UIActivityIndicatorView(style: .medium)
    #endif

    override init(frame: CGRect) {
      super.init(frame: frame)
      #if os(macOS)
        heading.maximumNumberOfLines = 0
        heading.lineBreakMode = .byWordWrapping
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("smart-routing-card")
        icon.image = NSImage(systemSymbolName: "brain", accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        icon.setAccessibilityElement(false)
        toggle.cell = RoutingDisclosureCell()
        toggle.cell?.setAccessibilityIdentifier("smart-routing-raw")
        toggle.isBordered = false
        toggle.imagePosition = .imageOnly
        toggle.title = ""
        toggle.target = self
        toggle.action = #selector(disclose)
        toggle.setAccessibilityLabel("Show raw routing response")
        toggle.toolTip = "Show raw routing response"
        progress.style = .spinning
        progress.controlSize = .mini
        progress.isIndeterminate = true
        progress.setAccessibilityElement(false)
      #else
        heading.numberOfLines = 0
        heading.lineBreakMode = .byWordWrapping
        accessibilityIdentifier = "smart-routing-card"
        icon.image = UIImage(systemName: "brain")
        icon.contentMode = .scaleAspectFit
        icon.tintColor = .secondaryLabel
        toggle.accessibilityLabel = "Show raw routing response"
        toggle.addTarget(self, action: #selector(disclose), for: .primaryActionTriggered)
        progress.isAccessibilityElement = false
      #endif
      addSubview(icon)
      addSubview(heading)
      addSubview(progress)
      addSubview(toggle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    @objc private func disclose() { toggleRaw?() }

    func clearSelection() {
      for task in tasks { task.removeFromSuperview() }
      tasks.removeAll()
      lastTasks.removeAll()
      unavailable?.removeFromSuperview()
      unavailable = nil
    }

    func show(
      _ plan: SmartRoutingPlan, judging: Bool, output: String?, style: TranscriptNativeTextStyle
    ) {
      let restyled = styleSerial != style.serial || self.judging != judging
      self.judging = judging
      styleSerial = style.serial
      let values = style.environment.values ?? EnvironmentValues()
      rtl = values.layoutDirection == .rightToLeft
      let font = RoutingText.font(style)
      let header = NSMutableAttributedString(
        attributedString: RoutingText.fragment(
          "Smart routing", font: .systemFont(ofSize: font.pointSize, weight: .medium)))
      header.append(
        RoutingText.fragment("  " + plan.status(judging: judging), font: font, secondary: true))
      RoutingText.set(heading, header)
      #if os(macOS)
        let surface = layer
        if judging { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
      #else
        let surface: CALayer? = layer
        if judging { progress.startAnimating() } else { progress.stopAnimating() }
      #endif
      progress.isHidden = !judging
      toggle.isHidden = output == nil
      surface?.backgroundColor = ThemeColor.surface.resolve(in: values).resolve(in: values).cgColor
      surface?.borderColor = ThemeColor.border.resolve(in: values).resolve(in: values).cgColor
      surface?.cornerRadius = Theme.Radius.small
      surface?.borderWidth = values.colorSchemeContrast == .increased ? 1.5 : 0.5

      let displaysTasks = judging || plan.isSized
      let rows = displaysTasks ? plan.tasks : []
      while tasks.count > rows.count { tasks.removeLast().removeFromSuperview() }
      while tasks.count < rows.count {
        let row = TranscriptRoutingTask(frame: .zero)
        tasks.append(row)
        addSubview(row)
      }
      for index in rows.indices
      where restyled || index >= lastTasks.count || lastTasks[index] != rows[index] {
        tasks[index].show(rows[index], judging: judging, font: font)
      }
      lastTasks = rows
      if displaysTasks {
        unavailable?.removeFromSuperview()
        unavailable = nil
      } else {
        let text = unavailable ?? RoutingText.paragraph()
        if unavailable == nil {
          unavailable = text
          addSubview(text)
        }
        RoutingText.set(text, text: output ?? SmartRoutingPlan.missingDecision, font: font)
      }
    }

    func showDisclosure(_ expanded: Bool) {
      let symbol = expanded ? "chevron.down" : (rtl ? "chevron.left" : "chevron.right")
      guard symbol != disclosureSymbol else { return }
      disclosureSymbol = symbol
      let status = expanded ? String(localized: "Expanded") : String(localized: "Collapsed")
      #if os(macOS)
        toggle.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        toggle.setAccessibilityValue(status)
      #else
        toggle.setImage(UIImage(systemName: symbol), for: .normal)
        toggle.accessibilityValue = status
      #endif
    }

    func fit(width: CGFloat) -> CGFloat {
      let inset = min(width / 2, Theme.Spacing.small)
      let room = max(0, width - 2 * inset)
      let gap = Theme.Spacing.extraSmall
      let natural = heading.intrinsicContentSize
      let line = ceil(max(natural.height, Theme.Control.icon))
      let symbol = min(room, line)
      let trailing = toggle.isHidden ? 0 : min(room, line + 2 * gap)
      let spinner = progress.isHidden ? 0 : min(14, line)
      let text = min(ceil(natural.width), max(0, room - symbol - trailing - spinner - 2 * gap))
      var height = line
      if text > 0, text < natural.width {
        let size = CGSize(width: text, height: CGFloat.greatestFiniteMagnitude)
        #if os(macOS)
          height = max(
            line,
            ceil(heading.cell?.cellSize(forBounds: CGRect(origin: .zero, size: size)).height ?? 0))
        #else
          height = max(line, ceil(heading.sizeThatFits(size).height))
        #endif
      }
      var leading = inset
      func place(_ view: LoopingPlatformView, _ length: CGFloat) {
        view.frame = CGRect(
          x: rtl ? width - leading - length : leading, y: inset, width: length, height: height)
        leading += length + gap
      }
      place(icon, symbol)
      place(heading, text)
      if !progress.isHidden { place(progress, spinner) }
      toggle.frame = CGRect(
        x: rtl ? inset : width - inset - trailing, y: inset, width: trailing, height: height)
      var bottom = inset + height
      for row in tasks {
        row.frame = CGRect(
          x: inset, y: bottom + Theme.Spacing.small, width: room,
          height: row.fit(width: room, rtl: rtl))
        bottom = row.frame.maxY
      }
      if let unavailable {
        unavailable.frame = CGRect(
          x: inset, y: bottom + Theme.Spacing.small, width: room,
          height: RoutingText.height(unavailable, width: room))
        bottom = unavailable.frame.maxY
      }
      return bottom + Theme.Spacing.small
    }
  }
#endif

#if os(macOS)
  /// AppKit exposes the cell when the transcript row participates in the accessibility tree.
  private final class RoutingDisclosureCell: NSButtonCell {
    override func accessibilityPerformPress() -> Bool {
      (controlView as? MacPressButton)?.accessibilityPerformPress() ?? false
    }
  }
#endif
