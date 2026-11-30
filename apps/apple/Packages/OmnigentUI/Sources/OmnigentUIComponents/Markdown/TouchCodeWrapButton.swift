#if os(iOS)
  import SwiftUI
  import UIKit

  /// The same wrap control in a drawn header and in a horizontally scrolling code block.
  final class TouchCodeWrapButton: UIButton {
    private var setWrapped: (Bool) -> Void = { _ in }

    override init(frame: CGRect) {
      super.init(frame: frame)
      accessibilityLabel = "Wrap code lines"
      accessibilityIdentifier = "markdown.code.wrap"
      addAction(
        UIAction { [weak self] _ in
          guard let self else { return }
          setWrapped(!isSelected)
        }, for: .primaryActionTriggered)
    }

    required init?(coder: NSCoder) { nil }

    func show(
      wrapped: Bool, symbol: UIImage.SymbolConfiguration, setWrapped: @escaping (Bool) -> Void
    ) {
      self.setWrapped = setWrapped
      isSelected = wrapped
      if wrapped {
        accessibilityTraits.insert(.selected)
      } else {
        accessibilityTraits.remove(.selected)
      }
      accessibilityValue = wrapped ? "On" : "Off"
      setImage(UIImage(systemName: "text.word.spacing", withConfiguration: symbol), for: .normal)
    }
  }

  struct CodeWrapControl: UIViewRepresentable {
    @Binding var wraps: Bool
    @Environment(\.typeRamp) private var ramp

    func makeUIView(context: Context) -> TouchCodeWrapButton {
      TouchCodeWrapButton(type: .system)
    }

    func updateUIView(_ button: TouchCodeWrapButton, context: Context) {
      button.tintColor = .secondaryLabel
      button.show(wrapped: wraps, symbol: .init(pointSize: ramp.body)) { wraps = $0 }
    }
  }
#endif
