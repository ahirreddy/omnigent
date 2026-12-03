#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// Copies the current raw tool section, including lines outside a folded preview.
  final class MobileToolCopyButton: TouchPrimaryActionButton {
    private var label = ""
    private var source: (() -> String)?
    private var confirmation: Task<Void, Never>?

    override init(frame: CGRect) {
      super.init(frame: frame)
      tintColor = .secondaryLabel
      addTarget(self, action: #selector(copySource), for: .primaryActionTriggered)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(label: String, sourceChanged: Bool, source: @escaping () -> String) {
      self.source = source
      if self.label != label || sourceChanged {
        self.label = label
        confirmation?.cancel()
        showCopied(false)
      }
    }

    @objc private func copySource() {
      guard let source else { return }
      Pasteboard.copy(source())
      showCopied(true)
      confirmation?.cancel()
      confirmation = Task { [weak self] in
        do { try await Task.sleep(for: Theme.Timing.pause(.seconds(1.5))) } catch { return }
        self?.showCopied(false)
      }
    }

    private func showCopied(_ copied: Bool) {
      accessibilityLabel = copied ? String(localized: "Copied") : label
      setImage(UIImage(systemName: copied ? "checkmark" : "doc.on.doc"), for: .normal)
    }
  }
#endif
