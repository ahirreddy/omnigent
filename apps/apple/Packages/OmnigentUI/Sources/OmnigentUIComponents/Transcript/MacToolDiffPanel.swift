#if os(macOS)
  import AppKit
  import SwiftUI

  /// A selectable patch and its controls, shared by tool rows and change previews.
  final class MacToolDiffPanel: NSView {
    private let files = NSTextField(labelWithString: "")
    private let counts = NSTextField(labelWithString: "")
    private let copyPatch = MacToolCopyButton()
    private let lines = MacToolDiffLines()
    private let remaining = NSTextField(wrappingLabelWithString: "")
    private let expand = MacPressButton(title: "", target: nil, action: nil)
    private var model: DiffView?
    private var rightToLeft = false

    override init(frame: NSRect) {
      super.init(frame: frame)
      files.lineBreakMode = .byTruncatingMiddle
      counts.lineBreakMode = .byTruncatingTail
      copyPatch.cell?.setAccessibilityIdentifier("copy-diff")
      expand.cell = MacPressButton.AccessibleCell()
      expand.cell?.setAccessibilityIdentifier("preview-show-all")
      expand.isBordered = false
      expand.bezelStyle = .inline
      expand.target = self
      expand.action = #selector(showAll)
      remaining.textColor = .secondaryLabelColor
      expand.contentTintColor = .secondaryLabelColor
      for view in [files, counts, copyPatch, lines, remaining, expand] as [NSView] {
        addSubview(view)
      }
      wantsLayer = true
      layer?.cornerRadius = Theme.Radius.medium
      layer?.masksToBounds = true
      layer?.borderWidth = 1
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override var isFlipped: Bool { true }

    func show(_ card: DiffView, environment: EnvironmentValues) {
      model = card
      rightToLeft = environment.layoutDirection == .rightToLeft
      files.stringValue = card.fileNames
      files.toolTip = card.diff.files.joined(separator: "\n")
      files.alignment = rightToLeft ? .right : .left
      files.font =
        Theme.Typography.section.resolve(in: environment.fontResolutionContext).ctFont as NSFont
      layer?.backgroundColor = NSColor(Color(Theme.codeBackground.resolve(in: environment))).cgColor
      layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.6).cgColor
      showCounts(card.diff, environment: environment)
      copyPatch.show(label: String(localized: "Copy diff"), enabled: environment.isEnabled) {
        card.patchText
      }
      lines.show(
        card.diff.lines.prefix(card.maxLines), font: card.codeFont, wraps: card.wrapsLines,
        environment: environment)
      let hidden = card.diff.lines.count - card.maxLines
      remaining.isHidden = hidden <= 0 || card.showAll != nil
      expand.isHidden = hidden <= 0 || card.showAll == nil
      let caption = Font.caption.resolve(in: environment.fontResolutionContext).ctFont as NSFont
      if !remaining.isHidden {
        remaining.font = caption
        remaining.alignment = rightToLeft ? .right : .left
        remaining.stringValue = String(localized: "\(hidden) more lines")
      }
      if !expand.isHidden {
        expand.font = caption
        expand.isEnabled = environment.isEnabled
        expand.title = ShowAllButton.title(hidden)
      }
      needsLayout = true
    }

    private func showCounts(_ diff: DiffSummary, environment: EnvironmentValues) {
      let font =
        Font.caption.monospacedDigit().weight(.medium).resolve(
          in: environment.fontResolutionContext
        ).ctFont as NSFont
      let value = NSMutableAttributedString()
      for (count, sign, tint) in [
        (diff.added, "+", ThemeColor.diffAdded), (diff.removed, "−", ThemeColor.diffRemoved),
      ] where count > 0 {
        let color = NSColor(Color(tint.resolve(in: environment).resolve(in: environment)))
        let prefix = value.length == 0 ? "" : " "
        value.append(
          NSAttributedString(
            string: "\(prefix)\(sign)\(count)", attributes: [.font: font, .foregroundColor: color]))
      }
      counts.attributedStringValue = value
      counts.setAccessibilityLabel(
        String(localized: "\(diff.added) lines added, \(diff.removed) removed"))
    }

    @objc private func showAll() { model?.showAll?() }

    private var headerHeight: CGFloat {
      ceil(
        max(
          files.intrinsicContentSize.height, counts.intrinsicContentSize.height,
          Theme.Control.target) + 2 * Theme.Spacing.extraSmall)
    }

    private func footerHeight(for width: CGFloat) -> CGFloat {
      if !expand.isHidden { return expand.intrinsicContentSize.height + Theme.Spacing.small }
      if !remaining.isHidden {
        return MacToolDetailStyle.height(remaining, width: max(0, width - 2 * Theme.Spacing.small))
          + 2 * Theme.Spacing.small
      }
      return 0
    }

    var naturalWidth: CGFloat {
      let gap = Theme.Spacing.small
      let header =
        Theme.Spacing.medium + files.intrinsicContentSize.width + 3 * gap
        + max(0, counts.intrinsicContentSize.width) + Theme.Control.target
      let footer: CGFloat
      if !expand.isHidden {
        footer = 2 * Theme.Spacing.medium + expand.intrinsicContentSize.width
      } else if !remaining.isHidden {
        footer = 2 * gap + remaining.intrinsicContentSize.width
      } else {
        footer = 0
      }
      return ceil(max(header, footer, lines.size(fitting: nil).width))
    }

    func height(for width: CGFloat) -> CGFloat {
      ceil(headerHeight + 1 + lines.size(fitting: width).height + footerHeight(for: width))
    }

    override func layout() {
      super.layout()
      let width = bounds.width
      let header = headerHeight
      let target = min(width, Theme.Control.target)
      let gap = Theme.Spacing.small
      func frame(_ leading: CGFloat, _ top: CGFloat, _ itemWidth: CGFloat, _ height: CGFloat)
        -> CGRect
      {
        CGRect(
          x: rightToLeft ? width - leading - itemWidth : leading, y: top, width: itemWidth,
          height: height)
      }
      let copyLeading = max(0, width - gap - target)
      copyPatch.frame = frame(copyLeading, (header - target) / 2, target, target)
      let digitSize = counts.intrinsicContentSize
      let countWidth = min(max(0, digitSize.width), max(0, copyLeading - 2 * gap))
      let countX = max(0, copyLeading - gap - countWidth)
      counts.frame = frame(countX, (header - digitSize.height) / 2, countWidth, digitSize.height)
      let labelHeight = files.intrinsicContentSize.height
      let left = min(width, Theme.Spacing.medium)
      files.frame = frame(
        left, (header - labelHeight) / 2, max(0, countX - gap - left), labelHeight)
      let footer = footerHeight(for: width)
      lines.frame = CGRect(
        x: 0, y: header + 1, width: width, height: max(0, bounds.height - header - 1 - footer))
      if !remaining.isHidden {
        remaining.frame = frame(
          gap, lines.frame.maxY + gap, max(0, width - 2 * gap), footer - 2 * gap)
      }
      if !expand.isHidden {
        expand.frame = frame(
          left, lines.frame.maxY, min(max(0, width - 2 * left), expand.intrinsicContentSize.width),
          footer - gap)
      }
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      NSColor.separatorColor.withAlphaComponent(0.6).setFill()
      CGRect(x: 0, y: headerHeight, width: bounds.width, height: 1).fill()
    }
  }
#endif
