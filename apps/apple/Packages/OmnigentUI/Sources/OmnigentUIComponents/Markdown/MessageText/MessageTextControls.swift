import Foundation
import OmnigentPlatform

#if os(macOS)
  public import AppKit
  public import UniformTypeIdentifiers
  extension NSScrollView {
    func legacyHorizontalBarHeight(overflows: Bool) -> CGFloat {
      scrollerStyle == .legacy && overflows
        ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
    }
  }
  class MarkdownSheetPanel: NSPanel {
    init(owner: NSWindow, maxW: CGFloat, maxH: CGFloat, minW: CGFloat, minH: CGFloat) {
      let size = owner.contentLayoutRect.size
      let rect = cgRect(0, 0, min(maxW, max(minW, size.width)), min(maxH, max(minH, size.height)))
      super.init(
        contentRect: rect, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
      (isReleasedWhenClosed, isRestorable) = (false, false)
    }
    @objc func closeSheet() { sheetParent?.endSheet(self) }
    override func cancelOperation(_ sender: Any?) { closeSheet() }
  }
  extension NSButton {
    func configureIcon(
      _ symbol: String?, label: String, id: String? = nil, tip: String? = nil,
      pointSize: CGFloat? = nil, tint: NSColor? = .secondaryLabelColor,
      accessibleCell: Bool = false, target: AnyObject? = nil, action: Selector? = nil
    ) {
      if accessibleCell { cell = MacPressButton.AccessibleCell() }
      (isBordered, title, imagePosition) = (false, "", .imageOnly)
      (contentTintColor, self.target, self.action) = (tint, target, action)
      if let symbol { image = pointSize.flatMap { .sym(symbol, $0) } ?? .sym(symbol) }
      if let tip { setToolTip(tip) }
      a11y(id: id, label: label)
    }
  }
  extension NSAppearance {
    static func aqua(dark: Bool) -> NSAppearance? { NSAppearance(named: dark ? .darkAqua : .aqua) }
  }
#else
  import UIKit
  import UniformTypeIdentifiers
  typealias MessageTextCodeControls = MessageCodeHeaderView
  typealias MessageTextTableControls = MessageTableControlsView
  extension UITextView {
    func configureReadOnly(scrollable: Bool = false, inset: UIEdgeInsets = .zero) {
      (isScrollEnabled, isEditable, isSelectable) = (scrollable, false, true)
      (backgroundColor, textContainerInset) = (.clear, inset)
      (textContainer.lineFragmentPadding, contentInsetAdjustmentBehavior) = (0, .never)
    }
  }
#endif
private typealias Control = MarkdownTableControl
private typealias TableEnv = TranscriptTableEnvironment

extension NativeView {
  func exportText(_ text: String, name: String, type: UTType? = nil) {
    #if os(macOS)
      MessageTextExport.save(text, name: name, type: type, from: self)
    #else
      presentTextExport(TextExport(text: text, name: name, type: type ?? .plainText))
    #endif
  }
  func placeHeaderBar(
    width fullW: CGFloat, top: CGFloat, trailing: [(NativeView, CGFloat)], label: NativeLabel?,
    labelY: CGFloat, labelHeight: CGFloat, rtl: Bool
  ) {
    let (pad, target) = (Gap.medium, Theme.Control.target)
    var edge = fullW - pad
    for (view, wid) in trailing {
      view.place(x: rtl ? fullW - edge : edge - wid, y: top, width: wid, height: target)
      edge -= wid + Gap.small
    }
    guard let label else { return }
    let labelW = max(0, edge - pad)
    label.place(x: rtl ? fullW - pad - labelW : pad, y: labelY, width: labelW, height: labelHeight)
  }
}
final class MessageCodeHeaderView: NativeLayoutView {
  private(set) var code: String
  private var language: String?
  private let reset = TranscriptCopyReset()
  let languageLabel: NativeLabel?
  var wrapChanged: ((Bool) -> Void)?
  #if os(macOS)
    let (wrapButton, downloadButton) = (NSButton(), NSButton())
    let copyButton: MessageHoverButton
    private let (labelFont, palette): (NSFont, MTPalette)
    var rightToLeft = false {
      didSet {
        guard oldValue != rightToLeft else { return }
        languageLabel?.alignRTL(rightToLeft)
        requestLayout()
      }
    }
    var wrapsLines: Bool {
      get { wrapButton.state == .on }
      set {
        wrapButton.state = newValue ? .on : .off
        wrapButton.toolTip = newValue ? "Scroll long lines" : "Wrap long lines"
      }
    }
    init(language: String?, code: String, palette: MTPalette, showsLanguage: Bool = false) {
      (self.code, self.language) = (code, language)
      (self.palette, labelFont) = (palette, palette.sectionFont)
      languageLabel = Self.makeLanguageLabel(language, shows: showsLanguage)
      copyButton = MessageHoverButton(highlight: palette.hover)
      super.init(frame: .zero)
      let (size, tint) = (palette.style.ramp.body, palette.secondary)
      wrapButton.configureIcon(
        "text.word.spacing", label: "Wrap code lines", pointSize: size, tint: tint, target: self,
        action: #selector(toggleWrap))
      wrapButton.setButtonType(.pushOnPushOff)
      downloadButton.configureIcon(
        "arrow.down.circle", label: "Download code", id: "markdown.code.download",
        tip: "Download code", pointSize: size, tint: tint, target: self, action: #selector(download)
      )
      copyButton.configureIcon(
        nil, label: "Copy code", tip: "Copy code", tint: tint, target: self,
        action: #selector(copyCode))
      (copyButton.imagePosition, copyButton.imageHugsTitle) = (.imageLeading, true)
      (copyButton.font, wrapsLines) = (labelFont, true)
      languageLabel?.font = labelFont
      languageLabel?.textColor = tint
      mountControls()
      showCopied(false)
    }
    private var copyWidth: CGFloat {
      (copyButton.image?.size.width ?? 0) + Gap.extraSmall + copyButton.attributedTitle.size().width
    }
    var preferredWidth: CGFloat {
      2 * Gap.medium + 5 * Gap.small + 2 * Theme.Control.target
        + (languageLabel?.intrinsicContentSize.width ?? 0) + max(Theme.Control.target, copyWidth)
    }
    @objc private func toggleWrap() {
      wrapButton.toolTip = wrapsLines ? "Scroll long lines" : "Wrap long lines"
      wrapChanged?(wrapsLines)
    }
  #else
    let (wrapButton, downloadButton) = (UIButton(type: .system), UIButton(type: .system))
    let copyButton = UIButton(type: .system)
    private var copied = false
    var wrapsLines: Bool {
      get { wrapButton.isSelected }
      set {
        wrapButton.isSelected = newValue
        wrapButton.configureAccessibility(value: newValue ? "On" : "Off", selected: newValue)
      }
    }
    init(
      code: String, language: String?, palette: MTPalette, showsLanguage: Bool = false,
      unwrap: @escaping @MainActor () -> Void
    ) {
      (self.code, self.language, wrapChanged) = (code, language, { _ in unwrap() })
      languageLabel = Self.makeLanguageLabel(language, shows: showsLanguage)
      super.init(frame: .zero)
      hitTestBehavior = .passThroughBackground
      wrapButton.a11y(id: "markdown.code.wrap", label: "Wrap code lines")
      downloadButton.a11y(id: "markdown.code.download", label: "Download code")
      for (btn, act) in [
        (wrapButton, #selector(toggleWrap)), (downloadButton, #selector(download)),
        (copyButton, #selector(copyCode)),
      ] { btn.addTarget(self, action: act, for: .primaryActionTriggered) }
      wrapsLines = true
      mountControls()
      apply(palette)
    }
    @objc private func toggleWrap() { wrapChanged?(!wrapsLines) }
    func apply(_ palette: MTPalette) {
      let size = palette.style.ramp.body
      let sym = UIImage.SymbolConfiguration(pointSize: size)
      for (btn, name) in [(wrapButton, "text.word.spacing"), (downloadButton, "arrow.down.circle")]
      {
        btn.setImage(UIImage(systemName: name, withConfiguration: sym), for: .normal)
      }
      var copy = UIButton.Configuration.plain()
      (copy.imagePadding, copy.contentInsets, copy.preferredSymbolConfigurationForImage) = (
        Gap.extraSmall, .zero, sym
      )
      copy.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
        var attrs = $0
        attrs.uiKit.font = .systemFont(ofSize: size)
        return attrs
      }
      copyButton.configuration = copy
      for btn in [wrapButton, downloadButton, copyButton] { btn.tintColor = palette.secondary }
      if let lbl = languageLabel {
        (lbl.font, lbl.textColor, backgroundColor) = (
          palette.sectionFont, palette.secondary, palette.hover
        )
      }
      showCopied(copied)
    }
  #endif
  private static func makeLanguageLabel(_ language: String?, shows: Bool) -> NativeLabel? {
    shows ? NativeLabel(CodeLanguageName.label(for: language), secondary: true, lines: 1) : nil
  }
  private func mountControls() {
    if let languageLabel { addSubview(languageLabel) }
    addSubviews([wrapButton, downloadButton, copyButton])
  }
  override func arrange(in rect: CGRect) {
    let target = Theme.Control.target
    #if os(macOS)
      if let lbl = languageLabel {
        let room = rect.width - 2 * Gap.medium - 2 * target - 3 * Gap.small
        let pos: NSControl.ImagePosition =
          room < lbl.intrinsicContentSize.width + copyWidth ? .imageOnly : .imageLeading
        if copyButton.imagePosition != pos { copyButton.imagePosition = pos }
      }
      let copyW = max(target, copyButton.imagePosition != .imageOnly ? copyWidth : 0)
      let (top, rtl) = (((rect.height - target) / 2).rounded(), rightToLeft)
      let labelY = palette.codeHeaderBaseline - (languageLabel?.firstBaselineOffsetFromTop ?? 0)
      let labelH = languageLabel?.intrinsicContentSize.height ?? 0
    #else
      let copyW = max(target, copyButton.intrinsicContentSize.width.rounded(.up))
      let (top, rtl, labelY, labelH) = (
        Gap.extraSmall, isLayoutRightToLeft, CGFloat(0), rect.height
      )
    #endif
    placeHeaderBar(
      width: bounds.maxX, top: top,
      trailing: [(copyButton, copyW), (downloadButton, target), (wrapButton, target)],
      label: languageLabel, labelY: labelY, labelHeight: labelH, rtl: rtl)
  }
  private func showCopied(_ copied: Bool) {
    let (title, icon) = (copied ? "Copied" : "Copy code", copied ? "checkmark" : "doc.on.doc")
    #if os(macOS)
      (copyButton.title, copyButton.image) = (title, .sym(icon, labelFont.pointSize, .medium))
      copyButton.setAccessibilityLabel(title)
    #else
      (self.copied, copyButton.accessibilityLabel) = (copied, title)
      (copyButton.configuration?.title, copyButton.configuration?.image) = (title, .sym(icon))
    #endif
    requestLayout()
  }
  func setContent(code: String, language: String?) {
    guard self.code != code || self.language != language else { return }
    (self.code, self.language) = (code, language)
    languageLabel?.value = CodeLanguageName.label(for: language)
    reset.cancel()
    showCopied(false)
  }
  @objc private func download() {
    exportText(code, name: "snippet.\(CodeFileExtension.for(language))")
  }
  @objc func copyCode() {
    Pasteboard.copy(code)
    showCopied(true)
    reset.schedule { [weak self] in self?.showCopied(false) }
  }
}
final class MessageTableControlsView: NativeLayoutView {
  var table: MDTable?
  var onExpand: (() -> Void)?
  var direction: InterfaceDirection? { didSet { if oldValue != direction { requestLayout() } } }
  var showsExpand = true { didSet { if showsExpand != oldValue { updateExpandVisibility() } } }
  private let environment: TableEnv?
  static func barSize(showsExpand: Bool) -> CGSize {
    let rect = (showsExpand ? Control.expand : .download).frame(in: .zero, rightToLeft: false)
    return cgSize(rect.maxX, rect.height)
  }
  static func make(for table: MDTable, in ctx: TabCtx, showsExpand: Bool) -> Self {
    #if os(macOS)
      let view = Self(environment: nil)
    #else
      let view = Self(
        table: table, environment: nil, size: ctx.typeRamp.body, tint: .secondaryLabel)
    #endif
    view.configure(table: table, in: ctx, showsExpand: showsExpand)
    return view
  }
  func configure(table: MDTable, in ctx: TabCtx, showsExpand: Bool) {
    (self.table, direction, self.showsExpand) = (table, ctx.layoutDirection, showsExpand)
    #if os(macOS)
      onExpand = { [weak self] in _ = self?.presentNativeTable(in: ctx) }
    #else
      onExpand = { [weak self] in if self?.window != nil { self?.presentTable(in: ctx) } }
      updateSymbols(size: ctx.typeRamp.body, tint: .secondaryLabel)
    #endif
  }
  #if os(macOS)
    private var stamp: MTStamp?
    init(environment: TranscriptTableEnvironment?, stamp: MTStamp? = nil) {
      (self.environment, self.stamp) = (environment, stamp)
      super.init(frame: .zero)
      if stamp == nil { mountButtons() }
    }
    convenience init(table: MDTable, palette: MTPalette) {
      let (style, env) = (palette.style, TableEnv())
      var ctx = TabCtx()
      (ctx.typeRamp, ctx.colorScheme) = (style.ramp, style.isDark ? .dark : .light)
      env.values = ctx
      self.init(environment: env)
      (self.table, appearance) = (table, .aqua(dark: style.isDark))
    }
    private func updateExpandVisibility() { subviews.last?.isHidden = !showsExpand }
    func updateStamp(_ image: MTStamp?) {
      guard stamp != nil else { return }
      if image == nil {
        mountButtons()
      } else if stamp?.image !== image?.image {
        (stamp, needsDisplay) = (image, true)
      }
    }
    func mountButtons() {
      guard subviews.isEmpty else { return }
      stamp = nil
      for ctrl in Control.allCases {
        let btn: NSButton
        if ctrl == .expand {
          btn = NSButton()
          btn.configureIcon(
            ctrl.systemImage, label: ctrl.label, id: ctrl.identifier, tip: ctrl.label, target: self,
            action: #selector(openTable))
          btn.isHidden = !showsExpand
        } else {
          let popup = NSPopUpButton(frame: .zero, pullsDown: true)
          (popup.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
          popup.addItem(withTitle: "")
          for act in ctrl.actions {
            popup.menu?.addItem(
              withTitle: act.rawValue, action: #selector(performItem(_:)), keyEquivalent: ""
            ).target = self
          }
          popup.configureIcon(nil, label: ctrl.label, id: ctrl.identifier, tip: ctrl.label)
          popup.item(at: 0)?.image = .sym(ctrl.systemImage)
          popup.synchronizeTitleAndSelectedItem()
          btn = popup
        }
        addSubview(btn)
      }
      (needsLayout, needsDisplay) = (true, true)
    }
    override func draw(_ dirtyRect: NSRect) {
      if let stamp, let ctx = NSGraphicsContext.current?.cgContext {
        MTRaster.drawImage(stamp.image, in: stamp.frame(in: bounds), context: ctx)
      }
    }
    override func mouseDown(with event: NSEvent) {
      if stamp != nil {
        mountButtons()
        layoutSubtreeIfNeeded()
        let pos = convert(event.locationInWindow, from: nil)
        if let btn = subviews.first(where: { !$0.isHidden && $0.frame.contains(pos) }) {
          btn.mouseDown(with: event)
          return
        }
      }
      super.mouseDown(with: event)
    }
    override func arrange(in rect: CGRect) {
      let rtl = direction.map { $0 == .rightToLeft } ?? isLayoutRightToLeft
      for (ctrl, btn) in zip(Control.allCases, subviews) {
        btn.place(in: ctrl.frame(in: rect, rightToLeft: rtl))
      }
    }
    @objc private func performItem(_ item: NSMenuItem) {
      guard let table, let act = MarkdownTableAction(rawValue: item.title) else { return }
      act.run(on: table) { exportText($0.text, name: $0.name, type: $0.type) }
    }
    func presentNativeTable(in values: TabCtx?) -> Bool {
      guard let parent = unsafe window, let table else { return false }
      parent.beginSheet(
        MacExpandedMarkdownTable(table: table, values: values ?? TabCtx(view: self), owner: parent))
      return true
    }
  #else
    private var (symbolSize, symbolColor) = (nil as CGFloat?, nil as UIColor?)
    private var overflow: UIScrollView?
    private(set) var buttons: [Control: UIButton] = [:]
    init(table: MDTable, environment: TranscriptTableEnvironment?, size: CGFloat, tint: UIColor) {
      (self.table, self.environment) = (table, environment)
      super.init(frame: .zero)
      hitTestBehavior = .passThroughBackground
      for ctrl in Control.allCases {
        let btn = UIButton(type: .system)
        btn.a11y(id: ctrl.identifier, label: ctrl.label)
        btn.setToolTip(ctrl.label)
        if ctrl == .expand {
          btn.addAction(.init { [weak self] _ in self?.openTable() }, for: .primaryActionTriggered)
        } else {
          btn.menu = UIMenu(
            children: ctrl.actions.map { act in
              UIAction(title: act.rawValue) { [weak self] _ in
                if let self, let table = self.table {
                  act.run(on: table) { self.presentTextExport($0) }
                }
              }
            })
          btn.showsMenuAsPrimaryAction = true
        }
        buttons[ctrl] = btn
        addSubview(btn)
      }
      setReadingOrder()
      updateSymbols(size: size, tint: tint)
    }
    convenience init(table: MDTable, environment: TableEnv, palette: MTPalette) {
      self.init(
        table: table, environment: environment, size: palette.style.ramp.body,
        tint: palette.secondary)
    }
    private func updateExpandVisibility() {
      buttons[.expand]?.isHidden = !showsExpand
      setReadingOrder()
      requestLayout()
    }
    func updateSymbols(size: CGFloat, tint: UIColor) {
      guard size != symbolSize || symbolColor != tint else { return }
      (symbolSize, symbolColor) = (size, tint)
      let sym = UIImage.SymbolConfiguration(pointSize: size)
      for (ctrl, btn) in buttons {
        btn.setImage(UIImage(systemName: ctrl.systemImage, withConfiguration: sym), for: .normal)
        btn.tintColor = tint
      }
    }
    private func setReadingOrder() {
      accessibilityElements =
        Control.allCases.compactMap { buttons[$0] }.filter { !$0.isHidden } as [UIButton]
    }
    override func arrange(in rect: CGRect) {
      guard rect.width > 0 else { return }
      let rtl =
        (direction ?? environment?.values?.layoutDirection).map { $0 == .rightToLeft }
        ?? isLayoutRightToLeft
      let barW = max(rect.width, Self.barSize(showsExpand: showsExpand).width)
      let (canvas, views) = (cgRect(0, 0, barW, rect.height), Array(buttons.values))
      if barW > rect.width {
        let scroll: UIScrollView
        if let cur = overflow {
          scroll = cur
        } else {
          let made = UIScrollView().tabWith {
            ($0.contentInsetAdjustmentBehavior, $0.delaysContentTouches) = (.never, false)
            ($0.showsHorizontalScrollIndicator, $0.showsVerticalScrollIndicator) = (false, false)
            $0.addSubviews(views)
          }
          overflow = made
          addSubview(made)
          scroll = made
        }
        let pinned =
          rtl && scroll.contentOffset.x >= scroll.contentSize.width - scroll.bounds.width - 0.5
        (scroll.frame, scroll.contentSize) = (rect, canvas.size)
        if pinned { scroll.contentOffset.x = barW - rect.width }
      } else if let old = overflow {
        overflow = nil
        addSubviews(views)
        old.removeFromSuperview()
      }
      for (ctrl, btn) in buttons { btn.place(in: ctrl.frame(in: canvas, rightToLeft: rtl)) }
    }
    func presentTable(in ctx: TabCtx?) {
      guard let table else { return }
      let nav = UINavigationController(
        rootViewController: ExpandedTableController(table: table, context: ctx ?? .init(view: self))
      )
      nav.modalPresentationStyle = .fullScreen
      presentFromFront(nav)
    }
  #endif
  @objc private func openTable() {
    if let onExpand {
      onExpand()
      return
    }
    #if os(macOS)
      _ = presentNativeTable(in: environment?.values)
    #else
      presentTable(in: environment?.values)
    #endif
  }
}
#if os(macOS)
  @MainActor protocol MessageTextKeyScrolling: AnyObject {
    func scrollsForKey(_ event: NSEvent) -> Bool
  }
  final class MessageTextKitView: NSTextView {
    var (fileMenu, linkAt) = (nil as ((CGPoint) -> NSMenu?)?, nil as ((CGPoint) -> URL?)?)
    var resigned: (() -> Void)?
    private(set) var dragSelection: TranscriptDragSelection?
    private weak var trackingSelection: TranscriptDragSelection?
    private var pointerArea: NSTrackingArea?
    private(set) lazy var turns: LinkHandTurns = LinkHandTurns { [weak self] in
      if let self, let loc = unsafe turns.restingLocation(in: window) { pointerMoved(to: loc) }
    }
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
    private static func isStringType(_ type: NSPasteboard.PasteboardType) -> Bool {
      type == .string || type.rawValue == "NSStringPboardType"
    }
    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
      super.writablePasteboardTypes.filter(Self.isStringType)
    }
    func copiedText(in range: NSRange) -> String {
      textContentStorage?.attributedString?.messageCopyText(in: range) ?? ""
    }
    var copiedSelection: String { selectedRanges.map { copiedText(in: $0.rangeValue) }.nlJoined }
    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType])
      -> Bool
    {
      let (plain, cross) = (types.filter(Self.isStringType), dragSelection?.text)
      guard !plain.isEmpty, selectedRange().length > 0 || cross?.isEmpty == false else {
        return false
      }
      pboard.declareTypes(plain, owner: nil)
      let text = cross?.nilIfEmpty ?? copiedSelection
      return plain.allSatisfy { pboard.setString(text, forType: $0) }
    }
    override func resignFirstResponder() -> Bool {
      let didResign = super.resignFirstResponder()
      if didResign {
        let sel = selectedRange()
        if sel.length > 0 { setSelectedRange(nsRange(sel.location, 0)) }
        endDragSelection()
        resigned?()
      }
      return didResign
    }
    override func menu(for event: NSEvent) -> NSMenu? {
      fileMenu?(convert(event.locationInWindow, from: nil))
        ?? (selectedRange().length > 0 ? super.menu(for: event) : nil)
    }
    override func rightMouseDown(with event: NSEvent) {
      if let menu = fileMenu?(convert(event.locationInWindow, from: nil)) {
        NSMenu.popUpContextMenu(menu, with: event, for: self)
        return
      }
      if selectedRange().length > 0 {
        super.rightMouseDown(with: event)
      } else {
        unsafe nextResponder?.rightMouseDown(with: event)
      }
    }
    override func keyDown(with event: NSEvent) {
      if !(event.modifierFlags.contains(.command) && event.charactersIgnoringModifiers == "c") {
        endDragSelection()
      }
      if !isEditable, let root = unsafe superview,
        let hit = sequence(first: root, next: { unsafe $0.superview }).first(where: {
          $0 is any MessageTextKeyScrolling
        }) as? any MessageTextKeyScrolling, hit.scrollsForKey(event)
      {
        return
      }
      super.keyDown(with: event)
    }
    override func mouseDown(with event: NSEvent) {
      if let win = unsafe window, win.firstResponder !== self { win.makeFirstResponder(self) }
      endDragSelection()
      let drag = TranscriptDragSelection(origin: self, event: event)
      (dragSelection, trackingSelection) = (drag, drag)
      super.mouseDown(with: event)
      if let rel = NSApp.currentEvent, rel.type == .leftMouseUp, rel.timestamp >= event.timestamp,
        let drag
      {
        drag.finish(with: rel, originalSelection: dragSelection === drag)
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
      let prev = pointerArea
      pointerArea = nil
      if let prev { removeTrackingArea(prev) }
      let area = NSTrackingArea(
        rect: .zero,
        options: [
          .mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect,
        ],
        owner: self)
      pointerArea = area
      addTrackingArea(area)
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
      guard isOverLink(event.locationInWindow) else {
        super.cursorUpdate(with: event)
        return
      }
      isOverLinkNow = true
      NSCursor.pointingHand.set()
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
    private func pointerMoved(to loc: NSPoint) {
      if isOverLink(loc) {
        isOverLinkNow = true
        if NSCursor.current != NSCursor.pointingHand { NSCursor.pointingHand.set() }
      } else if isOverLinkNow {
        isOverLinkNow = false
        (isOwnText(at: loc) ? NSCursor.iBeam : NSCursor.arrow).set()
      }
    }
    func isOverLink(_ loc: NSPoint) -> Bool {
      linkAt?(convert(loc, from: nil)) != nil && isOwnText(at: loc)
    }
    private func isOwnText(at loc: NSPoint) -> Bool {
      guard let content = unsafe window?.contentView else { return false }
      let hit = unsafe content.hitTest(content.superview?.convert(loc, from: nil) ?? loc)
      return hit.map { $0 === self || $0.isDescendant(of: self) } ?? false
    }
    func configureForMessage(palette: MTPalette) {
      (isEditable, isSelectable, isRichText, importsGraphics) = (false, true, true, false)
      (drawsBackground, textContainerInset, usesFindBar, usesFindPanel) = (
        false, .zero, false, false
      )
      (isVerticallyResizable, isHorizontallyResizable, isIncrementalSearchingEnabled) = (
        false, false, false
      )
      (displaysLinkToolTips, enabledTextCheckingTypes) = (false, 0)
      linkTextAttributes = [
        .foregroundColor: palette.link, .underlineStyle: singleUnderline,
        .cursor: NSCursor.pointingHand,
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
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
      super.viewWillMove(toWindow: newWindow)
      if newWindow == nil { isHovered = false }
    }
    override func draw(_ dirtyRect: NSRect) {
      if isHovered, isEnabled { bounds.fillRounded(radius: Theme.Radius.small, color: highlight) }
      super.draw(dirtyRect)
    }
  }
  /// Saves text or data via `NSSavePanel` and reports write failures.
  @MainActor public enum MessageTextExport {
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
      let win = unsafe view.window
      let finish: (NSApplication.ModalResponse) -> Void = { resp in
        guard resp == .OK, allowsWrite?() != false, let url = panel.url else { return }
        do {
          try data.write(to: url, options: .atomic)
          finished?(.success(url))
        } catch {
          if let finished {
            finished(.failure(error))
            return
          }
          let alert = NSAlert()
          (alert.messageText, alert.informativeText) = (
            "Could Not Save", error.localizedDescription
          )
          alert.addButton(withTitle: "OK")
          if let win { alert.beginSheetModal(for: win) } else { alert.runModal() }
        }
      }
      if let win {
        panel.beginSheetModal(for: win, completionHandler: finish)
      } else {
        panel.begin(completionHandler: finish)
      }
    }
  }
  @MainActor enum MessageTextChromeStamps {
    static let isEnabled =
      UserDefaults.standard.string(forKey: "omnigent:message-text-chrome") != "views"
    struct Stamps { var code, table: MTStamp? }
    private static var made: [KeyPair<MTStyle, CGFloat>: Stamps] = [:]
    static func stamps(for palette: MTPalette, scale: CGFloat) -> Stamps {
      guard isEnabled, scale > 0 else { return Stamps() }
      let key = KeyPair(first: palette.style, second: scale)
      if let kept = made[key] { return kept }
      let dark = palette.style.isDark
      let codeView = CodeHdr(language: nil, code: "", palette: palette)
      let tableView = TableCtrls(
        table: MDTable(header: [], rows: [], alignments: []), palette: palette)
      let stamps = Stamps(
        code: stamp(
          codeView, size: cgSize(240, MTMetrics.codeHeaderHeight), scale: scale, isDark: dark,
          isTrailing: true),
        table: stamp(
          tableView, size: cgSize(MTMetrics.tableButtonWidth, MTMetrics.tableControlsHeight),
          scale: scale, isDark: dark, isTrailing: false))
      if made.count >= 8 { made.removeAll() }
      made[key] = stamps
      return stamps
    }
    static func stamp(
      _ view: NSView, size: CGSize, scale: CGFloat, isDark: Bool, isTrailing: Bool
    ) -> MTStamp? {
      let win = NSWindow(
        contentRect: zeroRect(size), styleMask: [.borderless], backing: .buffered, defer: true)
      (win.isReleasedWhenClosed, win.appearance) = (false, .aqua(dark: isDark))
      let host = NSTableCellView(frame: zeroRect(size))
      (win.contentView, view.frame) = (host, host.bounds)
      host.addSubview(view)
      host.layoutSubtreeIfNeeded()
      defer { win.contentView = nil }
      guard
        let rep = unsafe NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: Int((size.width * scale).rounded(.up)),
          pixelsHigh: Int((size.height * scale).rounded(.up)), bitsPerSample: 8, samplesPerPixel: 4,
          hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
          bitsPerPixel: 0)
      else { return nil }
      rep.size = size
      view.cacheDisplay(in: view.bounds, to: rep)
      guard let data = unsafe rep.bitmapData,
        (0..<rep.pixelsWide * rep.pixelsHigh).contains(where: { unsafe data[$0 * 4 + 3] > 0 }),
        let image = rep.cgImage
      else { return nil }
      return MTStamp(image: image, size: size, isTrailing: isTrailing)
    }
  }
#endif
