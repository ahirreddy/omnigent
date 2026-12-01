#if os(macOS)
  import AppKit
  import SwiftUI

  final class MacChangedFileCell: NSTableCellView {
    private let badge = NSTextField(labelWithString: "")
    private let name = NSTextField(labelWithString: "")
    private let folder = NSTextField(labelWithString: "")
    private let counts = NSTextField(labelWithString: "")
    let downloadButton = NSButton()
    private(set) var file: ChangedFile?
    private var download: ((String) -> Void)?

    override init(frame: NSRect) {
      super.init(frame: frame)
      badge.font = .monospacedSystemFont(ofSize: 10, weight: .bold)
      badge.alignment = .center
      badge.wantsLayer = true
      badge.layer?.cornerRadius = 4
      name.font = .systemFont(ofSize: 12)
      folder.font = .systemFont(ofSize: 10)
      folder.textColor = .secondaryLabelColor
      counts.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
      for field in [badge, name, folder, counts] {
        field.maximumNumberOfLines = 1
        field.lineBreakMode = field === folder ? .byTruncatingHead : .byTruncatingTail
        field.setAccessibilityElement(false)
        addSubview(field)
      }
      downloadButton.image = NSImage(
        systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)
      downloadButton.imagePosition = .imageOnly
      downloadButton.title = ""
      downloadButton.isBordered = false
      downloadButton.bezelStyle = .regularSquare
      downloadButton.target = self
      downloadButton.action = #selector(downloadFile)
      addSubview(downloadButton)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ file: ChangedFile, download: ((String) -> Void)?) {
      self.download = download
      let hidesDownload = file.status == .deleted || download == nil
      if downloadButton.isHidden != hidesDownload {
        downloadButton.isHidden = hidesDownload
        needsLayout = true
      }
      guard self.file != file else { return }
      self.file = file
      let title = WorkspacePaths.name(of: file.path)
      badge.stringValue = file.status.badge
      updateBadge()
      var attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12)]
      if file.status == .deleted { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
      name.attributedStringValue = NSAttributedString(string: title, attributes: attrs)
      folder.stringValue = WorkspacePaths.directory(of: file.path)
      folder.isHidden = folder.stringValue.isEmpty
      let changes = NSMutableAttributedString()
      if let added = file.linesAdded { appendCount("+\(added)", color: .systemGreen, to: changes) }
      if let removed = file.linesRemoved {
        appendCount("-\(removed)", color: .systemRed, to: changes)
      }
      counts.attributedStringValue = changes
      setAccessibilityLabel("\(file.status.label) \(file.path)")
      setAccessibilityValue(changes.string)
      downloadButton.toolTip = "Download " + title
      downloadButton.setAccessibilityLabel("Download " + title)
      downloadButton.setAccessibilityIdentifier("workspace.row.download." + file.path)
      needsLayout = true
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      updateBadge()
    }

    private func updateBadge() {
      guard let file else { return }
      let color = NSColor(WorkspaceTheme.statusColor(file.status))
      badge.textColor = color
      effectiveAppearance.performAsCurrentDrawingAppearance {
        badge.layer?.backgroundColor = color.withAlphaComponent(0.14).cgColor
      }
    }

    private func appendCount(_ value: String, color: NSColor, to text: NSMutableAttributedString) {
      if text.length > 0 { text.append(NSAttributedString(string: " ")) }
      text.append(
        NSAttributedString(
          string: value,
          attributes: [
            .foregroundColor: color,
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
          ]))
    }

    @objc private func downloadFile() {
      if let file, file.status != .deleted { download?(file.path) }
    }

    override func layout() {
      super.layout()
      let start: CGFloat = 8
      let end = bounds.width - start
      let nameStart = start + 24
      func place(
        _ view: NSView, x leading: CGFloat, y bottom: CGFloat, width: CGFloat, height: CGFloat
      ) {
        view.frame = CGRect(
          x: userInterfaceLayoutDirection == .rightToLeft
            ? bounds.width - leading - width : leading,
          y: floor(bottom), width: max(0, width), height: height)
      }
      place(badge, x: start, y: (bounds.height - 16) / 2, width: 16, height: 16)
      var trailing = end
      if !downloadButton.isHidden {
        trailing -= 20
        place(downloadButton, x: trailing, y: (bounds.height - 20) / 2, width: 20, height: 20)
        trailing -= 4
      }
      let countWidth = min(ceil(counts.intrinsicContentSize.width), max(0, trailing - nameStart))
      place(
        counts, x: trailing - countWidth, y: (bounds.height - 16) / 2, width: countWidth, height: 16
      )
      let textWidth = max(0, trailing - countWidth - 4 - nameStart)
      let hasFolder = !folder.isHidden
      let top = hasFolder ? (bounds.height - 27) / 2 : (bounds.height - 16) / 2
      place(
        name, x: nameStart, y: isFlipped ? top : bounds.height - top - 16, width: textWidth,
        height: 16)
      if hasFolder {
        place(
          folder, x: nameStart, y: isFlipped ? top + 15 : bounds.height - top - 27,
          width: textWidth, height: 12)
      }
    }
  }
#endif
