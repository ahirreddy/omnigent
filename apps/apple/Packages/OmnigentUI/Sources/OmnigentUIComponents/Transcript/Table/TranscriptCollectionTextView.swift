#if os(iOS)
  import Observation
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  /// Selectable chat text on touch. Live prose keeps its TextKit editor; settled runs use cached drawings.
  final class TranscriptCollectionTextView: UIView, TranscriptCollectionRowView {
    let style: TranscriptCollectionTextStyle
    private(set) var shown: TranscriptTableShown?
    private(set) var kind: TranscriptTableCellKind?
    private(set) var message: TranscriptTableTextMessage?
    private(set) var document: MessageTextDocument?
    private(set) var runView: MessageTextRunView?
    private(set) var prose: TranscriptCollectionLiveProse?
    private(set) var figures: TranscriptCollectionFigures?
    var messageStatus: TranscriptCollectionMessageStatus?
    var actionFooter: TranscriptCollectionAnswerFooter?
    var fileCards: TranscriptCollectionFileCards?
    var promptButton: UIButton?
    var mentionChips: TranscriptCollectionMentionChips?
    var avatarView: TranscriptCollectionAvatar?
    let bubbleView = UIView()
    var workedLabel: UILabel?
    private(set) var frames: TranscriptCollectionTextFrames?
    /// Told when the row's height changed by itself: its math typeset, a cited path found.
    var sizeChanged: ((TranscriptCollectionTextView) -> Void)?
    /// Told when the drawing at a new width took the place of the old one, at another height.
    var drawingLanded: ((TranscriptCollectionTextView) -> Void)?
    /// Report the row ID when a drawing needs to be replaced with a native block.
    var cannotDraw: ((String) -> Void)?
    /// Where row `id` is in the transcript, for drawing its run at a new width: the rows
    /// nearest the reader are drawn first.
    var redrawPosition: ((String) -> Double?)?
    /// The width the run is being drawn at off the main thread, while its drawing at the width
    /// it had stands in.
    var awaitedWidth: CGFloat?
    private var styleSerial = -1
    /// The row shown, to show again once its math is typeset or its links are found.
    private var shownRow: TranscriptTableRow?
    private var typesetting: Task<Void, Never>?
    /// Lists the folders of the workspace paths the shown message cites, while in a window.
    var linkCheck: Task<Void, Never>?
    /// Counts reads of the links' state; only the latest read's change shows the row again.
    var linkWatch = 0
    var flashView: UIView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?

    init(style: TranscriptCollectionTextStyle) {
      self.style = style
      super.init(frame: .zero)
      backgroundColor = .clear
      bubbleView.isHidden = true
      bubbleView.isUserInteractionEnabled = false
      bubbleView.layer.cornerRadius = Theme.Radius.bubble
      bubbleView.layer.cornerCurve = .continuous
      addSubview(bubbleView)
      addInteraction(UIContextMenuInteraction(delegate: self))
      isAccessibilityElement = false
      accessibilityContainerType = .semanticGroup
    }

    required init?(coder: NSCoder) { nil }

    var rowView: UIView { self }

    // MARK: Showing

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      figures?.prepareForMeasurement()
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      let isRestyle = next == shown && (styleSerial != style.serial || style.promptChanged(message))
      guard next != shown || isRestyle || runView?.isReleased == true else { return }
      // Shown again as it was: its drawing comes back from the cache, if it is there.
      if next == shown, !isRestyle, takeBitmapBack() { return }
      guard let message = style.message(for: row, version: version) else {
        releaseContent()
        return
      }
      let isNewRow = next.id != shown?.id || next.version != shown?.version
      let sameAnswer = shownRow?.id == row.id
      // When a new turn hides the action row the same document keeps its selection.
      if !sameAnswer { runView?.endSelecting() }
      shownRow = row
      let keepEditor =
        sameAnswer && prose != nil && message.supportsProseEditor
        && (self.message?.row.isStreaming == true
          || (prose?.textView.selectedRange.length ?? 0) > 0)
      if message.usesProseEditor || keepEditor {
        showProse(
          message, next: next, sameAnswer: sameAnswer, isRestyle: isRestyle)
        return
      }
      showDrawing(message, row: row, next: next, isNewRow: isNewRow, isRestyle: isRestyle)
    }

    /// Shows `document` drawn as `raster`: in the run view that shows it already, else a new
    /// one.
    func adopt(_ document: MessageTextDocument, raster: MessageTextRaster) {
      if let runView, document === self.document {
        if raster !== runView.raster { runView.show(raster) }
        return
      }
      runView?.endSelecting()
      runView?.removeFromSuperview()
      self.document = document
      let view = MessageTextRunView(run: document.run, raster: raster)
      view.chrome = document.chrome
      view.openURL = { [weak self] url in self?.openLink(url) }
      view.copyFileCitation = { [weak self] path in
        self?.style.environment.values?.copyFileCitation(path)
      }
      view.selectionActions = { [weak self] in self?.selectionMenu(for: $0, range: $1) ?? [] }
      view.accessibilityActions = { [weak self] in self?.messageAccessibilityActions() ?? [] }
      view.makeChrome = { [weak self, weak document] block in
        guard let self, let chrome = document?.chrome[block] else { return nil }
        return self.makeChrome(chrome)
      }
      view.refreshChrome()
      addSubview(view)
      runView = view
    }

    /// A block’s controls over the drawing: code actions or a table’s controls.
    private func makeChrome(_ chrome: MessageTextChrome) -> UIView? {
      switch chrome {
      case .code(let code, let language):
        guard let palette = style.palette else { return nil }
        return MessageTextCodeControls(
          code: code, language: language, palette: palette, unwrap: style.unwrapCode)
      case .table(let table):
        guard let palette = style.palette else { return nil }
        return MessageTextTableControls(
          table: table, environment: style.environment, palette: palette)
      }
    }

    /// Places the run, the bubble and the "Worked for" line where the frames say.
    func layOut(
      _ message: TranscriptTableTextMessage, document: MessageTextDocument,
      raster: MessageTextRaster, width: CGFloat
    ) {
      let drawn = style.runSize(
        raster.size, of: document, role: message.role, textWidth: raster.width)
      // A drawing standing in at a narrower width shrinks to fit until its own lands.
      let fit = min(1, style.textWidth(of: message, width: width) / max(1, raster.width))
      let size = CGSize(width: drawn.width * fit, height: drawn.height * fit)
      let figuresHeight = figures?.height ?? 0
      let fullSize = CGSize(width: size.width, height: size.height + figuresHeight)
      var frames = style.frames(of: message, runSize: fullSize, width: width)
      frames.run.size = size
      figures?.frame = CGRect(
        x: frames.run.minX, y: frames.run.maxY, width: style.metrics(width: width).columnWidth,
        height: figuresHeight)
      if let runView {
        // The run view is as wide as its drawing, so a selection lays the text out as drawn;
        // touches past a prompt's text pass to the bubble.
        let origin = frames.run.origin
        runView.transform = .identity
        runView.frame = CGRect(
          origin: origin, size: CGSize(width: raster.width, height: drawn.height))
        if fit < 1 {
          runView.transform = CGAffineTransform(scaleX: fit, y: fit)
          runView.center = CGPoint(
            x: origin.x + raster.width * fit / 2, y: origin.y + drawn.height * fit / 2)
        }
        runView.touchWidth = message.role == .user ? drawn.width : nil
      }
      placeBubble(message, frames: frames)
      placeMessageFooter(message, frames: &frames)
      self.frames = frames
      updateAccessibilityOrder()
      if flashingRowID != nil { flashView?.frame = flashFrame }
    }

    func idealHeight(at width: CGFloat) -> CGFloat { frames?.height ?? 0 }

    /// Shows the row again as if it were new: its math typeset or its links found since.
    func showAgain() {
      guard let shown, let row = shownRow else { return }
      let previous = frames?.height ?? 0
      self.shown = nil
      show(row, version: shown.version, width: shown.width)
      if self.shown != nil, abs(previous - (frames?.height ?? 0)) >= 0.5 { sizeChanged?(self) }
    }

    /// Lets go of what the row shows.
    func releaseContent() {
      typesetting?.cancel()
      typesetting = nil
      stopLinkCheck()
      endFlash()
      runView?.endSelecting()
      runView?.removeFromSuperview()
      runView = nil
      prose?.removeFromSuperview()
      prose = nil
      clearFigures()
      clearAvatar()
      clearMessageStrip()
      clearPromptButton()
      clearActionFooter()
      clearStatus()
      document = nil
      awaitedWidth = nil
      message = nil
      shown = nil
      shownRow = nil
      frames = nil
      bubbleView.isHidden = true
      workedLabel?.isHidden = true
    }

    /// Off screen, the drawing's bitmap goes; the rasters' cache keeps it under its budget.
    func didLeaveScreen() {
      runView?.releaseBitmap()
      figures?.trailingRun?.releaseBitmap()
      prose?.endSelecting()
      endFlash()
    }

    /// Takes the drawing's bitmap back from the rasters' cache.
    /// - Returns: Whether the run shows its drawing again.
    private func takeBitmapBack() -> Bool {
      guard let runView, let document, figures?.restoreBitmap() != false else { return false }
      return runView.restoreBitmap(document: document.serial)
    }

    /// Typesets `math` the shown message doesn't have yet, then shows it again with it; math
    /// KaTeX rejects keeps its Unicode form, as in the rich Markdown view.
    private func typeset(_ math: [String], ramp: TypeRamp, for shown: TranscriptTableShown) {
      typesetting?.cancel()
      typesetting = nil
      guard !math.isEmpty else { return }
      typesetting = Task { [weak self] in
        var typeset = false
        for tex in math {
          let request = TranscriptCollectionTextStyle.mathRequest(tex, ramp: ramp)
          do {
            let image = try await RichBlockRenderer.shared.render(request)
            MessageTextTypesetMath.shared.store(image, for: request)
            typeset = true
          } catch is CancellationError {
            return
          } catch {
            continue
          }
        }
        guard typeset, !Task.isCancelled, let self, self.shown == shown else { return }
        self.showAgain()
      }
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil { stopLinkCheck() } else { startLinkCheck() }
    }
  }

  extension TranscriptCollectionTextView {
    private func showDrawing(
      _ message: TranscriptTableTextMessage, row: TranscriptTableRow,
      next: TranscriptTableShown, isNewRow: Bool, isRestyle: Bool
    ) {
      self.message = message
      let width = next.width
      let textWidth = style.textWidth(of: message, width: width)
      prose?.removeFromSuperview()
      prose = nil
      clearPromptButton()
      guard let document = style.document(for: message, linked: linkedPaths(of: message)),
        style.canDraw(document, width: textWidth),
        let raster = drawing(
          of: document, width: textWidth, rowID: row.id, standsIn: !isNewRow && !isRestyle),
        raster.size.height * raster.scale <= TranscriptCollectionTextStyle.tallestDrawing
      else {
        style.keepHosted(row.id, version: next.version)
        releaseContent()
        cannotDraw?(row.id)
        return
      }
      let previous = frames?.height
      shown = next
      kind = .text(row.kind)
      styleSerial = style.serial
      if isNewRow { restartLinkCheck() }
      if let run = message.runs.first, let ramp = style.style?.ramp {
        let soFar = TranscriptCollectionTextStyle.typesetMath(run.inlineMath, ramp: ramp)
        typeset(run.inlineMath.filter { soFar[$0] == nil }, ramp: ramp, for: next)
      }
      showFigures(message, shown: next, width: textWidth)
      adopt(document, raster: raster)
      layOut(message, document: document, raster: raster, width: width)
      accessibilityIdentifier = "message-\(message.row.id)"
      accessibilityLabel = message.speaker
      runView?.accessibilityIdentifier =
        message.role == .answer ? "message-text-\(message.row.id)" : nil
      showFlash(style.environment.values?.transcriptFocus?.flashedRowID)
      if isRestyle, let previous, abs(previous - (frames?.height ?? 0)) >= 0.5 {
        sizeChanged?(self)
      }
    }

    private func clearFigures() {
      guard let figures else { return }
      accessibilityElements = nil
      figures.removeFromSuperview()
      self.figures = nil
    }

    private func showFigures(
      _ message: TranscriptTableTextMessage, shown: TranscriptTableShown, width: CGFloat
    ) {
      guard message.hasTrailingFigures else {
        clearFigures()
        return
      }
      let view = figures ?? TranscriptCollectionFigures(style: style)
      if figures == nil {
        figures = view
        addSubview(view)
        view.sizeChanged = { [weak self] in self?.figuresResized() }
      }
      view.show(message, version: shown.version, width: width)
    }

    private func figuresResized() {
      guard let message, let shown, let document, let raster = runView?.raster else { return }
      let previous = frames?.height
      layOut(message, document: document, raster: raster, width: shown.width)
      if previous != frames?.height { sizeChanged?(self) }
    }

    private func showProse(
      _ message: TranscriptTableTextMessage, next: TranscriptTableShown,
      sameAnswer: Bool, isRestyle: Bool
    ) {
      let document = style.document(for: message)
      guard document != nil || message.isPreparing else { return }
      let appends =
        sameAnswer && styleSerial == style.serial && message.row.isStreaming
        && self.message.map { $0.row.isStreaming && message.markdown.hasPrefix($0.markdown) }
          == true
      self.message = message
      let previous = frames?.height
      shown = next
      styleSerial = style.serial
      kind = .text(message.role == .user ? .userMessage : .answer)
      stopLinkCheck()
      runView?.endSelecting()
      runView?.removeFromSuperview()
      runView = nil
      awaitedWidth = nil
      bubbleView.isHidden = true
      workedLabel?.isHidden = true
      clearFigures()
      if message.role == .answer {
        clearAvatar()
        clearMentions()
        clearPromptButton()
        clearActionFooter()
      }
      let editor = prose ?? TranscriptCollectionLiveProse(owner: self)
      if prose == nil {
        addSubview(editor)
        prose = editor
      }
      self.document = document
      editor.show(
        message, document: document, width: style.textWidth(of: message, width: next.width),
        sameAnswer: sameAnswer, appends: appends)
      if message.role == .user {
        frames = placeLongPrompt(message, editor: editor, width: next.width)
      } else {
        let metrics = style.metrics(width: next.width)
        editor.frame.origin = CGPoint(x: metrics.columnX, y: 0)
        frames = TranscriptCollectionTextFrames(
          role: .answer, runSize: editor.bounds.size, metrics: metrics, workedHeight: nil)
      }
      accessibilityIdentifier = "message-\(message.row.id)"
      accessibilityLabel = message.speaker
      if flashingRowID != nil { flashView?.frame = flashFrame }
      showFlash(style.environment.values?.transcriptFocus?.flashedRowID)
      if isRestyle, let previous, abs(previous - (frames?.height ?? 0)) >= 0.5 {
        sizeChanged?(self)
      }
    }
  }

  // MARK: - Drawing

  extension TranscriptCollectionTextView {
    // MARK: Drawings at a new width

    /// `document`'s drawing `width` wide: the one kept or shown, else, for the run this view
    /// shows at another width (`standsIn`), its drawing there while the new one is drawn off
    /// the main thread, else one drawn now.
    func drawing(
      of document: MessageTextDocument, width: CGFloat, rowID: String, standsIn: Bool
    ) -> MessageTextRaster? {
      if let kept = style.keptRaster(for: document, width: width) {
        awaitedWidth = nil
        return kept
      }
      if document === self.document, let own = standInDrawing() {
        if abs(own.width - width) < 0.5 {
          awaitedWidth = nil
          return own
        }
        if standsIn,
          style.redraw(
            document, width: width, at: redrawPosition?(rowID) ?? 0,
            landed: { [weak self, serial = document.serial] raster in
              self?.redrawLanded(raster, serial: serial)
            })
        {
          awaitedWidth = width
          return own
        }
      }
      awaitedWidth = nil
      return style.raster(for: document, width: width)
    }

    /// The drawing the run view shows, or showed before it let its bitmap go, if the rasters'
    /// cache still has it.
    private func standInDrawing() -> MessageTextRaster? {
      guard let runView, let document else { return nil }
      guard runView.isReleased else { return runView.raster }
      let key = MessageTextRasterKey(
        document: document.serial, width: runView.raster.width, scale: runView.raster.scale)
      return MessageTextRasters.shared.raster(for: key)
    }

    /// The run's drawing at the width it waited for landed: it takes the old one's place, and
    /// the row's height follows it.
    private func redrawLanded(_ raster: MessageTextRaster, serial: UInt64) {
      guard let awaitedWidth, abs(raster.width - awaitedWidth) < 0.5, let document,
        document.serial == serial, let message, let shown
      else { return }
      self.awaitedWidth = nil
      guard raster.size.height * raster.scale <= TranscriptCollectionTextStyle.tallestDrawing
      else {
        style.keepHosted(shown.id, version: shown.version)
        releaseContent()
        cannotDraw?(shown.id)
        return
      }
      let previous = frames?.height ?? 0
      adopt(document, raster: raster)
      layOut(message, document: document, raster: raster, width: shown.width)
      if window == nil { runView?.releaseBitmap() }
      if abs(previous - (frames?.height ?? 0)) >= 0.5 { drawingLanded?(self) }
    }
  }

  // MARK: - Flash

  /// A native transcript row that can highlight a linked message.
  @MainActor
  protocol TranscriptCollectionFlashRow: TranscriptCollectionRowView where Self: UIView {
    var style: TranscriptCollectionTextStyle { get }
    var flashView: UIView? { get set }
    var flashingRowID: String? { get set }
    var flashFading: Task<Void, Never>? { get set }
    var flashFrame: CGRect { get }
  }

  extension TranscriptCollectionTextView: TranscriptCollectionFlashRow {
    /// A little larger than the message, as ``MessageFlash`` pads it.
    var flashFrame: CGRect {
      (frames?.content ?? .zero).insetBy(dx: -Theme.Spacing.small, dy: -Theme.Spacing.small)
    }
  }

  extension TranscriptCollectionFlashRow {
    // MARK: Flash

    /// How long a linked message's tint holds before it fades, and how long it fades for.
    static var flashHold: Duration { .seconds(0.6) }
    static var flashFade: TimeInterval { 0.9 }

    /// Tints the message while `flashedRowID` is the row shown, as ``MessageFlash`` does.
    func showFlash(_ flashedRowID: String?) {
      guard let id = shown?.id, flashedRowID == id else {
        endFlash()
        return
      }
      guard flashingRowID != id else { return }
      flashingRowID = id
      let view = flashView ?? makeFlashView()
      let isDark = style.environment.values?.colorScheme == .dark
      let warning = style.environment.values.map {
        ThemeColor.warning.resolve(in: $0)
      }
      view.backgroundColor = warning?.withAlphaComponent(isDark ? 0.24 : 0.16)
      view.frame = flashFrame
      view.alpha = 1
      view.isHidden = false
      flashFading?.cancel()
      flashFading = Task { [weak self] in
        do {
          try await Task.sleep(for: Theme.Timing.pause(Self.flashHold))
        } catch {
          return  // The flash ended, or another took over, with a fade of its own.
        }
        self?.fadeFlash()
      }
    }

    func endFlash() {
      flashFading?.cancel()
      flashFading = nil
      flashingRowID = nil
      flashView?.isHidden = true
    }

    func fadeFlash() {
      guard let view = flashView else { return }
      let reduceMotion = style.environment.values?.accessibilityReduceMotion ?? false
      guard Theme.Motion.isEnabled, !reduceMotion else {
        view.alpha = 0
        return
      }
      UIView.animate(withDuration: Self.flashFade, delay: 0, options: .curveEaseOut) {
        view.alpha = 0
      }
    }

    func makeFlashView() -> UIView {
      let view = UIView()
      view.isUserInteractionEnabled = false
      view.isAccessibilityElement = false
      view.layer.cornerRadius = Theme.Radius.medium
      view.layer.cornerCurve = .continuous
      insertSubview(view, at: 0)
      flashView = view
      return view
    }
  }

  // MARK: - Links

  /// Resolve workspace paths from folder listings for a text row.
  extension TranscriptCollectionMessageActions {
    // MARK: Links

    /// Open workspace files in the session and forward other links to the transcript.
    func openLink(_ url: URL) {
      style.environment.openLink(url)
    }
  }

  extension TranscriptTableEnvironment {
    func openLink(_ url: URL) {
      guard let values else { return }
      let action =
        values.workspaceFileLinks?.openURLAction(fallback: values.openURL) ?? values.openURL
      action(url)
    }
  }

  extension TranscriptCollectionTextView {
    /// The URLs of the paths `message` cites, in order; empty while none is known to exist,
    /// so the text is the one built ahead. Reading the listings here shows the row again once
    /// one changes.
    func linkedPaths(of message: TranscriptTableTextMessage) -> [URL?] {
      let cited = message.split.cited
      guard let links = style.environment.values?.workspaceFileLinks, !cited.isEmpty else {
        return []
      }
      linkWatch += 1
      let watch = linkWatch
      let scope = links.scope
      let linked = withObservationTracking {
        cited.map { links.link(for: $0) }
      } onChange: { [weak self, weak links] in
        MainRunLoop.perform {
          MainActor.assumeIsolated { self?.linksChanged(watch, recheck: links?.scope != scope) }
        }
      }
      return linked.contains { $0 != nil } ? linked : []
    }

    func linksChanged(_ watch: Int, recheck: Bool) {
      guard watch == linkWatch else { return }
      if recheck { restartLinkCheck() }
      showAgain()
    }

    func restartLinkCheck() {
      stopLinkCheck()
      startLinkCheck()
    }

    func stopLinkCheck() {
      linkCheck?.cancel()
      linkCheck = nil
    }

    /// Resolve only the folders cited by the visible message.
    func startLinkCheck() {
      guard linkCheck == nil, window != nil, let message, !message.split.cited.isEmpty,
        let links = style.environment.values?.workspaceFileLinks
      else { return }
      let cited = message.split.cited
      linkCheck = Task { await links.check(cited) }
    }
  }

  // MARK: - Menus

  /// A text row's menus and what VoiceOver offers: the message's context menu off its text,
  /// the edit menu's actions for a selection, and the row's actions on each element.
  extension TranscriptCollectionTextView: UIContextMenuInteractionDelegate {
    func updateAccessibilityOrder() {
      let prompt = message?.role == .user
      let strip = fileCards as UIView? ?? mentionChips
      guard
        strip != nil || actionFooter != nil || messageStatus != nil || promptButton != nil
          || figures != nil || avatarView != nil
      else { return }
      let elements: [UIView?] = [
        prompt ? strip : nil, runView, prose, promptButton, avatarView, figures,
        prompt ? nil : strip, messageStatus,
        workedLabel, actionFooter,
      ]
      accessibilityElements = elements.compactMap { $0 }.filter { !$0.isHidden }
    }

    // MARK: Menus

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      if let fileCards,
        let menu = fileCards.menu(at: convert(location, to: fileCards))
      {
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
      }
      if let runView, let copy = style.environment.values?.copyFileCitation {
        let point = runView.textPoint(convert(location, to: runView))
        if let path = runView.raster.fileAreas.first(where: { $0.rect.contains(point) })?.path {
          return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(children: [FileCitationMenu.action { copy(path) }])
          }
        }
      }
      // A long press on the text selects it; the edit menu has the message's actions too.
      guard message != nil, !isOnText(location) else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        guard let self else { return nil }
        return UIMenu(children: self.messageMenu())
      }
    }

    /// Whether `point` is on the run's text.
    func isOnText(_ point: CGPoint) -> Bool {
      if let prose { return prose.textView.frame.contains(convert(point, to: prose)) }
      guard let runView, let frames else { return false }
      return CGRect(origin: runView.frame.origin, size: frames.run.size).contains(point)
    }

  }

  // MARK: - TranscriptCollectionMessageActions

  @MainActor
  protocol TranscriptCollectionMessageActions: TranscriptCollectionRowView where Self: UIView {
    var style: TranscriptCollectionTextStyle { get }
    var actionRow: Row? { get }
    var selectionDocument: NSAttributedString? { get }
    func endMessageSelection()
  }

  extension TranscriptCollectionTextView: TranscriptCollectionMessageActions {
    var actionRow: Row? { message?.row }
    var selectionDocument: NSAttributedString? { document?.text }

    func endMessageSelection() {
      runView?.endSelecting()
      prose?.endSelecting()
    }
  }

  extension TranscriptCollectionMessageActions {
    /// The message's menu, as ``MessageContextMenu`` builds it on touch: Reply and Ask in side
    /// chat with the whole message, its actions (one that doesn't apply disabled, with why),
    /// Share, then Copy Message ID.
    func messageMenu() -> [UIMenuElement] {
      guard let row = actionRow, let values = style.environment.values else { return [] }
      let actions = values.conversationActions
      let copy = values.copyWithConfirmation
      var sections: [UIMenuElement] = []
      let quotes = MessageActionItem.quoteItems(for: row, actions: actions).map(Self.menuAction)
      let across = quoteAction()
      if !quotes.isEmpty || across != nil {
        sections.append(
          UIMenu(options: .displayInline, children: quotes + [across].compactMap { $0 }))
      }
      var main: [UIMenuElement] = MessageActionItem.items(
        for: row, actions: actions, copy: copy
      ).map(Self.menuAction)
      let text = row.text
      let shareImage = UIImage(systemName: "square.and.arrow.up")
      let share = UIAction(title: "Share", image: shareImage) { [weak self] _ in
        self?.presentFromFront(
          UIActivityViewController(activityItems: [text], applicationActivities: nil))
      }
      if text.isEmpty { share.attributes = .disabled }
      main.append(share)
      sections.append(UIMenu(options: .displayInline, children: main))
      let id = row.id
      let copyID = UIAction(title: "Copy Message ID", image: UIImage(systemName: "number")) { _ in
        copy(id, confirmation: "Message ID copied")
      }
      sections.append(UIMenu(options: .displayInline, children: [copyID]))
      return sections
    }

    private static func menuAction(_ item: MessageActionItem) -> UIAction {
      let perform = item.perform
      let image = UIImage(systemName: item.systemImage)
      let action = UIAction(title: item.menuTitle, image: image) { _ in perform() }
      if let reason = item.unavailableReason {
        action.attributes = .disabled
        action.subtitle = reason
      }
      return action
    }

    /// The selected run's original UTF-16 range is mapped to its plain text when the menu action runs.
    private func quoteAction(range: NSRange? = nil) -> UIAction? {
      guard let id = shown?.id, let select = style.environment.values?.selectAcrossMessages else {
        return nil
      }
      return UIAction(
        title: TranscriptQuotePicker.actionTitle, image: UIImage(systemName: "text.cursor")
      ) { [weak self] _ in
        guard let self, self.shown?.id == id else { return }
        let selection = range.flatMap { range in
          self.selectionDocument.map { TranscriptQuoteAnchor(document: $0, range: range) }
        }
        select(id, selection)
      }
    }

    /// What the edit menu offers for `selected` text after Copy: Reply and Ask in side chat
    /// quoting it, where the conversation has them, then the message's own menu.
    func selectionMenu(for selected: String, range: NSRange) -> [UIMenuElement] {
      guard let values = style.environment.values else { return [] }
      let actions = values.conversationActions
      var own: [UIMenuElement] = []
      if let reply = actions.replyWithSelection {
        let image = UIImage(systemName: "arrowshape.turn.up.left")
        own.append(
          UIAction(title: "Reply", image: image) { [weak self] _ in
            self?.endMessageSelection()
            reply(selected)
          })
      }
      if let ask = actions.askInSideChat {
        let image = UIImage(systemName: "bubble.left.and.bubble.right")
        own.append(
          UIAction(title: "Ask in Side Chat", image: image) { [weak self] _ in
            self?.endMessageSelection()
            ask(selected)
          })
      }
      if let across = quoteAction(range: range) { own.append(across) }
      let menu = messageMenu()
      if !menu.isEmpty {
        let image = UIImage(systemName: "text.bubble")
        own.append(UIMenu(title: "Message", image: image, children: menu))
      }
      return own
    }

    // MARK: VoiceOver

    /// Offer applicable VoiceOver actions, then reply and side chat for the whole message.
    func messageAccessibilityActions() -> [UIAccessibilityCustomAction] {
      guard let row = actionRow, let values = style.environment.values else { return [] }
      let actions = values.conversationActions
      let items =
        MessageActionItem.items(
          for: row, actions: actions, copy: values.copyWithConfirmation
        ).filter { $0.unavailableReason == nil }
        + MessageActionItem.quoteItems(for: row, actions: actions)
      var result = items.map { item in
        let perform = item.perform
        return UIAccessibilityCustomAction(name: item.title) { _ in
          perform()
          return true
        }
      }
      if let select = values.selectAcrossMessages, let id = shown?.id {
        result.append(
          UIAccessibilityCustomAction(name: TranscriptQuotePicker.actionTitle) { _ in
            select(id, nil)
            return true
          })
      }
      return result
    }
  }

  // MARK: - TranscriptCollectionAvatar

  /// A shared prompt's author, using the same initials and colors as ``AuthorAvatar``.
  final class TranscriptCollectionAvatar: UILabel {
    private let help = UIToolTipInteraction()

    override init(frame: CGRect) {
      super.init(frame: frame)
      let bold = UIFont.systemFont(ofSize: 11, weight: .bold)
      font =
        bold.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: 11) } ?? bold
      textAlignment = .center
      textColor = .white
      adjustsFontSizeToFitWidth = true
      minimumScaleFactor = 0.8
      baselineAdjustment = .alignCenters
      clipsToBounds = true
      layer.cornerRadius = frame.height / 2
      isUserInteractionEnabled = true
      addInteraction(help)
      isAccessibilityElement = true
      accessibilityTraits = .staticText
    }

    required init?(coder: NSCoder) { nil }

    func show(author: String) {
      guard help.defaultToolTip != author else { return }
      text = AuthorAvatar.initials(author)
      backgroundColor = NativeColor(hex: AuthorAvatar.color(for: author))
      help.defaultToolTip = author
      accessibilityLabel = author
    }
  }

  extension TranscriptCollectionTextView {
    func placeBubble(_ message: TranscriptTableTextMessage, frames: TranscriptCollectionTextFrames)
    {
      bubbleView.isHidden = frames.bubble == nil
      if let bubble = frames.bubble {
        bubbleView.frame = bubble
        bubbleView.backgroundColor = style.bubble
      }
      placeMessageStrip(message, frames: frames)
      guard let author = message.avatar, let frame = frames.avatar else {
        clearAvatar()
        return
      }
      let view = avatarView ?? TranscriptCollectionAvatar(frame: frame)
      if avatarView == nil {
        avatarView = view
        addSubview(view)
      }
      view.frame = frame
      view.show(author: author)
      view.accessibilityCustomActions = messageAccessibilityActions()
    }

    func clearAvatar() {
      guard let avatarView else { return }
      avatarView.removeFromSuperview()
      self.avatarView = nil
      accessibilityElements = nil
    }
  }
#endif
