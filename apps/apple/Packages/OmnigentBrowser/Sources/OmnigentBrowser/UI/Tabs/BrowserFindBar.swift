import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Find follows requests from both the page's selection and the window's Edit menu.
final class BrowserFindBar: NativeLayoutView {
  private let model: BrowserTabModel
  private let field = BrowserTextField("Find in page", identifier: "browser.find.field")
  private let count = BrowserLabel.browserLabel("", secondary: true)
  private let previous = BrowserButton("Previous", icon: "chevron.up", style: .plain)
  private let nextMatch = BrowserButton("Next", icon: "chevron.down", style: .plain)
  private let match = BrowserButton("Match Case", icon: "textformat", style: .plain)
  private let done = BrowserButton("Done", identifier: "browser.find.done", style: .plain)
  private let observation = NativeObservation()
  private var focusRequest: Int?
  private var selectAllRequest: Int?
  private var query: String
  private var caseSensitive: Bool
  var commandsActive: Bool {
    didSet {
      if commandsActive != oldValue { update() }
    }
  }

  init(model: BrowserTabModel, commandsActive: Bool = true) {
    self.model = model
    self.commandsActive = commandsActive
    query = model.find.query
    caseSensitive = model.find.caseSensitive
    super.init(frame: .zero)
    identify("browser.find")
    count.identify("browser.find.count")
    count.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    #if os(macOS)
      match.setButtonType(.pushOnPushOff)
    #else
      field.autocorrectionType = .no
      field.autocapitalizationType = .none
      field.returnKeyType = .search
    #endif
    for child in [field, count, previous, nextMatch, match, done] as [BrowserPlatformView] {
      addSubview(child)
    }
    field.edit = { model.find.query = $0 }
    field.submit = { Task { await model.findNext() } }
    field.focusChanged = { model.find.isFieldFocused = $0 }
    field.cancel = { [weak self] in if self?.commandsActive == true { model.hideFindBar() } }
    previous.pressed = { Task { await model.findNext(forward: false) } }
    nextMatch.pressed = field.submit
    match.pressed = { model.find.caseSensitive.toggle() }
    done.pressed = { model.hideFindBar() }
    attachmentDidChange = { [weak self] mounted in
      if mounted { self?.update() } else { model.find.isFieldFocused = false }
    }
    observation.observe { [weak self] in self?.update() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func update() {
    let find = model.find
    let needsSearch = query != find.query || caseSensitive != find.caseSensitive
    query = find.query
    caseSensitive = find.caseSensitive
    isHidden = !find.isVisible
    guard find.isVisible else {
      if find.isFieldFocused {
        #if os(macOS)
          if field.currentEditor() != nil { window?.makeFirstResponder(nil) }
        #else
          field.resignFirstResponder()
        #endif
        find.isFieldFocused = false
      }
      return
    }
    field.value = query
    if needsSearch { Task { [model] in await model.findNext() } }
    count.browserText = Self.matchText(query: query, result: find.result)
    #if os(macOS)
      done.keyEquivalent = commandsActive ? "\u{1b}" : ""
      match.state = caseSensitive ? .on : .off
      match.contentTintColor = caseSensitive ? .controlAccentColor : .labelColor
    #else
      match.isSelected = caseSensitive
      match.configuration?.baseForegroundColor = caseSensitive ? .tintColor : .label
    #endif
    requestLayout()
    updateFocus(find)
  }

  private func updateFocus(_ find: BrowserFindModel) {
    let needsFocus = focusRequest != find.focusRequest
    let select = find.selectAllRequest > 0 && selectAllRequest != find.selectAllRequest
    guard commandsActive, let window else { return }
    focusRequest = find.focusRequest
    selectAllRequest = find.selectAllRequest
    #if os(macOS)
      if needsFocus { window.makeFirstResponder(field) }
      if select { field.selectText(nil) }
    #else
      if needsFocus && !window.isHidden { field.becomeFirstResponder() }
      if select { field.selectAll(nil) }
    #endif
  }

  static func matchText(query: String, result: BrowserFindResult?) -> String {
    guard !query.isEmpty, let result else { return "" }
    guard result.matchFound else { return "No matches" }
    if let count = result.matchCount { return "\(result.activeMatch ?? 1) of \(count)" }
    return "Found"
  }

  override func arrange(in rect: CGRect) {
    let rtl = isLayoutRightToLeft
    #if os(macOS)
      let cap: CGFloat = 28
    #else
      let cap: CGFloat = 44
    #endif
    let slot = min(cap, floor(rect.width / 8))
    let doneWidth = min(rect.width / 5, max(slot, ceil(done.intrinsicContentSize.width)))
    let counter = min(ceil(count.intrinsicContentSize.width), max(0, rect.width * 0.2))
    let input = max(1, min(280, rect.width - 3 * slot - counter - doneWidth - 40))
    let views: [BrowserPlatformView] = [field, count, previous, nextMatch, match, done]
    let widths = [input, counter, slot, slot, slot, doneWidth]
    var offset: CGFloat = 10
    for (view, width) in zip(views, widths) {
      if view === done { offset = rect.width - doneWidth - 10 }
      let height = view === count ? count.intrinsicContentSize.height : cap
      view.frame = CGRect(
        x: rtl ? rect.width - width - offset : offset,
        y: floor(rect.midY - height / 2), width: width, height: height)
      offset += width + 4
    }
  }
}
