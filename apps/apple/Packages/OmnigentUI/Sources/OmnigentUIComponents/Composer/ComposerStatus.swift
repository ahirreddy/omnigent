import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import PhotosUI
import QuartzCore
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
typealias Gap = Theme.Spacing
func monoFont(_ size: CGFloat) -> NativeFont {
  .monospacedSystemFont(ofSize: size, weight: .regular)
}
extension ContentInsets {
  static func edges(_ horiz: CGFloat, _ vert: CGFloat) -> Self {
    .init(horizontal: horiz, vertical: vert)
  }
}
extension NativeViewContext {
  func tint(_ color: ThemeColor) -> NativeColor { color.resolve(in: self) }
  func note(
    _ text: String, _ symbol: String, color: NativeColor = .secondaryText, id: String? = nil
  )
    -> NativeView
  {
    let view = contentCaption(text, symbol: symbol, in: self, color: color)
    return id.map { view.named($0) } ?? view
  }
}
@MainActor func observing<Value: Equatable>(
  _ read: @escaping @MainActor () -> Value, _ render: @escaping @MainActor (Value) -> NativeView?
) -> ObservedContent { ObservedContent(reading: read, render: render) }
extension NativeLabel { func alignRTL(_ rtl: Bool) { align(rtl ? .right : .left) } }
extension NativeListView {
  func pruneSelection(_ valid: Set<RowID>) {
    let kept = selection.intersection(valid)
    if kept != selection { setSelection(kept) }
  }
}
extension NativeStack {
  @discardableResult func backdropCard(
    _ ctx: NativeViewContext, tint: ThemeColor = .surface, radius: CGFloat = Theme.Radius.medium
  ) -> Self {
    backdrop = ThemeBackdrop(.card(tint: tint), in: ctx, radius: radius)
    return self
  }
  @discardableResult func backdropGlass(
    _ ctx: NativeViewContext, radius: CGFloat = Theme.Radius.large
  ) -> Self {
    backdrop = ThemeBackdrop(.glass(), in: ctx, radius: radius)
    return self
  }
}
final class ComposerMenuBindings {
  private typealias Action = @MainActor () -> Void
  private(set) var current = ComposerActions(send: {})
  func update(_ actions: ComposerActions) { current = actions }
  private func relay(_ path: KeyPath<ComposerActions, Action?>) -> Action? {
    current[keyPath: path] == nil
      ? nil : { @MainActor [weak self] in self?.current[keyPath: path]?() }
  }
  private func relay<Arg>(_ path: KeyPath<ComposerActions, (@MainActor (Arg) -> Void)?>)
    -> (@MainActor (Arg) -> Void)?
  {
    current[keyPath: path] == nil
      ? nil : { @MainActor [weak self] in self?.current[keyPath: path]?($0) }
  }
  var forwarded: ComposerActions {
    var out = ComposerActions(send: {})
    (out.selectAgent, out.selectModel) = (relay(\.selectAgent), relay(\.selectModel))
    (out.selectEffort, out.extras.isPlanOn) = (relay(\.selectEffort), current.extras.isPlanOn)
    (out.extras.createAgent, out.extras.importAgentBundle) = (
      relay(\.extras.createAgent), relay(\.extras.importAgentBundle)
    )
    (out.extras.setSmartRouting, out.extras.togglePlan) = (
      relay(\.extras.setSmartRouting), relay(\.extras.togglePlan)
    )
    (out.extras.selectHost, out.extras.connectHost) = (
      relay(\.extras.selectHost), relay(\.extras.connectHost)
    )
    return out
  }
  struct Options: Equatable {
    let flags: [Bool]
    init(_ act: ComposerActions) {
      let ext = act.extras
      flags = [
        act.selectAgent != nil, act.selectModel != nil, act.selectEffort != nil,
        ext.createAgent != nil, ext.importAgentBundle != nil, ext.setSmartRouting != nil,
        ext.selectHost != nil, ext.connectHost != nil, ext.isPlanOn, ext.togglePlan != nil,
      ]
    }
  }
}
struct ComposerBarStyle: Equatable {
  let (appearance, layout, width, size):
    (
      TranscriptAppearance, ComposerLayoutStyle, LayoutWidth, InterfaceTextSize
    )
  let (locale, theme, flags): (Locale, OmnigentTheme, [Bool])
  let harnessIconStyle: String?
  init(_ ctx: NativeViewContext) {
    appearance = ctx.transcriptAppearance
    (layout, width, size) = (ctx.composerLayoutStyle, ctx.layoutWidth, ctx.dynamicTypeSize)
    (locale, theme) = (ctx.locale, ctx.omnigentTheme)
    harnessIconStyle = ctx.settingsDefaults.string(forKey: InterfacePreferences.harnessIconKey)
    flags = [
      ctx.isDark, ctx.isRightToLeft, ctx.isEnabled, ctx.usesPhonePortraitComposer,
      ctx.flattensGlass, ctx.showsModelInSessionToolbar, ctx.showsApprovalsInSessionToolbar,
      ctx.remoteHostProviderSource != nil,
    ]
  }
}
final class ComposerStatus: NativeSlot {
  enum Kind { case footer, tray, cli }
  let (menus, model, approvals) = (ComposerMenuBindings(), NativeSlot(), NativeSlot())
  let indicators: ComposerIndicatorsView
  let (requests, usage, goal) = (NativeSlot(), NativeSlot(), NativeSlot())
  let kind: Kind
  private var (layout, configuration): (Layout?, ComposerConfiguration?) = (nil, nil)
  private var (lastUsage, lastGoal): ((Double?, ContextTokens?), ComposerGoal?) = ((nil, nil), nil)
  private var (canOpenGoal, approvalLabel): (Bool, ApprovalModeOption?) = (false, nil)
  init(_ kind: Kind) {
    (self.kind, indicators) = (kind, ComposerIndicatorsView(wraps: kind == .footer))
    super.init(frame: .zero)
  }
  private struct Layout: Equatable {
    let (style, options, purpose, hosts, context):
      (
        ComposerBarStyle, ComposerMenuBindings.Options, ComposerPurpose, ComposerHosts?,
        ExecutionContext?
      )
    let directory, branch: String?
    let isEditable, readOnly: Bool
    let (flags, warnings, palette): ([Bool], [String], CLIPalette?)
  }
  func apply(
    _ state: ComposerViewState, actions: ComposerActions, in ctx: NativeViewContext,
    isEditable: Bool, details: Bool = false, warnings: [String] = [], build: () -> NativeView
  ) {
    menus.update(actions)
    let (tray, links, cli) = (state.tray, actions.extras.indicators, kind == .cli)
    var items = tray?.indicators ?? .init()
    if cli { items.goal = nil }
    let flags = [
      state.configuration != nil, !items.isEmpty, tray?.pullRequest != nil,
      tray?.contextFraction != nil, tray?.indicators.goal != nil, state.approvalModes != nil,
      cli && state.isRunning, ctx.composerFillsWindow, details,
    ]
    let layoutContext: ExecutionContext? =
      (kind == .footer && !details && state.purpose == .start && state.hosts?.isLocked == false)
      ? nil : state.context
    let key = Layout(
      style: ComposerBarStyle(ctx), options: .init(actions), purpose: state.purpose,
      hosts: state.hosts, context: layoutContext, directory: tray?.directory, branch: tray?.branch,
      isEditable: isEditable, readOnly: state.isReadOnly, flags: flags, warnings: warnings,
      palette: cli ? ctx.cliPalette : nil)
    let restyle = layout?.style != key.style || layout?.palette != key.palette
    let nextUsage = (tray?.contextFraction, tray?.contextTokens)
    if restyle || lastUsage != nextUsage {
      lastUsage = nextUsage
      let pct = kind == .tray && ctx.layoutWidth != .compact
      usage.content = nextUsage.0.map {
        cli
          ? CLIStatusLine.contextUsage($0, in: ctx)
          : ComposerTrayView.contextUsage($0, tokens: nextUsage.1, showsPercent: pct, in: ctx)
      }
    }
    let goalOpen = links.openGoal != nil
    if restyle || lastGoal != tray?.indicators.goal || canOpenGoal != goalOpen {
      (lastGoal, canOpenGoal) = (tray?.indicators.goal, goalOpen)
      let open: (@MainActor () -> Void)? =
        goalOpen ? { @MainActor [weak menus] in menus?.current.extras.indicators.openGoal?() } : nil
      goal.content = lastGoal.map { composerGoalButton($0, open: open, in: ctx) }
    }
    indicators.apply(items, actions: links, in: ctx)
    requests.show(when: tray?.pullRequest != nil, make: ComposerPullRequestChipView(in: ctx)) {
      if let tray, let label = tray.pullRequest {
        $0.apply(
          label: label, status: tray.pullRequestStatus, preview: tray.pullRequestPreview,
          open: links.openPullRequests, openOne: links.openPullRequest, in: ctx)
      }
    }
    configureApproval(state.approvalModes, editable: isEditable, restyle: restyle, in: ctx)
    let rebuild = layout != key
    if rebuild || configuration != state.configuration {
      configuration = state.configuration
      if let cfg = configuration, kind != .tray, !cli || !ctx.showsModelInSessionToolbar {
        let menu = ConfigurationMenu(
          configuration: cfg, actions: menus.forwarded,
          isCompact: !cli && ctx.layoutWidth == .compact,
          showsAgent: !cli && key.purpose == .start)
        let values = ctx.setting(
          \.isEnabled, key.isEditable && ctx.isEnabled && (!cli || !key.readOnly))
        model.content = cli ? menu.statusLineView(in: values) : menu.makeView(in: values)
      } else {
        model.content = nil
      }
    }
    if rebuild { (layout, content) = (key, build()) }
  }
  private func configureApproval(
    _ modes: ApprovalModes?, editable: Bool, restyle: Bool, in ctx: NativeViewContext
  ) {
    guard let modes, kind != .tray else {
      (approvalLabel, approvals.content) = (nil, nil)
      return
    }
    let select = menus.current.extras.selectApprovalMode
    if kind == .cli, select == nil, let mode = modes.selected {
      guard restyle || approvalLabel != mode else { return }
      approvalLabel = mode
      let pal = ctx.cliPalette
      let color = mode.risk == .fullAccess ? pal.needsYou.color : pal.dim.color
      approvals.content = contentLabel(mode.label, font: ctx.cliFont(), color: color, lines: 1)
      return
    }
    approvalLabel = nil
    let style: NativeApprovalMenu.Style =
      kind == .cli ? .statusLine(points: CLIFontSize(ctx).points) : .footer
    let ok = ctx.isEnabled && (kind == .cli || editable) && select != nil
    approvals.mount(
      NativeApprovalMenu(modes: modes, style: style, select: select),
      in: ctx.setting(\.isEnabled, ok))
  }
}
@MainActor func composerDeliveryBanner(
  _ state: ComposerViewState, _ actions: ComposerActions, in ctx: NativeViewContext
) -> NativeView? {
  switch state.delivery {
  case .idle, .sending: return nil
  case .uncertain(let msg):
    var banner = StatusBanner(
      kind: .uncertain, title: "Delivery uncertain", detail: msg, identifier: "composer-uncertain")
    if let ack = actions.acknowledgeUncertainDelivery {
      let help = "You checked the conversation and the composer can send again."
      let id = "composer-acknowledge-uncertain"
      banner.actions.append(ctx.button("Allow another send", help: help, id: id, action: ack))
    }
    return banner.makeView(in: ctx)
  case .failed(let msg):
    let restore = state.offersUnsentMessage ? actions.extras.restoreUnsent : nil
    return ErrorBanner(
      message: msg, title: "Message not sent", dismiss: actions.dismissDeliveryError,
      retry: restore, dismissTitle: restore == nil ? "Dismiss" : "Discard message",
      retryTitle: "Restore message", identifier: "composer-delivery-error"
    ).makeView(in: ctx)
  }
}
enum AttachmentLoading {
  struct Result {
    var inputs: [ComposerAttachmentInput] = []
    var failures: [String] = []
  }
  static func photos(_ providers: [NSItemProvider]) async -> Result {
    var out = Result()
    for (idx, provider) in providers.enumerated() {
      let types = provider.registeredContentTypes.filter {
        $0.conforms(to: .image) || $0.conforms(to: .movie) || $0.conforms(to: .video)
      }
      do {
        guard let type = types.first,
          let data = try await ItemProviderLoader.optionalData(from: provider, type: type)
        else {
          out.failures.append("Photo \(idx + 1) has no data this app can read.")
          continue
        }
        let name = "Photo \(idx + 1).\(type.preferredFilenameExtension ?? "dat")"
        out.inputs.append(.data(data, suggestedName: name, contentType: type))
      } catch { out.failures.append("Photo \(idx + 1): \(error.localizedDescription)") }
    }
    return out
  }
  static func unavailable(_ reason: String?) -> String {
    ["This conversation can't take attachments right now.", reason].compactMap(\.self)
      .joined(separator: " ")
  }
  static func providers(_ providers: [NSItemProvider]) async -> Result {
    var out = Result()
    for (idx, provider) in providers.enumerated() {
      do { out.inputs.append(try await ItemProviderLoader.load(provider, index: idx)) } catch {
        out.failures.append(error.localizedDescription)
      }
    }
    return out
  }
}
final class ComposerAttachmentHost: NativeLayoutView, PHPickerViewControllerDelegate {
  private enum Kind: Equatable { case files, photos }
  private let (editing, observer): (ComposerEditing, NativeObservation)
  private var (pending, scheduled): (Kind?, Bool) = (nil, false)
  #if os(macOS)
    private var started: Bool = false
    private var (filePanel, photoSheet): (NSOpenPanel?, NSWindow?) = (nil, nil)
    private var isBusy: Bool { started }
  #else
    fileprivate var (picker, finishing): (UIViewController?, Bool) = (nil, false)
    private var isBusy: Bool { picker != nil }
  #endif
  init(editing: ComposerEditing) {
    (self.editing, observer) = (editing, NativeObservation())
    super.init(frame: .zero)
    hitTestBehavior = .ignoreAll
    configureAccessibility(isElement: false)
    hideFromAccessibilityTree()
    attachmentDidChange = { [weak self] in if $0 { self?.schedule() } else { self?.stop() } }
    observer.bind(
      { [editing] in
        editing.importing.value ? Kind.files : (editing.pickingPhotos.value ? .photos : nil)
      },
      update: { [weak self] kind in
        guard let self else { return }
        guard let kind else {
          stop()
          return
        }
        #if os(iOS)
          guard picker == nil else { return }
        #endif
        pending = kind
        schedule()
      })
  }
  isolated deinit { stop() }
  private func schedule() {
    guard !isBusy, !scheduled, pending != nil, isAttachedToWindow else { return }
    scheduled = true
    MainRunLoop.onMain { [weak self] in self?.present() }
  }
  private func makePhotoPicker() -> PHPickerViewController {
    var cfg = PHPickerConfiguration()
    (cfg.selectionLimit, cfg.filter) = (0, .any(of: [.images, .videos]))
    let picker = PHPickerViewController(configuration: cfg)
    picker.delegate = self
    return picker
  }
  fileprivate func didPickFiles(_ urls: [URL]?) {
    if let urls {
      editing.apply(.init(inputs: urls.map { .file(url: $0) }))
    } else {
      let msg = CocoaError(.fileReadUnknown).localizedDescription
      editing.apply(.init(failures: ["Could not open the files: \(msg)"]))
    }
  }
  private func clearFlag(_ kind: Kind) {
    let flag = kind == .files ? editing.importing : editing.pickingPhotos
    if flag.value { flag.value = false }
  }
  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    let providers = results.map(\.itemProvider)
    #if os(macOS)
      guard let sheet = photoSheet, sheet.contentViewController === picker,
        let owner = sheet.sheetParent
      else { return }
      picker.delegate = nil
    #else
      guard picker === self.picker, !finishing else { return }
    #endif
    if !providers.isEmpty {
      Task { [editing] in editing.apply(await AttachmentLoading.photos(providers)) }
    }
    #if os(macOS)
      owner.endSheet(sheet)
    #else
      finish(picker)
    #endif
  }
  #if os(macOS)
    private func present() {
      scheduled = false
      guard !started, let kind = pending, let owner = unsafe window else { return }
      started = true
      if kind == .files {
        let panel = NSOpenPanel()
        (panel.canChooseFiles, panel.canChooseDirectories) = (true, false)
        (panel.allowsMultipleSelection, panel.allowedContentTypes) = (true, [.item])
        filePanel = panel
        panel.beginSheetModal(for: owner) { [weak self] resp in
          guard let self, let panel = self.filePanel else { return }
          (self.filePanel, self.started, self.pending) = (nil, false, nil)
          if resp == .OK { didPickFiles(panel.urls) } else if resp != .cancel { didPickFiles(nil) }
          clearFlag(.files)
        }
      } else {
        let sheet = NSWindow(contentViewController: makePhotoPicker())
        (sheet.title, photoSheet) = (sloc("Photos"), sheet)
        owner.beginSheet(sheet) { [weak self] _ in
          guard let self, self.photoSheet === sheet else { return }
          (self.photoSheet, self.started, self.pending) = (nil, false, nil)
          clearFlag(.photos)
        }
      }
    }
    private func stop() {
      (pending, started) = (nil, false)
      filePanel?.cancel(nil)
      filePanel = nil
      guard let sheet = photoSheet else { return }
      (sheet.contentViewController as? PHPickerViewController)?.delegate = nil
      sheet.sheetParent?.endSheet(sheet)
      photoSheet = nil
    }
  #else
    private func present() {
      scheduled = false
      guard let kind = pending, picker == nil, window?.rootViewController != nil else { return }
      let ctrl: UIViewController =
        kind == .files
        ? {
          let docs = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: false)
          (docs.allowsMultipleSelection, docs.delegate) = (true, self)
          return docs
        }() : makePhotoPicker()
      picker = ctrl
      guard presentFromFront(ctrl), ctrl.presentingViewController != nil else {
        (picker, pending, finishing) = (nil, nil, false)
        clearFlag(kind)
        return
      }
      ctrl.presentationController?.delegate = self
    }
    fileprivate func finish(_ ctrl: UIViewController) {
      guard !finishing, ctrl === picker, let kind = pending else { return }
      finishing = true
      let done = { [weak self] in
        guard let self, self.picker === ctrl else { return }
        (self.picker, self.pending, self.finishing) = (nil, nil, false)
        self.clearFlag(kind)
      }
      if let presenter = ctrl.presentingViewController, !ctrl.isBeingDismissed {
        presenter.dismiss(animated: true, completion: done)
      } else {
        done()
      }
    }
    private func stop() {
      let current = picker
      (picker, pending, finishing) = (nil, nil, false)
      if editing.importing.value { editing.importing.value = false }
      if editing.pickingPhotos.value { editing.pickingPhotos.value = false }
      if let current, let presenter = current.presentingViewController, !current.isBeingDismissed {
        presenter.dismiss(animated: false)
      }
    }
  #endif
}
#if os(iOS)
  extension ComposerAttachmentHost: UIDocumentPickerDelegate,
    UIAdaptivePresentationControllerDelegate
  {
    func documentPicker(_ ctrl: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
      guard ctrl === picker, !finishing else { return }
      if !urls.isEmpty { didPickFiles(urls) }
      finish(ctrl)
    }
    func documentPickerWasCancelled(_ ctrl: UIDocumentPickerViewController) { finish(ctrl) }
    func presentationControllerDidDismiss(_ ctrl: UIPresentationController) {
      finish(ctrl.presentedViewController)
    }
  }
