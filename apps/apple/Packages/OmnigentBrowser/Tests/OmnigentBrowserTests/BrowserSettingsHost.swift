#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// Exercises a native settings section independently of the application window.
  @MainActor final class BrowserSettingsHost: NativeLayoutView {
    private let changes = NativeObservation()
    private let content: NativeSettingsContent
    private let row: NSView
    private let footer: NSTextField
    private let spacer: CGFloat

    init(
      _ content: NativeSettingsContent, rtl: Bool = false, spacer: CGFloat = 0,
      request: SettingsRowRequest? = nil, footer: String = ""
    ) {
      self.content = content
      self.spacer = spacer
      row = content.makeView()
      self.footer = NSTextField(wrappingLabelWithString: footer)
      super.init(frame: .zero)
      addSubview(row)
      if !footer.isEmpty { addSubview(self.footer) }
      var context = NativeViewContext()
      context.isRightToLeft = rtl
      context.requestedSettingsRow = request
      changes.observe { [weak self] in
        guard let self else { return }
        content.update(row, context)
        invalidateMeasurement()
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let width = limit.width ?? 520
      return CGSize(
        width: width,
        height: spacer + content.height(row, width) + footer.intrinsicContentSize.height + 12)
    }

    override func arrange(in rect: CGRect) {
      row.frame = CGRect(
        x: 0, y: spacer, width: rect.width, height: content.height(row, rect.width))
      footer.frame = CGRect(
        x: 0, y: row.frame.maxY + 8, width: rect.width, height: footer.intrinsicContentSize.height)
    }
  }
#endif
