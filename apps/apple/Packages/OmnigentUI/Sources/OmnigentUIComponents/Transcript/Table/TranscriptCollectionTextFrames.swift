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
    /// An answer's "Worked for" line.
    var worked: CGRect?
    /// The message's own frame in the column: what a linked message's flash tints.
    var content: CGRect = .zero
    var height: CGFloat = 0

    init(
      role: TranscriptTableTextMessage.Role, runSize: CGSize,
      metrics: TranscriptTableTextMetrics, workedHeight: CGFloat?
    ) {
      switch role {
      case .answer:
        run = CGRect(origin: CGPoint(x: metrics.columnX, y: 0), size: runSize)
        var bottom = runSize.height
        if let workedHeight {
          bottom += Theme.Spacing.small
          worked = CGRect(
            x: metrics.columnX, y: bottom, width: metrics.columnWidth, height: workedHeight)
          bottom += workedHeight
        }
        content = CGRect(x: metrics.columnX, y: 0, width: metrics.columnWidth, height: bottom)
        height = (bottom + Theme.Spacing.row).rounded(.up)
      case .user:
        let bubbleWidth = runSize.width + 2 * Theme.Spacing.large
        let bubbleX = metrics.columnX + metrics.columnWidth - bubbleWidth
        run = CGRect(
          origin: CGPoint(x: bubbleX + Theme.Spacing.large, y: Theme.Spacing.bubbleVertical),
          size: runSize)
        let bubbleHeight = runSize.height + 2 * Theme.Spacing.bubbleVertical
        bubble = CGRect(x: bubbleX, y: 0, width: bubbleWidth, height: bubbleHeight)
        content = CGRect(
          x: metrics.columnX, y: 0, width: metrics.columnWidth, height: bubbleHeight)
        height = (bubbleHeight + Theme.Spacing.row).rounded(.up)
      }
    }
  }
#endif
