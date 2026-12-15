#if os(iOS)
  import UIKit

  /// Where a text row puts a message from its run's size: an answer's run down the column with
  /// its "Worked for" line under it, a prompt's in a bubble that hugs it at the column's
  /// trailing edge, as ``MessageRowView`` stacks them on touch, where a hidden action row takes
  /// no space.
  struct TranscriptCollectionTextFrames: Equatable {
    var run: CGRect = .zero
    /// A prompt's bubble.
    var bubble: CGRect?
    var avatar: CGRect?
    var strip: CGRect?
    var stripLayout: TranscriptCollectionStripLayout?
    /// An answer's "Worked for" line.
    var worked: CGRect?
    /// The message's own frame in the column: what a linked message's flash tints.
    var content: CGRect = .zero
    var height: CGFloat = 0

    init(
      role: TranscriptTableTextMessage.Role, runSize: CGSize,
      metrics: TranscriptTableTextMetrics, stripLayout: TranscriptCollectionStripLayout? = nil,
      mirrored: Bool = false, hasAvatar: Bool = false, workedHeight: CGFloat?
    ) {
      self.stripLayout = stripLayout
      let bottom: CGFloat
      switch role {
      case .answer:
        run = CGRect(origin: CGPoint(x: metrics.columnX, y: 0), size: runSize)
        strip = stripLayout?.below(run, mirrored: mirrored)
        var height = strip?.maxY ?? run.maxY
        if let workedHeight {
          height += Theme.Spacing.small
          worked = CGRect(
            x: metrics.columnX, y: height, width: metrics.columnWidth, height: workedHeight)
          height += workedHeight
        }
        bottom = height
      case .user:
        let innerWidth = max(runSize.width, stripLayout?.size.width ?? 0)
        let padding = Theme.Spacing.bubbleHorizontal(hasHinge: metrics.hasHinge)
        let bubbleWidth = innerWidth + 2 * padding
        let lane = hasAvatar ? TranscriptTableTextMetrics.avatarLane : 0
        let right = metrics.columnX + metrics.columnWidth
        if hasAvatar {
          let size = lane - Theme.Spacing.small
          avatar = CGRect(
            x: mirrored ? metrics.columnX : right - size, y: 0, width: size, height: size)
        }
        let bubbleX = mirrored ? metrics.columnX + lane : right - lane - bubbleWidth
        let leading = bubbleX + padding
        let gap = stripLayout.map { $0.size.height + Theme.Spacing.small } ?? 0
        if let stripLayout {
          strip = CGRect(
            x: leading + (mirrored ? innerWidth - stripLayout.size.width : 0),
            y: Theme.Spacing.bubbleVertical, width: stripLayout.size.width,
            height: stripLayout.size.height)
        }
        run = CGRect(
          origin: CGPoint(
            x: leading + (mirrored ? innerWidth - runSize.width : 0),
            y: Theme.Spacing.bubbleVertical + gap),
          size: runSize)
        let bubbleHeight = runSize.height + gap + 2 * Theme.Spacing.bubbleVertical
        bubble = CGRect(x: bubbleX, y: 0, width: bubbleWidth, height: bubbleHeight)
        bottom = max(bubbleHeight, avatar?.maxY ?? 0)
      }
      content = CGRect(x: metrics.columnX, y: 0, width: metrics.columnWidth, height: bottom)
      height = (bottom + Theme.Spacing.row).rounded(.up)
    }
  }
#endif
