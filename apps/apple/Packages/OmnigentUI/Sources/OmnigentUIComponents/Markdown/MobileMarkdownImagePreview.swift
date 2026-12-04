#if os(iOS)
  import SwiftUI
  import UIKit

  final class MobileChatPhoto {
    let preview: UIImage
    let natural: CGSize
    let original: Data
    let document: ChatImageExport?

    init(data: Data, suggestedName: String?, scale: CGFloat) async throws {
      let thumbnail = await ChatImageThumbnail.decode(data, displayScale: scale)
      try Task.checkCancellation()
      if let thumbnail {
        preview = UIImage(cgImage: thumbnail.pixels)
        natural = thumbnail.natural
      } else if let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 {
        preview = image
        natural = CGSize(
          width: image.size.width * image.scale, height: image.size.height * image.scale)
      } else {
        throw WorkspaceImageError.notAnImage
      }
      original = data
      document = ChatImageExport(data: data, suggestedName: suggestedName)
    }
  }

  struct MobileMarkdownImagePreview: UIViewRepresentable {
    let photo: MobileChatPhoto
    let title: String

    func makeUIView(context: Context) -> Row { Row(frame: .zero) }

    func updateUIView(_ view: Row, context: Context) {
      let environment = context.environment
      view.semanticContentAttribute =
        environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      view.overrideUserInterfaceStyle = environment.colorScheme == .dark ? .dark : .light
      view.show(photo, title: title, enabled: environment.isEnabled)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Row, context: Context) -> CGSize? {
      uiView.size(in: proposal)
    }

    static func dismantleUIView(_ view: Row, coordinator: Void) {
      view.show(nil, title: "", enabled: false)
    }

    final class Row: UIView {
      let preview = TouchPrimaryActionButton(type: .custom)
      let save = TouchPrimaryActionButton(type: .system)
      private let thumbnail = UIImageView()
      private var photo: MobileChatPhoto?
      private weak var viewer: UINavigationController?

      override init(frame: CGRect) {
        super.init(frame: frame)
        preview.accessibilityIdentifier = "chat-image-preview"
        preview.accessibilityHint = "Opens the image larger"
        preview.addTarget(self, action: #selector(enlarge), for: .primaryActionTriggered)
        thumbnail.contentMode = .scaleAspectFit
        thumbnail.clipsToBounds = true
        thumbnail.layer.cornerRadius = Theme.Radius.small
        thumbnail.isAccessibilityElement = false
        thumbnail.isUserInteractionEnabled = false
        preview.addSubview(thumbnail)
        var configuration = UIButton.Configuration.gray()
        configuration.image = UIImage(systemName: "square.and.arrow.down")
        configuration.buttonSize = .small
        save.configuration = configuration
        save.accessibilityLabel = "Save Image…"
        save.accessibilityIdentifier = "chat-image-save"
        save.addTarget(self, action: #selector(saveOriginal), for: .primaryActionTriggered)
        addSubview(preview)
        addSubview(save)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

      func show(_ next: MobileChatPhoto?, title: String, enabled: Bool) {
        if photo !== next {
          viewer?.dismiss(animated: false)
          viewer = nil
          photo = next
          thumbnail.image = next?.preview
        }
        viewer?.overrideUserInterfaceStyle = overrideUserInterfaceStyle
        preview.accessibilityLabel = title.isEmpty ? "Image" : title
        preview.isEnabled = enabled && next != nil
        save.isEnabled = enabled && next?.document != nil
        save.isHidden = next?.document == nil
        accessibilityElements = save.isHidden ? [preview] : [preview, save]
        setNeedsLayout()
      }

      private var saveSize: CGSize {
        save.isHidden ? .zero : save.sizeThatFits(UIView.layoutFittingCompressedSize)
      }

      private func reservation(_ width: CGFloat) -> CGFloat {
        save.isHidden ? 0 : min(width, saveSize.width + Theme.Spacing.extraSmall)
      }

      func size(in proposal: ProposedViewSize) -> CGSize {
        let width = max(0, proposal.width ?? 640)
        guard let photo else { return .zero }
        let reserved = reservation(width)
        let fitted = ChatImageZoom.inlineSize(photo.natural, width: width, reserved: reserved)
        let height = proposal.height.map { max(28, min($0, 256)) } ?? fitted.height
        let controlWidth = min(width, max(28, min(photo.natural.width, 560)) + reserved)
        return CGSize(width: controlWidth, height: max(height, saveSize.height))
      }

      override func layoutSubviews() {
        super.layoutSubviews()
        let reserved = reservation(bounds.width)
        let available = bounds.width - reserved
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let natural = photo?.natural ?? .zero
        let fitted = ChatImageZoom.fitted(
          natural, in: CGSize(width: min(available, 560), height: min(bounds.height, 256)))
        let height = bounds.height
        preview.frame = CGRect(x: rtl ? reserved : 0, y: 0, width: available, height: height)
        thumbnail.bounds = CGRect(origin: .zero, size: fitted)
        thumbnail.center = CGPoint(
          x: rtl ? available - fitted.width / 2 : fitted.width / 2, y: preview.bounds.midY)
        let width = min(bounds.width, saveSize.width)
        save.frame = CGRect(
          x: rtl ? 0 : bounds.width - width, y: 0, width: width, height: saveSize.height)
      }

      @objc private func enlarge() {
        guard let photo, let image = UIImage(data: photo.original),
          viewer?.presentingViewController == nil
        else { return }
        let detail = MobileChatImageViewer(
          image: image, natural: photo.natural, title: preview.accessibilityLabel ?? "Image",
          document: photo.document)
        let navigation = UINavigationController(rootViewController: detail)
        navigation.overrideUserInterfaceStyle = overrideUserInterfaceStyle
        navigation.modalPresentationStyle = .pageSheet
        viewer = navigation
        presentFromFront(navigation)
      }

      @objc private func saveOriginal() {
        if let document = photo?.document { presentImageExport(document) }
      }
    }
  }
#endif
