#if os(iOS)
  import Observation
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  final class TranscriptCollectionTextView: TranscriptNativeCellView, TranscriptCollectionRowView {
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
    var workedLabel: NativeLabel?
    private(set) var frames: TranscriptCollectionTextFrames?
    var sizeChanged: ((TranscriptCollectionTextView) -> Void)?
    var drawingLanded: ((TranscriptCollectionTextView) -> Void)?
    var cannotDraw: ((String) -> Void)?
    var redrawPosition: ((String) -> Double?)?
    var awaitedWidth: CGFloat?
    private var styleSerial = -1
    private var shownRow: TranscriptTableRow?
    private var typesetting: Task<Void, Never>?
    var linkCheck: Task<Void, Never>?
    var linkWatch = 0
    var flashView: UIView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    init(style: TranscriptCollectionTextStyle) {
      self.style = style
      super.init(frame: .zero)
      bubbleView.isHidden = true
      bubbleView.setInteractionEnabled(false)
      bubbleView.setSurface(cornerRadius: Theme.Radius.bubble)
      addSubview(bubbleView)
      addInteraction(UIContextMenuInteraction(delegate: self))
      configureSemanticGroup()
    }
    required init?(coder: NSCoder) { nil }
    func detach<V: UIView>(_ slot: inout V?) {
      guard let view = slot else { return }
      view.removeFromSuperview()
      slot = nil
      accessibilityElements = nil
    }
    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      figures?.prepareForMeasurement()
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      let isRestyle = next == shown && (styleSerial != style.serial || style.promptChanged(message))
      guard next != shown || isRestyle || runView?.isReleased == true else { return }
      if next == shown, !isRestyle, takeBitmapBack() { return }
      guard let message = style.message(for: row, version: version) else {
        releaseContent()
        return
      }
      let isNewRow = next.id != shown?.id || next.version != shown?.version
      let sameAnswer = shownRow?.id == row.id
      if !sameAnswer { runView?.endSelecting() }
      shownRow = row
      let keepEditor =
        sameAnswer && prose != nil && message.supportsProseEditor
        && (self.message?.row.isStreaming == true
          || (prose?.textView.selectedRange.length ?? 0) > 0)
      if message.usesProseEditor || keepEditor {
        showProse(message, next: next, sameAnswer: sameAnswer, isRestyle: isRestyle)
        return
      }
      showDrawing(message, row: row, next: next, isNewRow: isNewRow, isRestyle: isRestyle)
    }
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
    func layOut(
      _ message: TranscriptTableTextMessage, document: MessageTextDocument,
      raster: MessageTextRaster, width: CGFloat
    ) {
      let drawn = style.runSize(
        raster.size, of: document, role: message.role, textWidth: raster.width)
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
    override func idealHeight(at width: CGFloat) -> CGFloat { frames?.height ?? 0 }
    func showAgain() {
      guard let shown, let row = shownRow else { return }
      let previous = frames?.height ?? 0
      self.shown = nil
      show(row, version: shown.version, width: shown.width)
      if self.shown != nil, abs(previous - (frames?.height ?? 0)) >= 0.5 { sizeChanged?(self) }
    }
    func releaseContent() {
      typesetting?.cancel()
      typesetting = nil
      stopLinkCheck()
      endFlash()
      runView?.endSelecting()
      runView?.removeFromSuperview()
      prose?.removeFromSuperview()
      (runView, prose) = (nil, nil)
      clearFigures()
      clearAvatar()
      clearMessageStrip()
      clearPromptButton()
      clearActionFooter()
      clearStatus()
      (document, awaitedWidth, message, shown, shownRow, frames) = (nil, nil, nil, nil, nil, nil)
      bubbleView.isHidden = true
      workedLabel?.isHidden = true
    }
    override func didLeaveScreen() {
      runView?.releaseBitmap()
      figures?.trailingRun?.releaseBitmap()
      prose?.endSelecting()
      super.didLeaveScreen()
    }
    private func takeBitmapBack() -> Bool {
      guard let runView, let document, figures?.restoreBitmap() != false else { return false }
      return runView.restoreBitmap(document: document.serial)
    }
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
          } catch { continue }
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
      configureAccessibility(id: "message-\(message.row.id)", label: message.speaker)
      runView?.accessibilityIdentifier =
        message.role == .answer ? "message-text-\(message.row.id)" : nil
      showFlash(style.environment.values?.transcriptFocus?.flashedRowID)
      if isRestyle, let previous, abs(previous - (frames?.height ?? 0)) >= 0.5 {
        sizeChanged?(self)
      }
    }
    private func clearFigures() { detach(&figures) }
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
      (shown, styleSerial) = (next, style.serial)
      kind = .text(message.role == .user ? .userMessage : .answer)
      stopLinkCheck()
      runView?.endSelecting()
      runView?.removeFromSuperview()
      (runView, awaitedWidth) = (nil, nil)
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
      configureAccessibility(id: "message-\(message.row.id)", label: message.speaker)
      if flashingRowID != nil { flashView?.frame = flashFrame }
      showFlash(style.environment.values?.transcriptFocus?.flashedRowID)
      if isRestyle, let previous, abs(previous - (frames?.height ?? 0)) >= 0.5 {
        sizeChanged?(self)
      }
    }
  }

  extension TranscriptCollectionTextView {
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
    private func standInDrawing() -> MessageTextRaster? {
      guard let runView, let document else { return nil }
      guard runView.isReleased else { return runView.raster }
      let key = MessageTextRasterKey(
        document: document.serial, width: runView.raster.width, scale: runView.raster.scale)
      return MessageTextRasters.shared.raster(for: key)
    }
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

  extension TranscriptCollectionTextView: TranscriptCollectionFlashRow {
    var flashFrame: CGRect {
      (frames?.content ?? .zero).insetBy(dx: -Theme.Spacing.small, dy: -Theme.Spacing.small)
    }
  }

  extension TranscriptCollectionMessageActions {
    func openLink(_ url: URL) { style.environment.openLink(url) }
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
    func startLinkCheck() {
      guard linkCheck == nil, window != nil, let message, !message.split.cited.isEmpty,
        let links = style.environment.values?.workspaceFileLinks
      else { return }
      let cited = message.split.cited
      linkCheck = Task { await links.check(cited) }
    }
  }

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
      guard message != nil, !isOnText(location) else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        guard let self else { return nil }
        return UIMenu(children: self.messageMenu())
      }
    }
    func isOnText(_ point: CGPoint) -> Bool {
      if let prose { return prose.textView.frame.contains(convert(point, to: prose)) }
      guard let runView, let frames else { return false }
      return CGRect(origin: runView.frame.origin, size: frames.run.size).contains(point)
    }
  }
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
      let share = UIAction(title: "Share", image: NativeImage.symbol("square.and.arrow.up")) {
        [weak self] _ in
        self?.presentFromFront(
          UIActivityViewController(activityItems: [text], applicationActivities: nil))
      }
      if text.isEmpty { share.attributes = .disabled }
      main.append(share)
      sections.append(UIMenu(options: .displayInline, children: main))
      let id = row.id
      let copyID = UIAction(title: "Copy Message ID", image: NativeImage.symbol("number")) { _ in
        copy(id, confirmation: "Message ID copied")
      }
      sections.append(UIMenu(options: .displayInline, children: [copyID]))
      return sections
    }
    private static func menuAction(_ item: MessageActionItem) -> UIAction {
      let perform = item.perform
      let action = UIAction(title: item.menuTitle, image: NativeImage.symbol(item.systemImage)) {
        _ in perform()
      }
      if let reason = item.unavailableReason {
        action.attributes = .disabled
        action.subtitle = reason
      }
      return action
    }
    private func quoteAction(range: NSRange? = nil) -> UIAction? {
      guard let id = shown?.id, let select = style.environment.values?.selectAcrossMessages else {
        return nil
      }
      return UIAction(
        title: TranscriptQuotePicker.actionTitle, image: NativeImage.symbol("text.cursor")
      ) { [weak self] _ in
        guard let self, self.shown?.id == id else { return }
        let selection = range.flatMap { range in
          self.selectionDocument.map { TranscriptQuoteAnchor(document: $0, range: range) }
        }
        select(id, selection)
      }
    }
    func selectionMenu(for selected: String, range: NSRange) -> [UIMenuElement] {
      guard let values = style.environment.values else { return [] }
      let actions = values.conversationActions
      var own: [UIMenuElement] = []
      if let reply = actions.replyWithSelection {
        own.append(
          UIAction(title: "Reply", image: NativeImage.symbol("arrowshape.turn.up.left")) {
            [weak self] _ in
            self?.endMessageSelection()
            reply(selected)
          })
      }
      if let ask = actions.askInSideChat {
        own.append(
          UIAction(
            title: "Ask in Side Chat", image: NativeImage.symbol("bubble.left.and.bubble.right")
          ) { [weak self] _ in
            self?.endMessageSelection()
            ask(selected)
          })
      }
      if let across = quoteAction(range: range) { own.append(across) }
      let menu = messageMenu()
      if !menu.isEmpty {
        own.append(
          UIMenu(title: "Message", image: NativeImage.symbol("text.bubble"), children: menu))
      }
      return own
    }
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

  final class TranscriptCollectionAvatar: UILabel {
    private var author = ""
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
      setSurface(cornerRadius: frame.height / 2, continuous: false)
      setInteractionEnabled(true)
      configureAccessibility(role: .staticText, isElement: true)
    }
    required init?(coder: NSCoder) { nil }
    func show(author: String) {
      guard self.author != author else { return }
      self.author = author
      text = AuthorAvatar.initials(author)
      backgroundColor = NativeColor(hex: AuthorAvatar.color(for: author))
      setToolTip(author)
      configureAccessibility(label: author)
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
      let view = mount(&avatarView) { TranscriptCollectionAvatar(frame: frame) }
      view.frame = frame
      view.show(author: author)
      view.accessibilityCustomActions = messageAccessibilityActions()
    }
    func clearAvatar() { detach(&avatarView) }
    func placeStatus(_ message: TranscriptTableTextMessage, in parent: UIView, column: CGRect)
      -> CGFloat
    {
      guard let accessory = message.messageStatus else {
        clearStatus()
        return 0
      }
      let status = messageStatus ?? TranscriptCollectionMessageStatus()
      if status.superview !== parent {
        (messageStatus, accessibilityElements) = (status, nil)
        parent.addSubview(status)
      }
      status.show(accessory, message: message, style: style, column: column)
      status.accessibilityCustomActions = messageAccessibilityActions()
      return status.frame.maxY - column.maxY
    }
    func clearStatus() { detach(&messageStatus) }
    func placeLongPrompt(
      _ message: TranscriptTableTextMessage, editor: TranscriptCollectionLiveProse, width: CGFloat
    ) -> TranscriptCollectionTextFrames {
      let button = promptButton ?? makePromptButton()
      let toggle = message.promptToggle
      let rtl = style.layoutDirection == .rightToLeft
      button.isEnabled = style.environment.unobservedValues?.isEnabled ?? true
      button.identify(toggle?.collapses == false ? "user-prompt-show-more" : nil)
      button.contentHorizontalAlignment = rtl ? .right : .left
      button.titleLabel?.textAlignment = rtl ? .right : .left
      button.titleLabel?.font = RoutingText.font(style)
      button.setTitle(toggle?.title, for: .normal)
      let textWidth = editor.bounds.width
      let proposal = CGSize(width: textWidth, height: .greatestFiniteMagnitude)
      let height = max(
        Theme.Control.target, ceil(button.titleLabel?.sizeThatFits(proposal).height ?? 0))
      var frames = style.frames(
        of: message,
        runSize: CGSize(
          width: textWidth, height: editor.bounds.height + Theme.Spacing.small + height),
        width: width)
      frames.run.size = editor.bounds.size
      editor.frame = frames.run
      button.frame = CGRect(
        x: frames.run.minX, y: frames.run.maxY + Theme.Spacing.small,
        width: textWidth, height: height)
      placeBubble(message, frames: frames)
      placeMessageFooter(message, frames: &frames)
      updateAccessibilityOrder()
      return frames
    }
    private func makePromptButton() -> UIButton {
      mount(&promptButton) {
        let button = TouchPrimaryActionButton(type: .system)
        button.titleLabel?.numberOfLines = 0
        button.titleLabel?.lineBreakMode = .byWordWrapping
        button.setPrimaryAction { [weak self] in
          guard let self, let message, let fold = message.promptFold,
            style.environment.unobservedValues?.isEnabled != false
          else { return }
          style.disclosures.choice(message.row.id).isExpanded = fold == .collapsed
          style.disclosures.changed()
          showAgain()
        }
        return button
      }
    }
    func clearPromptButton() { detach(&promptButton) }
  }

  final class TranscriptCollectionMessageStatus: UIView {
    private let image = NativeIcon()
    private let label = NativeLabel("", secondary: true)
    init() {
      super.init(frame: .zero)
      configureAccessibility(role: .staticText, isElement: true)
      addSubview(image)
      addSubview(label)
    }
    required init?(coder: NSCoder) { nil }
    func show(
      _ accessory: TranscriptTableAccessory, message: TranscriptTableTextMessage,
      style: TranscriptCollectionTextStyle, column: CGRect
    ) {
      var title: LocalizedStringResource
      let symbol: String
      let font: UIFont
      let identifier: String
      switch accessory {
      case .interrupted:
        (title, symbol, identifier, font) = (
          InterruptedLabel.title, InterruptedLabel.symbol,
          InterruptedLabel(rowID: message.row.id).identifier, RoutingText.font(style)
        )
      case .startupDelivery(let outcome):
        let delivery = StartupDeliveryLabel(outcome: outcome, rowID: message.row.id)
        (title, symbol, identifier, font) = (
          delivery.title, StartupDeliveryLabel.symbol, delivery.identifier, style.captionFont
        )
      default: return
      }
      title.locale = style.locale
      label.value = String(localized: title)
      configureAccessibility(id: identifier, label: label.value)
      let resolvedFont: UIFont =
        style.environment.values?.legibilityWeight == .bold
        ? .systemFont(ofSize: font.pointSize, weight: .semibold) : font
      label.font = resolvedFont
      image.image = UIImage(
        systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: resolvedFont))
      layout(
        in: column, prompt: message.role == .user, interrupted: accessory == .interrupted,
        rtl: style.layoutDirection == .rightToLeft)
    }
    private func layout(in column: CGRect, prompt: Bool, interrupted: Bool, rtl: Bool) {
      let glyph = image.image?.size ?? .zero
      let indent = TranscriptTurnStatusColumn(
        originX: 0, width: column.width, glyphWidth: glyph.width, rightToLeft: rtl)
      let reserved =
        interrupted
        ? column.width - indent.captionWidth
        : min(column.width, ceil(glyph.width) + Theme.Spacing.small)
      let available = column.width - reserved
      let measured = label.sizeThatFits(
        CGSize(width: max(1, available), height: .greatestFiniteMagnitude))
      let textWidth = min(available, ceil(measured.width))
      let width = reserved + textWidth
      let height = ceil(max(glyph.height, measured.height))
      let gap = prompt ? Theme.Spacing.extraSmall : Theme.Spacing.small
      frame = CGRect(
        x: (prompt ? rtl : !rtl) ? column.minX : column.maxX - width, y: column.maxY + gap,
        width: width, height: height)
      let iconWidth = interrupted ? indent.glyphWidth : min(glyph.width, width)
      image.frame = CGRect.rtl(
        leading: 0, top: 0, width: iconWidth, height: height, in: width, rtl: rtl)
      label.align(rtl ? .right : .left)
      label.frame = CGRect.rtl(
        leading: reserved, top: 0, width: textWidth, height: height, in: width, rtl: rtl)
    }
  }
#endif
