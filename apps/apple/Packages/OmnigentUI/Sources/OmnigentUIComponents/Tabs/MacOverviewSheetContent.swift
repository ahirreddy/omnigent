#if os(macOS)
  import AppKit

  final class MacOverviewSheetContent: NSView {
    let search = NSSearchField()
    let done = NSButton(title: "", target: nil, action: nil)
    let empty = NSStackView()
    private let title = NSTextField(labelWithString: "")
    private let noTabs = NSTextField(labelWithString: "")
    private let hint = NSTextField(wrappingLabelWithString: "")
    private var locale: Locale?

    init(scroll: NSScrollView) {
      super.init(frame: .zero)
      title.font = .preferredFont(forTextStyle: .headline, options: [:])
      noTabs.font = title.font
      hint.alignment = .center
      hint.textColor = .secondaryLabelColor
      let symbol = NSImageView(
        image: NSImage(systemSymbolName: "square.on.square", accessibilityDescription: nil)
          ?? NSImage())
      symbol.contentTintColor = .secondaryLabelColor
      symbol.symbolConfiguration = .init(pointSize: 24, weight: .regular)
      for label in [symbol, noTabs, hint] { empty.addArrangedSubview(label) }
      empty.orientation = .vertical
      empty.alignment = .centerX
      setAccessibilityElement(true)
      setAccessibilityIdentifier("tab-overview-sheet")
      setAccessibilityRole(.group)
      search.setAccessibilityIdentifier("tab-overview-search")
      search.sendsSearchStringImmediately = true
      done.setAccessibilityIdentifier("tab-overview-done")
      done.bezelStyle = .rounded
      done.keyEquivalent = "\r"
      for child in [title, search, scroll, empty, done] {
        child.translatesAutoresizingMaskIntoConstraints = false
        addSubview(child)
      }
      NSLayoutConstraint.activate([
        title.topAnchor.constraint(equalTo: topAnchor, constant: 16),
        title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
        search.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8),
        search.leadingAnchor.constraint(equalTo: title.leadingAnchor),
        search.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
        scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8),
        scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
        scroll.bottomAnchor.constraint(equalTo: done.topAnchor, constant: -8),
        done.trailingAnchor.constraint(equalTo: search.trailingAnchor),
        done.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
        empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        empty.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -32),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func localize(_ locale: Locale) {
      guard self.locale != locale else { return }
      self.locale = locale
      title.stringValue = String(localized: "Tabs", locale: locale)
      noTabs.stringValue = String(localized: "No Tabs", locale: locale)
      hint.stringValue = String(
        localized: "Open a session from the sidebar, or start a new tab.", locale: locale)
      done.title = String(localized: "Done", locale: locale)
      let prompt = String(localized: "Search tabs", locale: locale)
      search.placeholderString = prompt
      search.setAccessibilityLabel(prompt)
    }

    override func cancelOperation(_ sender: Any?) { done.performClick(sender) }
  }
#endif
