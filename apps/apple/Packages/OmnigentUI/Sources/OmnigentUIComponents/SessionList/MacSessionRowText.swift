#if os(macOS)
  import AppKit
  import SwiftUI

  extension EnvironmentValues {
    @Entry var usesAppKitSidebarRows =
      UserDefaults.standard.string(forKey: "omnigent:sidebar-rows") == "appkit"
  }

  extension SessionRow {
    func nativeLabels(_ metadata: [Detail]) -> some View {
      MacSessionRowText(content: nativeText(metadata))
        .anchorPreference(
          key: SessionMarkAnchor.self,
          value: .rect(CGRect(x: 0, y: 0, width: 1, height: MacSessionRowTextView.titleHeight))
        ) { $0 }
        .accessibilityHidden(true)
    }

    private func nativeText(_ metadata: [Detail]) -> MacSessionRowText.Content {
      let goal = info.goal.map {
        MacSessionRowText.Caption(text: "\($0.statusLabel) · \($0.objective)", symbol: $0.symbol)
      }
      let detail = metadata.map(\.value).joined(separator: " · ")
      let projectTitle = project.map { project in
        project.icon.map { "\($0) \(project.name)" } ?? project.name
      }
      let caption = [projectTitle, detail].compactMap { $0 }.filter { !$0.isEmpty }
        .joined(separator: " · ")
      return MacSessionRowText.Content(
        title: session.title, unread: isUnread, muted: session.isMuted, goal: goal,
        metadata: caption.isEmpty
          ? nil
          : .init(
            text: caption, symbol: project != nil && project?.icon == nil ? "folder" : nil))
    }
  }

  struct MacSessionRowText: NSViewRepresentable {
    struct Caption: Equatable {
      var text: String
      var symbol: String?
    }

    struct Content: Equatable {
      var title: String
      var unread: Bool
      var muted: Bool
      var goal: Caption?
      var metadata: Caption?
    }

    let content: Content

    func makeNSView(context: Context) -> MacSessionRowTextView {
      let view = MacSessionRowTextView(frame: .zero)
      view.show(content)
      return view
    }

    func updateNSView(_ view: MacSessionRowTextView, context: Context) {
      view.show(content)
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, nsView view: MacSessionRowTextView, context: Context
    ) -> CGSize? {
      view.show(content)
      let size = view.idealSize
      return CGSize(width: min(size.width, proposal.width ?? size.width), height: size.height)
    }
  }

  /// Draws up to three single-line labels, reusing their measurements while the sidebar resizes.
  final class MacSessionRowTextView: NSView {
    private static let titleFont = NSFont.preferredFont(forTextStyle: .callout)
    private static let unreadFont = NSFont.systemFont(
      ofSize: titleFont.pointSize, weight: .semibold)
    private static let captionFont = NSFont.preferredFont(forTextStyle: .caption1)
    private static let truncating: NSParagraphStyle = {
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakMode = .byTruncatingTail
      paragraph.alignment = .natural
      return paragraph
    }()

    static let titleHeight = lineHeight(titleFont)
    private var content: MacSessionRowText.Content?
    private var lines: [Line] = []
    private(set) var idealSize = CGSize.zero
    @objc var drawnText: String { lines.map(\.text.string).joined(separator: "\n") }

    private struct Line {
      var text: NSAttributedString
      var symbol: NSImage?
      var height: CGFloat
      var width: CGFloat
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ next: MacSessionRowText.Content) {
      guard next != content else { return }
      content = next
      let title = line(
        .init(text: next.title), font: next.unread ? Self.unreadFont : Self.titleFont,
        color: next.muted ? .secondaryLabelColor : .labelColor)
      lines = [title]
      for caption in [next.goal, next.metadata].compactMap({ $0 }) {
        lines.append(line(caption, font: Self.captionFont, color: .secondaryLabelColor))
      }
      idealSize = CGSize(
        width: lines.map(\.width).max() ?? 0,
        height: lines.reduce(CGFloat(lines.count - 1)) { $0 + $1.height })
      needsDisplay = true
    }

    private static func lineHeight(_ font: NSFont) -> CGFloat {
      ceil(font.ascender - font.descender + font.leading)
    }

    private func line(_ caption: MacSessionRowText.Caption, font: NSFont, color: NSColor) -> Line {
      let text = NSAttributedString(
        string: caption.text,
        attributes: [.font: font, .foregroundColor: color, .paragraphStyle: Self.truncating])
      let image = caption.symbol.flatMap {
        NSImage(systemSymbolName: $0, accessibilityDescription: nil)?
          .withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: font.pointSize, weight: .regular)
              .applying(.init(paletteColors: [color])))
      }
      let leading = image.map { $0.size.width + Theme.Spacing.tiny } ?? 0
      return Line(
        text: text, symbol: image, height: Self.lineHeight(font),
        width: ceil(leading + text.size().width))
    }

    override func draw(_ dirtyRect: NSRect) {
      var top: CGFloat = 0
      let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
      for line in lines {
        var frame = CGRect(x: 0, y: top, width: bounds.width, height: line.height)
        if let image = line.symbol {
          let size = image.size
          let leading = rightToLeft ? bounds.maxX - size.width : bounds.minX
          let icon = CGRect(
            x: leading, y: frame.midY - size.height / 2, width: size.width, height: size.height)
          image.draw(
            in: icon, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
            hints: nil)
          let inset = size.width + Theme.Spacing.tiny
          if !rightToLeft { frame.origin.x += inset }
          frame.size.width = max(0, frame.width - inset)
        }
        line.text.draw(with: frame, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        top += line.height + 1
      }
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      needsDisplay = true
    }
  }
#endif
