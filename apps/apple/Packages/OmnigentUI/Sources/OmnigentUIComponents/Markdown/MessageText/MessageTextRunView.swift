#if os(iOS)
  import OmnigentCoreFFI
  import OmnigentPlatform
  public import UIKit
  private typealias Item = MessageTextAccessibilityItem
  private typealias Export = MessageTextExportFile

  final class MessageTextRunView: UIView, UITextViewDelegate, UIGestureRecognizerDelegate {
    let run: MTRun
    private(set) var raster: MTRaster
    let image = MessageTextImageView()
    private(set) var live: MTSelView?
    var (copyFileCitation, openURL) = (nil as (@MainActor (String) -> Void)?, nil as ((URL) -> Void)?)
    var selectionActions: ((String, NSRange) -> [UIMenuElement])?
    var makeChrome: ((Int) -> UIView?)?
    var accessibilityActions: () -> [UIAccessibilityCustomAction] = { [] }
    var (chrome, touchWidth) = ([:] as [Int: MTChrome], nil as CGFloat?)
    private(set) var chromeViews: [Int: UIView] = [:]
    private(set) var isReleased = false
    private var (elements, elementsAreBuilt) = ([] as [Any], false)
    init(run: MTRun, raster: MTRaster) {
      (self.run, self.raster) = (run, raster)
      super.init(frame: .zero)
      (backgroundColor, isAccessibilityElement) = (.clear, false)
      addSubview(image)
      show(raster)
      for gesture in [UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:))), UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))] {
        gesture.delegate = self
        addGestureRecognizer(gesture)
      }
    }
    required init?(coder: NSCoder) { nil }
    func show(_ raster: MTRaster) {
      let widthChanged = self.raster.width != raster.width
      (self.raster, isReleased) = (raster, false)
      if widthChanged, let live, run.chrome.values.contains(.table) {
        let sel = live.selectedRange
        setSelectableText(in: live)
        live.selectedRange = sel
      }
      image.show(raster.surface, scale: raster.scale)
      refreshChrome()
      invalidateIntrinsicContentSize()
      setNeedsLayout()
    }
    func refreshChrome() {
      elementsAreBuilt = false
      for block in chromeViews.keys where raster.chromeFrames[block] == nil { chromeViews.removeValue(forKey: block)?.removeFromSuperview() }
      for block in raster.chromeFrames.keys.sorted() where chromeViews[block] == nil {
        if let view = makeChrome?(block) {
          chromeViews[block] = view
          addSubview(view)
        }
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
      guard let drawing = MessageTextRasters.shared.raster(for: MTRasterKey(document: document, width: raster.width, scale: raster.scale)) else { return false }
      show(drawing)
      return true
    }
    override var intrinsicContentSize: CGSize { cgSize(raster.width, raster.size.height) }
    override func sizeThatFits(_ size: CGSize) -> CGSize { intrinsicContentSize }
    override func layoutSubviews() {
      super.layoutSubviews()
      raster.placeChrome(chromeViews, image: image)
      live?.place(in: cgRect(0, 0, raster.width, bounds.height))
    }
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
      live == nil && touchWidth.map { point.x > $0 } == true ? false : super.point(inside: point, with: event)
    }
    func textPoint(_ pos: CGPoint) -> CGPoint { cgPoint(pos.x, pos.y - raster.topInset) }
    func gestureRecognizer(_ rec: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
      touch.view.map { target in !chromeViews.values.contains { target.isDescendant(of: $0) } } ?? true
    }
    @objc private func tapped(_ rec: UITapGestureRecognizer) { tap(at: rec.location(in: self)) }
    func tap(at point: CGPoint) {
      if live != nil { endSelecting() } else if let url = raster.link(at: textPoint(point)) { openURL?(url) }
    }
    @objc private func pressed(_ rec: UILongPressGestureRecognizer) {
      if rec.state == .began { beginSelecting(at: rec.location(in: self)) }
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
    private func setSelectableText(in view: MTSelView) {
      let text = MutAttrStr(attributedString: run.text(for: raster.width))
      text.removeAttribute(.link, range: text.fullRange)
      text.addAttribute(.foregroundColor, value: UIColor.clear, range: text.fullRange)
      view.attributedText = text
    }
    private func makeLive() -> MTSelView {
      let view = MTSelView(usingTextLayoutManager: true)
      view.configureReadOnly(inset: UIEdgeInsets(top: raster.topInset, left: 0, bottom: 0, right: 0))
      (view.frame, view.isSelectable, view.delegate) = (cgRect(0, 0, raster.width, bounds.height), true, self)
      setSelectableText(in: view)
      view.resigned = { [weak self] in self?.endSelecting() }
      if let first = chromeViews.values.first { insertSubview(view, belowSubview: first) } else { addSubview(view) }
      live = view
      return view
    }
    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
      guard let selected = run.text.messageCopyText(in: range).trimmedNonEmpty else { return nil }
      var own = selectionActions?(selected, range) ?? []
      if let copyFileCitation, let path = run.fileCitations.first(where: { NSIntersectionRange($0.range, range) == range })?.path {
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
      let (items, actions) = (Item.items(in: run.text, chrome: chrome), accessibilityActions())
      return MTKit2.withLayout(text: run.text(for: raster.width), width: raster.width) { manager in
        manager.ensureLayout(for: manager.documentRange)
        func element(_ item: Item) -> MessageTextRunElement {
          let elem = MessageTextRunElement(item: item, container: self)
          elem.accessibilityFrameInContainerSpace = (MTKit2.boundingRect(of: item.range, in: manager) ?? .zero).offsetBy(dx: 0, dy: run.topInset)
          elem.accessibilityCustomActions = actions
          return elem
        }
        func chromeView(_ block: Int) -> [Any] { chromeViews[block].map { [$0] } ?? [] }
        return items.flatMap { item -> [Any] in
          switch item.role {
          case .codeBlock(let block): chromeView(block) + item.children.dropFirst().map(element) + [element(item)]
          case .table(let block): chromeView(block) + item.children.map(element)
          case .text: item.children.map(element) + [element(item)]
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
      accessibilityTraits = switch item.role {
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
    @discardableResult func selectWord(at point: CGPoint) -> Bool {
      guard let pos = closestPosition(to: point),
        let word = tokenizer.rangeEnclosingPosition(pos, with: .word, inDirection: .storage(.forward))
          ?? tokenizer.rangeEnclosingPosition(pos, with: .word, inDirection: .storage(.backward))
      else { return false }
      selectedTextRange = word
      return true
    }
    func clearSelection() {
      selectedRange = nsRange(0, 0)
      if isFirstResponder { resignFirstResponder() }
    }
    override func copy(_ sender: Any?) { Pasteboard.copy(copiedText) }
    @discardableResult override func resignFirstResponder() -> Bool {
      let didResign = super.resignFirstResponder()
      if didResign { resigned?() }
      return didResign
    }
  }
  extension UIMenu {
    static func insertingInline(_ own: [UIMenuElement], into suggested: [UIMenuElement]) -> UIMenu? {
      guard !own.isEmpty else { return nil }
      return UIMenu(children: Array(suggested.prefix(1)) + [UIMenu(options: .displayInline, children: own)] + suggested.dropFirst())
    }
  }
  extension UIView {
    /// Presents `controller` over the front-most controller of this view's window.
    @discardableResult
    public func presentFromFront(_ controller: UIViewController, animated: Bool = true) -> Bool {
      var front = window?.rootViewController
      while let presented = front?.presentedViewController, !presented.isBeingDismissed { front = presented }
      guard let front, front.presentedViewController == nil, !front.isBeingDismissed,
        !front.isBeingPresented
      else { return false }
      if let pop = controller.popoverPresentationController {
        if isDescendant(of: front.view) {
          (pop.sourceView, pop.sourceRect) = (self, bounds)
        } else {
          (pop.sourceView, pop.sourceRect) = (
            front.view, CGRect(x: front.view.bounds.midX, y: front.view.bounds.midY, width: 1, height: 1))
        }
      }
      front.present(controller, animated: animated)
      return controller.presentingViewController != nil
    }
    func presentTextExport(_ item: TextExport) { presentExport { try Export(item) } }
    func presentImageExport(_ document: ChatImageExport) { presentExport { try Export(data: document.data, filename: document.filename) } }
    /// Exports a file using this view's scene document picker.
    public func exportDocument(_ data: Data, filename: String) throws {
      guard window?.rootViewController != nil else { throw CocoaError(.fileWriteUnknown) }
      presentFromFront(try Export(data: data, filename: filename).picker())
    }
    private func presentExport(_ prepare: () throws -> Export) {
      guard window?.rootViewController != nil else { return }
      do { presentFromFront(try prepare().picker()) } catch {
        let alert = UIAlertController(title: "Could Not Save", message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .cancel))
        presentFromFront(alert)
      }
    }
  }
  final class MessageTextExportFile: NSObject, UIDocumentPickerDelegate {
    private static let pending = NSMapTable<UIDocumentPickerViewController, Export>.weakToStrongObjects()
    let url: URL
    convenience init(_ export: TextExport) throws { try self.init(data: Data(export.text.utf8), filename: export.name) }
    init(data: Data, filename: String) throws {
      guard !filename.isEmpty, ![".", ".."].contains(filename), !filename.contains("/"), !filename.contains("\0") else { throw CocoaError(.fileWriteInvalidFileName) }
      let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      url = dir.appendingPathComponent(filename)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      do { try data.write(to: url) } catch {
        try? FileManager.default.removeItem(at: dir)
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
    func documentPicker(_ ctrl: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { finish(ctrl) }
    func documentPickerWasCancelled(_ ctrl: UIDocumentPickerViewController) { finish(ctrl) }
    private func finish(_ ctrl: UIDocumentPickerViewController) {
      try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
      Self.pending.removeObject(forKey: ctrl)
    }
  }
#endif
