#if os(iOS)
  import OmnigentCoreFFI
  import OmnigentPlatform
  public import UIKit

  final class MessageTextRunView: UIView, UITextViewDelegate, UIGestureRecognizerDelegate {
    let run: MessageTextRun
    private(set) var raster: MessageTextRaster
    let image = MessageTextRunImageView()
    private(set) var live: MessageTextSelectionView?
    var copyFileCitation: (@MainActor (String) -> Void)?
    var openURL: ((URL) -> Void)?
    var selectionActions: ((String, NSRange) -> [UIMenuElement])?
    var accessibilityActions: () -> [UIAccessibilityCustomAction] = { [] }
    var chrome: [Int: MessageTextChrome] = [:]
    var makeChrome: ((Int) -> UIView?)?
    private(set) var chromeViews: [Int: UIView] = [:]
    var touchWidth: CGFloat?
    private(set) var isReleased = false
    private var elements: [Any] = []
    private var elementsAreBuilt = false
    init(run: MessageTextRun, raster: MessageTextRaster) {
      (self.run, self.raster) = (run, raster)
      super.init(frame: .zero)
      (backgroundColor, isAccessibilityElement) = (.clear, false)
      addSubview(image)
      show(raster)
      for gesture in [
        UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:))),
        UITapGestureRecognizer(target: self, action: #selector(tapped(_:))),
      ] {
        gesture.delegate = self
        addGestureRecognizer(gesture)
      }
    }
    required init?(coder: NSCoder) { nil }
    func show(_ raster: MessageTextRaster) {
      let widthChanged = self.raster.width != raster.width
      (self.raster, isReleased) = (raster, false)
      if widthChanged, let live, run.chrome.values.contains(.table) {
        let selection = live.selectedRange
        setSelectableText(in: live)
        live.selectedRange = selection
      }
      image.show(raster.surface, scale: raster.scale)
      refreshChrome()
      invalidateIntrinsicContentSize()
      setNeedsLayout()
    }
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
    func releaseBitmap() {
      guard !isReleased else { return }
      endSelecting()
      (raster, isReleased) = (raster.withoutBitmap(), true)
      image.show(nil, scale: raster.scale)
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
        if let frame = raster.chromeFrames[block] {
          view.frame = frame.offsetBy(dx: 0, dy: raster.topInset)
        }
      }
      let textFrame = CGRect(x: 0, y: 0, width: raster.width, height: bounds.height)
      if let live, live.frame != textFrame { live.frame = textFrame }
    }
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
      if live == nil, let touchWidth, point.x > touchWidth { return false }
      return super.point(inside: point, with: event)
    }
    func textPoint(_ point: CGPoint) -> CGPoint {
      CGPoint(x: point.x, y: point.y - raster.topInset)
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch)
      -> Bool
    { acceptsTextGesture(on: touch.view) }
    func acceptsTextGesture(on view: UIView?) -> Bool {
      view.map { target in !chromeViews.values.contains { target.isDescendant(of: $0) } } ?? true
    }
    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
      tap(at: gesture.location(in: self))
    }
    func tap(at point: CGPoint) {
      if live != nil {
        endSelecting()
      } else if let url = raster.link(at: textPoint(point)) {
        openURL?(url)
      }
    }
    @objc private func pressed(_ gesture: UILongPressGestureRecognizer) {
      if gesture.state == .began { beginSelecting(at: gesture.location(in: self)) }
    }
    func beginSelecting(at point: CGPoint) {
      let view = live ?? makeLive()
      view.layoutIfNeeded()
      view.selectWord(at: convert(point, to: view))
      view.becomeFirstResponder()
    }
    func endSelecting() {
      guard let view = live else { return }
      (live, view.resigned) = (nil, nil)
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
    private func makeLive() -> MessageTextSelectionView {
      let view = MessageTextSelectionView(usingTextLayoutManager: true)
      (
        view.isEditable, view.isSelectable, view.isScrollEnabled, view.backgroundColor,
        view.textContainerInset, view.textContainer.lineFragmentPadding, view.delegate, view.frame
      ) = (
        false, true, false, .clear,
        UIEdgeInsets(top: raster.topInset, left: 0, bottom: 0, right: 0),
        0, self, CGRect(x: 0, y: 0, width: raster.width, height: bounds.height)
      )
      setSelectableText(in: view)
      view.resigned = { [weak self] in self?.endSelecting() }
      if let first = chromeViews.values.first {
        insertSubview(view, belowSubview: first)
      } else {
        addSubview(view)
      }
      live = view
      return view
    }
    func textView(
      _ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
      let selected = run.text.messageCopyText(in: range).trimmingCharacters(
        in: .whitespacesAndNewlines)
      guard !selected.isEmpty else { return nil }
      var own = selectionActions?(selected, range) ?? []
      if let copyFileCitation,
        let path = run.fileCitations.first(where: { NSIntersectionRange($0.range, range) == range }
        )?.path
      {
        own.insert(FileCitationMenu.action { copyFileCitation(path) }, at: 0)
      }
      return UIMenu.insertingInline(own, into: suggestedActions)
    }
    // swiftlint:disable:next discouraged_optional_collection
    override var accessibilityElements: [Any]? {
      get {
        if !elementsAreBuilt { (elements, elementsAreBuilt) = (makeAccessibilityElements(), true) }
        return elements
      }
      set { (elements, elementsAreBuilt) = (newValue ?? [], newValue != nil) }
    }
    private func makeAccessibilityElements() -> [Any] {
      let items = MessageTextAccessibilityItem.items(in: run.text, chrome: chrome)
      let stack = MessageTextKit2.makeStack(text: run.text(for: raster.width), width: raster.width)
      stack.manager.ensureLayout(for: stack.manager.documentRange)
      let actions = accessibilityActions()
      func element(_ item: MessageTextAccessibilityItem) -> MessageTextRunElement {
        let element = MessageTextRunElement(item: item, container: self)
        let rect = MessageTextKit2.boundingRect(of: item.range, in: stack.manager) ?? .zero
        (element.accessibilityFrameInContainerSpace, element.accessibilityCustomActions) = (
          rect.offsetBy(dx: 0, dy: run.topInset), actions
        )
        return element
      }
      return withExtendedLifetime(stack.storage) {
        items.flatMap { item -> [Any] in
          switch item.role {
          case .codeBlock(let block):
            [element(item)] + (chromeViews[block].map { [$0] } ?? [])
              + item.children.dropFirst().map(element)
          case .table(let block):
            (chromeViews[block].map { [$0] } ?? []) + item.children.map(element)
          case .text: [element(item)] + item.children.map(element)
          case .heading, .link, .image: [element(item)]
          }
        }
      }
    }
  }
  final class MessageTextRunElement: UIAccessibilityElement {
    let item: MessageTextAccessibilityItem
    private weak var run: MessageTextRunView?
    init(item: MessageTextAccessibilityItem, container: MessageTextRunView) {
      (self.item, run) = (item, container)
      super.init(accessibilityContainer: container)
      accessibilityLabel = item.label ?? item.value
      accessibilityTraits =
        switch item.role {
        case .heading: [.staticText, .header]
        case .text, .codeBlock, .table: .staticText
        case .link: .link
        case .image: .image
        }
    }
    override func accessibilityActivate() -> Bool {
      guard case .link(let url) = item.role, let openURL = run?.openURL else { return false }
      openURL(url)
      return true
    }
  }
  final class MessageTextSelectionView: UITextView {
    var resigned: (() -> Void)?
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
    func clearSelection() {
      selectedRange = NSRange(location: 0, length: 0)
      if isFirstResponder { resignFirstResponder() }
    }
    override func copy(_ sender: Any?) { Pasteboard.copy(copiedText) }
    @discardableResult
    override func resignFirstResponder() -> Bool {
      let didResign = super.resignFirstResponder()
      if didResign { resigned?() }
      return didResign
    }
  }
  extension UIMenu {
    static func insertingInline(_ own: [UIMenuElement], into suggested: [UIMenuElement]) -> UIMenu?
    {
      guard !own.isEmpty else { return nil }
      return UIMenu(
        children: Array(suggested.prefix(1)) + [UIMenu(options: .displayInline, children: own)]
          + suggested.dropFirst())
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
        (popover.sourceView, popover.sourceRect) = (self, bounds)
      }
      front.present(controller, animated: animated)
    }
    func presentTextExport(_ export: TextExport) {
      presentExport { try MessageTextExportFile(export) }
    }
    func presentImageExport(_ document: ChatImageExport) {
      presentExport { try MessageTextExportFile(data: document.data, filename: document.filename) }
    }
    /// Exports a file using this view's scene document picker.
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
      do { try data.write(to: url) } catch {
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
    ) { finish(controller) }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
      finish(controller)
    }
    private func finish(_ controller: UIDocumentPickerViewController) {
      try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
      Self.pending.removeObject(forKey: controller)
    }
  }
#endif
