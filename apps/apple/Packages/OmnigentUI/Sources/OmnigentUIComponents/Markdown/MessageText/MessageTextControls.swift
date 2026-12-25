#if os(macOS)
  public import AppKit
  import OmnigentPlatform
  public import UniformTypeIdentifiers

  @MainActor
  protocol MessageTextKeyScrolling: AnyObject {
    func scrollsForKey(_ event: NSEvent) -> Bool
  }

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
      guard let trackingSelection else { return super.autoscroll(with: event) }
      return trackingSelection.autoscroll(with: event) { super.autoscroll(with: event) }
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
      if resigned, selected.length > 0 {
        setSelectedRange(NSRange(location: selected.location, length: 0))
      }
      if resigned {
        endDragSelection()
        self.resigned?()
      }
      return resigned
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      if let menu = fileMenu?(convert(event.locationInWindow, from: nil)) { return menu }
      return selectedRange().length > 0 ? super.menu(for: event) : nil
    }

    override func rightMouseDown(with event: NSEvent) {
      if let menu = fileMenu?(convert(event.locationInWindow, from: nil)) {
        NSMenu.popUpContextMenu(menu, with: event, for: self)
        return
      }
      guard selectedRange().length > 0 else {
        unsafe nextResponder?.rightMouseDown(with: event)
        return
      }
      super.rightMouseDown(with: event)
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
      dragSelection = drag
      trackingSelection = drag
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
        ],
        owner: self)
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
      if newWindow == nil { endDragSelection() }
      if newWindow == nil, isOverLinkNow {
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
      guard let location = unsafe turns.restingLocation(in: window, given: pointerLocation) else {
        return
      }
      pointerMoved(to: location)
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
      isEditable = false
      isSelectable = true
      isRichText = true
      importsGraphics = false
      drawsBackground = false
      textContainerInset = .zero
      isVerticallyResizable = false
      isHorizontallyResizable = false
      usesFindBar = false
      usesFindPanel = false
      isIncrementalSearchingEnabled = false
      displaysLinkToolTips = false
      enabledTextCheckingTypes = 0
      linkTextAttributes = [
        .foregroundColor: palette.link,
        .underlineStyle: NSUnderlineStyle.single.rawValue,
        .cursor: NSCursor.pointingHand,
      ]
    }
  }

  final class MessageCodeHeaderView: NSView {
    private let labelFont: NSFont
    let wrapButton: NSButton
    let downloadButton: NSButton
    let copyButton: MessageHoverButton
    private var code: String
    private var language: String?
    private let languageLabel: NSTextField?
    private let palette: MessageTextPalette
    private var reset: Task<Void, Never>?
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
      languageLabel =
        showsLanguage ? NSTextField(labelWithString: CodeLanguageName.label(for: language)) : nil
      self.code = code
      self.language = language
      self.palette = palette
      labelFont = palette.sectionFont
      let symbolSize = palette.style.ramp.body
      wrapButton = Self.iconButton("text.word.spacing", label: "Wrap code lines", size: symbolSize)
      downloadButton = Self.iconButton(
        "arrow.down.circle", label: "Download code", size: symbolSize)
      copyButton = MessageHoverButton(highlight: palette.hover)
      super.init(frame: .zero)
      wrapButton.setButtonType(.pushOnPushOff)
      wrapButton.state = .on
      wrapButton.target = self
      wrapButton.action = #selector(toggleWrap)
      downloadButton.setToolTip("Download code")
      downloadButton.configureAccessibility(id: "markdown.code.download", label: "Download code")
      downloadButton.target = self
      downloadButton.action = #selector(download)
      copyButton.isBordered = false
      copyButton.imagePosition = .imageLeading
      copyButton.imageHugsTitle = true
      copyButton.font = palette.sectionFont
      copyButton.contentTintColor = palette.secondary
      copyButton.setToolTip("Copy code")
      copyButton.target = self
      copyButton.action = #selector(copyCode)
      for button in [wrapButton, downloadButton] { button.contentTintColor = palette.secondary }
      showWrap()
      showCopied(false)
      if let languageLabel {
        languageLabel.font = labelFont
        languageLabel.textColor = palette.secondary
        languageLabel.lineBreakMode = .byTruncatingTail
        languageLabel.maximumNumberOfLines = 1
        addSubview(languageLabel)
      }
      addSubview(wrapButton)
      addSubview(downloadButton)
      addSubview(copyButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    private static func iconButton(_ name: String, label: String, size: CGFloat) -> NSButton {
      let button = NSButton(title: "", target: nil, action: nil)
      button.isBordered = false
      button.imagePosition = .imageOnly
      button.setAccessibilityLabel(label)
      button.image = NSImage(systemSymbolName: name, accessibilityDescription: label)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .regular))
      return button
    }

    override func layout() {
      super.layout()
      let target = Theme.Control.target
      let top = ((bounds.height - target) / 2).rounded()
      var trailing = bounds.maxX - Theme.Spacing.medium
      if let languageLabel {
        let remaining =
          bounds.width - 2 * Theme.Spacing.medium - 2 * target - 3 * Theme.Spacing.small
        let position: NSControl.ImagePosition =
          remaining < languageLabel.intrinsicContentSize.width + copyWidth
          ? .imageOnly : .imageLeading
        if copyButton.imagePosition != position { copyButton.imagePosition = position }
      }
      for button in [copyButton, downloadButton, wrapButton] {
        let width = max(
          target, button === copyButton && button.imagePosition != .imageOnly ? copyWidth : 0)
        button.frame = CGRect(
          x: rightToLeft ? bounds.maxX - trailing : trailing - width, y: top, width: width,
          height: target)
        trailing -= width + Theme.Spacing.small
      }
      if let languageLabel {
        let width = max(0, trailing - Theme.Spacing.medium)
        languageLabel.frame = CGRect(
          x: rightToLeft ? bounds.maxX - Theme.Spacing.medium - width : Theme.Spacing.medium,
          y: palette.codeHeaderBaseline - languageLabel.firstBaselineOffsetFromTop,
          width: width, height: languageLabel.intrinsicContentSize.height)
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

    func setContent(code: String, language: String?) {
      guard self.code != code || self.language != language else { return }
      self.code = code
      self.language = language
      languageLabel?.stringValue = CodeLanguageName.label(for: language)
      reset?.cancel()
      showCopied(false)
    }

    @objc private func toggleWrap() {
      showWrap()
      wrapChanged?(wrapsLines)
    }

    private func showWrap() {
      wrapButton.toolTip = wrapsLines ? "Scroll long lines" : "Wrap long lines"
    }

    @objc private func download() {
      MessageTextExport.save(code, name: "snippet.\(CodeFileExtension.for(language))", from: self)
    }

    @objc private func copyCode() {
      Pasteboard.copy(code)
      showCopied(true)
      reset?.cancel()
      reset = Task { [weak self] in
        guard (try? await Task.sleep(for: Theme.Timing.pause(.seconds(1.5)))) != nil else { return }
        self?.showCopied(false)
      }
    }

    private func showCopied(_ copied: Bool) {
      let title = copied ? "Copied" : "Copy code"
      copyButton.title = title
      copyButton.image = NSImage(
        systemSymbolName: copied ? "checkmark" : "doc.on.doc", accessibilityDescription: title)?
        .withSymbolConfiguration(
          NSImage.SymbolConfiguration(pointSize: labelFont.pointSize, weight: .medium))
      copyButton.setAccessibilityLabel(title)
      needsLayout = true
    }
  }

  final class MessageTableControlsView: NSView {
    var table: MarkdownTable?
    var onExpand: (() -> Void)?
    var direction: InterfaceDirection? {
      didSet { if oldValue != direction { needsLayout = true } }
    }
    var showsExpand = true {
      didSet { if showsExpand != oldValue { subviews.last?.isHidden = !showsExpand } }
    }
    private let environment: TranscriptTableEnvironment?
    private var stamp: MessageTextChromeStamp?

    init(environment: TranscriptTableEnvironment?, stamp: MessageTextChromeStamp? = nil) {
      self.environment = environment
      self.stamp = stamp
      super.init(frame: .zero)
      if stamp == nil { mountButtons() }
    }

    convenience init(table: MarkdownTable, palette: MessageTextPalette) {
      let style = palette.style
      var values = NativeViewContext()
      values.typeRamp = style.ramp
      values.colorScheme = style.isDark ? .dark : .light
      let environment = TranscriptTableEnvironment()
      environment.values = values
      self.init(environment: environment)
      self.table = table
      appearance = NSAppearance(named: style.isDark ? .darkAqua : .aqua)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    func updateStamp(_ image: MessageTextChromeStamp?) {
      guard stamp != nil else { return }
      guard let image else {
        mountButtons()
        return
      }
      if stamp?.image !== image.image {
        stamp = image
        needsDisplay = true
      }
    }

    func mountButtons() {
      guard subviews.isEmpty else { return }
      stamp = nil
      for control in MarkdownTableControl.allCases {
        let button: NSButton
        if control == .expand {
          button = NSButton()
          button.target = self
          button.action = #selector(openTable)
        } else {
          button = menuButton(actions: control.actions)
        }
        configure(button, for: control)
        if control == .expand { button.isHidden = !showsExpand }
        addSubview(button)
      }
      needsLayout = true
      needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
      guard let stamp, let context = NSGraphicsContext.current?.cgContext else { return }
      MessageTextRaster.drawImage(stamp.image, in: stamp.frame(in: bounds), context: context)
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
      button.isBordered = false
      button.title = ""
      let image = NSImage(systemSymbolName: control.systemImage, accessibilityDescription: nil)
      if let menu = button as? NSPopUpButton {
        menu.item(at: 0)?.image = image
        menu.synchronizeTitleAndSelectedItem()
      } else {
        button.image = image
      }
      button.imagePosition = .imageOnly
      button.contentTintColor = .secondaryLabelColor
      button.setToolTip(control.label)
      button.configureAccessibility(id: control.identifier, label: control.label)
    }

    @objc private func performItem(_ item: NSMenuItem) {
      guard let table, let action = MarkdownTableAction(rawValue: item.title) else { return }
      action.run(on: table) { file in
        MessageTextExport.save(file.text, name: file.name, type: file.type, from: self)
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
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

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
      panel.nameFieldStringValue = name
      if let kind = type ?? UTType(filenameExtension: URL(filePath: name).pathExtension) {
        panel.allowedContentTypes = [kind]
      }
      panel.allowsOtherFileTypes = true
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
      alert.messageText = "Could Not Save"
      alert.informativeText = error.localizedDescription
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
      let code = stamp(
        MessageCodeHeaderView(language: nil, code: "", palette: palette),
        size: CGSize(width: codeWidth, height: MessageTextMetrics.codeHeaderHeight),
        scale: scale, isDark: isDark, isTrailing: true)
      let table = stamp(
        MessageTableControlsView(
          table: MarkdownTable(header: [], rows: [], alignments: []), palette: palette),
        size: CGSize(width: tableWidth, height: MessageTextMetrics.tableControlsHeight),
        scale: scale, isDark: isDark, isTrailing: false)
      if made.count >= 8 { made.removeAll() }
      let stamps = Stamps(code: code, table: table)
      made[key] = stamps
      return stamps
    }

    static func stamp(
      _ view: NSView, size: CGSize, scale: CGFloat, isDark: Bool, isTrailing: Bool
    ) -> MessageTextChromeStamp? {
      let window = NSWindow(
        contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
        backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
      let container = NSTableCellView(frame: CGRect(origin: .zero, size: size))
      window.contentView = container
      view.frame = container.bounds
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
      for line in 0..<rep.pixelsHigh {
        for column in 0..<rep.pixelsWide
        where rep.colorAt(x: column, y: line)?.alphaComponent ?? 0 > 0 {
          return true
        }
      }
      return false
    }
  }
#endif
