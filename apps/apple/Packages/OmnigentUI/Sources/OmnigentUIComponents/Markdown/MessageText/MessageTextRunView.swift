#if os(iOS)
  import IOSurface
  import OmnigentCoreFFI
  import OmnigentPlatform
  public import UIKit
  import UniformTypeIdentifiers

  /// A run of message text drawn ahead (``MessageTextRaster``), shown as layer contents, so
  /// scrolling moves it and draws nothing: the iPhone and iPad text cells' surface. A long press
  /// lays a TextKit 2 text view over it with the run's text, its glyphs clear so the drawing
  /// shows through, for selecting and copying until a tap ends it; a tap on a link opens it from
  /// the raster's link rectangles. A block's controls (``makeChrome``) sit over the drawing, and
  /// VoiceOver reads the same semantic blocks as a live text view.
  final class MessageTextRunView: UIView, UITextViewDelegate, UIGestureRecognizerDelegate {
    let run: MessageTextRun
    private(set) var raster: MessageTextRaster
    let image = MessageTextRunImageView()
    /// The text view laid over the drawing while the reader selects.
    private(set) var live: MessageTextSelectionView?
    var copyFileCitation: (@MainActor (String) -> Void)?
    var openURL: ((URL) -> Void)?
    /// The app's actions for selected text, which the edit menu offers after Copy.
    var selectionActions: ((String, NSRange) -> [UIMenuElement])?
    /// The actions VoiceOver offers on each of the run's elements.
    var accessibilityActions: () -> [UIAccessibilityCustomAction] = { [] }
    /// Each block's control, for a code block's language in what VoiceOver reads.
    var chrome: [Int: MessageTextChrome] = [:]
    /// Makes the controls over a block (a code block's header, a table's row), by block.
    var makeChrome: ((Int) -> UIView?)?
    /// The controls made, by block.
    private(set) var chromeViews: [Int: UIView] = [:]
    /// Touches beyond this width pass through: a prompt's bubble hugs its text.
    var touchWidth: CGFloat?
    /// Whether the bitmap was let go while the view is off screen (``releaseBitmap()``).
    private(set) var isReleased = false
    /// VoiceOver's elements, built when it first asks.
    private var elements: [Any] = []
    private var elementsAreBuilt = false

    init(run: MessageTextRun, raster: MessageTextRaster) {
      self.run = run
      self.raster = raster
      super.init(frame: .zero)
      backgroundColor = .clear
      addSubview(image)
      show(raster)
      isAccessibilityElement = false
      let press = UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
      let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
      for gesture in [press, tap] {
        gesture.delegate = self
        addGestureRecognizer(gesture)
      }
    }

    required init?(coder: NSCoder) { nil }

    /// Shows `raster`, a drawing of this view's run; the controls it has no view for are made.
    func show(_ raster: MessageTextRaster) {
      let widthChanged = self.raster.width != raster.width
      self.raster = raster
      if widthChanged, let live, run.chrome.values.contains(.table) {
        let selection = live.selectedRange
        setSelectableText(in: live)
        live.selectedRange = selection
      }
      isReleased = false
      image.show(raster.surface, scale: raster.scale)
      refreshChrome()
      invalidateIntrinsicContentSize()
      setNeedsLayout()
    }

    /// Makes the controls of the blocks the drawing has and no view shows yet, and lets go of
    /// those of blocks it no longer has.
    func refreshChrome() {
      elementsAreBuilt = false
      for (block, view) in chromeViews where raster.chromeFrames[block] == nil {
        view.removeFromSuperview()
        chromeViews[block] = nil
      }
      for block in raster.chromeFrames.keys.sorted() where chromeViews[block] == nil {
        guard let view = makeChrome?(block) else { continue }
        addSubview(view)
        chromeViews[block] = view
      }
    }

    /// Lets the bitmap go while the view is off screen; ``show(_:)`` takes one again.
    func releaseBitmap() {
      guard !isReleased else { return }
      endSelecting()
      raster = raster.withoutBitmap()
      image.show(nil, scale: raster.scale)
      isReleased = true
    }

    func restoreBitmap(document: UInt64) -> Bool {
      guard isReleased else { return true }
      let key = MessageTextRasterKey(document: document, width: raster.width, scale: raster.scale)
      guard let drawing = MessageTextRasters.shared.raster(for: key) else { return false }
      show(drawing)
      return true
    }

    override var intrinsicContentSize: CGSize {
      CGSize(width: raster.width, height: raster.size.height)
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize { intrinsicContentSize }

    override func layoutSubviews() {
      super.layoutSubviews()
      image.frame = CGRect(
        x: 0, y: raster.topInset, width: raster.width,
        height: max(0, raster.size.height - raster.topInset))
      for (block, view) in chromeViews {
        guard let frame = raster.chromeFrames[block] else { continue }
        view.frame = frame.offsetBy(dx: 0, dy: raster.topInset)
      }
      let textFrame = CGRect(x: 0, y: 0, width: raster.width, height: bounds.height)
      if let live, live.frame != textFrame { live.frame = textFrame }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
      if live == nil, let touchWidth, point.x > touchWidth { return false }
      return super.point(inside: point, with: event)
    }

    /// `point` in this view, in the raster's text coordinates.
    func textPoint(_ point: CGPoint) -> CGPoint {
      CGPoint(x: point.x, y: point.y - raster.topInset)
    }

    // MARK: Taps and presses

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch)
      -> Bool
    {
      acceptsTextGesture(on: touch.view)
    }

    func acceptsTextGesture(on view: UIView?) -> Bool {
      guard let view else { return true }
      return !chromeViews.values.contains { view.isDescendant(of: $0) }
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
      tap(at: gesture.location(in: self))
    }

    /// A tap ends a selection, else opens the link under it.
    func tap(at point: CGPoint) {
      if live != nil {
        endSelecting()
      } else if let url = raster.link(at: textPoint(point)) {
        openURL?(url)
      }
    }

    @objc private func pressed(_ gesture: UILongPressGestureRecognizer) {
      guard gesture.state == .began else { return }
      beginSelecting(at: gesture.location(in: self))
    }

    /// Lays the live text view over the drawing and selects the word at `point`.
    func beginSelecting(at point: CGPoint) {
      let view = live ?? makeLive()
      view.layoutIfNeeded()
      let inText = convert(point, to: view)
      view.selectWord(at: inText)
      view.becomeFirstResponder()
    }

    /// Takes the live text view away; the drawing shows the run again.
    func endSelecting() {
      guard let view = live else { return }
      live = nil
      view.resigned = nil
      view.resignFirstResponder()
      view.removeFromSuperview()
    }

    private func setSelectableText(in view: MessageTextSelectionView) {
      let text = NSMutableAttributedString(attributedString: run.text(for: raster.width))
      let whole = NSRange(location: 0, length: text.length)
      text.removeAttribute(.link, range: whole)
      text.addAttribute(.foregroundColor, value: UIColor.clear, range: whole)
      view.attributedText = text
    }

    /// The run's text laid out as the raster lays it out, its glyphs and links' styling clear,
    /// so the selection draws over the drawing and links open from this view's taps.
    private func makeLive() -> MessageTextSelectionView {
      let view = MessageTextSelectionView(usingTextLayoutManager: true)
      view.isEditable = false
      view.isSelectable = true
      view.isScrollEnabled = false
      view.backgroundColor = .clear
      view.textContainerInset = UIEdgeInsets(top: raster.topInset, left: 0, bottom: 0, right: 0)
      view.textContainer.lineFragmentPadding = 0
      setSelectableText(in: view)
      view.delegate = self
      view.resigned = { [weak self] in self?.endSelecting() }
      view.frame = CGRect(x: 0, y: 0, width: raster.width, height: bounds.height)
      // Under the controls, which stay pressable while the reader selects.
      if let first = chromeViews.values.first {
        insertSubview(view, belowSubview: first)
      } else {
        addSubview(view)
      }
      live = view
      return view
    }

    /// The edit menu: the system's first group (Copy, Select All), then the app's actions for
    /// the selection, then the rest of the system's.
    func textView(
      _ textView: UITextView, editMenuForTextIn range: NSRange,
      suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
      let selected = run.text.messageCopyText(in: range)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !selected.isEmpty else { return nil }
      var own = selectionActions?(selected, range) ?? []
      if let copyFileCitation,
        let path = run.fileCitations.first(where: { NSIntersectionRange($0.range, range) == range }
        )?.path
      {
        own.insert(FileCitationMenu.action { copyFileCitation(path) }, at: 0)
      }
      guard !own.isEmpty else { return nil }
      var children: [UIMenuElement] = Array(suggestedActions.prefix(1))
      children.append(UIMenu(options: .displayInline, children: own))
      children += suggestedActions.dropFirst()
      return UIMenu(children: children)
    }

    // MARK: VoiceOver

    // UIKit's signature makes them optional.
    // swiftlint:disable:next discouraged_optional_collection
    override var accessibilityElements: [Any]? {
      get {
        if !elementsAreBuilt {
          elements = makeAccessibilityElements()
          elementsAreBuilt = true
        }
        return elements
      }
      set {
        elements = newValue ?? []
        elementsAreBuilt = newValue != nil
      }
    }

    /// Code controls follow their labels. Table controls follow their cells.
    private func makeAccessibilityElements() -> [Any] {
      let items = MessageTextAccessibilityItem.items(in: run.text, chrome: chrome)
      let frames = MessageTextRunFrames(run, width: raster.width)
      let actions = accessibilityActions()
      func element(_ item: MessageTextAccessibilityItem) -> MessageTextRunElement {
        let element = MessageTextRunElement(item: item, container: self)
        element.accessibilityFrameInContainerSpace = frames.frame(of: item.range)
        element.accessibilityCustomActions = actions
        return element
      }
      var built: [Any] = []
      for item in items {
        switch item.role {
        case .codeBlock(let block):
          built.append(element(item))
          if let controls = chromeViews[block] { built.append(controls) }
          built += item.children.dropFirst().map(element)
        case .table(let block):
          if let controls = chromeViews[block] { built.append(controls) }
          built += item.children.map(element)
        case .text:
          built.append(element(item))
          built += item.children.map(element)
        case .heading, .link, .image:
          built.append(element(item))
        }
      }
      return built
    }
  }

  /// One element of a drawn run's text: a heading, a paragraph, a link that opens, a list's
  /// number or task box, a code block's label or code, or a table's cell.
  final class MessageTextRunElement: UIAccessibilityElement {
    let item: MessageTextAccessibilityItem
    private weak var run: MessageTextRunView?

    init(item: MessageTextAccessibilityItem, container: MessageTextRunView) {
      self.item = item
      run = container
      super.init(accessibilityContainer: container)
      accessibilityLabel = item.label ?? item.value
      switch item.role {
      case .heading: accessibilityTraits = [.staticText, .header]
      case .text, .codeBlock, .table: accessibilityTraits = .staticText
      case .link: accessibilityTraits = .link
      case .image: accessibilityTraits = .image
      }
    }

    override func accessibilityActivate() -> Bool {
      guard case .link(let url) = item.role, let openURL = run?.openURL else { return false }
      openURL(url)
      return true
    }
  }

  /// Where ranges of a run's text land, laid out as its raster lays it out: for VoiceOver's
  /// frames, made only when it asks.
  struct MessageTextRunFrames {
    private let manager: NSTextLayoutManager
    private let topInset: CGFloat

    init(_ run: MessageTextRun, width: CGFloat) {
      let storage = NSTextContentStorage()
      manager = NSTextLayoutManager()
      storage.addTextLayoutManager(manager)
      let container = NSTextContainer(size: CGSize(width: width, height: 10_000_000))
      container.lineFragmentPadding = 0
      manager.textContainer = container
      storage.textStorage?.setAttributedString(run.text(for: width))
      manager.ensureLayout(for: manager.documentRange)
      topInset = run.topInset
    }

    /// The union of `range`'s line segments, in the run view's coordinates.
    func frame(of range: NSRange) -> CGRect {
      guard let content = manager.textContentManager,
        let start = content.location(content.documentRange.location, offsetBy: range.location),
        let end = content.location(start, offsetBy: range.length),
        let textRange = NSTextRange(location: start, end: end)
      else { return .zero }
      var union: CGRect?
      manager.enumerateTextSegments(in: textRange, type: .standard) { _, frame, _, _ in
        union = union?.union(frame) ?? frame
        return true
      }
      return (union ?? .zero).offsetBy(dx: 0, dy: topInset)
    }
  }

  /// The text laid over a drawn run while the reader selects. A copy gives the text as the
  /// message reads (no list markers, math in its Unicode form), not its clear glyphs; giving up
  /// the keyboard ends the selection.
  final class MessageTextSelectionView: UITextView {
    var resigned: (() -> Void)?

    /// What a copy of the selection gives.
    var copiedText: String { attributedText.messageCopyText(in: selectedRange) }

    @discardableResult
    func selectWord(at point: CGPoint) -> Bool {
      guard let position = closestPosition(to: point),
        let word = tokenizer.rangeEnclosingPosition(
          position, with: .word, inDirection: .storage(.forward))
          ?? tokenizer.rangeEnclosingPosition(
            position, with: .word, inDirection: .storage(.backward))
      else { return false }
      selectedTextRange = word
      return true
    }

    override func copy(_ sender: Any?) {
      Pasteboard.copy(copiedText)
    }

    @discardableResult
    override func resignFirstResponder() -> Bool {
      let didResign = super.resignFirstResponder()
      if didResign { resigned?() }
      return didResign
    }
  }

  /// A raster's bitmap as layer contents. Touches pass through it to the run view.
  final class MessageTextRunImageView: UIView {
    override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
      backgroundColor = .clear
    }

    required init?(coder: NSCoder) { nil }

    /// Whether it shows a drawing.
    var showsDrawing: Bool { layer.contents != nil }

    func show(_ surface: IOSurface?, scale: CGFloat) {
      layer.contents = surface
      layer.contentsScale = scale
    }
  }

  /// A drawn code header: unwrapping hands the row to the horizontally scrollable code view.
  /// Download exports the original code, and Copy shows a brief confirmation.
  final class MessageTextCodeControls: UIView {
    let wrapButton = TouchCodeWrapButton(type: .system)
    let downloadButton = UIButton(type: .system)
    let copyButton = UIButton(type: .system)
    /// What Copy and Download give.
    private(set) var code: String
    private var language: String?
    private var copied = false
    private var reset: Task<Void, Never>?

    init(
      code: String, language: String?, palette: MessageTextPalette,
      unwrap: @escaping @MainActor () -> Void
    ) {
      self.code = code
      self.language = language
      super.init(frame: .zero)
      wrapButton.show(wrapped: true, symbol: .init(pointSize: palette.style.ramp.body)) { _ in
        unwrap()
      }
      downloadButton.accessibilityLabel = "Download code"
      downloadButton.accessibilityIdentifier = "markdown.code.download"
      downloadButton.addTarget(self, action: #selector(download), for: .primaryActionTriggered)
      copyButton.addTarget(self, action: #selector(copyCode), for: .primaryActionTriggered)
      for button in [wrapButton, downloadButton, copyButton] { addSubview(button) }
      apply(palette)
    }

    func apply(_ palette: MessageTextPalette) {
      let size = palette.style.ramp.body
      let symbol = UIImage.SymbolConfiguration(pointSize: size)
      downloadButton.setImage(
        UIImage(systemName: "arrow.down.circle", withConfiguration: symbol), for: .normal)
      var copy = UIButton.Configuration.plain()
      copy.imagePadding = Theme.Spacing.extraSmall
      copy.preferredSymbolConfigurationForImage = symbol
      copy.contentInsets = .zero
      copy.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
        var attributes = $0
        attributes.uiKit.font = UIFont.systemFont(ofSize: size)
        return attributes
      }
      copyButton.configuration = copy
      for button in [wrapButton, downloadButton, copyButton] {
        button.tintColor = palette.secondary
      }
      showCopied(copied)
    }

    required init?(coder: NSCoder) { nil }

    func setContent(code: String, language: String?) {
      self.code = code
      self.language = language
      reset?.cancel()
      showCopied(false)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      // Match the header’s outer margin and the spacing between controls.
      let target = Theme.Control.target
      let top = Theme.Spacing.extraSmall
      let copyWidth = max(target, copyButton.intrinsicContentSize.width.rounded(.up))
      let trailing = bounds.width - Theme.Spacing.medium
      copyButton.frame = CGRect(x: trailing - copyWidth, y: top, width: copyWidth, height: target)
      downloadButton.frame = CGRect(
        x: copyButton.frame.minX - Theme.Spacing.small - target, y: top, width: target,
        height: target)
      wrapButton.frame = downloadButton.frame.offsetBy(dx: -target - Theme.Spacing.small, dy: 0)
      if effectiveUserInterfaceLayoutDirection == .rightToLeft {
        for button in [wrapButton, downloadButton, copyButton] {
          button.frame.origin.x = bounds.width - button.frame.maxX
        }
      }
    }

    // Only the buttons take touches: the rest of the header is the run's text.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      let hit = super.hitTest(point, with: event)
      return hit === self ? nil : hit
    }

    private func showCopied(_ copied: Bool) {
      self.copied = copied
      copyButton.configuration?.title = copied ? "Copied" : "Copy code"
      copyButton.configuration?.image = UIImage(systemName: copied ? "checkmark" : "doc.on.doc")
      copyButton.accessibilityLabel = copied ? "Copied" : "Copy code"
      setNeedsLayout()
    }

    /// Copies the code, and says "Copied" for a moment.
    @objc func copyCode() {
      Pasteboard.copy(code)
      showCopied(true)
      reset?.cancel()
      reset = Task { [weak self] in
        do {
          try await Task.sleep(for: Theme.Timing.pause(.seconds(1.5)))
        } catch {
          // A newer copy or the view going away cancelled it; that one shows its own state.
          return
        }
        self?.showCopied(false)
      }
    }

    @objc private func download() {
      let name = "snippet.\(CodeFileExtension.for(language))"
      presentTextExport(TextExport(text: code, name: name, type: .plainText))
    }
  }

  extension UIView {
    /// Presents `controller` over the front-most controller of this view's window.
    public func presentFromFront(_ controller: UIViewController, animated: Bool = true) {
      var front = window?.rootViewController
      while let presented = front?.presentedViewController, !presented.isBeingDismissed {
        front = presented
      }
      guard let front else { return }
      if let popover = controller.popoverPresentationController {
        popover.sourceView = self
        popover.sourceRect = bounds
      }
      front.present(controller, animated: animated)
    }
  }

  /// The drawn table's toolbar. Its expanded grid is created when the reader opens it.
  final class MessageTextTableControls: UIView {
    var table: MarkdownTable
    var onExpand: (() -> Void)?
    private var symbolSize: CGFloat?
    private var symbolColor: UIColor?
    var showsExpand = true {
      didSet {
        guard oldValue != showsExpand else { return }
        buttons[.expand]?.isHidden = !showsExpand
        setReadingOrder()
        setNeedsLayout()
      }
    }
    private let environment: TranscriptTableEnvironment?
    var direction: InterfaceDirection? { didSet { if oldValue != direction { setNeedsLayout() } } }
    private var overflow: UIScrollView?
    private(set) var buttons: [MarkdownTableControl: UIButton] = [:]

    init(
      table: MarkdownTable, environment: TranscriptTableEnvironment?, size: CGFloat, tint: UIColor
    ) {
      self.table = table
      self.environment = environment
      super.init(frame: .zero)
      for control in MarkdownTableControl.allCases {
        let button = UIButton(type: .system)
        button.accessibilityLabel = control.label
        button.accessibilityIdentifier = control.identifier
        button.addInteraction(UIToolTipInteraction(defaultToolTip: control.label))
        if control == .expand {
          button.addAction(
            UIAction { [weak self] _ in self?.expand() }, for: .primaryActionTriggered)
        } else {
          button.menu = UIMenu(
            children: control.actions.map { action in
              UIAction(title: action.rawValue) { [weak self] _ in
                guard let self else { return }
                action.run(on: self.table) { self.presentTextExport($0) }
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

    func updateSymbols(size: CGFloat, tint: UIColor) {
      guard size != symbolSize || symbolColor != tint else { return }
      symbolSize = size
      symbolColor = tint
      let symbol = UIImage.SymbolConfiguration(pointSize: size)
      for (control, button) in buttons {
        button.setImage(
          UIImage(systemName: control.systemImage, withConfiguration: symbol), for: .normal)
        button.tintColor = tint
      }
    }

    private func setReadingOrder() {
      accessibilityElements =
        MarkdownTableControl.allCases.compactMap { control in
          guard let button = buttons[control], !button.isHidden else { return nil }
          return button
        } as [UIButton]
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
      super.layoutSubviews()
      let rtl =
        (direction ?? environment?.values?.layoutDirection).map { $0 == .rightToLeft }
        ?? (effectiveUserInterfaceLayoutDirection == .rightToLeft)
      guard bounds.width > 0 else { return }
      let canvas = CGRect(
        x: 0, y: 0,
        width: max(
          bounds.width,
          (showsExpand ? MarkdownTableControl.expand : .download).frame(
            in: .zero, rightToLeft: false
          ).maxX),
        height: bounds.height)
      if canvas.width > bounds.width {
        let scroll = overflow ?? makeScroll()
        let pinned =
          rtl && scroll.contentOffset.x >= scroll.contentSize.width - scroll.bounds.width - 0.5
        scroll.frame = bounds
        scroll.contentSize = canvas.size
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

    /// A very narrow pane can still reach all three full-sized controls.
    private func makeScroll() -> UIScrollView {
      let scroll = UIScrollView()
      scroll.contentInsetAdjustmentBehavior = .never
      scroll.showsHorizontalScrollIndicator = false
      scroll.showsVerticalScrollIndicator = false
      scroll.delaysContentTouches = false
      addSubview(scroll)
      for button in buttons.values { scroll.addSubview(button) }
      overflow = scroll
      return scroll
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      let hit = super.hitTest(point, with: event)
      return hit === self ? nil : hit
    }

    private func expand() {
      if let onExpand {
        onExpand()
        return
      }
      presentTable(in: environment?.values)
    }

    func presentTable(in context: NativeViewContext?) {
      let controller = ExpandedTableController(table: table, context: context ?? .init(view: self))
      let navigation = UINavigationController(rootViewController: controller)
      navigation.modalPresentationStyle = .fullScreen
      presentFromFront(navigation)
    }
  }

  /// The Files picker needs the exported bytes even if the transcript row scrolls away.
  final class MessageTextExportFile: NSObject, UIDocumentPickerDelegate {
    private static let pending = NSMapTable<UIDocumentPickerViewController, MessageTextExportFile>
      .weakToStrongObjects()
    let url: URL

    convenience init(_ export: TextExport) throws {
      try self.init(data: Data(export.text.utf8), filename: export.name)
    }

    init(data: Data, filename: String) throws {
      guard !filename.isEmpty, ![".", ".."].contains(filename), !filename.contains("/"),
        !filename.contains("\0")
      else { throw CocoaError(.fileWriteInvalidFileName) }
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString, isDirectory: true)
      url = directory.appendingPathComponent(filename)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      do {
        try data.write(to: url)
      } catch {
        try? FileManager.default.removeItem(at: directory)
        throw error
      }
    }

    deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    func picker() -> UIDocumentPickerViewController {
      let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
      picker.delegate = self
      Self.pending.setObject(self, forKey: picker)
      return picker
    }

    func documentPicker(
      _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
    ) {
      finish(controller)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
      finish(controller)
    }

    private func finish(_ controller: UIDocumentPickerViewController) {
      try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
      Self.pending.removeObject(forKey: controller)
    }
  }

  extension UIView {
    func presentTextExport(_ export: TextExport) {
      presentExport { try MessageTextExportFile(export) }
    }

    func presentImageExport(_ document: ChatImageExport) {
      presentExport { try MessageTextExportFile(data: document.data, filename: document.filename) }
    }

    /// Exports a workspace file or a transcript using this view’s scene.
    public func exportDocument(_ data: Data, filename: String) throws {
      guard window?.rootViewController != nil else { throw CocoaError(.fileWriteUnknown) }
      presentFromFront(try MessageTextExportFile(data: data, filename: filename).picker())
    }

    private func presentExport(_ prepare: () throws -> MessageTextExportFile) {
      guard window?.rootViewController != nil else { return }
      do {
        presentFromFront(try prepare().picker())
      } catch {
        let alert = UIAlertController(
          title: "Could Not Save", message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .cancel))
        presentFromFront(alert)
      }
    }
  }
#endif
