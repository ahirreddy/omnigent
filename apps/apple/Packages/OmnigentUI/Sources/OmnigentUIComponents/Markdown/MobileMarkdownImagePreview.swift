#if os(iOS)
  import OmnigentPlatform
  import UIKit

  @Observable final class MobileChatPhoto {
    private(set) var preview: UIImage?
    let natural: CGSize
    let original: Data
    let document: ChatImageExport?

    private var source: Thumbnail?
    private let displayScale: CGFloat

    init(data: Data, suggestedName: String?, scale: CGFloat) throws {
      displayScale = scale
      if let source = Thumbnail(data) {
        natural = source.natural
        self.source = source
      } else if let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 {
        natural = CGSize(
          width: image.size.width * image.scale, height: image.size.height * image.scale)
        preview = image
      } else {
        throw WorkspaceImageError.notAnImage
      }
      original = data
      document = ChatImageExport(data: data, suggestedName: suggestedName)
    }

    private actor Thumbnail {
      private let source: ChatImageThumbnail.Source
      let natural: CGSize

      init?(_ data: Data) {
        guard let source = ChatImageThumbnail.Source(data) else { return nil }
        self.source = source
        natural = source.natural
      }

      func prepare(displayScale: CGFloat) -> ChatImageThumbnail? {
        source.thumbnail(displayScale: displayScale)
      }
    }

    func preparePreview() async throws {
      guard let source else { return }
      try Task.checkCancellation()
      let thumbnail = await source.prepare(displayScale: displayScale)
      try Task.checkCancellation()
      if let thumbnail {
        preview = UIImage(cgImage: thumbnail.pixels)
      } else if let image = UIImage(data: original) {
        preview = image
      } else {
        throw WorkspaceImageError.notAnImage
      }
      self.source = nil
    }
  }

  struct MobileMarkdownImagePreview: NativeControlConfiguration {
    let photo: MobileChatPhoto?
    let title: String
    let image: UIImage?

    typealias Coordinator = Void
    typealias Control = Row
    func makeControl(context: Context) -> Row { Row(frame: .zero) }

    func refresh(_ view: Row, context: Context) {
      let environment = context.environment
      view.semanticContentAttribute =
        environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      view.overrideUserInterfaceStyle = environment.colorScheme == .dark ? .dark : .light
      view.backgroundColor =
        photo == nil ? ThemeColor.hover.resolve(in: environment) : .clear
      view.show(photo, image: image, title: title, enabled: environment.isEnabled)
    }

    func measure(_ proposal: ControlSizeLimit, control uiView: Row, context: Context) -> CGSize? {
      uiView.size(in: proposal)
    }

    static func releaseControl(_ view: Row, coordinator: Void) {
      view.show(nil, image: nil, title: "", enabled: false)
    }

    struct Geometry {
      let natural: CGSize
      let save: CGSize?

      static func size(_ geometry: Self?, in proposal: ControlSizeLimit) -> CGSize {
        let width = max(0, proposal.width ?? 640)
        guard let geometry else { return CGSize(width: min(width, 160), height: 120) }
        let reserved = geometry.save.map { min(width, $0.width + Theme.Spacing.extraSmall) } ?? 0
        let fitted = ChatImageZoom.inlineSize(geometry.natural, width: width, reserved: reserved)
        let height = proposal.height.map { max(28, min($0, 256)) } ?? fitted.height
        let controlWidth = min(width, max(28, min(geometry.natural.width, 560)) + reserved)
        return CGSize(width: controlWidth, height: max(height, geometry.save?.height ?? 0))
      }
    }

    final class Row: UIView {
      let preview = TouchPrimaryActionButton(type: .custom)
      let save = TouchPrimaryActionButton(type: .system)
      private let thumbnail = UIImageView()
      private let loading = UIActivityIndicatorView(style: .medium)
      private var photo: MobileChatPhoto?
      private weak var viewer: UINavigationController?

      override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = Theme.Radius.small
        preview.accessibilityHint = "Opens the image larger"
        preview.addTarget(self, action: #selector(enlarge), for: .primaryActionTriggered)
        thumbnail.contentMode = .scaleAspectFit
        thumbnail.clipsToBounds = true
        thumbnail.layer.cornerRadius = Theme.Radius.small
        thumbnail.isAccessibilityElement = false
        thumbnail.isUserInteractionEnabled = false
        preview.addSubview(thumbnail)
        loading.isAccessibilityElement = false
        loading.isUserInteractionEnabled = false
        addSubview(loading)
        var configuration = UIButton.Configuration.gray()
        configuration.image = UIImage(systemName: "square.and.arrow.down")
        configuration.buttonSize = .small
        save.configuration = configuration
        save.accessibilityLabel = "Save Image…"
        save.addTarget(self, action: #selector(saveOriginal), for: .primaryActionTriggered)
        addSubview(preview)
        addSubview(save)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

      func show(_ next: MobileChatPhoto?, image: UIImage?, title: String, enabled: Bool) {
        if photo !== next {
          closePreview()
          photo = next
        }
        thumbnail.image = image
        preview.accessibilityIdentifier = next == nil ? nil : "chat-image-preview"
        save.accessibilityIdentifier = next?.document == nil ? nil : "chat-image-save"
        preview.isHidden = next == nil
        isAccessibilityElement = next == nil
        accessibilityLabel = next == nil ? "Loading image \(title)" : nil
        if image == nil {
          loading.startAnimating()
        } else {
          loading.stopAnimating()
        }
        viewer?.overrideUserInterfaceStyle = overrideUserInterfaceStyle
        preview.accessibilityLabel = title.isEmpty ? "Image" : title
        preview.isEnabled = enabled && next != nil
        save.isEnabled = enabled && next?.document != nil
        save.isHidden = next?.document == nil
        accessibilityElements = next == nil ? nil : (save.isHidden ? [preview] : [preview, save])
        setNeedsLayout()
      }

      private var saveSize: CGSize {
        save.isHidden ? .zero : save.sizeThatFits(UIView.layoutFittingCompressedSize)
      }

      private func reservation(_ width: CGFloat) -> CGFloat {
        save.isHidden ? 0 : min(width, saveSize.width + Theme.Spacing.extraSmall)
      }

      var geometry: Geometry? {
        photo.map { Geometry(natural: $0.natural, save: save.isHidden ? nil : saveSize) }
      }

      func size(in proposal: ControlSizeLimit) -> CGSize { Geometry.size(geometry, in: proposal) }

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
        loading.center = CGPoint(x: preview.frame.midX, y: preview.frame.midY)
        thumbnail.bounds = CGRect(origin: .zero, size: fitted)
        thumbnail.center = CGPoint(
          x: rtl ? available - fitted.width / 2 : fitted.width / 2, y: preview.bounds.midY)
        let width = min(bounds.width, saveSize.width)
        save.frame = CGRect(
          x: rtl ? 0 : bounds.width - width, y: 0, width: width, height: saveSize.height)
      }

      func closePreview() {
        viewer?.dismiss(animated: false)
        viewer = nil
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
