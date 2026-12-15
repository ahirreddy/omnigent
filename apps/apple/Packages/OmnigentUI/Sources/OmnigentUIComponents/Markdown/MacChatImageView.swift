#if os(macOS)
  import AppKit
  import OmnigentPlatform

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
