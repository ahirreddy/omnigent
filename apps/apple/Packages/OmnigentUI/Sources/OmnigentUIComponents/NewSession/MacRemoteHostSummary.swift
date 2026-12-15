#if os(macOS)
  import AppKit
  import OmnigentPlatform

  struct MacRemoteHostSummary: NativeControlConfiguration {
    let summary: RemoteHostSummary

    typealias Coordinator = Void
    typealias Control = HostSummaryField
    func makeControl(context: Context) -> HostSummaryField { HostSummaryField() }
    func refresh(_ view: HostSummaryField, context: Context) { view.update(summary) }
    func measure(_ proposal: ControlSizeLimit, control nsView: HostSummaryField, context: Context)
      -> CGSize?
    {
      nsView.measured(width: proposal.width)
    }
  }

  final class HostSummaryField: NSTextField {
    private var summary: RemoteHostSummary?
    private var hostnameRange: NSRange?
    private var natural: CGSize = .zero
    private var heights = [CGFloat: CGFloat]()
    private static let caption = NSFont.preferredFont(forTextStyle: .caption1)
    private static let titleFont = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
    private static let paragraph: NSParagraphStyle = {
      let style = NSMutableParagraphStyle()
      style.lineBreakMode = .byWordWrapping
      style.paragraphSpacing = 3
      return style
    }()

    override init(frame: NSRect) {
      super.init(frame: frame)
      isBordered = false
      isBezeled = false
      drawsBackground = false
      isEditable = false
      isSelectable = true
      cell?.wraps = true
      cell?.isScrollable = false
      maximumNumberOfLines = 0
      lineBreakMode = .byWordWrapping
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func update(_ next: RemoteHostSummary) {
      guard summary != next else { return }
      let editor = currentEditor() as? NSTextView
      let previousSelection = editor?.selectedRange()
      let oldHostname = hostnameRange
      let text = NSMutableAttributedString(
        string: next.title,
        attributes: [
          .font: Self.titleFont, .foregroundColor: NSColor.labelColor,
          .paragraphStyle: Self.paragraph,
        ])
      func append(_ string: String?, prefix: String = "\n", secondary: Bool) {
        guard let string else { return }
        text.append(
          NSAttributedString(
            string: prefix + string,
            attributes: [
              .font: Self.caption,
              .foregroundColor: secondary ? NSColor.secondaryLabelColor : .labelColor,
              .paragraphStyle: Self.paragraph,
            ]))
      }
      append(next.status, prefix: "  ", secondary: true)
      hostnameRange = next.hostname.map {
        NSRange(location: text.length + 1, length: $0.utf16.count)
      }
      append(next.hostname, secondary: true)
      append(next.hardware, secondary: false)
      append(next.shutdown, secondary: false)
      append(next.launched, secondary: true)
      append(next.failure, secondary: true)
      attributedStringValue = text
      if let editor, let previousSelection {
        // A changed status can move the hostname while it is selected for copying.
        var selected = previousSelection
        if summary?.hostname == next.hostname, let oldHostname, let hostnameRange,
          previousSelection.location >= oldHostname.location,
          NSMaxRange(previousSelection) <= NSMaxRange(oldHostname)
        {
          selected.location =
            hostnameRange.location + previousSelection.location - oldHostname.location
        }
        selected.location = min(selected.location, text.length)
        selected.length = min(selected.length, text.length - selected.location)
        // The active field editor owns its text storage throughout this main-thread update.
        unsafe editor.textStorage?.setAttributedString(text)
        editor.setSelectedRange(selected)
      }
      summary = next
      natural = cell?.cellSize ?? .zero
      heights.removeAll(keepingCapacity: true)
      invalidateIntrinsicContentSize()
    }

    func measured(width proposed: CGFloat?) -> CGSize {
      let width = min(proposed ?? natural.width, natural.width)
      guard width > 0 else { return .zero }
      if width >= natural.width { return natural }
      if let height = heights[width] { return CGSize(width: width, height: height) }
      let height = ceil(
        cell?.cellSize(
          forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)
        ).height ?? natural.height)
      if heights.count >= 4 { heights.removeAll(keepingCapacity: true) }
      heights[width] = height
      return CGSize(width: width, height: height)
    }
  }
#endif
