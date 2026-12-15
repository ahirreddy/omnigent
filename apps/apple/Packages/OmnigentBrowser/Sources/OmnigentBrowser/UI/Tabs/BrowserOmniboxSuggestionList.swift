import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The suggestion panel lives in the tab's overlay space so rows below the toolbar receive clicks.
final class BrowserOmniboxSuggestionList: NativeLayoutView {
  private let content = NativeStack(insets: ContentInsets(4))
  private lazy var scroll = NativeScrollPane(content: content)
  private var entries: [BrowserOmniboxSuggestion] = []
  private var rows: [BrowserButton] = []
  var choose: ((BrowserOmniboxSuggestion) -> Void)?
  private(set) var selected = 0
  #if os(macOS)
    private let material = NSVisualEffectView()
    private let rowHeight: CGFloat = 26
  #else
    private let material = UIVisualEffectView(effect: UIBlurEffect(style: .regular))
    private let rowHeight: CGFloat = 44
  #endif

  init() {
    super.init(frame: .zero)
    identify("browser.omnibox.suggestions")
    #if os(macOS)
      wantsLayer = true
      material.blendingMode = .withinWindow
      material.material = .popover
      material.wantsLayer = true
      material.layer?.cornerRadius = 10
      material.layer?.masksToBounds = true
      layer?.shadowOpacity = 0.22
      layer?.shadowRadius = 8
      layer?.shadowOffset = CGSize(width: 0, height: -4)
    #else
      material.layer.cornerRadius = 10
      material.clipsToBounds = true
      layer.shadowOpacity = 0.22
      layer.shadowRadius = 8
      layer.shadowOffset = CGSize(width: 0, height: 4)
    #endif
    addSubview(material)
    addSubview(scroll)
    isHidden = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  var highlighted: BrowserOmniboxSuggestion? {
    guard selected > 0, entries.indices.contains(selected) else { return nil }
    return entries[selected]
  }

  func move(_ delta: Int) {
    selected = min(max(0, selected + delta), max(0, entries.count - 1))
    highlight()
    guard rows.indices.contains(selected) else { return }
    let row = rows[selected]
    #if os(macOS)
      row.scrollToVisible(row.bounds)
    #else
      scroll.scrollView.scrollRectToVisible(row.frame, animated: false)
    #endif
  }

  func show(_ suggestions: [BrowserOmniboxSuggestion]) {
    entries = suggestions
    selected = 0
    isHidden = suggestions.isEmpty
    let resize = rows.count != suggestions.count
    if resize { content.reset() }
    while rows.count > suggestions.count { rows.removeLast() }
    for (index, entry) in suggestions.enumerated() {
      if index == rows.count {
        let button = BrowserButton(
          "", identifier: "browser.omnibox.suggestion.\(index)", style: .plain)
        rows.append(button)
      }
      let row = rows[index]
      if resize { content.append(row, fixed: rowHeight) }
      configure(row, entry: entry)
      row.pressed = { [weak self] in self?.choose?(entry) }
    }
    highlight()
    #if os(macOS)
      scroll.scrollView.contentView.scroll(to: .zero)
    #else
      scroll.scrollView.contentOffset = .zero
    #endif
    requestLayout()
  }

  private func configure(_ button: BrowserButton, entry: BrowserOmniboxSuggestion) {
    let image = Self.icon(entry.kind)
    let title = entry.title
    let subtitle = entry.subtitle
    #if os(macOS)
      button.refusesFirstResponder = true
      button.wantsLayer = true
      button.layer?.cornerRadius = 6
      button.alignment = .natural
      button.imagePosition = .imageLeading
      button.image = NSImage(systemSymbolName: image, accessibilityDescription: nil)
      button.lineBreakMode = .byTruncatingTail
      let text = NSMutableAttributedString(
        string: "  \(title)", attributes: [.foregroundColor: NSColor.labelColor])
      text.append(
        NSAttributedString(
          string: "   \(subtitle)",
          attributes: [
            .foregroundColor: NSColor.secondaryLabelColor,
            .font: NSFont.preferredFont(forTextStyle: .caption1),
          ]))
      button.attributedTitle = text
      button.setAccessibilityLabel("\(title), \(subtitle)")
    #else
      button.contentHorizontalAlignment = .leading
      button.configuration?.image = UIImage(systemName: image)
      button.configuration?.imagePadding = 8
      button.configuration?.title = title
      button.configuration?.subtitle = subtitle
      button.configuration?.titleLineBreakMode = .byTruncatingTail
      button.configuration?.subtitleLineBreakMode = .byTruncatingTail
      button.configuration?.baseForegroundColor = .label
      button.accessibilityLabel = "\(title), \(subtitle)"
    #endif
  }

  private func highlight() {
    for (index, button) in rows.enumerated() {
      let active = index == selected
      #if os(macOS)
        button.layer?.backgroundColor =
          active ? NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor : nil
        button.setAccessibilityValue(active)
      #else
        button.configuration?.background.backgroundColor =
          active ? tintColor.withAlphaComponent(0.18) : .clear
        if active {
          button.accessibilityTraits.insert(.selected)
        } else {
          button.accessibilityTraits.remove(.selected)
        }
      #endif
    }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? 420, height: CGFloat(rows.count) * rowHeight + 8)
  }

  override func arrange(in rect: CGRect) {
    material.place(in: rect)
    scroll.place(in: rect)
  }

  private static func icon(_ kind: BrowserOmniboxSuggestion.Kind) -> String {
    switch kind {
    case .navigate: "globe"
    case .search: "magnifyingglass"
    case .history: "clock"
    case .bookmark: "star"
    case .openTab: "square.on.square"
    }
  }
}
