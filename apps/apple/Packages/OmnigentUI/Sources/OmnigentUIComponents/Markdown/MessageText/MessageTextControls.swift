import Foundation
import OmnigentPlatform

#if os(macOS)
  public import AppKit
  public import UniformTypeIdentifiers
#else
  import UIKit
  import UniformTypeIdentifiers
  typealias MessageTextCodeControls = MessageCodeHeaderView
  typealias MessageTextTableControls = MessageTableControlsView
#endif

final class MessageCodeHeaderView: NativeView {
  private(set) var code: String
  private var language: String?
  private var reset: Task<Void, Never>?

  #if os(macOS)
    private let labelFont: NSFont
    let wrapButton: NSButton
    let downloadButton: NSButton
    let copyButton: MessageHoverButton
    private let languageLabel: NSTextField?
    private let palette: MessageTextPalette
    var wrapChanged: ((Bool) -> Void)?
    var rightToLeft = false {
      didSet {
        guard oldValue != rightToLeft else { return }
        languageLabel?.alignment = rightToLeft ? .right : .left
        needsLayout = true
      }
    }

    var wrapsLines: Bool {
      get { wrapButton.state == .on }
      set {
        wrapButton.state = newValue ? .on : .off
        showWrap()
      }
    }

    init(language: String?, code: String, palette: MessageTextPalette, showsLanguage: Bool = false)
    {
      (languageLabel, self.code, self.language, self.palette, labelFont) = (
        showsLanguage ? NSTextField(labelWithString: CodeLanguageName.label(for: language)) : nil,
        code, language, palette, palette.sectionFont
      )
      let symbolSize = palette.style.ramp.body
      wrapButton = Self.iconButton("text.word.spacing", label: "Wrap code lines", size: symbolSize)
      downloadButton = Self.iconButton(
        "arrow.down.circle", label: "Download code", size: symbolSize)
      copyButton = MessageHoverButton(highlight: palette.hover)
      super.init(frame: .zero)
      wrapButton.setButtonType(.pushOnPushOff)
      (wrapButton.state, wrapButton.target, wrapButton.action) = (.on, self, #selector(toggleWrap))
      downloadButton.setToolTip("Download code")
      downloadButton.configureAccessibility(id: "markdown.code.download", label: "Download code")
      (downloadButton.target, downloadButton.action) = (self, #selector(download))
      (
        copyButton.isBordered, copyButton.imagePosition, copyButton.imageHugsTitle, copyButton.font,
        copyButton.contentTintColor, copyButton.target, copyButton.action
      ) = (false, .imageLeading, true, labelFont, palette.secondary, self, #selector(copyCode))
      copyButton.setToolTip("Copy code")
      for button in [wrapButton, downloadButton] { button.contentTintColor = palette.secondary }
      showWrap()
      showCopied(false)
      if let languageLabel {
        (
          languageLabel.font, languageLabel.textColor, languageLabel.lineBreakMode,
          languageLabel.maximumNumberOfLines
        ) = (labelFont, palette.secondary, .byTruncatingTail, 1)
        addSubview(languageLabel)
      }
      for view in [wrapButton, downloadButton, copyButton] as [NSView] { addSubview(view) }
    }

    override var isFlipped: Bool { true }

    private static func iconButton(_ name: String, label: String, size: CGFloat) -> NSButton {
      let button = NSButton(title: "", target: nil, action: nil)
      (button.isBordered, button.imagePosition) = (false, .imageOnly)
      button.setAccessibilityLabel(label)
      button.image = NSImage(systemSymbolName: name, accessibilityDescription: label)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .regular))
      return button
    }

    override func layout() {
      super.layout()
      let (target, top) = (
        Theme.Control.target, ((bounds.height - Theme.Control.target) / 2).rounded()
      )
      if let languageLabel {
        let remaining =
          bounds.width - 2 * Theme.Spacing.medium - 2 * target - 3 * Theme.Spacing.small
        let position: NSControl.ImagePosition =
          remaining < languageLabel.intrinsicContentSize.width + copyWidth
          ? .imageOnly : .imageLeading
        if copyButton.imagePosition != position { copyButton.imagePosition = position }
      }
      let width = max(target, copyButton.imagePosition != .imageOnly ? copyWidth : 0)
      let labelRect = arrangeControls(
        buttons: [copyButton, downloadButton, wrapButton], copyWidth: width, top: top,
        rightToLeft: rightToLeft)
      if let languageLabel {
        languageLabel.frame = CGRect(
          x: labelRect.minX, y: palette.codeHeaderBaseline - languageLabel.firstBaselineOffsetFromTop,
          width: labelRect.width, height: languageLabel.intrinsicContentSize.height)
      }
    }

    private var copyWidth: CGFloat {
      (copyButton.image?.size.width ?? 0) + Theme.Spacing.extraSmall
        + copyButton.attributedTitle.size().width
    }

    var preferredWidth: CGFloat {
      2 * Theme.Spacing.medium + 5 * Theme.Spacing.small + 2 * Theme.Control.target
        + (languageLabel?.intrinsicContentSize.width ?? 0) + max(Theme.Control.target, copyWidth)
    }

    @objc private func toggleWrap() {
      showWrap()
      wrapChanged?(wrapsLines)
    }

    private func showWrap() {
      wrapButton.toolTip = wrapsLines ? "Scroll long lines" : "Wrap long lines"
    }

    private func updateLanguageLabel() {
      languageLabel?.stringValue = CodeLanguageName.label(for: language)
    }

    private func exportCode(name: String) { MessageTextExport.save(code, name: name, from: self) }

    private func showCopied(_ copied: Bool) {
      let title = copied ? "Copied" : "Copy code"
      copyButton.title = title
      copyButton.image = NSImage(
        systemSymbolName: copied ? "checkmark" : "doc.on.doc", accessibilityDescription: title)?
        .withSymbolConfiguration(.init(pointSize: labelFont.pointSize, weight: .medium))
      copyButton.setAccessibilityLabel(title)
      needsLayout = true
    }
  #else
    let wrapButton = TouchCodeWrapButton(type: .system)
    let downloadButton = UIButton(type: .system)
    let copyButton = UIButton(type: .system)
    let languageLabel: NativeLabel?
    private var copied = false

    init(
      code: String, language: String?, palette: MessageTextPalette, showsLanguage: Bool = false,
      unwrap: @escaping @MainActor () -> Void
    ) {
      (self.code, self.language, languageLabel) = (
        code, language,
        showsLanguage ? NativeLabel(CodeLanguageName.label(for: language), secondary: true, lines: 1) : nil
      )
      super.init(frame: .zero)
      wrapButton.show(wrapped: true, symbol: .init(pointSize: palette.style.ramp.body)) { _ in
        unwrap()
      }
      downloadButton.configureAccessibility(id: "markdown.code.download", label: "Download code")
      downloadButton.addTarget(self, action: #selector(download), for: .primaryActionTriggered)
      copyButton.addTarget(self, action: #selector(copyCode), for: .primaryActionTriggered)
      if let languageLabel { addSubview(languageLabel) }
      for button in [wrapButton, downloadButton, copyButton] { addSubview(button) }
      apply(palette)
    }

    func apply(_ palette: MessageTextPalette) {
      let size = palette.style.ramp.body
      let symbol = UIImage.SymbolConfiguration(pointSize: size)
      downloadButton.setImage(
        UIImage(systemName: "arrow.down.circle", withConfiguration: symbol), for: .normal)
      var copy = UIButton.Configuration.plain()
      (copy.imagePadding, copy.preferredSymbolConfigurationForImage, copy.contentInsets) = (
        Theme.Spacing.extraSmall, symbol, .zero
      )
      copy.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
        var attributes = $0
        attributes.uiKit.font = UIFont.systemFont(ofSize: size)
        return attributes
      }
      copyButton.configuration = copy
      for button in [wrapButton, downloadButton, copyButton] { button.tintColor = palette.secondary }
      if let languageLabel {
        (languageLabel.font, languageLabel.textColor, backgroundColor) = (
          palette.sectionFont, palette.secondary, palette.hover
        )
      }
      showCopied(copied)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let copyWidth = max(Theme.Control.target, copyButton.intrinsicContentSize.width.rounded(.up))
      let labelRect = arrangeControls(
        buttons: [copyButton, downloadButton, wrapButton], copyWidth: copyWidth,
        top: Theme.Spacing.extraSmall,
        rightToLeft: effectiveUserInterfaceLayoutDirection == .rightToLeft)
      languageLabel?.frame = CGRect(
        x: labelRect.minX, y: 0, width: labelRect.width, height: bounds.height)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      let hit = super.hitTest(point, with: event)
      return hit === self ? nil : hit
    }

    private func updateLanguageLabel() {
      languageLabel?.value = CodeLanguageName.label(for: language)
    }

    private func exportCode(name: String) {
      presentTextExport(TextExport(text: code, name: name, type: .plainText))
    }

    private func showCopied(_ copied: Bool) {
      let title = copied ? "Copied" : "Copy code"
      (self.copied, copyButton.accessibilityLabel) = (copied, title)
      copyButton.configuration?.title = title
      copyButton.configuration?.image = UIImage(systemName: copied ? "checkmark" : "doc.on.doc")
      setNeedsLayout()
    }
  #endif

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func arrangeControls(
    buttons: [NativeView], copyWidth: CGFloat, top: CGFloat, rightToLeft: Bool
  ) -> CGRect {
    let (margin, target) = (Theme.Spacing.medium, Theme.Control.target)
    var trailing = bounds.maxX - margin
    for (index, button) in buttons.enumerated() {
      let width = index == 0 ? copyWidth : target
      button.frame = CGRect(
        x: rightToLeft ? bounds.maxX - trailing : trailing - width, y: top, width: width,
        height: target)
      trailing -= width + Theme.Spacing.small
    }
    let width = max(0, trailing - margin)
    return CGRect(
      x: rightToLeft ? bounds.maxX - margin - width : margin, y: 0, width: width, height: 0)
  }

  func setContent(code: String, language: String?) {
    guard self.code != code || self.language != language else { return }
    (self.code, self.language) = (code, language)
    updateLanguageLabel()
    reset?.cancel()
    showCopied(false)
  }

  @objc private func download() {
    exportCode(name: "snippet.\(CodeFileExtension.for(language))")
  }

  @objc func copyCode() {
    Pasteboard.copy(code)
    showCopied(true)
    reset?.cancel()
    reset = Task { [weak self] in
      guard (try? await Task.sleep(for: Theme.Timing.pause(.seconds(1.5)))) != nil else { return }
      self?.showCopied(false)
    }
  }
}

final class MessageTableControlsView: NativeView {
  var table: MarkdownTable?
  var onExpand: (() -> Void)?
  var direction: InterfaceDirection? {
    didSet { if oldValue != direction { requestControlLayout() } }
  }
  var showsExpand = true {
    didSet { if showsExpand != oldValue { updateExpandVisibility() } }
  }
  private let environment: TranscriptTableEnvironment?

  #if os(macOS)
    private var stamp: MessageTextChromeStamp?

    init(environment: TranscriptTableEnvironment?, stamp: MessageTextChromeStamp? = nil) {
      (self.environment, self.stamp) = (environment, stamp)
      super.init(frame: .zero)
      if stamp == nil { mountButtons() }
    }

    convenience init(table: MarkdownTable, palette: MessageTextPalette) {
      let style = palette.style
      var values = NativeViewContext()
      (values.typeRamp, values.colorScheme) = (style.ramp, style.isDark ? .dark : .light)
      let environment = TranscriptTableEnvironment()
      environment.values = values
      self.init(environment: environment)
      (self.table, appearance) = (table, NSAppearance(named: style.isDark ? .darkAqua : .aqua))
    }

    override var isFlipped: Bool { true }
    private func requestControlLayout() { needsLayout = true }
    private func updateExpandVisibility() { subviews.last?.isHidden = !showsExpand }

    func updateStamp(_ image: MessageTextChromeStamp?) {
      guard stamp != nil else { return }
      guard let image else {
        mountButtons()
        return
      }
      if stamp?.image !== image.image { (stamp, needsDisplay) = (image, true) }
    }

    func mountButtons() {
      guard subviews.isEmpty else { return }
      stamp = nil
      for control in MarkdownTableControl.allCases {
        let button: NSButton
        if control == .expand {
          button = NSButton()
          (button.target, button.action) = (self, #selector(openTable))
          button.isHidden = !showsExpand
        } else {
          button = menuButton(actions: control.actions)
        }
        configure(button, for: control)
        addSubview(button)
      }
      (needsLayout, needsDisplay) = (true, true)
    }

    override func draw(_ dirtyRect: NSRect) {
      if let stamp, let context = NSGraphicsContext.current?.cgContext {
        MessageTextRaster.drawImage(stamp.image, in: stamp.frame(in: bounds), context: context)
      }
    }

    override func mouseDown(with event: NSEvent) {
      if stamp != nil {
        mountButtons()
        layoutSubtreeIfNeeded()
        let point = convert(event.locationInWindow, from: nil)
        if let button = subviews.first(where: { !$0.isHidden && $0.frame.contains(point) }) {
          button.mouseDown(with: event)
          return
        }
      }
      super.mouseDown(with: event)
    }

    override func layout() {
      super.layout()
      let rightToLeft =
        direction.map { $0 == .rightToLeft } ?? (userInterfaceLayoutDirection == .rightToLeft)
      for (control, button) in zip(MarkdownTableControl.allCases, subviews) {
        let frame = control.frame(in: bounds, rightToLeft: rightToLeft)
        if button.frame != frame { button.frame = frame }
      }
    }

    private func menuButton(actions: [MarkdownTableAction]) -> NSPopUpButton {
      let button = NSPopUpButton(frame: .zero, pullsDown: true)
      (button.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      button.addItem(withTitle: "")
      for action in actions {
        let item = NSMenuItem(
          title: action.rawValue, action: #selector(performItem(_:)), keyEquivalent: "")
        item.target = self
        button.menu?.addItem(item)
      }
      return button
    }

    private func configure(_ button: NSButton, for control: MarkdownTableControl) {
      (button.isBordered, button.title, button.imagePosition, button.contentTintColor) = (
        false, "", .imageOnly, .secondaryLabelColor
      )
      let image = NSImage(systemSymbolName: control.systemImage, accessibilityDescription: nil)
      if let menu = button as? NSPopUpButton {
        menu.item(at: 0)?.image = image
        menu.synchronizeTitleAndSelectedItem()
      } else {
        button.image = image
      }
      button.setToolTip(control.label)
      button.configureAccessibility(id: control.identifier, label: control.label)
    }

    @objc private func performItem(_ item: NSMenuItem) {
      guard let table, let action = MarkdownTableAction(rawValue: item.title) else { return }
      action.run(on: table) {
        MessageTextExport.save($0.text, name: $0.name, type: $0.type, from: self)
      }
    }

    func presentNativeTable(in values: NativeViewContext?) -> Bool {
      guard let parent = unsafe window, let table else { return false }
      parent.beginSheet(
        MacExpandedMarkdownTable(
          table: table, values: values ?? NativeViewContext(view: self), owner: parent))
      return true
    }

    @objc private func openTable() {
      if let onExpand { onExpand() } else { _ = presentNativeTable(in: environment?.values) }
    }
  #else
    private var symbolSize: CGFloat?
    private var symbolColor: UIColor?
    private var overflow: UIScrollView?
    private(set) var buttons: [MarkdownTableControl: UIButton] = [:]

    init(
      table: MarkdownTable, environment: TranscriptTableEnvironment?, size: CGFloat, tint: UIColor
    ) {
      (self.table, self.environment) = (table, environment)
      super.init(frame: .zero)
      for control in MarkdownTableControl.allCases {
        let button = UIButton(type: .system)
        button.configureAccessibility(id: control.identifier, label: control.label)
        button.setToolTip(control.label)
        if control == .expand {
          button.addAction(
            UIAction { [weak self] _ in self?.openTable() }, for: .primaryActionTriggered)
        } else {
          button.menu = UIMenu(
            children: control.actions.map { action in
              UIAction(title: action.rawValue) { [weak self] _ in
                guard let self, let table = self.table else { return }
                action.run(on: table) { self.presentTextExport($0) }
              }
            })
          button.showsMenuAsPrimaryAction = true
        }
        buttons[control] = button
        addSubview(button)
      }
      setReadingOrder()
      updateSymbols(size: size, tint: tint)
    }

    convenience init(
      table: MarkdownTable, environment: TranscriptTableEnvironment, palette: MessageTextPalette
    ) {
      self.init(
        table: table, environment: environment, size: palette.style.ramp.body,
        tint: palette.secondary)
    }

    private func requestControlLayout() { setNeedsLayout() }

    private func updateExpandVisibility() {
      buttons[.expand]?.isHidden = !showsExpand
      setReadingOrder()
      setNeedsLayout()
    }

    func updateSymbols(size: CGFloat, tint: UIColor) {
      guard size != symbolSize || symbolColor != tint else { return }
      (symbolSize, symbolColor) = (size, tint)
      let symbol = UIImage.SymbolConfiguration(pointSize: size)
      for (control, button) in buttons {
        button.setImage(
          UIImage(systemName: control.systemImage, withConfiguration: symbol), for: .normal)
        button.tintColor = tint
      }
    }

    private func setReadingOrder() {
      accessibilityElements =
        MarkdownTableControl.allCases.compactMap {
          guard let button = buttons[$0], !button.isHidden else { return nil }
          return button
        } as [UIButton]
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let rtl =
        (direction ?? environment?.values?.layoutDirection).map { $0 == .rightToLeft }
        ?? (effectiveUserInterfaceLayoutDirection == .rightToLeft)
      guard bounds.width > 0 else { return }
      let minWidth = (showsExpand ? MarkdownTableControl.expand : .download).frame(
        in: .zero, rightToLeft: false
      ).maxX
      let canvas = CGRect(x: 0, y: 0, width: max(bounds.width, minWidth), height: bounds.height)
      if canvas.width > bounds.width {
        let scroll = overflow ?? makeScroll()
        let pinned =
          rtl && scroll.contentOffset.x >= scroll.contentSize.width - scroll.bounds.width - 0.5
        (scroll.frame, scroll.contentSize) = (bounds, canvas.size)
        if pinned { scroll.contentOffset.x = canvas.width - bounds.width }
      } else if let overflow {
        for button in buttons.values { addSubview(button) }
        overflow.removeFromSuperview()
        self.overflow = nil
      }
      for (control, button) in buttons {
        button.frame = control.frame(in: canvas, rightToLeft: rtl)
      }
    }

    private func makeScroll() -> UIScrollView {
      let scroll = UIScrollView()
      (
        scroll.contentInsetAdjustmentBehavior, scroll.showsHorizontalScrollIndicator,
        scroll.showsVerticalScrollIndicator, scroll.delaysContentTouches
      ) = (.never, false, false, false)
      addSubview(scroll)
      for button in buttons.values { scroll.addSubview(button) }
      overflow = scroll
      return scroll
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      let hit = super.hitTest(point, with: event)
      return hit === self ? nil : hit
    }

    private func openTable() {
      if let onExpand { onExpand() } else { presentTable(in: environment?.values) }
    }

    func presentTable(in context: NativeViewContext?) {
      guard let table else { return }
      let navigation = UINavigationController(
        rootViewController: ExpandedTableController(
          table: table, context: context ?? .init(view: self)))
      navigation.modalPresentationStyle = .fullScreen
      presentFromFront(navigation)
    }
  #endif

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}

#if os(macOS)
  @MainActor
  protocol MessageTextKeyScrolling: AnyObject { func scrollsForKey(_ event: NSEvent) -> Bool }

  final class MessageTextKitView: NSTextView {
    var fileMenu: ((CGPoint) -> NSMenu?)?
    var linkAt: ((CGPoint) -> URL?)?
    var resigned: (() -> Void)?
    private(set) var dragSelection: TranscriptDragSelection?
    private weak var trackingSelection: TranscriptDragSelection?
    private var pointerArea: NSTrackingArea?
    var pointerLocation: (() -> NSPoint)?
    private(set) lazy var turns = LinkHandTurns { [weak self] in self?.turnEnded() }
    private(set) var isOverLinkNow = false { didSet { turns.isWatching = isOverLinkNow } }

    static let viewportCoversText =
      UserDefaults.standard.string(forKey: "omnigent:message-text-viewport") == "full"

    func acceptScrollSelection(_ selection: TranscriptDragSelection) { dragSelection = selection }

    override func autoscroll(with event: NSEvent) -> Bool {
      trackingSelection?.autoscroll(with: event) { super.autoscroll(with: event) }
        ?? super.autoscroll(with: event)
    }

    private func endDragSelection() {
      dragSelection?.clear()
      dragSelection = nil
    }

    override var visibleRect: NSRect { Self.viewportCoversText ? bounds : super.visibleRect }
    override var preparedContentRect: NSRect {
      get { Self.viewportCoversText ? bounds : super.preparedContentRect }
      set { super.preparedContentRect = newValue }
    }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
      super.writablePasteboardTypes.filter { $0 == .string || $0.rawValue == "NSStringPboardType" }
    }

    func copiedText(in range: NSRange) -> String {
      textContentStorage?.attributedString?.messageCopyText(in: range) ?? ""
    }

    var copiedSelection: String {
      selectedRanges.map { copiedText(in: $0.rangeValue) }.joined(separator: "\n")
    }

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType])
      -> Bool
    {
      let plain = types.filter { $0 == .string || $0.rawValue == "NSStringPboardType" }
      let crossRun = dragSelection?.text
      guard !plain.isEmpty, selectedRange().length > 0 || crossRun?.isEmpty == false else {
        return false
      }
      pboard.declareTypes(plain, owner: nil)
      let text = crossRun.flatMap { $0.isEmpty ? nil : $0 } ?? copiedSelection
      return plain.allSatisfy { pboard.setString(text, forType: $0) }
    }

    override func resignFirstResponder() -> Bool {
      let resigned = super.resignFirstResponder()
      let selected = selectedRange()
      if resigned {
        if selected.length > 0 { setSelectedRange(NSRange(location: selected.location, length: 0)) }
        endDragSelection()
        self.resigned?()
      }
      return resigned
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      fileMenu?(convert(event.locationInWindow, from: nil))
        ?? (selectedRange().length > 0 ? super.menu(for: event) : nil)
    }

    override func rightMouseDown(with event: NSEvent) {
      if let menu = fileMenu?(convert(event.locationInWindow, from: nil)) {
        NSMenu.popUpContextMenu(menu, with: event, for: self)
      } else if selectedRange().length > 0 {
        super.rightMouseDown(with: event)
      } else {
        unsafe nextResponder?.rightMouseDown(with: event)
      }
    }

    override func keyDown(with event: NSEvent) {
      if !(event.modifierFlags.contains(.command) && event.charactersIgnoringModifiers == "c") {
        endDragSelection()
      }
      if !isEditable, let list = enclosingKeyScroller, list.scrollsForKey(event) { return }
      super.keyDown(with: event)
    }

    private var enclosingKeyScroller: (any MessageTextKeyScrolling)? {
      var view = unsafe superview
      while let current = view {
        if let scroller = current as? any MessageTextKeyScrolling { return scroller }
        view = unsafe current.superview
      }
      return nil
    }

    override func mouseDown(with event: NSEvent) {
      if let window = unsafe window, window.firstResponder !== self {
        window.makeFirstResponder(self)
      }
      endDragSelection()
      let drag = TranscriptDragSelection(origin: self, event: event)
      (dragSelection, trackingSelection) = (drag, drag)
      super.mouseDown(with: event)
      if let released = NSApp.currentEvent, released.type == .leftMouseUp,
        released.timestamp >= event.timestamp, let drag
      {
        drag.finish(with: released, originalSelection: dragSelection === drag)
        if unsafe window?.firstResponder !== self { dragSelection = nil }
        NotificationCenter.default.post(
          name: NSTextView.didChangeSelectionNotification,
          object: unsafe drag.watcher?.window?.firstResponder)
      }
      trackingSelection = nil
      if drag?.text.isEmpty != false { dragSelection = nil }
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      guard pointerArea == nil else { return }
      let area = NSTrackingArea(
        rect: .zero,
        options: [
          .mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect,
        ], owner: self)
      addTrackingArea(area)
      pointerArea = area
    }

    override func mouseMoved(with event: NSEvent) {
      super.mouseMoved(with: event)
      pointerMoved(to: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
      super.mouseExited(with: event)
      pointerMoved(to: event.locationInWindow)
    }

    override func cursorUpdate(with event: NSEvent) {
      if isOverLink(event.locationInWindow) {
        isOverLinkNow = true
        NSCursor.pointingHand.set()
      } else {
        super.cursorUpdate(with: event)
      }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      super.viewWillMove(toWindow: newWindow)
      guard newWindow == nil else { return }
      endDragSelection()
      if isOverLinkNow {
        isOverLinkNow = false
        NSCursor.arrow.set()
      }
    }

    private func pointerMoved(to location: NSPoint) {
      if isOverLink(location) {
        isOverLinkNow = true
        if NSCursor.current != NSCursor.pointingHand { NSCursor.pointingHand.set() }
      } else if isOverLinkNow {
        isOverLinkNow = false
        (isOwnText(at: location) ? NSCursor.iBeam : NSCursor.arrow).set()
      }
    }

    private func turnEnded() {
      if let location = unsafe turns.restingLocation(in: window, given: pointerLocation) {
        pointerMoved(to: location)
      }
    }

    func isOverLink(_ location: NSPoint) -> Bool {
      linkAt?(convert(location, from: nil)) != nil && isOwnText(at: location)
    }

    private func isOwnText(at location: NSPoint) -> Bool {
      guard let content = unsafe window?.contentView else { return false }
      let hit = unsafe content.hitTest(content.superview?.convert(location, from: nil) ?? location)
      return hit.map { $0 === self || $0.isDescendant(of: self) } ?? false
    }

    func configureForMessage(palette: MessageTextPalette) {
      (
        isEditable, isSelectable, isRichText, importsGraphics, drawsBackground,
        textContainerInset, isVerticallyResizable, isHorizontallyResizable, usesFindBar,
        usesFindPanel, isIncrementalSearchingEnabled, displaysLinkToolTips, enabledTextCheckingTypes
      ) = (false, true, true, false, false, .zero, false, false, false, false, false, false, 0)
      linkTextAttributes = [
        .foregroundColor: palette.link,
        .underlineStyle: NSUnderlineStyle.single.rawValue, .cursor: NSCursor.pointingHand,
      ]
    }
  }

  final class MessageHoverButton: NSButton {
    private let highlight: NSColor
    private(set) var isHovered = false {
      didSet { if isHovered != oldValue { needsDisplay = true } }
    }

    init(highlight: NSColor) {
      self.highlight = highlight
      super.init(frame: .zero)
      title = ""
      onHover { [weak self] inside in self?.isHovered = inside }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      super.viewWillMove(toWindow: newWindow)
      if newWindow == nil { isHovered = false }
    }

    override func draw(_ dirtyRect: NSRect) {
      if isHovered, isEnabled {
        highlight.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
          .fill()
      }
      super.draw(dirtyRect)
    }
  }

  /// Saves text or data via `NSSavePanel` and reports write failures.
  @MainActor
  public enum MessageTextExport {
    static func save(_ text: String, name: String, type: UTType? = nil, from view: NSView) {
      save(Data(text.utf8), name: name, type: type, from: view)
    }

    /// Presents a save panel in the originating window and reports write failures.
    public static func save(
      _ data: Data, name: String, type: UTType?, from view: NSView,
      allowsWrite: (() -> Bool)? = nil,
      finished: (@MainActor (Result<URL, any Error>) -> Void)? = nil
    ) {
      let panel = NSSavePanel()
      (panel.nameFieldStringValue, panel.allowsOtherFileTypes) = (name, true)
      if let kind = type ?? UTType(filenameExtension: URL(filePath: name).pathExtension) {
        panel.allowedContentTypes = [kind]
      }
      let window = unsafe view.window
      let finish: (NSApplication.ModalResponse) -> Void = { response in
        guard response == .OK, allowsWrite?() != false, let url = panel.url else { return }
        do {
          try data.write(to: url, options: .atomic)
          finished?(.success(url))
        } catch {
          if let finished { finished(.failure(error)) } else { showFailure(error, in: window) }
        }
      }
      if let window {
        panel.beginSheetModal(for: window, completionHandler: finish)
      } else {
        panel.begin(completionHandler: finish)
      }
    }

    private static func showFailure(_ error: any Error, in window: NSWindow?) {
      let alert = NSAlert()
      (alert.messageText, alert.informativeText) = ("Could Not Save", error.localizedDescription)
      alert.addButton(withTitle: "OK")
      if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }
  }

  @MainActor
  enum MessageTextChromeStamps {
    static let isEnabled =
      UserDefaults.standard.string(forKey: "omnigent:message-text-chrome") != "views"
    static let codeWidth: CGFloat = 240
    static let tableWidth = MessageTextMetrics.tableButtonWidth

    struct Stamps {
      var code: MessageTextChromeStamp?
      var table: MessageTextChromeStamp?
    }

    private struct Key: Hashable {
      var style: MessageTextStyle
      var scale: CGFloat
    }

    private static var made: [Key: Stamps] = [:]

    static func stamps(for palette: MessageTextPalette, scale: CGFloat) -> Stamps {
      guard isEnabled, scale > 0 else { return Stamps() }
      let key = Key(style: palette.style, scale: scale)
      if let kept = made[key] { return kept }
      let isDark = palette.style.isDark
      let stamps = Stamps(
        code: stamp(
          MessageCodeHeaderView(language: nil, code: "", palette: palette),
          size: CGSize(width: codeWidth, height: MessageTextMetrics.codeHeaderHeight),
          scale: scale, isDark: isDark, isTrailing: true),
        table: stamp(
          MessageTableControlsView(
            table: MarkdownTable(header: [], rows: [], alignments: []), palette: palette),
          size: CGSize(width: tableWidth, height: MessageTextMetrics.tableControlsHeight),
          scale: scale, isDark: isDark, isTrailing: false))
      if made.count >= 8 { made.removeAll() }
      made[key] = stamps
      return stamps
    }

    static func stamp(
      _ view: NSView, size: CGSize, scale: CGFloat, isDark: Bool, isTrailing: Bool
    ) -> MessageTextChromeStamp? {
      let window = NSWindow(
        contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
        backing: .buffered, defer: true)
      (window.isReleasedWhenClosed, window.appearance) = (
        false, NSAppearance(named: isDark ? .darkAqua : .aqua)
      )
      let container = NSTableCellView(frame: CGRect(origin: .zero, size: size))
      (window.contentView, view.frame) = (container, container.bounds)
      container.addSubview(view)
      container.layoutSubtreeIfNeeded()
      defer { window.contentView = nil }
      guard
        let rep = unsafe NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: Int((size.width * scale).rounded(.up)),
          pixelsHigh: Int((size.height * scale).rounded(.up)), bitsPerSample: 8,
          samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
          bytesPerRow: 0, bitsPerPixel: 0)
      else { return nil }
      rep.size = size
      view.cacheDisplay(in: view.bounds, to: rep)
      guard hasInk(rep), let image = rep.cgImage else { return nil }
      return MessageTextChromeStamp(image: image, size: size, isTrailing: isTrailing)
    }

    static func hasInk(_ rep: NSBitmapImageRep) -> Bool {
      (0..<rep.pixelsHigh).contains { line in
        (0..<rep.pixelsWide).contains { rep.colorAt(x: $0, y: line)?.alphaComponent ?? 0 > 0 }
      }
    }
  }
#endif