#endif
@MainActor func composerCard(
  _ body: NativeView, in ctx: NativeViewContext,
  insets: ContentInsets = .edges(Gap.medium, Gap.small), tint: ThemeColor = .surface,
  radius: CGFloat = Theme.Radius.medium
) -> NativeStack {
  NativeStack(insets: insets, views: [body]).backdropCard(ctx, tint: tint, radius: radius)
}
@MainActor func composerChipStrip<Element>(
  _ items: [Element], in ctx: NativeViewContext,
  build: (Element) -> (id: String, body: [(view: NativeView, width: CGFloat?)], remove: NativeView?)
) -> NativeView {
  let list = hRow(Gap.small, insets: .init(Gap.tiny))
  for item in items {
    let spec = build(item)
    let chip = hRow(Gap.extraSmall, insets: .edges(Gap.small, Gap.extraSmall)).backdropCard(ctx)
    for part in spec.body { chip.append(part.view, fixed: part.width) }
    if let remove = spec.remove { chip.append(remove) }
    list.append(chip.named(spec.id))
  }
  return NativeScrollPane(content: list, axis: .horizontal)
}
extension NativeView {
  @discardableResult func composerMeta(
    id: String? = nil, label: String? = nil, help: String? = nil
  ) -> Self {
    if let id { identify(id) }
    if let label { describeContent(label) }
    if let help { explain(help) }
    return self
  }
}
extension NativeSlot {
  func show<View: NativeView>(
    when active: Bool, make: @autoclosure () -> View, update: (View) -> Void
  ) { if active { update(reuse(make)) } else { content = nil } }
}
class ComposerInteractiveRow: NativeLayoutView {
  var onRowActivate: (() -> Bool)?
  #if os(macOS)
    let button = MacPressButton()
    func installRowButton(restrictAccessibilityChildren: Bool = false) {
      (button.isBordered, button.title) = (false, "")
      (button.target, button.action) = (self, #selector(triggerRowActivation))
      addSubview(button)
      if restrictAccessibilityChildren { setAccessibilityChildren([button]) }
    }
    func applyRowAccessibility(
      id: String, label: String, help: String?, toolTip: String? = nil, enabled: Bool,
      selected: Bool = false, cancelPress: Bool = false, highlightSelectedBackground: Bool = false
    ) {
      if cancelPress { button.cancelPress() }
      button.isEnabled = enabled
      if let toolTip { button.setToolTip(toolTip) }
      button.configureAccessibility(id: id, label: label, help: help)
    }
    func placeRowButton(in rect: CGRect) { button.place(in: rect) }
    @objc private func triggerRowActivation() { _ = onRowActivate?() }
  #else
    func installRowButton(restrictAccessibilityChildren: Bool = false) {
      isAccessibilityElement = true
    }
    func applyRowAccessibility(
      id: String, label: String, help: String?, toolTip: String? = nil, enabled: Bool,
      selected: Bool = false, cancelPress: Bool = false, highlightSelectedBackground: Bool = false
    ) {
      if highlightSelectedBackground {
        setSurface(background: selected ? .tertiarySystemFill : .clear)
      }
      if let toolTip { setToolTip(toolTip) }
      configureAccessibility(id: id, label: label, help: help, role: .button, selected: selected)
      if enabled {
        accessibilityTraits.remove(.notEnabled)
      } else {
        accessibilityTraits.insert(.notEnabled)
      }
    }
    func placeRowButton(in rect: CGRect) {}
    override func accessibilityActivate() -> Bool { onRowActivate?() ?? false }
  #endif
}
#if os(macOS)
  typealias ComposerPanGesture = NSPanGestureRecognizer
  var composerIsDictating: Bool { false }
  extension NativeColor {
    static var composerDraftText: NativeColor { .textColor }
    static var composerSelectionFill: NativeColor {
      .selectedContentBackgroundColor.withAlphaComponent(0.18)
    }
  }
  extension ContentField { func setComposerKeyboard(url: Bool) {} }
  extension NativeView {
    func hideFromAccessibilityTree() { setAccessibilityChildren([]) }
    func hideControlCellAccessibility() {
      (self as? NSControl)?.cell?.setAccessibilityElement(false)
    }
    func clearAccessibilityLabel() { setAccessibilityLabel(nil) }
  }
  extension NativeSpinner { func setIndicatorTint(_ color: NativeColor) {} }
  extension NativeIcon { func scaleDown() { imageScaling = .scaleProportionallyDown } }
  extension NativeScrollPane {
    func hideHorizontalScroller() {
      (scrollView.hasHorizontalScroller, scrollView.scrollerStyle) = (false, .overlay)
    }
  }
#else
  typealias ComposerPanGesture = UIPanGestureRecognizer
  var composerIsDictating: Bool { SpeechDictation.shared.isListening }
  extension NativeColor {
    static var composerDraftText: NativeColor { .label }
    static var composerSelectionFill: NativeColor { .tertiarySystemFill }
  }
  extension ContentField {
    func setComposerKeyboard(url: Bool) { field.keyboardType = url ? .URL : .numberPad }
  }
  extension NativeView {
    func hideFromAccessibilityTree() {
      (isUserInteractionEnabled, accessibilityElementsHidden) = (false, true)
    }
    func hideControlCellAccessibility() {}
    func clearAccessibilityLabel() { accessibilityLabel = nil }
  }
  extension NativeSpinner {
    func setIndicatorTint(_ color: NativeColor) {
      (subviews.first as? UIActivityIndicatorView)?.color = color
    }
  }
  extension NativeIcon { func scaleDown() {} }
  extension NativeScrollPane {
    func hideHorizontalScroller() { scrollView.showsHorizontalScrollIndicator = false }
  }
#endif
