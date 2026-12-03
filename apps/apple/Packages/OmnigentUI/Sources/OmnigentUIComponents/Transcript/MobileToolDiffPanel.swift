#if os(iOS)
  import SwiftUI
  import UIKit

  /// A selectable patch with its filename, counts, copy action and folded tail.
  final class MobileToolDiffPanel: UIView {
    private let files = UILabel()
    private let counts = UILabel()
    private let copyPatch = MobileToolCopyButton(type: .system)
    private let lines = MobileToolDiffView()
    private let rule = UIView()
    private let remaining = UILabel()
    private let expand = TouchPrimaryActionButton(type: .system)
    private let help = UIToolTipInteraction()
    private var card: DiffView?
    private var mirrored = false
    private var pixel: CGFloat = 1

    override init(frame: CGRect) {
      super.init(frame: frame)
      clipsToBounds = true
      layer.cornerRadius = Theme.Radius.medium
      layer.cornerCurve = .continuous
      files.lineBreakMode = .byTruncatingMiddle
      files.addInteraction(help)
      counts.isAccessibilityElement = true
      remaining.numberOfLines = 0
      remaining.textColor = .secondaryLabel
      expand.tintColor = .secondaryLabel
      expand.accessibilityIdentifier = "preview-show-all"
      expand.addTarget(self, action: #selector(showAll), for: .primaryActionTriggered)
      copyPatch.accessibilityIdentifier = "copy-diff"
      accessibilityContainerType = .semanticGroup
      for view in [files, counts, copyPatch, lines, rule, remaining, expand] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ next: DiffView, in environment: EnvironmentValues) {
      let patchChanged = card?.diff != next.diff
      card = next
      mirrored = environment.layoutDirection == .rightToLeft
      pixel = 1 / max(1, environment.displayScale)
      let context = environment.fontResolutionContext
      files.font = Theme.Typography.section.resolve(in: context).ctFont as UIFont
      files.textAlignment = mirrored ? .right : .left
      files.text = next.fileNames
      help.defaultToolTip = next.diff.files.joined(separator: "\n")
      copyPatch.show(
        label: String(localized: "Copy diff", locale: environment.locale),
        sourceChanged: patchChanged
      ) { next.patchText }
      copyPatch.isEnabled = environment.isEnabled
      configureCounts(next.diff, in: environment)
      lines.show(
        next.diff.lines.prefix(next.maxLines), font: next.codeFont, wraps: next.wrapsLines,
        in: environment)
      let hidden = next.diff.lines.count - next.maxLines
      remaining.isHidden = hidden <= 0 || next.showAll != nil
      expand.isHidden = hidden <= 0 || next.showAll == nil
      remaining.font = Font.caption.resolve(in: context).ctFont as UIFont
      remaining.textAlignment = mirrored ? .right : .left
      if !remaining.isHidden {
        remaining.text = String(localized: "\(hidden) more lines", locale: environment.locale)
      }
      if !expand.isHidden {
        expand.titleLabel?.font = remaining.font
        expand.setTitle(ShowAllButton.title(hidden), for: .normal)
        expand.isEnabled = environment.isEnabled
      }
      backgroundColor = UIColor(Color(Theme.codeBackground.resolve(in: environment)))
      layer.borderWidth = pixel
      let border = UIColor.separator.withAlphaComponent(0.6)
      layer.borderColor = border.cgColor
      rule.backgroundColor = border
      accessibilityElements = [files, counts, copyPatch, lines, remaining, expand].filter {
        !$0.isHidden
      }
      setNeedsLayout()
    }

    private func configureCounts(_ diff: DiffSummary, in environment: EnvironmentValues) {
      let font =
        Font.caption.monospacedDigit().weight(.medium).resolve(
          in: environment.fontResolutionContext
        ).ctFont as UIFont
      let value = NSMutableAttributedString(string: "")
      for (count, sign, tint) in [
        (diff.added, "+", ThemeColor.diffAdded), (diff.removed, "−", ThemeColor.diffRemoved),
      ] where count > 0 {
        let prefix = value.length == 0 ? "" : " "
        let color = UIColor(tint.resolve(in: environment))
        value.append(
          NSAttributedString(
            string: "\(prefix)\(sign)\(count)", attributes: [.font: font, .foregroundColor: color]))
      }
      counts.attributedText = value
      counts.accessibilityLabel = String(
        localized: "\(diff.added) lines added, \(diff.removed) removed", locale: environment.locale)
    }

    @objc private func showAll() { card?.showAll?() }

    func size(fitting proposal: CGFloat?) -> CGSize {
      let doc = lines.size(fitting: proposal)
      let width =
        proposal
        ?? max(
          doc.width,
          files.intrinsicContentSize.width + counts.intrinsicContentSize.width
            + Theme.Control.target + 2 * Theme.Spacing.medium)
      return CGSize(width: width, height: headerHeight + pixel + doc.height + footerHeight(width))
    }

    private var headerHeight: CGFloat {
      ceil(max(Theme.Control.target, files.font.lineHeight, counts.intrinsicContentSize.height)) + 2
        * Theme.Spacing.extraSmall
    }

    private func footerHeight(_ width: CGFloat) -> CGFloat {
      if !remaining.isHidden {
        return ceil(
          remaining.sizeThatFits(
            CGSize(width: max(1, width - 2 * Theme.Spacing.small), height: .greatestFiniteMagnitude)
          ).height) + 2 * Theme.Spacing.small
      }
      return expand.isHidden
        ? 0 : ceil(expand.titleLabel?.font.lineHeight ?? 0) + Theme.Spacing.small
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let width = bounds.width
      let header = headerHeight
      let gap = Theme.Spacing.small
      let actionSize = min(Theme.Control.target, max(0, width - gap))
      func frame(_ leading: CGFloat, _ top: CGFloat, _ itemWidth: CGFloat, _ itemHeight: CGFloat)
        -> CGRect
      {
        CGRect(
          x: mirrored ? width - leading - itemWidth : leading, y: top, width: itemWidth,
          height: itemHeight)
      }
      let copyX = max(0, width - gap - actionSize)
      copyPatch.frame = frame(copyX, (header - actionSize) / 2, actionSize, actionSize)
      let countWidth = min(ceil(counts.intrinsicContentSize.width), max(0, copyX - gap))
      let countX = max(0, copyX - gap - countWidth)
      counts.frame = frame(countX, 0, countWidth, header)
      let leading = min(width, Theme.Spacing.medium)
      files.frame = frame(leading, 0, max(0, countX - gap - leading), header)
      rule.frame = CGRect(x: 0, y: header, width: width, height: pixel)
      let footer = footerHeight(width)
      lines.frame = CGRect(
        x: 0, y: header + pixel, width: width,
        height: max(0, bounds.height - header - pixel - footer))
      if !remaining.isHidden {
        remaining.frame = frame(
          gap, lines.frame.maxY + gap, max(0, width - 2 * gap), max(0, footer - 2 * gap))
      }
      if !expand.isHidden {
        expand.frame = frame(
          leading, lines.frame.maxY,
          min(
            max(0, width - 2 * leading), ceil(expand.titleLabel?.intrinsicContentSize.width ?? 0)),
          max(0, footer - gap))
      }
    }
  }
#endif
