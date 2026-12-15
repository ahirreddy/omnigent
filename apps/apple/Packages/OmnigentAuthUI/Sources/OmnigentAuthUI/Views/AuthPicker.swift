#if os(macOS)
  import AppKit
  typealias AuthPickerControl = NSPopUpButton
#else
  import UIKit
  typealias AuthPickerControl = UIButton
#endif

extension AuthView {
  func picker(
    _ key: String, label: String, choices: [String], selected: Int, enabled: Bool = true,
    change: @escaping (Int) -> Void
  ) {
    let button = row(key, gap: 6, make: { AuthPicker() }, height: { $0.height(at: $1) })
    button.identify(key)
    button.isEnabled = enabled && options.isEnabled
    button.show(label, choices: choices, selected: selected, change: change)
  }
}

private final class AuthPicker: AuthPickerControl {
  private var change: ((Int) -> Void)?

  func show(_ label: String, choices: [String], selected: Int, change: @escaping (Int) -> Void) {
    self.change = change
    #if os(macOS)
      setAccessibilityLabel(label)
      cell?.setAccessibilityLabel(label)
      if choices != itemTitles {
        removeAllItems()
        for title in choices {
          menu?.addItem(withTitle: title, action: nil, keyEquivalent: "")
        }
      }
      controlSize = .large
      selectItem(at: selected)
      target = self
      action = #selector(choose)
    #else
      accessibilityLabel = label
      configuration = .gray()
      configuration?.title = choices[selected]
      configuration?.image = UIImage(systemName: "chevron.up.chevron.down")
      configuration?.imagePlacement = .trailing
      configuration?.imagePadding = 6
      showsMenuAsPrimaryAction = true
      menu = UIMenu(
        children: choices.enumerated().map { index, title in
          UIAction(title: title, state: selected == index ? .on : .off) { [weak self] _ in
            guard self?.isEnabled == true else { return }
            change(index)
          }
        })
    #endif
  }

  func height(at width: CGFloat) -> CGFloat {
    #if os(macOS)
      ceil(intrinsicContentSize.height)
    #else
      max(44, sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    #endif
  }

  #if os(macOS)
    @objc private func choose() {
      if isEnabled && indexOfSelectedItem >= 0 { change?(indexOfSelectedItem) }
    }
  #endif
}
