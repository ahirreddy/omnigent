import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

private struct ChatImageControlSpec {
  enum Kind { case save, zoomOut, fit, zoomIn }
  let title: String
  let symbol: String
  let id: String
  let key: String
  let kind: Kind
  static func viewerControls(canSave: Bool) -> [Self] {
    let base: [Self] = [
      .init(
        title: "Zoom Out", symbol: "minus.magnifyingglass", id: "chat-image-zoom-out", key: "-",
        kind: .zoomOut),
      .init(
        title: "Fit to Window", symbol: "arrow.down.right.and.arrow.up.left", id: "chat-image-fit",
        key: "0", kind: .fit),
      .init(
        title: "Zoom In", symbol: "plus.magnifyingglass", id: "chat-image-zoom-in", key: "=",
        kind: .zoomIn),
    ]
    guard canSave else { return base }
    return [
      .init(
        title: "Save Image…", symbol: "square.and.arrow.down", id: "chat-image-save", key: "",
        kind: .save)
    ] + base
  }
}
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
          x: 0, y: 0, width: min(960, max(340, size.width)), height: min(720, max(240, size.height))
        ), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
      (
        self.title, isReleasedWhenClosed, isRestorable, minSize, scroll.contentView,
        scroll.hasVerticalScroller, scroll.hasHorizontalScroller, scroll.autohidesScrollers,
        scroll.allowsMagnification, scroll.minMagnification, scroll.maxMagnification
      ) = (
        title.isEmpty ? "Image" : title, false, false, CGSize(width: 320, height: 200),
        CenteredClipView(), true, true, true, true, ChatImageZoom.minimum, ChatImageZoom.maximum
      )
      let photo = NSImageView(image: image)
      photo.imageScaling = .scaleAxesIndependently
      photo.setAccessibilityLabel(self.title)
      (scroll.natural, scroll.documentView) = (natural, photo)
      contentView = PanelLayout(controls: makeControls(), scroll: scroll)
    }
    private func makeControls() -> NSStackView {
      let controls = NSStackView()
      for spec in ChatImageControlSpec.viewerControls(canSave: document != nil) {
        let action: Selector =
          switch spec.kind {
          case .save: #selector(saveOriginal)
          case .zoomOut: #selector(zoomOut)
          case .fit: #selector(fit)
          case .zoomIn: #selector(zoomIn)
          }
        let button = MacPressButton(title: spec.title, target: self, action: action)
        button.image = NSImage(systemSymbolName: spec.symbol, accessibilityDescription: nil)
        (button.imagePosition, button.keyEquivalent, button.keyEquivalentModifierMask) = (
          .imageOnly, spec.key, spec.key.isEmpty ? [] : .command
        )
        button.setToolTip(spec.title)
        button.configureAccessibility(label: spec.title)
        controls.addArrangedSubview(button)
      }
      let done = NSButton(title: "Done", target: self, action: #selector(closeSheet))
      done.setAccessibilityIdentifier("chat-image-done")
      done.keyEquivalent = "\r"
      controls.addArrangedSubview(done)
      (defaultButtonCell, initialFirstResponder) = (done.cell as? NSButtonCell, done)
      return controls
    }
    static func present(
      image: NSImage, natural: CGSize, title: String, document: ChatImageExport?,
      from view: NSView, allowsSave: (() -> Bool)? = nil
    ) -> MacChatImagePanel? {
      guard let parent = unsafe view.window, parent.attachedSheet == nil else { return nil }
      let sheet = MacChatImagePanel(
        image: image, natural: natural, title: title, document: document, owner: parent)
      sheet.allowsSave = allowsSave
      parent.beginSheet(sheet)
      return sheet
    }
    @objc private func saveOriginal() {
      guard allowsSave?() != false, let document else { return }
      MessageTextExport.save(
        document.data, name: document.filename, type: document.type, from: scroll,
        allowsWrite: allowsSave)
    }
    @objc private func fit() { scroll.magnification = 1 }
    @objc private func zoomOut() {
      scroll.magnification = ChatImageZoom.stepped(scroll.magnification, zoomIn: false)
    }
    @objc private func zoomIn() {
      scroll.magnification = ChatImageZoom.stepped(scroll.magnification, zoomIn: true)
    }
    @objc private func closeSheet() { sheetParent?.endSheet(self) }
    override func cancelOperation(_ sender: Any?) { closeSheet() }
    private final class PanelLayout: NativeLayoutView {
      let controls: NSStackView
      let scroll: NSScrollView
      init(controls: NSStackView, scroll: NSScrollView) {
        (self.controls, self.scroll) = (controls, scroll)
        super.init(frame: .zero)
        for child in [scroll, controls] as [NSView] { addSubview(child) }
      }
      override func arrange(in rect: CGRect) {
        let size = controls.fittingSize
        controls.place(x: rect.maxX - 12 - size.width, y: 8, width: size.width, height: size.height)
        let top = controls.frame.maxY + 8
        scroll.place(x: 0, y: top, width: rect.width, height: max(0, rect.height - top))
      }
    }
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
        guard let size = documentView?.frame.size else { return rect }
        if size.width < rect.width { rect.origin.x = (size.width - rect.width) / 2 }
        if size.height < rect.height { rect.origin.y = (size.height - rect.height) / 2 }
        return rect
      }
    }
  }
  struct MacChatPhoto {
    let original: Data
    let image: NSImage
    var document: ChatImageExport?
    init(data: Data, image: NSImage, suggestedName: String?) {
      (self.image, original, document) = (
        image, data, ChatImageExport(data: data, suggestedName: suggestedName)
      )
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
    var rightToLeft = false { didSet { if rightToLeft != oldValue { needsLayout = true } } }
    override var isFlipped: Bool { true }
    override init(frame: CGRect) {
      super.init(frame: frame)
      setAccessibilityElement(false)
      (
        preview.isBordered, preview.imagePosition, preview.imageScaling, preview.wantsLayer,
        preview.target, preview.action, save.bezelStyle, save.imagePosition, save.target,
        save.action
      ) = (
        false, .imageOnly, .scaleProportionallyDown, true, self, #selector(enlarge),
        .accessoryBarAction, .imageOnly, self, #selector(saveOriginal)
      )
      preview.layer?.cornerRadius = Theme.Radius.small
      preview.layer?.masksToBounds = true
      preview.setToolTip("Click to enlarge")
      preview.configureAccessibility(id: "chat-image-preview", help: "Opens the image larger")
      save.image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil)
      save.setToolTip("Save the original image")
      save.configureAccessibility(id: "chat-image-save", label: "Save Image…")
      for view in [preview, save] {
        view.isHidden = true
        addSubview(view)
      }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func show(_ next: MacChatPhoto?, title: String, enabled: Bool) {
      if photo?.image !== next?.image {
        preview.cancelPress()
        save.cancelPress()
        closePreview()
        preview.image = next?.image
        needsLayout = true
      }
      (photo, imageTitle, preview.isHidden, preview.isEnabled, save.isHidden, save.isEnabled) = (
        next, title, next == nil, enabled && next != nil, next?.document == nil,
        enabled && next?.document != nil
      )
      preview.setAccessibilityLabel(title.isEmpty ? "Image" : title)
    }
    static func size(_ geometry: Geometry?, width: CGFloat) -> CGSize {
      let width = max(width, 0)
      guard let geometry else { return ChatImageZoom.placeholderSize(width: width) }
      return ChatImageZoom.inlineSize(
        geometry.natural, width: width, reserved: geometry.canSave ? min(width, saveWidth + gap) : 0
      )
    }
    override func layout() {
      super.layout()
      let reserved = photo?.document == nil ? 0 : min(bounds.width, Self.saveWidth + Self.gap)
      let saveWidth = min(bounds.width, Self.saveWidth)
      (preview.frame, save.frame) = (
        CGRect(
          x: rightToLeft ? reserved : 0, y: 0, width: bounds.width - reserved, height: bounds.height
        ),
        CGRect(x: rightToLeft ? 0 : bounds.width - saveWidth, y: 0, width: saveWidth, height: 28)
      )
    }
    func closePreview() {
      if let sheet { sheet.sheetParent?.endSheet(sheet) }
      sheet = nil
    }
    @objc private func enlarge() {
      guard allowsPhotoAction?() != false, let photo, let image = NSImage(data: photo.original)
      else { return }
      sheet = MacChatImagePanel.present(
        image: image, natural: photo.image.size, title: imageTitle, document: photo.document,
        from: self, allowsSave: allowsPhotoAction)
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
    var allowsAction: (() -> Bool)?
    typealias Coordinator = Void
    typealias Control = MacChatImageView
    func makeControl(context: Context) -> MacChatImageView { MacChatImageView(frame: .zero) }
    func refresh(_ view: MacChatImageView, context: Context) {
      view.rightToLeft = context.environment.layoutDirection == .rightToLeft
      view.allowsPhotoAction = allowsAction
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
#else
  final class MobileChatImageViewer: UIViewController, UIScrollViewDelegate {
    private let natural: CGSize
    private let document: ChatImageExport?
    let scroll = UIScrollView()
    let imageView: UIImageView
    private var viewport: CGSize = .zero
    private var establishingViewport = false
    init(image: UIImage, natural: CGSize, title: String, document: ChatImageExport?) {
      (imageView, self.natural, self.document) = (UIImageView(image: image), natural, document)
      super.init(nibName: nil, bundle: nil)
      self.title = title
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override func viewDidLoad() {
      super.viewDidLoad()
      (
        view.backgroundColor, view.accessibilityViewIsModal, imageView.contentMode,
        scroll.delegate, scroll.minimumZoomScale, scroll.maximumZoomScale,
        scroll.contentInsetAdjustmentBehavior, scroll.accessibilityIdentifier
      ) = (
        .systemBackground, true, .scaleAspectFit, self, ChatImageZoom.minimum,
        ChatImageZoom.maximum, .never, "chat-image-viewport"
      )
      imageView.configureAccessibility(label: title, role: .image, isElement: true)
      scroll.addSubview(imageView)
      view.addSubview(scroll)
      let done = UIBarButtonItem(
        systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.close() })
      done.accessibilityIdentifier = "chat-image-done"
      navigationItem.rightBarButtonItem = done
      toolbarItems = Array(
        ChatImageControlSpec.viewerControls(canSave: document != nil).map {
          spec -> [UIBarButtonItem] in
          let item = UIBarButtonItem(
            image: UIImage(systemName: spec.symbol), style: .plain, target: self,
            action: selector(for: spec.kind))
          (item.accessibilityLabel, item.accessibilityIdentifier) = (spec.title, spec.id)
          return [item]
        }.joined(separator: [.flexibleSpace()]))
      navigationController?.setToolbarHidden(false, animated: false)
    }
    private func selector(for kind: ChatImageControlSpec.Kind) -> Selector {
      switch kind {
      case .save: #selector(save)
      case .zoomOut: #selector(zoomOut)
      case .fit: #selector(fit)
      case .zoomIn: #selector(zoomIn)
      }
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
      (establishingViewport, scroll.frame) = (true, frame)
      scroll.setZoomScale(1, animated: false)
      let fitted = ChatImageZoom.fitted(natural, in: size)
      (imageView.frame, scroll.contentSize, viewport) = (
        CGRect(origin: .zero, size: fitted), fitted, size
      )
      scroll.setZoomScale(scale, animated: false)
      establishingViewport = false
      centerImage()
      let (inset, content) = (scroll.contentInset, scroll.contentSize)
      scroll.setContentOffset(
        CGPoint(
          x: max(
            -inset.left,
            min(
              relative.x * content.width - size.width / 2, content.width - size.width + inset.right)
          ),
          y: max(
            -inset.top,
            min(
              relative.y * content.height - size.height / 2,
              content.height - size.height + inset.bottom))),
        animated: false)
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
      ChatImageControlSpec.viewerControls(canSave: false).map {
        UIKeyCommand(input: $0.key, modifierFlags: .command, action: selector(for: $0.kind))
      } + [
        UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(close))
      ]
    }
    @objc private func save() { if let document { view.presentImageExport(document) } }
    @objc private func zoomIn() {
      scroll.setZoomScale(ChatImageZoom.stepped(scroll.zoomScale, zoomIn: true), animated: false)
    }
    @objc private func zoomOut() {
      scroll.setZoomScale(ChatImageZoom.stepped(scroll.zoomScale, zoomIn: false), animated: false)
    }
    @objc private func fit() { scroll.setZoomScale(1, animated: false) }
    @objc private func close() { dismiss(animated: true) }
  }
  final class MobileChatPhoto {
    private(set) var preview: UIImage?
    let natural: CGSize
    let original: Data
    let document: ChatImageExport?
    private var needsPreview = false
    private let displayScale: CGFloat
    init(data: Data, suggestedName: String?, scale: CGFloat) throws {
      displayScale = scale
      if let source = ChatImageThumbnail.Source(data) {
        (natural, needsPreview) = (source.natural, true)
      } else if let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 {
        natural = CGSize(
          width: image.size.width * image.scale, height: image.size.height * image.scale)
        preview = image
      } else {
        throw WorkspaceImageError.notAnImage
      }
      (original, document) = (data, ChatImageExport(data: data, suggestedName: suggestedName))
    }
    func preparePreview() async throws {
      guard needsPreview else { return }
      try Task.checkCancellation()
      let thumbnail = await ChatImageThumbnail.decode(original, displayScale: displayScale)
      try Task.checkCancellation()
      if let thumbnail {
        preview = UIImage(cgImage: thumbnail.pixels)
      } else if let image = UIImage(data: original) {
        preview = image
      } else {
        throw WorkspaceImageError.notAnImage
      }
      needsPreview = false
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
      (view.semanticContentAttribute, view.overrideUserInterfaceStyle, view.backgroundColor) = (
        environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight,
        environment.colorScheme == .dark ? .dark : .light,
        photo == nil ? ThemeColor.hover.resolve(in: environment) : .clear
      )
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
        guard let geometry else { return ChatImageZoom.placeholderSize(width: width) }
        let reserved = geometry.save.map { min(width, $0.width + Theme.Spacing.extraSmall) } ?? 0
        let fitted = ChatImageZoom.inlineSize(geometry.natural, width: width, reserved: reserved)
        return CGSize(
          width: min(width, max(28, min(geometry.natural.width, 560)) + reserved),
          height: max(
            proposal.height.map { max(28, min($0, 256)) } ?? fitted.height,
            geometry.save?.height ?? 0))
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
        (
          layer.cornerRadius, preview.accessibilityHint, thumbnail.contentMode,
          thumbnail.clipsToBounds, thumbnail.layer.cornerRadius
        ) = (
          Theme.Radius.small, "Opens the image larger", .scaleAspectFit, true, Theme.Radius.small
        )
        preview.addTarget(self, action: #selector(enlarge), for: .primaryActionTriggered)
        for passive in [thumbnail as UIView, loading] {
          (passive.isAccessibilityElement, passive.isUserInteractionEnabled) = (false, false)
        }
        preview.addSubview(thumbnail)
        var configuration = UIButton.Configuration.gray()
        (configuration.image, configuration.buttonSize) = (
          UIImage(systemName: "square.and.arrow.down"), .small
        )
        (save.configuration, save.accessibilityLabel) = (configuration, "Save Image…")
        save.addTarget(self, action: #selector(saveOriginal), for: .primaryActionTriggered)
        for view in [loading, preview, save] { addSubview(view) }
      }
      @available(*, unavailable) required init?(coder: NSCoder) { nil }
      func show(_ next: MobileChatPhoto?, image: UIImage?, title: String, enabled: Bool) {
        if photo !== next {
          closePreview()
          photo = next
        }
        (
          thumbnail.image, preview.accessibilityIdentifier, save.accessibilityIdentifier,
          preview.isHidden, isAccessibilityElement, accessibilityLabel,
          preview.accessibilityLabel, preview.isEnabled, save.isEnabled, save.isHidden
        ) = (
          image, next == nil ? nil : "chat-image-preview",
          next?.document == nil ? nil : "chat-image-save", next == nil, next == nil,
          next == nil ? "Loading image \(title)" : nil, title.isEmpty ? "Image" : title,
          enabled && next != nil, enabled && next?.document != nil, next?.document == nil
        )
        if image == nil { loading.startAnimating() } else { loading.stopAnimating() }
        viewer?.overrideUserInterfaceStyle = overrideUserInterfaceStyle
        accessibilityElements = next == nil ? nil : (save.isHidden ? [preview] : [preview, save])
        setNeedsLayout()
      }
      private var saveSize: CGSize {
        save.isHidden ? .zero : save.sizeThatFits(UIView.layoutFittingCompressedSize)
      }
      var geometry: Geometry? {
        photo.map { Geometry(natural: $0.natural, save: save.isHidden ? nil : saveSize) }
      }
      func size(in proposal: ControlSizeLimit) -> CGSize { Geometry.size(geometry, in: proposal) }
      override func layoutSubviews() {
        super.layoutSubviews()
        let reserved =
          save.isHidden ? 0 : min(bounds.width, saveSize.width + Theme.Spacing.extraSmall)
        let (available, rtl) = (
          bounds.width - reserved, effectiveUserInterfaceLayoutDirection == .rightToLeft
        )
        let fitted = ChatImageZoom.fitted(
          photo?.natural ?? .zero,
          in: CGSize(width: min(available, 560), height: min(bounds.height, 256)))
        let width = min(bounds.width, saveSize.width)
        (preview.frame, loading.center, thumbnail.bounds, thumbnail.center, save.frame) = (
          CGRect(x: rtl ? reserved : 0, y: 0, width: available, height: bounds.height),
          CGPoint(x: (rtl ? reserved : 0) + available / 2, y: bounds.midY),
          CGRect(origin: .zero, size: fitted),
          CGPoint(x: rtl ? available - fitted.width / 2 : fitted.width / 2, y: bounds.midY),
          CGRect(x: rtl ? 0 : bounds.width - width, y: 0, width: width, height: saveSize.height)
        )
      }
      func closePreview() {
        viewer?.dismiss(animated: false)
        viewer = nil
      }
      @objc private func enlarge() {
        guard let photo, let image = UIImage(data: photo.original),
          viewer?.presentingViewController == nil
        else { return }
        let navigation = UINavigationController(
          rootViewController: MobileChatImageViewer(
            image: image, natural: photo.natural, title: preview.accessibilityLabel ?? "Image",
            document: photo.document))
        (navigation.overrideUserInterfaceStyle, navigation.modalPresentationStyle, viewer) = (
          overrideUserInterfaceStyle, .pageSheet, navigation
        )
        presentFromFront(navigation)
      }
      @objc private func saveOriginal() {
        if let document = photo?.document { presentImageExport(document) }
      }
    }
  }
#endif
