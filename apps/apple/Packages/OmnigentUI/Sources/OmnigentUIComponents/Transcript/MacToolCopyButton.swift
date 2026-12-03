#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// Copies the current section, including content outside a folded preview.
  final class MacToolCopyButton: MacPressButton {
    private var copyLabel = ""
    private var source: (() -> String)?
    private var reset: Task<Void, Never>?

    init() {
      super.init(frame: .zero)
      cell = AccessibleCell()
      isBordered = false
      imagePosition = .imageOnly
      contentTintColor = .secondaryLabelColor
      target = self
      action = #selector(copySource)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(label: String, enabled: Bool, source: @escaping () -> String) {
      self.source = source
      isEnabled = enabled
      if copyLabel != label {
        copyLabel = label
        toolTip = label
        reset?.cancel()
        setCopied(false)
      }
    }

    @objc private func copySource() {
      guard let source else { return }
      Pasteboard.copy(source())
      reset?.cancel()
      setCopied(true)
      reset = Task { [weak self] in
        do { try await Task.sleep(for: Theme.Timing.pause(.seconds(1.5))) } catch { return }
        self?.setCopied(false)
      }
    }

    private func setCopied(_ copied: Bool) {
      image = NSImage(
        systemSymbolName: copied ? "checkmark" : "doc.on.doc", accessibilityDescription: nil)
      setAccessibilityLabel(copied ? String(localized: "Copied") : copyLabel)
    }
  }
#endif
