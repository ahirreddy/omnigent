#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// A shared prompt's author, using the same initials and colors as ``AuthorAvatar``.
  final class TranscriptCollectionAvatar: UILabel {
    private let help = UIToolTipInteraction()

    override init(frame: CGRect) {
      super.init(frame: frame)
      let bold = UIFont.systemFont(ofSize: 11, weight: .bold)
      font =
        bold.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: 11) } ?? bold
      textAlignment = .center
      textColor = .white
      adjustsFontSizeToFitWidth = true
      minimumScaleFactor = 0.8
      baselineAdjustment = .alignCenters
      clipsToBounds = true
      layer.cornerRadius = frame.height / 2
      isUserInteractionEnabled = true
      addInteraction(help)
      isAccessibilityElement = true
      accessibilityTraits = .staticText
    }

    required init?(coder: NSCoder) { nil }

    func show(author: String) {
      guard help.defaultToolTip != author else { return }
      text = AuthorAvatar.initials(author)
      backgroundColor = NativeColor(hex: AuthorAvatar.color(for: author))
      help.defaultToolTip = author
      accessibilityLabel = author
    }
  }

  extension TranscriptCollectionTextView {
    func placeBubble(_ message: TranscriptTableTextMessage, frames: TranscriptCollectionTextFrames)
    {
      bubbleView.isHidden = frames.bubble == nil
      if let bubble = frames.bubble {
        bubbleView.frame = bubble
        bubbleView.backgroundColor = style.bubble
      }
      placeMessageStrip(message, frames: frames)
      guard let author = message.avatar, let frame = frames.avatar else {
        clearAvatar()
        return
      }
      let view = avatarView ?? TranscriptCollectionAvatar(frame: frame)
      if avatarView == nil {
        avatarView = view
        addSubview(view)
      }
      view.frame = frame
      view.show(author: author)
      view.accessibilityCustomActions = messageAccessibilityActions()
    }

    func clearAvatar() {
      guard let avatarView else { return }
      avatarView.removeFromSuperview()
      self.avatarView = nil
      accessibilityElements = nil
    }
  }
#endif
