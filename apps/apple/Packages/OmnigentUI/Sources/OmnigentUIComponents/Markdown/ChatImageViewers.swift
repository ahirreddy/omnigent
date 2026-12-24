import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

#if os(macOS)
  extension ChatImageThumbnail {
    @MainActor func imageViewSource() -> NSImage { NSImage(cgImage: pixels, size: natural) }
  }

  final class MacChatImagePanel: NSPanel {
    private let scroll = ImageScrollView()
    private let document: ChatImageExport?
    var allowsSave: (() -> Bool)?

    init(
      image: NSImage, natural: CGSize, title: String, document: ChatImageExport?, owner: NSWindow
    ) {
      self.document = document
      let size = owner.contentLayoutRect.size
      super.init(
        contentRect: CGRect(
          x: 0, y: 0, width: min(960, max(340, size.width)),
          height: min(720, max(240, size.height))), styleMask: [.titled, .resizable],
        backing: .buffered, defer: false)
      self.title = title.isEmpty ? "Image" : title
      isReleasedWhenClosed = false
      isRestorable = false
      minSize = CGSize(width: 320, height: 200)
      scroll.contentView = CenteredClipView()
      scroll.hasVerticalScroller = true
      scroll.hasHorizontalScroller = true
      scroll.autohidesScrollers = true
      scroll.allowsMagnification = true
      scroll.minMagnification = ChatImageZoom.minimum
      scroll.maxMagnification = ChatImageZoom.maximum
      let photo = NSImageView(image: image)
      photo.imageScaling = .scaleAxesIndependently
      photo.setAccessibilityLabel(self.title)
      scroll.natural = natural
      scroll.documentView = photo
      let controls = makeControls()
      guard let root = contentView else { return }
      root.addSubview(scroll)
      root.addSubview(controls)
      scroll.translatesAutoresizingMaskIntoConstraints = false
      controls.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        controls.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
        controls.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
        scroll.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 8),
        scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      ])
    }

    private func makeControls() -> NSStackView {
      let controls = NSStackView()
      if document != nil {
        add(
          "Save Image…", icon: "square.and.arrow.down", action: #selector(saveOriginal),
          to: controls)
      }
      add(
        "Zoom Out", icon: "minus.magnifyingglass", key: "-", action: #selector(zoomOut),
        to: controls)
      add(
        "Fit to Window", icon: "arrow.down.right.and.arrow.up.left", key: "0",
        action: #selector(fit), to: controls)
      add(
        "Zoom In", icon: "plus.magnifyingglass", key: "=", action: #selector(zoomIn), to: controls)
      let done = NSButton(title: "Done", target: self, action: #selector(closeSheet))
      done.setAccessibilityIdentifier("chat-image-done")
      done.keyEquivalent = "\r"
      controls.addArrangedSubview(done)
      defaultButtonCell = done.cell as? NSButtonCell
      initialFirstResponder = done
      return controls
    }

    private func add(
      _ label: String, icon: String, key: String = "", action: Selector, to controls: NSStackView
    ) {
      let button = MacPressButton(title: label, target: self, action: action)
      button.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
      button.imagePosition = .imageOnly
      button.toolTip = label
      button.setAccessibilityLabel(label)
      button.keyEquivalent = key
      button.keyEquivalentModifierMask = key.isEmpty ? [] : .command
      controls.addArrangedSubview(button)
    }

    @objc private func saveOriginal() {
      guard allowsSave?() != false, let document else { return }
      MessageTextExport.save(
        document.data, name: document.filename, type: document.type, from: scroll,
        allowsWrite: allowsSave)
    }

    @objc private func fit() { scroll.magnification = 1 }
    @objc private func zoomOut() {
      scroll.magnification = ChatImageZoom.clamped(scroll.magnification / 1.5)
    }
    @objc private func zoomIn() {
      scroll.magnification = ChatImageZoom.clamped(scroll.magnification * 1.5)
    }
    @objc private func closeSheet() { sheetParent?.endSheet(self) }
    override func cancelOperation(_ sender: Any?) { closeSheet() }

    private final class ImageScrollView: NSScrollView {
      var natural = CGSize.zero

      override func tile() {
        super.tile()
        guard let documentView, natural != .zero else { return }
        let size = ChatImageZoom.fitted(natural, in: contentView.frame.size)
        if documentView.frame.size != size { documentView.setFrameSize(size) }
      }
    }

    private final class CenteredClipView: NSClipView {
      override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let documentView else { return rect }
        let size = documentView.frame.size
        if size.width < rect.width { rect.origin.x = (size.width - rect.width) / 2 }
        if size.height < rect.height { rect.origin.y = (size.height - rect.height) / 2 }
        return rect
      }
    }
  }

  /// The row displays a thumbnail and keeps the original bytes for zoom and export.
  struct MacChatPhoto {
    let original: Data
    let image: NSImage
    var document: ChatImageExport?

    init(data: Data, image: NSImage, suggestedName: String?) {
      self.image = image
      original = data
      document = ChatImageExport(data: data, suggestedName: suggestedName)
    }

    static func preview(from data: Data) async throws -> NSImage {
      let thumbnail = await ChatImageThumbnail.decode(data)
      try Task.checkCancellation()
      guard let image = thumbnail?.imageViewSource() ?? NSImage(data: data),
        image.size.width > 0, image.size.height > 0
      else { throw WorkspaceImageError.notAnImage }
      return image
    }
  }

  /// The inline preview and its full-size sheet, shared by Markdown images and attachments.
  class MacChatImageView: NSView {
    struct Geometry {
      let natural: CGSize
      let canSave: Bool
    }

    private static let saveWidth: CGFloat = 28
    private static let gap = Theme.Spacing.extraSmall
    private(set) var photo: MacChatPhoto?
    var allowsPhotoAction: (() -> Bool)?
    private var imageTitle = ""
    private weak var sheet: NSWindow?
    let preview = MacPressButton()
    let save = MacPressButton()
    var rightToLeft = false {
      didSet { if rightToLeft != oldValue { needsLayout = true } }
    }
    override var isFlipped: Bool { true }

    override init(frame: CGRect) {
      super.init(frame: frame)
      setAccessibilityElement(false)
      preview.isBordered = false
      preview.imagePosition = .imageOnly
      preview.image = nil
      preview.imageScaling = .scaleProportionallyDown
      preview.wantsLayer = true
      preview.layer?.cornerRadius = Theme.Radius.small
      preview.layer?.masksToBounds = true
      preview.target = self
      preview.action = #selector(enlarge)
      preview.toolTip = "Click to enlarge"
      preview.setAccessibilityHelp("Opens the image larger")
      preview.setAccessibilityIdentifier("chat-image-preview")
      save.bezelStyle = .accessoryBarAction
      save.imagePosition = .imageOnly
      save.image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil)
      save.target = self
      save.action = #selector(saveOriginal)
      save.toolTip = "Save the original image"
      save.setAccessibilityLabel("Save Image…")
      save.setAccessibilityIdentifier("chat-image-save")
      addSubview(preview)
      addSubview(save)
      preview.isHidden = true
      save.isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ next: MacChatPhoto?, title: String, enabled: Bool) {
      if photo?.image !== next?.image {
        preview.cancelPress()
        save.cancelPress()
        closePreview()
        preview.image = next?.image
        needsLayout = true
      }
      photo = next
      imageTitle = title
      preview.setAccessibilityLabel(title.isEmpty ? "Image" : title)
      preview.isHidden = next == nil
      preview.isEnabled = enabled && next != nil
      save.isHidden = next?.document == nil
      save.isEnabled = enabled && next?.document != nil
    }

    static func size(_ geometry: Geometry?, width: CGFloat) -> CGSize {
      let width = max(width, 0)
      guard let geometry else { return CGSize(width: min(160, width), height: 120) }
      let reserved = geometry.canSave ? min(width, saveWidth + gap) : 0
      return ChatImageZoom.inlineSize(geometry.natural, width: width, reserved: reserved)
    }

    override func layout() {
      super.layout()
      let reserved = photo?.document == nil ? 0 : min(bounds.width, Self.saveWidth + Self.gap)
      preview.frame = CGRect(
        x: rightToLeft ? reserved : 0, y: 0, width: bounds.width - reserved, height: bounds.height)
      let saveWidth = min(bounds.width, Self.saveWidth)
      save.frame = CGRect(
        x: rightToLeft ? 0 : bounds.width - saveWidth, y: 0, width: saveWidth, height: 28)
    }

    func closePreview() {
      if let sheet { sheet.sheetParent?.endSheet(sheet) }
      sheet = nil
    }

    @objc private func enlarge() {
      guard allowsPhotoAction?() != false, let photo, let image = NSImage(data: photo.original),
        let parent = unsafe window, parent.attachedSheet == nil
      else { return }
      let sheet = MacChatImagePanel(
        image: image, natural: photo.image.size, title: imageTitle, document: photo.document,
        owner: parent)
      sheet.allowsSave = allowsPhotoAction
      self.sheet = sheet
      parent.beginSheet(sheet)
    }

    @objc private func saveOriginal() {
      guard allowsPhotoAction?() != false, let document = photo?.document else { return }
      MessageTextExport.save(
        document.data, name: document.filename, type: document.type, from: self,
        allowsWrite: allowsPhotoAction)
    }

  }

  struct MacMarkdownImagePreview: NativeControlConfiguration {
    let photo: MacChatPhoto
    let title: String

    typealias Coordinator = Void
    typealias Control = MacChatImageView
    func makeControl(context: Context) -> MacChatImageView { MacChatImageView(frame: .zero) }

    func refresh(_ view: MacChatImageView, context: Context) {
      view.rightToLeft = context.environment.layoutDirection == .rightToLeft
      view.show(photo, title: title, enabled: context.environment.isEnabled)
    }

    func measure(_ proposal: ControlSizeLimit, control nsView: MacChatImageView, context: Context)
      -> CGSize?
    {
      MacChatImageView.size(
        .init(natural: photo.image.size, canSave: photo.document != nil),
        width: proposal.width ?? .greatestFiniteMagnitude)
    }

    static func releaseControl(_ view: MacChatImageView, coordinator: Void) {
      view.show(nil, title: "", enabled: false)
    }
  }
