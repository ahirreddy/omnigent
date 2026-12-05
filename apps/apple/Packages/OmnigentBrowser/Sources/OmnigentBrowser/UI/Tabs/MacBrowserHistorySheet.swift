#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacBrowserHistorySheet: NSViewRepresentable {
    let list: MacBrowserHistoryList
    @Binding var query: String
    let error: String?
    let removeSelected: (Set<UUID>) -> Void
    let clearData: (() -> Void)?
    let done: () -> Void

    func makeNSView(context: Context) -> HistoryPanel { HistoryPanel() }

    func updateNSView(_ view: HistoryPanel, context: Context) {
      view.update(self, environment: context.environment)
    }
  }

  final class HistoryPanel: NSView, NSSearchFieldDelegate {
    private let title = NSTextField(labelWithString: "")
    private let search = NSSearchField()
    private let history = HistoryScrollView()
    private var emptyTitle: NSTextField?
    private var emptyStack: NSStackView?
    private let error = NSTextField(wrappingLabelWithString: "")
    private let remove = NSButton()
    private let clear = NSButton()
    private let done = NSButton()
    private let divider = NSBox()
    private var model: MacBrowserHistorySheet?
    private var locale: Locale?

    override init(frame: NSRect) {
      super.init(frame: frame)
      setAccessibilityRole(.group)
      setAccessibilityElement(true)
      setAccessibilityIdentifier("browser.history")
      title.font = .systemFont(
        ofSize: NSFont.preferredFont(forTextStyle: .title2).pointSize, weight: .bold)
      search.delegate = self
      search.target = self
      search.action = #selector(queryChanged)
      search.setAccessibilityIdentifier("browser.history.search")

      remove.target = self
      remove.action = #selector(removeVisits)
      remove.setAccessibilityIdentifier("browser.history.remove")
      clear.target = self
      clear.action = #selector(clearData)
      clear.setAccessibilityIdentifier("browser.history.clear")
      done.target = self
      done.action = #selector(finish)
      done.keyEquivalent = "\r"
      done.setAccessibilityIdentifier("browser.history.done")
      for button in [remove, clear, done] { button.bezelStyle = .push }
      error.font = .preferredFont(forTextStyle: .caption1)
      error.textColor = .systemRed
      error.maximumNumberOfLines = 2
      error.lineBreakMode = .byTruncatingTail
      divider.boxType = .separator
      for view in [title, search, history, divider, remove, clear, error, done] as [NSView] {
        addSubview(view)
      }
    }

    override var isFlipped: Bool { true }

    override func layout() {
      super.layout()
      let width = bounds.width
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      func place(_ view: NSView, leading: CGFloat, centerY: CGFloat, size: NSSize) {
        let originX = rtl ? width - leading - size.width : leading
        let frame = NSRect(
          x: originX, y: floor(centerY - size.height / 2), width: size.width, height: size.height)
        if view.frame != frame { view.frame = frame }
      }
      let heading = title.intrinsicContentSize
      var field = search.intrinsicContentSize
      field.width = max(0, min(240, width - heading.width - 36))
      let headerHeight = max(heading.height, field.height) + 28
      place(title, leading: 14, centerY: headerHeight / 2, size: heading)
      place(search, leading: width - field.width - 14, centerY: headerHeight / 2, size: field)

      let trailing = done.intrinsicContentSize
      let footerHeight =
        max(
          trailing.height,
          error.isHidden ? 0 : ceil(error.font?.boundingRectForFont.height ?? 14) * 2) + 24
      let footerY = bounds.height - footerHeight / 2
      let doneX = width - trailing.width - 12
      place(done, leading: doneX, centerY: footerY, size: trailing)
      var nextLeading: CGFloat = 12
      for button in [remove, clear] where !button.isHidden {
        let size = button.intrinsicContentSize
        place(button, leading: nextLeading, centerY: footerY, size: size)
        nextLeading += size.width + 8
      }
      if !error.isHidden {
        place(
          error, leading: nextLeading, centerY: footerY,
          size: NSSize(width: max(0, doneX - nextLeading - 8), height: footerHeight - 24))
      }
      let lineY = max(headerHeight, bounds.height - footerHeight - 1)
      divider.frame = NSRect(x: 0, y: lineY, width: width, height: 1)
      let viewport = NSRect(x: 0, y: headerHeight, width: width, height: lineY - headerHeight)
      if history.frame != viewport { history.frame = viewport }
      if let emptyStack, !emptyStack.isHidden {
        let size = emptyStack.fittingSize
        place(emptyStack, leading: (width - size.width) / 2, centerY: viewport.midY, size: size)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func showEmptyTitle(_ message: String) {
      if let emptyTitle {
        emptyTitle.stringValue = message
        return
      }
      let label = NSTextField(labelWithString: message)
      label.font = .preferredFont(forTextStyle: .title2)
      let icon = NSImageView()
      icon.image = NSImage(
        systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)
      icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 36, weight: .regular)
      icon.contentTintColor = .secondaryLabelColor
      icon.setAccessibilityElement(false)
      let empty = NSStackView(views: [icon, label])
      empty.orientation = .vertical
      empty.alignment = .centerX
      addSubview(empty)
      emptyTitle = label
      emptyStack = empty
    }

    func update(_ next: MacBrowserHistorySheet, environment: EnvironmentValues) {
      model = next
      if locale != environment.locale {
        locale = environment.locale
        title.stringValue = String(localized: "History", locale: environment.locale)
        setAccessibilityLabel(title.stringValue)
        let prompt = String(localized: "Search history", locale: environment.locale)
        search.placeholderString = prompt
        search.setAccessibilityLabel(prompt)
        remove.title = String(localized: "Remove Selected", locale: environment.locale)
        clear.title = String(localized: "Clear Browsing Data…", locale: environment.locale)
        done.title = String(localized: "Done", locale: environment.locale)
      }
      if search.stringValue != next.query,
        (search.currentEditor() as? NSTextView)?.hasMarkedText() != true
      {
        search.stringValue = next.query
      }
      search.isEnabled = environment.isEnabled
      history.update(next.list, environment: environment)
      history.isHidden = next.list.visits.isEmpty
      emptyStack?.isHidden = !history.isHidden
      if history.isHidden {
        let message =
          next.query.isEmpty
          ? String(localized: "No History", locale: environment.locale)
          : String(localized: "No Matches", locale: environment.locale)
        if emptyTitle?.stringValue != message { showEmptyTitle(message) }
      }
      remove.isEnabled = environment.isEnabled && history.hasSelection
      clear.isEnabled = environment.isEnabled
      clear.isHidden = next.clearData == nil
      done.isEnabled = environment.isEnabled
      let message = next.error ?? ""
      error.isHidden = message.isEmpty
      if error.stringValue != message { error.stringValue = message }
      needsLayout = true
    }

    func controlTextDidChange(_ notification: Notification) { queryChanged() }

    @objc private func queryChanged() {
      guard let model, model.query != search.stringValue else { return }
      model.query = search.stringValue
    }

    @objc private func removeVisits() {
      let selected = history.selectedVisitIDs
      if !selected.isEmpty { model?.removeSelected(selected) }
    }

    @objc private func clearData() { model?.clearData?() }
    @objc private func finish() { model?.done() }
  }
#endif
