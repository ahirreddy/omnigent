import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias WorkspaceSymbol = NSImageView
#else
  import UIKit
  typealias WorkspaceSymbol = UIImageView
#endif

extension NativeView {
  func display(_ child: NativeView, when visible: Bool) {
    if visible {
      #if os(macOS)
        if unsafe child.superview !== self { addSubview(child) }
      #else
        if child.superview !== self { addSubview(child) }
      #endif
    } else {
      child.removeFromSuperview()
    }
  }

}

extension WorkspaceSymbol {
  func show(symbol: String) {
    #if os(macOS)
      image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      contentTintColor = .secondaryLabelColor
      imageScaling = .scaleProportionallyUpOrDown
      setAccessibilityElement(false)
    #else
      image = UIImage(systemName: symbol)
      tintColor = .secondaryLabel
      contentMode = .scaleAspectFit
      isAccessibilityElement = false
    #endif
  }
}

/// Shared placeholder for unavailable content, failures with copyable details, and progress.
final class WorkspaceStatus: WorkspaceSurface {
  private let title = WorkspaceLabel(style: .title)
  private let message = WorkspaceLabel(style: .small, secondary: true)
  private let icon = WorkspaceSymbol()
  private let action = WorkspaceButton("Try Again")
  private var progress: LoadingCaptionView?
  #if os(macOS)
    private var isInline = false
    private var spinner: NSProgressIndicator?
  #else
    private var selectableDetail: UITextView?
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    title.align(.center)
    message.align(.center)
    addSubview(title)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func loading(_ text: String) {
    guard progress?.title != text else { return }
    let caption = progress ?? LoadingCaptionView(title: text)
    caption.title = text
    progress = caption
    display(caption, when: true)
    title.isHidden = true
    for child in [message, action, icon] as [NativeView] { child.removeFromSuperview() }
    #if os(macOS)
      configureInline(false, loading: false)
    #else
      selectableDetail?.removeFromSuperview()
    #endif
    requestLayout()
  }

  func failure(_ error: WorkspaceFailure, retry: (() -> Void)? = nil) {
    show(
      error.presentationTitle, symbol: error.symbol, detail: error.displayMessage,
      selectable: true, perform: retry)
  }

  func show(
    _ text: String, symbol: String? = nil, detail: String = "", selectable: Bool = false,
    button: String = "Try Again", buttonID: String? = nil, inline: Bool = false,
    perform: (() -> Void)? = nil
  ) {
    progress?.removeFromSuperview()
    progress = nil
    display(icon, when: symbol != nil)
    if let symbol { icon.show(symbol: symbol) } else { icon.image = nil }
    title.isHidden = false
    title.value = text
    message.value = detail
    #if os(macOS)
      configureInline(inline, loading: inline && symbol == nil)
      message.isSelectable = selectable
      display(message, when: !detail.isEmpty)
    #else
      display(message, when: !detail.isEmpty && !selectable)
      if selectable, !detail.isEmpty {
        let copy = selectableDetail ?? UITextView()
        copy.font = message.font
        copy.textColor = message.textColor
        copy.adjustsFontForContentSizeCategory = true
        copy.textAlignment = .center
        copy.textContainerInset = .zero
        copy.textContainer.lineFragmentPadding = 0
        copy.isEditable = false
        copy.isSelectable = true
        copy.backgroundColor = .clear
        if copy.text != detail { copy.text = detail }
        display(copy, when: true)
        selectableDetail = copy
      } else {
        selectableDetail?.removeFromSuperview()
        selectableDetail = nil
      }
    #endif
    display(action, when: perform != nil)
    action.invoke = perform
    action.identify(buttonID)
    action.rename(button)
    requestLayout()
  }

  #if os(macOS)
    private func configureInline(_ inline: Bool, loading: Bool) {
      if isInline != inline {
        isInline = inline
        title.font = inline ? WorkspaceTextStyle.heading.font : WorkspaceTextStyle.title.font
        title.align(inline ? .natural : .center)
        message.align(inline ? .natural : .center)
      }
      if loading, spinner == nil {
        let activity = NSProgressIndicator()
        activity.style = .spinning
        activity.controlSize = .small
        activity.setAccessibilityLabel(title.value)
        addSubview(activity)
        activity.startAnimation(nil)
        spinner = activity
      } else if !loading, let spinner {
        spinner.stopAnimation(nil)
        spinner.removeFromSuperview()
        self.spinner = nil
      }
    }

    private func placeInlineHint() {
      let available = max(0, bounds.width - 32)
      let headingWidth = max(0, available - 20)
      let height = max(14, title.height(for: headingWidth))
      let reverse = userInterfaceLayoutDirection == .rightToLeft
      let symbol: NSView = spinner ?? icon
      symbol.place(
        x: reverse ? bounds.width - 30 : 16, y: 6 + floor((height - 14) / 2), width: 14, height: 14)
      title.place(x: reverse ? 16 : 36, y: 6, width: headingWidth, height: height)
      message.place(x: 16, y: height + 10, width: available, height: message.height(for: available))
    }
  #endif

  override func placeContents() {
    #if os(macOS)
      if isInline {
        placeInlineHint()
        return
      }
    #endif
    if let progress {
      progress.place(in: bounds)
      return
    }
    let width = max(0, min(540, bounds.width - 24))
    let left = (bounds.width - width) / 2
    let iconHeight: CGFloat = icon.image == nil ? 0 : 38
    let header = title.height(for: width)
    let button: CGFloat = action.invoke == nil ? 0 : max(36, action.intrinsicContentSize.height)
    let limit = max(0, bounds.height - iconHeight - header - button - 20)
    let detail = min(limit, message.height(for: width))
    let height = iconHeight + header + detail + button + (detail > 0 ? 8 : 0)
    var top = max(0, floor((bounds.height - height) / 2))
    icon.place(x: bounds.midX - 15, y: top, width: 30, height: 30)
    top += iconHeight
    title.place(x: left, y: top, width: width, height: header)
    top += header + (detail > 0 ? 8 : 0)
    let rect = CGRect(x: left, y: top, width: width, height: detail)
    message.place(in: rect)
    #if os(iOS)
      selectableDetail?.place(in: rect)
    #endif
    let span = min(width, action.intrinsicContentSize.width + 12)
    action.place(x: bounds.midX - span / 2, y: top + detail + 4, width: span, height: button)
  }
}

final class WorkspaceNotice: WorkspaceSurface {
  private let icon = WorkspaceSymbol()
  private let message = WorkspaceLabel(style: .caption, secondary: true)

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      wantsLayer = true
      layer?.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.12).cgColor
    #else
      backgroundColor = UIColor.systemYellow.withAlphaComponent(0.12)
    #endif
    addSubview(icon)
    addSubview(message)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ text: String, symbol: String = "exclamationmark.triangle") {
    icon.show(symbol: symbol)
    message.value = text
    requestLayout()
  }

  func height(for width: CGFloat) -> CGFloat {
    max(14, message.height(for: width - 40)) + 10
  }

  override func placeContents() {
    let reverse = NativeViewContext(view: self).isRightToLeft
    icon.place(x: reverse ? bounds.width - 24 : 10, y: bounds.midY - 7, width: 14, height: 14)
    message.place(
      x: reverse ? 10 : 30, y: 5, width: bounds.width - 40, height: bounds.height - 10)
  }
}