#endif

#if os(iOS)
  /// UIKit owns the pinch, pan, and zoomed content offset of the full-resolution image.
  final class MobileChatImageViewer: UIViewController, UIScrollViewDelegate {
    private let natural: CGSize
    private let document: ChatImageExport?
    let scroll = UIScrollView()
    let imageView: UIImageView
    private var viewport: CGSize = .zero
    private var establishingViewport = false

    init(image: UIImage, natural: CGSize, title: String, document: ChatImageExport?) {
      imageView = UIImageView(image: image)
      self.natural = natural
      self.document = document
      super.init(nibName: nil, bundle: nil)
      self.title = title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = .systemBackground
      view.accessibilityViewIsModal = true
      imageView.contentMode = .scaleAspectFit
      imageView.isAccessibilityElement = true
      imageView.accessibilityLabel = title
      imageView.accessibilityTraits = .image
      scroll.delegate = self
      scroll.minimumZoomScale = ChatImageZoom.minimum
      scroll.maximumZoomScale = ChatImageZoom.maximum
      scroll.contentInsetAdjustmentBehavior = .never
      scroll.accessibilityIdentifier = "chat-image-viewport"
      scroll.addSubview(imageView)
      view.addSubview(scroll)
      let done = UIBarButtonItem(
        systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.close() })
      done.accessibilityIdentifier = "chat-image-done"
      navigationItem.rightBarButtonItem = done
      var items: [UIBarButtonItem] = []
      if document != nil {
        items.append(
          item("Save Image…", "square.and.arrow.down", "chat-image-save", #selector(save)))
        items.append(.flexibleSpace())
      }
      items.append(
        item("Zoom Out", "minus.magnifyingglass", "chat-image-zoom-out", #selector(zoomOut)))
      items.append(.flexibleSpace())
      items.append(
        item(
          "Fit to Window", "arrow.down.right.and.arrow.up.left", "chat-image-fit", #selector(fit)))
      items.append(.flexibleSpace())
      items.append(item("Zoom In", "plus.magnifyingglass", "chat-image-zoom-in", #selector(zoomIn)))
      toolbarItems = items
      navigationController?.setToolbarHidden(false, animated: false)
    }

    private func item(
      _ title: String, _ symbol: String, _ id: String, _ action: Selector
    ) -> UIBarButtonItem {
      let item = UIBarButtonItem(
        image: UIImage(systemName: symbol), style: .plain, target: self, action: action)
      item.accessibilityLabel = title
      item.accessibilityIdentifier = id
      return item
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      let frame = view.safeAreaLayoutGuide.layoutFrame
      guard frame.width > 0, frame.height > 0 else { return }
      let size = frame.size
      guard size != viewport else {
        scroll.frame = frame
        return
      }
      let old = imageView.bounds.size
      let center = scroll.convert(
        CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: imageView)
      let relative = CGPoint(
        x: old.width > 0 ? center.x / old.width : 0.5,
        y: old.height > 0 ? center.y / old.height : 0.5)
      let scale = scroll.zoomScale
      establishingViewport = true
      scroll.frame = frame
      scroll.setZoomScale(1, animated: false)
      let fitted = ChatImageZoom.fitted(natural, in: size)
      imageView.frame = CGRect(origin: .zero, size: fitted)
      scroll.contentSize = fitted
      viewport = size
      scroll.setZoomScale(scale, animated: false)
      establishingViewport = false
      centerImage()
      let inset = scroll.contentInset
      let content = scroll.contentSize
      let offsetX = max(
        -inset.left,
        min(relative.x * content.width - size.width / 2, content.width - size.width + inset.right))
      let offsetY = max(
        -inset.top,
        min(
          relative.y * content.height - size.height / 2, content.height - size.height + inset.bottom
        ))
      scroll.setContentOffset(CGPoint(x: offsetX, y: offsetY), animated: false)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
      if !establishingViewport { centerImage() }
    }

    private func centerImage() {
      let horizontal = max(0, (scroll.bounds.width - scroll.contentSize.width) / 2)
      let vertical = max(0, (scroll.bounds.height - scroll.contentSize.height) / 2)
      scroll.contentInset = UIEdgeInsets(
        top: vertical, left: horizontal, bottom: vertical, right: horizontal)
      imageView.accessibilityValue = Double(scroll.zoomScale).formatted(
        .percent.precision(.fractionLength(0)))
    }

    override var keyCommands: [UIKeyCommand] {
      [
        UIKeyCommand(input: "-", modifierFlags: .command, action: #selector(zoomOut)),
        UIKeyCommand(input: "=", modifierFlags: .command, action: #selector(zoomIn)),
        UIKeyCommand(input: "0", modifierFlags: .command, action: #selector(fit)),
        UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(close)),
      ]
    }

    @objc private func save() { if let document { view.presentImageExport(document) } }

    @objc private func zoomIn() {
      scroll.setZoomScale(ChatImageZoom.clamped(scroll.zoomScale * 1.5), animated: false)
    }
    @objc private func zoomOut() {
      scroll.setZoomScale(ChatImageZoom.clamped(scroll.zoomScale / 1.5), animated: false)
    }
    @objc private func fit() { scroll.setZoomScale(1, animated: false) }
    @objc private func close() { dismiss(animated: true) }
  }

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
