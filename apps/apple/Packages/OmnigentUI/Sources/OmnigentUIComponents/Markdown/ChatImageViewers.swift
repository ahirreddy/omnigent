import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
private typealias Zoom = ChatImageZoom
private typealias Export = ChatImageExport

private enum ChatImageControl: Int {
  case save, zoomOut, fit, zoomIn
  static func list(_ canSave: Bool) -> [(String, String, String, String, Self)] {
    let base: [(String, String, String, String, Self)] = [
      ("Zoom Out", "minus.magnifyingglass", "chat-image-zoom-out", "-", .zoomOut),
      ("Fit to Window", "arrow.down.right.and.arrow.up.left", "chat-image-fit", "0", .fit),
      ("Zoom In", "plus.magnifyingglass", "chat-image-zoom-in", "=", .zoomIn),
    ]
    return canSave ? [("Save Image…", "square.and.arrow.down", "chat-image-save", "", .save)] + base : base
  }
}
#if os(macOS)
  final class MacChatImagePanel: MacSheetPanel {
    private let scroll = ImageScrollView()
    private let document: Export?
    var allowsSave: (() -> Bool)?
    init(image: NSImage, natural: CGSize, title: String, document: ChatImageExport?, owner: NSWindow) {
      self.document = document
      super.init(owner: owner, maxW: 960, maxH: 720, minW: 340, minH: 240)
      (self.title, minSize) = (title.nilIfEmpty ?? "Image", cgSize(320, 200))
      (scroll.contentView, scroll.autohidesScrollers, scroll.hasVerticalScroller, scroll.hasHorizontalScroller, scroll.allowsMagnification) = (CenteredClipView(), true, true, true, true)
      (scroll.minMagnification, scroll.maxMagnification) = (Zoom.minimum, Zoom.maximum)
      let photo = NSImageView(image: image)
      photo.imageScaling = .scaleAxesIndependently
      photo.setAccessibilityLabel(self.title)
      (scroll.natural, scroll.documentView) = (natural, photo)
      let controls = NSStackView()
      for (label, sym, _, key, kind) in ChatImageControl.list(document != nil) {
        let btn = MacPressButton(title: label, target: self, action: #selector(runControl(_:)))
        (btn.image, btn.tag, btn.imagePosition, btn.keyEquivalent, btn.keyEquivalentModifierMask) = (.sym(sym), kind.rawValue, .imageOnly, key, key.isEmpty ? [] : .command)
        btn.setToolTip(label)
        btn.a11y(label: label)
        controls.addArrangedSubview(btn)
      }
      let done = NSButton(title: "Done", target: self, action: #selector(closeSheet))
      (done.keyEquivalent, defaultButtonCell, initialFirstResponder) = ("\r", done.cell as? NSButtonCell, done)
      done.setAccessibilityIdentifier("chat-image-done")
      controls.addArrangedSubview(done)
      let bar = NativeStack(.horizontal, insets: ContentInsets(top: 8, leading: 12, bottom: 0, trailing: 12)).tabWith {
        $0.appendSpace()
        $0.append(controls)
      }
      contentView = NativeStack(spacing: 8).tabWith {
        $0.append(bar)
        $0.append(scroll, share: 1)
      }
    }
    static func present(image: NSImage, natural: CGSize, title: String, document: ChatImageExport?, from view: NSView, allowsSave: (() -> Bool)? = nil) -> MacChatImagePanel? {
      guard let parent = unsafe view.window, parent.attachedSheet == nil else { return nil }
      let sheet = MacChatImagePanel(image: image, natural: natural, title: title, document: document, owner: parent)
      sheet.allowsSave = allowsSave
      parent.beginSheet(sheet)
      return sheet
    }
    @objc private func runControl(_ sender: NSButton) {
      switch ChatImageControl(rawValue: sender.tag) {
      case .save:
        guard allowsSave?() != false, let doc = document else { return }
        MessageTextExport.save(doc.data, name: doc.filename, type: doc.type, from: scroll, allowsWrite: allowsSave)
      case .fit: scroll.magnification = 1
      case .zoomOut: scroll.magnification = Zoom.stepped(scroll.magnification, zoomIn: false)
      case .zoomIn: scroll.magnification = Zoom.stepped(scroll.magnification, zoomIn: true)
      case nil: break
      }
    }
    private final class ImageScrollView: NSScrollView {
      var natural = CGSize.zero
      override func tile() {
        super.tile()
        guard let documentView, natural != .zero else { return }
        let fit = Zoom.fitted(natural, in: contentView.frame.size)
        if documentView.frame.size != fit { documentView.setFrameSize(fit) }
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
      (self.image, original, document) = (image, data, Export(data: data, suggestedName: suggestedName))
    }
    static func preview(from data: Data) async throws -> NSImage {
      let thumb = await ChatImageThumbnail.decode(data)
      try Task.checkCancellation()
      guard let img = thumb.map({ NSImage(cgImage: $0.pixels, size: $0.natural) }) ?? NSImage(data: data),
        img.size.width > 0, img.size.height > 0
      else { throw WorkspaceImageError.notAnImage }
      return img
    }
  }
  class MacChatImageView: NSView, NativeMeasuring {
    struct Geometry {
      let natural: CGSize
      let canSave: Bool
    }
    private static let saveSize = cgSize(28, 28)
    private(set) var photo: MacChatPhoto?
    var allowsPhotoAction: (() -> Bool)?
    private var imageTitle = ""
    private weak var sheet: NSWindow?
    let (preview, save) = (MacPressButton(), MacPressButton())
    var rightToLeft = false { didSet { if rightToLeft != oldValue { needsLayout = true } } }
    nonisolated override var isFlipped: Bool { true }
    override init(frame: CGRect) {
      super.init(frame: frame)
      setAccessibilityElement(false)
      (preview.isBordered, preview.imagePosition, preview.imageScaling, preview.wantsLayer) = (false, .imageOnly, .scaleProportionallyDown, true)
      (preview.target, preview.action) = (self, #selector(enlarge))
      if let layer = preview.layer { (layer.cornerRadius, layer.masksToBounds) = (Theme.Radius.small, true) }
      preview.setToolTip("Click to enlarge")
      preview.a11y(id: "chat-image-preview", help: "Opens the image larger")
      (save.bezelStyle, save.imagePosition, save.target, save.action, save.image) = (.accessoryBarAction, .imageOnly, self, #selector(saveOriginal), .sym("square.and.arrow.down"))
      save.setToolTip("Save the original image")
      save.a11y(id: "chat-image-save", label: "Save Image…")
      (preview.isHidden, save.isHidden) = (true, true)
      addSubviews([preview, save])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func show(_ next: MacChatPhoto?, title: String, enabled: Bool) {
      if photo?.image !== next?.image {
        preview.cancelPress()
        save.cancelPress()
        closePreview()
        (preview.image, needsLayout) = (next?.image, true)
      }
      let noDoc = next?.document == nil
      (photo, imageTitle, preview.isHidden, save.isHidden) = (next, title, next == nil, noDoc)
      (preview.isEnabled, save.isEnabled) = (enabled && next != nil, enabled && !noDoc)
      preview.setAccessibilityLabel(title.nilIfEmpty ?? "Image")
    }
    static func size(_ geo: Geometry?, width: CGFloat) -> CGSize {
      let wid = max(width, 0)
      guard let geo else { return Zoom.placeholderSize(width: wid) }
      return Zoom.inlineSize(geo.natural, width: wid, reserved: geo.canSave ? min(wid, saveSize.width + Gap.extraSmall) : 0)
    }
    func preferredSize(in limit: CtrlLimit) -> CGSize {
      Self.size(photo.map { Geometry(natural: $0.image.size, canSave: $0.document != nil) }, width: limit.width ?? .greatestFiniteMagnitude)
    }
    override func layout() {
      super.layout()
      let (pFrame, sFrame) = Zoom.rowFrames(in: bounds.size, save: photo?.document == nil ? nil : Self.saveSize, rtl: rightToLeft)
      preview.place(in: pFrame)
      save.place(in: sFrame)
    }
    func closePreview() { MacSheetPanel.dismiss(&sheet) }
    @objc private func enlarge() {
      guard allowsPhotoAction?() != false, let photo, let img = NSImage(data: photo.original) else { return }
      sheet = MacChatImagePanel.present(image: img, natural: photo.image.size, title: imageTitle, document: photo.document, from: self, allowsSave: allowsPhotoAction)
    }
    @objc private func saveOriginal() {
      guard allowsPhotoAction?() != false, let doc = photo?.document else { return }
      MessageTextExport.save(doc.data, name: doc.filename, type: doc.type, from: self, allowsWrite: allowsPhotoAction)
    }
  }
#else
  final class MobileChatImageViewer: UIViewController, UIScrollViewDelegate {
    private let (natural, document): (CGSize, Export?)
    let scroll = UIScrollView()
    let imageView: UIImageView
    private var (viewport, establishingViewport) = (CGSize.zero, false)
    init(image: UIImage, natural: CGSize, title: String, document: ChatImageExport?) {
      (imageView, self.natural, self.document) = (UIImageView(image: image), natural, document)
      super.init(nibName: nil, bundle: nil)
      self.title = title
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override func viewDidLoad() {
      super.viewDidLoad()
      (view.backgroundColor, view.accessibilityViewIsModal, imageView.contentMode, scroll.delegate) = (.systemBackground, true, .scaleAspectFit, self)
      (scroll.minimumZoomScale, scroll.maximumZoomScale, scroll.contentInsetAdjustmentBehavior) = (Zoom.minimum, Zoom.maximum, .never)
      scroll.accessibilityIdentifier = "chat-image-viewport"
      imageView.configureAccessibility(label: title, role: .image, isElement: true)
      scroll.addSubview(imageView)
      view.addSubview(scroll)
      let done = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.close() })
      done.accessibilityIdentifier = "chat-image-done"
      navigationItem.rightBarButtonItem = done
      toolbarItems = Array(ChatImageControl.list(document != nil).map { label, sym, id, _, kind -> [UIBarButtonItem] in
        let item = UIBarButtonItem(image: .sym(sym), primaryAction: UIAction { [weak self] _ in self?.perform(kind) })
        (item.accessibilityLabel, item.accessibilityIdentifier) = (label, id)
        return [item]
      }.joined(separator: [.flexibleSpace()]))
      navigationController?.setToolbarHidden(false, animated: false)
    }
    private func perform(_ kind: ChatImageControl) {
      switch kind {
      case .save: if let document { view.presentImageExport(document) }
      case .fit: scroll.setZoomScale(1, animated: false)
      case .zoomOut, .zoomIn: scroll.setZoomScale(Zoom.stepped(scroll.zoomScale, zoomIn: kind == .zoomIn), animated: false)
      }
    }
    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      let frame = view.safeAreaLayoutGuide.layoutFrame
      guard frame.width > 0, frame.height > 0 else { return }
      guard frame.size != viewport else {
        scroll.frame = frame
        return
      }
      let (size, old, scale) = (frame.size, imageView.bounds.size, scroll.zoomScale)
      let ctr = scroll.convert(cgPoint(scroll.bounds.midX, scroll.bounds.midY), to: imageView)
      let (relX, relY) = (old.width > 0 ? ctr.x / old.width : 0.5, old.height > 0 ? ctr.y / old.height : 0.5)
      (establishingViewport, scroll.frame) = (true, frame)
      scroll.setZoomScale(1, animated: false)
      let fit = Zoom.fitted(natural, in: size)
      (imageView.frame, scroll.contentSize, viewport) = (CGRect(origin: .zero, size: fit), fit, size)
      scroll.setZoomScale(scale, animated: false)
      establishingViewport = false
      centerImage()
      let (ins, con) = (scroll.contentInset, scroll.contentSize)
      scroll.setContentOffset(cgPoint(
        max(-ins.left, min(relX * con.width - size.width / 2, con.width - size.width + ins.right)),
        max(-ins.top, min(relY * con.height - size.height / 2, con.height - size.height + ins.bottom))), animated: false)
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
    func scrollViewDidZoom(_ scroll: UIScrollView) { if !establishingViewport { centerImage() } }
    private func centerImage() {
      let (horiz, vert) = (max(0, (scroll.bounds.width - scroll.contentSize.width) / 2), max(0, (scroll.bounds.height - scroll.contentSize.height) / 2))
      scroll.contentInset = UIEdgeInsets(top: vert, left: horiz, bottom: vert, right: horiz)
      imageView.accessibilityValue = Double(scroll.zoomScale).formatted(.percent.precision(.fractionLength(0)))
    }
    override var keyCommands: [UIKeyCommand] {
      ChatImageControl.list(false).map { _, _, _, key, kind in
        UIKeyCommand(title: "", action: #selector(runKey(_:)), input: key, modifierFlags: .command, propertyList: kind.rawValue)
      } + [.init(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(close))]
    }
    @objc private func runKey(_ cmd: UIKeyCommand) {
      if let raw = cmd.propertyList as? Int, let kind = ChatImageControl(rawValue: raw) { perform(kind) }
    }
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
      if let (_, size) = ChatImageThumbnail.source(data) {
        (natural, needsPreview) = (size, true)
      } else if let img = UIImage(data: data), img.size.width > 0, img.size.height > 0 {
        (natural, preview) = (cgSize(img.size.width * img.scale, img.size.height * img.scale), img)
      } else {
        throw WorkspaceImageError.notAnImage
      }
      (original, document) = (data, Export(data: data, suggestedName: suggestedName))
    }
    func preparePreview() async throws {
      guard needsPreview else { return }
      try Task.checkCancellation()
      let thumb = await ChatImageThumbnail.decode(original, displayScale: displayScale)
      try Task.checkCancellation()
      guard let img = thumb.map({ UIImage(cgImage: $0.pixels) }) ?? UIImage(data: original) else { throw WorkspaceImageError.notAnImage }
      (preview, needsPreview) = (img, false)
    }
  }
  enum MobileMarkdownImagePreview {
    struct Geometry {
      let natural: CGSize
      let save: CGSize?
      static func size(_ geo: Self?, in limit: CtrlLimit) -> CGSize {
        let wid = max(0, limit.width ?? 640)
        guard let geo else { return Zoom.placeholderSize(width: wid) }
        let res = geo.save.map { min(wid, $0.width + Gap.extraSmall) } ?? 0
        let fit = Zoom.inlineSize(geo.natural, width: wid, reserved: res)
        let boxH = limit.height.map { max(28, min($0, 256)) } ?? fit.height
        return cgSize(min(wid, max(28, min(geo.natural.width, 560)) + res), max(boxH, geo.save?.height ?? 0))
      }
    }
    final class Row: UIView, NativeMeasuring {
      let (preview, save) = (TouchPrimaryActionButton(type: .custom), TouchPrimaryActionButton(type: .system))
      private let (thumbnail, loading) = (UIImageView(), UIActivityIndicatorView(style: .medium))
      private var photo: MobileChatPhoto?
      private weak var viewer: UINavigationController?
      override init(frame: CGRect) {
        super.init(frame: frame)
        (layer.cornerRadius, preview.accessibilityHint, thumbnail.contentMode, thumbnail.clipsToBounds, thumbnail.layer.cornerRadius) = (
          Theme.Radius.small, "Opens the image larger", .scaleAspectFit, true, Theme.Radius.small
        )
        preview.addTarget(self, action: #selector(enlarge), for: .primaryActionTriggered)
        preview.addPassive([thumbnail], interactive: false)
        var cfg = UIButton.Configuration.gray()
        (cfg.image, cfg.buttonSize) = (.sym("square.and.arrow.down"), .small)
        (save.configuration, save.accessibilityLabel) = (cfg, "Save Image…")
        save.addTarget(self, action: #selector(saveOriginal), for: .primaryActionTriggered)
        addPassive([loading], interactive: false)
        addSubviews([preview, save])
      }
      @available(*, unavailable) required init?(coder: NSCoder) { nil }
      func show(_ next: MobileChatPhoto?, image: UIImage?, title: String, enabled: Bool) {
        if photo !== next {
          closePreview()
          photo = next
        }
        let noDoc = next?.document == nil
        (thumbnail.image, preview.isHidden, save.isHidden) = (image, next == nil, noDoc)
        (preview.accessibilityIdentifier, save.accessibilityIdentifier) = (next == nil ? nil : "chat-image-preview", noDoc ? nil : "chat-image-save")
        (isAccessibilityElement, accessibilityLabel, preview.accessibilityLabel) = (next == nil, next == nil ? "Loading image \(title)" : nil, title.nilIfEmpty ?? "Image")
        (preview.isEnabled, save.isEnabled) = (enabled && next != nil, enabled && !noDoc)
        if image == nil { loading.startAnimating() } else { loading.stopAnimating() }
        viewer?.overrideUserInterfaceStyle = overrideUserInterfaceStyle
        accessibilityElements = next == nil ? nil : (save.isHidden ? [preview] : [preview, save])
        setNeedsLayout()
      }
      private var saveSize: CGSize { save.isHidden ? .zero : save.sizeThatFits(UIView.layoutFittingCompressedSize) }
      var geometry: Geometry? { photo.map { Geometry(natural: $0.natural, save: save.isHidden ? nil : saveSize) } }
      func preferredSize(in limit: CtrlLimit) -> CGSize { Geometry.size(geometry, in: limit) }
      override func layoutSubviews() {
        super.layoutSubviews()
        let rtl = isLayoutRightToLeft
        let (pFrame, sFrame) = Zoom.rowFrames(in: bounds.size, save: save.isHidden ? nil : saveSize, rtl: rtl)
        let fit = Zoom.fitted(photo?.natural ?? .zero, in: cgSize(min(pFrame.width, 560), min(bounds.height, 256)))
        preview.place(in: pFrame)
        loading.center = cgPoint(pFrame.midX, bounds.midY)
        thumbnail.bounds = CGRect(origin: .zero, size: fit)
        thumbnail.center = cgPoint(rtl ? pFrame.width - fit.width / 2 : fit.width / 2, bounds.midY)
        save.place(in: sFrame)
      }
      func closePreview() {
        viewer?.dismiss(animated: false)
        viewer = nil
      }
      @objc private func enlarge() {
        guard let photo, let img = UIImage(data: photo.original), viewer?.presentingViewController == nil else { return }
        let nav = UINavigationController(rootViewController: MobileChatImageViewer(image: img, natural: photo.natural, title: preview.accessibilityLabel ?? "Image", document: photo.document))
        (nav.overrideUserInterfaceStyle, nav.modalPresentationStyle, viewer) = (overrideUserInterfaceStyle, .pageSheet, nav)
        presentFromFront(nav)
      }
      @objc private func saveOriginal() { if let doc = photo?.document { presentImageExport(doc) } }
    }
  }
#endif
