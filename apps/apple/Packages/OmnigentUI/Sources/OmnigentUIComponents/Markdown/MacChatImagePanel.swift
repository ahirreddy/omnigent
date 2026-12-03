#if os(macOS)
  import AppKit
  import ImageIO

  /// Decodes only the pixels the inline preview needs. Enlargement and export use the original.
  nonisolated struct ChatImageThumbnail: Sendable {
    let pixels: CGImage
    let natural: CGSize

    @concurrent static func decode(_ data: Data) async -> Self? {
      guard !Task.isCancelled,
        let source = CGImageSourceCreateWithData(data as CFData, nil),
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
        let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
        let height = properties[kCGImagePropertyPixelHeight] as? CGFloat, width > 0, height > 0
      else { return nil }
      let rotated = (5...8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
      let natural =
        rotated ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
      let fitted = ChatImageZoom.fitted(natural, in: CGSize(width: 560, height: 256))
      let maxPixels = min(max(width, height), 2 * max(fitted.width, fitted.height))
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: max(1, ceil(maxPixels)),
      ]
      guard let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
      else { return nil }
      return Self(pixels: pixels, natural: natural)
    }

    @MainActor func imageViewSource() -> NSImage { NSImage(cgImage: pixels, size: natural) }
  }

  final class MacChatImagePanel: NSPanel {
    private let scroll = ImageScrollView()
    private let document: ChatImageExport?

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
      guard let document else { return }
      MessageTextExport.save(
        document.data, name: document.filename, type: document.type, from: scroll)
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
#endif
