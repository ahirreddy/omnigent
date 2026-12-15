import OmnigentPlatform

#if os(macOS)
  import AppKit

  /// The pending caption wraps at the chat column's width, independently of the bubble.
  struct TranscriptAwaitingPrompt: Equatable {
    let title: String
    let identifier: String
    let width: CGFloat
    let captionHeight: CGFloat
    let labelFrame: CGRect
    let buttonFrame: CGRect?
    let submission: Submission?

    struct Submission: Equatable {
      let title: String
      let identifier: String
      let isEnabled: Bool
      let unavailableReason: String?

      init?(rowID: String, values: NativeViewContext?) {
        guard let values, let action = values.conversationActions.pendingSubmission?(rowID) else {
          return nil
        }
        title = action.title(locale: values.locale)
        identifier = "message-submit-now-\(rowID)"
        isEnabled = values.isEnabled && action.isEnabled
        unavailableReason = action.unavailableReason
      }
    }

    private static let measuringButton = makeButton()

    static func makeButton() -> NSButton {
      let button = NSButton(title: "", target: nil, action: nil)
      configure(button)
      return button
    }

    static func configure(_ button: NSButton) {
      button.isBordered = true
      button.controlSize = .small
      button.bezelStyle = .rounded
      button.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
    }

    var height: CGFloat { captionHeight + Theme.Spacing.tiny + Theme.Control.target }

    private static let measuringLabel = makeLabel()

    static func makeLabel() -> NSTextField {
      let label = NSTextField(wrappingLabelWithString: "")
      label.alignment = .right
      label.font = .preferredFont(forTextStyle: .caption1)
      label.textColor = .secondaryLabelColor
      return label
    }

    init?(_ message: TranscriptTableTextMessage, style: TranscriptTableTextStyle, width: CGFloat) {
      guard message.row.awaitingAgentSince != nil else { return nil }
      let values = style.environment.values
      submission = Submission(rowID: message.row.id, values: values)
      title = MessageActionRow.awaitingCaption(
        locale: values?.locale ?? .current, reason: submission?.unavailableReason)
      identifier = "awaiting-agent-\(message.row.id)"
      self.width = width
      Self.measuringLabel.stringValue = title
      guard let submission else {
        captionHeight = RoutingText.height(Self.measuringLabel, width: width)
        labelFrame = CGRect(x: 0, y: 0, width: width, height: captionHeight)
        buttonFrame = nil
        return
      }
      Self.measuringButton.title = submission.title
      let size = Self.measuringButton.intrinsicContentSize
      let buttonWidth = min(width, ceil(size.width))
      let buttonHeight = max(Theme.Control.target, ceil(size.height))
      let remaining = width - buttonWidth - Theme.Spacing.small
      let stacked = remaining < 120
      let textWidth = stacked ? width : remaining
      let textHeight = RoutingText.height(Self.measuringLabel, width: textWidth)
      captionHeight =
        stacked
        ? textHeight + Theme.Spacing.tiny + buttonHeight : max(textHeight, buttonHeight)
      labelFrame = CGRect(
        x: 0, y: stacked ? 0 : floor((captionHeight - textHeight) / 2),
        width: textWidth, height: textHeight)
      buttonFrame = CGRect(
        x: width - buttonWidth,
        y: stacked ? captionHeight - buttonHeight : floor((captionHeight - buttonHeight) / 2),
        width: buttonWidth, height: buttonHeight)
    }
  }

  /// Where a text cell puts a message's entries, from their sizes: the cell lays its views out
  /// by it, and a row far from view is measured by it with no views.
  struct TranscriptTableTextFrames: Equatable {
    /// Each entry's frame, top to bottom (``TranscriptTableTextMessage/entries``).
    var entries: [CGRect] = []
    /// A user's bubble.
    var bubble: CGRect?
    /// What shows under a prompt's bubble, at the column's trailing edge.
    var belowBubble: CGRect?
    /// A shared session author's avatar, beside their prompt's bubble.
    var avatar: CGRect?
    /// An answer's "Worked for" line.
    var worked: CGRect?
    /// Where the actions' row starts (under the text, or on the "Worked for" line) and ends.
    var actionsTop: CGFloat = 0
    var actionsLineHeight: CGFloat = 0
    var actionsTrailing: CGFloat = 0
    /// The focus ring and linked-message flash share this rectangle in the text column.
    var content: CGRect = .zero
    var height: CGFloat = 0

    /// - Parameters:
    ///   - role: An answer's entries go down the column; a prompt's sit in a bubble that hugs
    ///     them at its trailing edge.
    ///   - gaps: The gap above each entry.
    ///   - sizes: Each entry's size: an answer's as wide as the column, a prompt's as its own.
    ///   - metrics: The column.
    ///   - workedHeight: The "Worked for" line's height, when an answer has one.
    ///   - belowBubbleSize: The size of what shows under a prompt's bubble, if anything does.
    ///   - hasAvatar: A prompt shows its author's avatar beside its bubble.
    ///   - hasFooter: A settled answer reserves space for its actions.
    ///   - awaitingHeight: A pending prompt reserves its caption and actions even off hover.
    init(
      role: TranscriptTableTextMessage.Role, gaps: [CGFloat], sizes: [CGSize],
      metrics: TranscriptTableTextMetrics, workedHeight: CGFloat?,
      belowBubbleSize: CGSize? = nil, hasAvatar: Bool = false, hasFooter: Bool = true,
      awaitingHeight: CGFloat = 0
    ) {
      actionsTrailing = metrics.columnX + metrics.columnWidth
      switch role {
      case .answer:
        stackAnswer(
          gaps: gaps, sizes: sizes, metrics: metrics, workedHeight: workedHeight,
          hasFooter: hasFooter)
      case .user:
        if hasAvatar {
          let size = TranscriptTableAvatarView.size
          avatar = CGRect(x: actionsTrailing - size, y: 0, width: size, height: size)
        }
        stackPrompt(gaps: gaps, sizes: sizes, metrics: metrics, belowBubbleSize: belowBubbleSize)
        if awaitingHeight > 0 {
          actionsTop = content.maxY
          content.size.height += awaitingHeight
          height += awaitingHeight
        }
      }
    }

    private static func gap(_ gaps: [CGFloat], _ index: Int) -> CGFloat {
      gaps.indices.contains(index) ? gaps[index] : 0
    }

    /// An answer's entries down the column, then its footer.
    private mutating func stackAnswer(
      gaps: [CGFloat], sizes: [CGSize], metrics: TranscriptTableTextMetrics,
      workedHeight: CGFloat?, hasFooter: Bool
    ) {
      var bottom: CGFloat = 0
      for (index, size) in sizes.enumerated() {
        bottom += Self.gap(gaps, index)
        entries.append(
          CGRect(x: metrics.columnX, y: bottom, width: size.width, height: size.height))
        bottom += size.height
      }
      // The footer follows the stack's spacing; without "Worked for" it takes no height and
      // the actions hang into the gap below the text.
      if hasFooter { bottom += Theme.Spacing.small }
      if let workedHeight {
        worked = CGRect(
          x: metrics.columnX, y: bottom, width: metrics.columnWidth / 2, height: workedHeight)
        actionsTop = bottom
        actionsLineHeight = workedHeight
        bottom += workedHeight
      } else {
        actionsTop = bottom - Theme.Spacing.small
      }
      content = CGRect(x: metrics.columnX, y: 0, width: metrics.columnWidth, height: bottom)
      height = (bottom + Theme.Spacing.row).rounded(.up)
    }

    /// A prompt's entries in a bubble that hugs them at the column's trailing edge (before the
    /// avatar, if it has one), then what shows under them.
    private mutating func stackPrompt(
      gaps: [CGFloat], sizes: [CGSize], metrics: TranscriptTableTextMetrics,
      belowBubbleSize: CGSize?
    ) {
      let used = sizes.map(\.width).max() ?? 0
      let bubbleWidth = used + 2 * Theme.Spacing.large
      let trailing = actionsTrailing - (avatar == nil ? 0 : TranscriptTableTextMetrics.avatarLane)
      let bubbleX = trailing - bubbleWidth
      var bottom = Theme.Spacing.bubbleVertical
      for (index, size) in sizes.enumerated() {
        bottom += Self.gap(gaps, index)
        entries.append(
          CGRect(
            x: bubbleX + Theme.Spacing.large, y: bottom, width: size.width, height: size.height))
        bottom += size.height
      }
      let bubbleHeight = bottom + Theme.Spacing.bubbleVertical
      bubble = CGRect(x: bubbleX, y: 0, width: bubbleWidth, height: bubbleHeight)
      // The row's stack spaces what follows the bubble and avatar at its trailing edge: a line,
      // then the actions.
      bottom = max(bubbleHeight, avatar?.maxY ?? 0)
      if let belowBubbleSize {
        bottom += Theme.Spacing.extraSmall
        belowBubble = CGRect(
          x: actionsTrailing - belowBubbleSize.width, y: bottom, width: belowBubbleSize.width,
          height: belowBubbleSize.height)
        bottom += belowBubbleSize.height
      }
      actionsTop = bottom
      // Settled prompts let actions hang into the row gap.
      content = CGRect(
        x: metrics.columnX, y: 0, width: metrics.columnWidth,
        height: bottom + Theme.Spacing.extraSmall)
      height = (bottom + Theme.Spacing.extraSmall + Theme.Spacing.row).rounded(.up)
    }
  }
#endif
