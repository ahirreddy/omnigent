#if os(macOS)
  import AppKit
  import OmnigentPlatform

  struct MacHostActivityRow: NativeControlConfiguration {
    let name: String
    let summary: String
    let date: String
    let open: (() -> Void)?

    typealias Coordinator = Void
    typealias Control = HostActivityView
    func makeControl(context: Context) -> HostActivityView { HostActivityView(frame: .zero) }

    func refresh(_ view: HostActivityView, context: Context) {
      view.show(self, environment: context.environment)
    }

    func measure(_ proposal: ControlSizeLimit, control nsView: HostActivityView, context: Context)
      -> CGSize?
    {
      guard let width = proposal.width, width.isFinite else { return nil }
      return CGSize(width: width, height: nsView.place(at: width, apply: false))
    }
  }

  final class HostActivityView: NSView {
    private let name = NSTextField(wrappingLabelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let time = NSTextField(wrappingLabelWithString: "")
    private var terminal: NSButton?
    private var open: (() -> Void)?
    private var rtl = false

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      name.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
      status.font = .preferredFont(forTextStyle: .callout)
      time.font = .preferredFont(forTextStyle: .caption1)
      status.textColor = .secondaryLabelColor
      time.textColor = .secondaryLabelColor
      for field in [name, status, time] {
        field.lineBreakMode = .byWordWrapping
        field.maximumNumberOfLines = 0
        addSubview(field)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ row: MacHostActivityRow, environment: NativeViewContext) {
      open = row.open
      let rightToLeft = environment.layoutDirection == .rightToLeft
      let title = open.map { _ in String(localized: "Open Terminal", locale: environment.locale) }
      guard
        name.stringValue != row.name || status.stringValue != row.summary
          || time.stringValue != row.date || terminal?.title != title || rtl != rightToLeft
      else { return }
      rtl = rightToLeft
      name.stringValue = row.name
      status.stringValue = row.summary
      time.stringValue = row.date
      if let title {
        let button = terminal ?? NSButton(title: "", target: self, action: #selector(openTerminal))
        button.title = title
        if terminal == nil {
          button.bezelStyle = .rounded
          addSubview(button)
          terminal = button
        }
      } else {
        terminal?.removeFromSuperview()
        terminal = nil
      }
      needsLayout = true
    }

    override func layout() {
      super.layout()
      _ = place(at: bounds.width, apply: true)
    }

    func place(at width: CGFloat, apply: Bool) -> CGFloat {
      let size = terminal?.intrinsicContentSize ?? .zero
      let available = max(0, width - (terminal == nil ? 0 : size.width + 8))
      var offset: CGFloat = 0
      for field in [name, status, time] {
        let limit = NSRect(x: 0, y: 0, width: max(1, available), height: .greatestFiniteMagnitude)
        let height = ceil(field.cell?.cellSize(forBounds: limit).height ?? 0)
        if apply {
          field.frame = NSRect(
            x: rtl ? width - available : 0, y: offset, width: available, height: height)
        }
        offset += height + 2
      }
      let height = max(offset - 2, size.height)
      if apply, let terminal {
        terminal.frame = CGRect(
          x: rtl ? 0 : width - size.width, y: (height - size.height) / 2, width: size.width,
          height: size.height)
      }
      return height
    }

    @objc private func openTerminal() { open?() }
  }
#endif
