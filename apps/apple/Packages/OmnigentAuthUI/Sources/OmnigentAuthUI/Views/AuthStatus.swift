#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension AuthView {
  func waiting(_ text: String) {
    let status = row("waiting", make: { AuthStatus() }, height: { $0.height(at: $1) })
    status.show(text, host: self)
  }
}

private final class AuthStatus: AuthSurface {
  private let text = AuthLabel.authText()
  #if os(macOS)
    private let spinner = NSProgressIndicator()
  #else
    private let spinner = UIActivityIndicatorView(style: .medium)
  #endif
  private var rtl = false

  func show(_ value: String, host: AuthView) {
    rtl = host.context.rtl
    text.authConfigure(value, font: host.authFont(.caption1), secondary: true, rtl: rtl)
    if subviews.isEmpty {
      addSubview(text)
      addSubview(spinner)
      #if os(macOS)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.setAccessibilityElement(false)
        spinner.startAnimation(nil)
      #else
        spinner.isAccessibilityElement = false
        spinner.startAnimating()
      #endif
    }
    requestLayout()
  }

  func height(at width: CGFloat) -> CGFloat {
    max(20, text.authHeight(at: max(0, width - 28)))
  }

  #if os(macOS)
    override func layout() {
      super.layout()
      position()
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      position()
    }
  #endif

  private func position() {
    spinner.frame = CGRect(
      x: rtl ? bounds.width - 20 : 0, y: bounds.midY - 10, width: 20, height: 20)
    text.frame = CGRect(
      x: rtl ? 0 : 28, y: 0, width: max(0, bounds.width - 28), height: bounds.height)
  }
}
