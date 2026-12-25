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

final class ComposerMenuBindings {
  private(set) var current = ComposerActions(send: {})
  func update(_ actions: ComposerActions) { current = actions }

  private func relay(_ path: KeyPath<ComposerActions, (@MainActor () -> Void)?>)
    -> (@MainActor () -> Void)?
  {
    guard current[keyPath: path] != nil else { return nil }
    return { [weak self] in self?.current[keyPath: path]?() }
  }

  private func relay<Arg>(_ path: KeyPath<ComposerActions, (@MainActor (Arg) -> Void)?>)
    -> (@MainActor (Arg) -> Void)?
  {
    guard current[keyPath: path] != nil else { return nil }
    return { [weak self] arg in self?.current[keyPath: path]?(arg) }
  }

  var forwarded: ComposerActions {
    var result = ComposerActions(send: {})
    result.selectAgent = relay(\.selectAgent)
    result.selectModel = relay(\.selectModel)
    result.selectEffort = relay(\.selectEffort)
    result.extras.createAgent = relay(\.extras.createAgent)
    result.extras.importAgentBundle = relay(\.extras.importAgentBundle)
    result.extras.setSmartRouting = relay(\.extras.setSmartRouting)
    result.extras.selectHost = relay(\.extras.selectHost)
    result.extras.connectHost = relay(\.extras.connectHost)
    result.extras.isPlanOn = current.extras.isPlanOn
    result.extras.togglePlan = relay(\.extras.togglePlan)
    return result
  }

  struct Options: Equatable {
    let agent: Bool
    let model: Bool
    let effort: Bool
    let create: Bool
    let bundle: Bool
    let routing: Bool
    let host: Bool
    let connect: Bool
    let plan: Bool
    let canTogglePlan: Bool

    init(_ actions: ComposerActions) {
      (agent, model, effort, create, bundle) = (
        actions.selectAgent != nil, actions.selectModel != nil, actions.selectEffort != nil,
        actions.extras.createAgent != nil, actions.extras.importAgentBundle != nil
      )
      (routing, host, connect, plan, canTogglePlan) = (
        actions.extras.setSmartRouting != nil, actions.extras.selectHost != nil,
        actions.extras.connectHost != nil, actions.extras.isPlanOn,
        actions.extras.togglePlan != nil
      )
    }
  }
}

struct ComposerBarStyle: Equatable {
  let appearance: TranscriptAppearance
  let layout: ComposerLayoutStyle
  let width: LayoutWidth
  let size: InterfaceTextSize
  let dark: Bool
  let rtl: Bool
  let enabled: Bool
  let portrait: Bool
  let flat: Bool
  let modelInToolbar: Bool
  let approvalsInToolbar: Bool
  let managesHosts: Bool
  let locale: Locale
  let theme: OmnigentTheme

  init(_ context: NativeViewContext) {
    (appearance, layout, width, size, locale, theme) = (
      context.transcriptAppearance, context.composerLayoutStyle, context.layoutWidth,
      context.dynamicTypeSize, context.locale, context.omnigentTheme
    )
    (dark, rtl, enabled, portrait, flat) = (
      context.isDark, context.isRightToLeft, context.isEnabled, context.usesPhonePortraitComposer,
      context.flattensGlass
    )
    (modelInToolbar, approvalsInToolbar, managesHosts) = (
      context.showsModelInSessionToolbar, context.showsApprovalsInSessionToolbar,
      context.remoteHostProviderSource != nil
    )
  }
}

final class ComposerStatus: NativeSlot {
  enum Kind { case footer, tray, cli }
  let menus = ComposerMenuBindings()
  let model = NativeSlot(frame: .zero)
  let approvals = NativeSlot(frame: .zero)
  let indicators: ComposerIndicatorsView.Body
  let requests = NativeSlot(frame: .zero)
  let usage = NativeSlot(frame: .zero)
  let goal = NativeSlot(frame: .zero)
  let kind: Kind
  private var layout: Layout?
  private var configuration: ComposerConfiguration?
  private var lastUsage: Usage?
  private var lastGoal: ComposerGoal?
  private var canOpenGoal = false
  private var approvalLabel: ApprovalModeOption?

  init(_ kind: Kind) {
    self.kind = kind
    indicators = ComposerIndicatorsView.Body(wraps: kind == .footer)
    super.init(frame: .zero)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }

  private struct Usage: Equatable {
    let fraction: Double?
    let tokens: ContextTokens?
  }

  private struct Layout: Equatable {
    let style: ComposerBarStyle
    let options: ComposerMenuBindings.Options
    let purpose: ComposerPurpose
    let hosts: ComposerHosts?
    let context: ExecutionContext?
    let directory: String?
    let branch: String?
    let hasModel: Bool
    let hasIndicators: Bool
    let hasRequests: Bool
    let hasUsage: Bool
    let hasGoal: Bool
    let hasApproval: Bool
    let isEditable: Bool
    let readOnly: Bool
    let running: Bool
    let fillsWindow: Bool
    let details: Bool
    let warnings: [String]
    let palette: CLIPalette?
  }

  func apply(
    _ state: ComposerViewState, actions: ComposerActions, in context: NativeViewContext,
    isEditable: Bool, details: Bool = false, warnings: [String] = [], build: () -> NativeView
  ) {
    menus.update(actions)
    let (tray, links, cli) = (state.tray, actions.extras.indicators, kind == .cli)
    var items = tray?.indicators ?? .init()
    if cli { items.goal = nil }
    let key = Layout(
      style: ComposerBarStyle(context), options: .init(actions), purpose: state.purpose,
      hosts: state.hosts, context: state.context, directory: tray?.directory, branch: tray?.branch,
      hasModel: state.configuration != nil, hasIndicators: !items.isEmpty,
      hasRequests: tray?.pullRequest != nil, hasUsage: tray?.contextFraction != nil,
      hasGoal: cli && tray?.indicators.goal != nil, hasApproval: state.approvalModes != nil,
      isEditable: isEditable, readOnly: state.isReadOnly, running: cli && state.isRunning,
      fillsWindow: context.composerFillsWindow, details: details, warnings: warnings,
      palette: cli ? context.cliPalette : nil)
    let restyle = layout?.style != key.style || layout?.palette != key.palette
    configureUsage(tray, restyle: restyle, in: context)
    if cli { configureGoal(tray?.indicators.goal, restyle: restyle, in: context) }
    indicators.apply(.init(indicators: items, actions: links, wraps: kind == .footer), in: context)
    if let tray, let label = tray.pullRequest {
      ComposerPullRequestChip(
        label: label, status: tray.pullRequestStatus, preview: tray.pullRequestPreview,
        open: links.openPullRequests, openOne: links.openPullRequest
      ).mount(in: requests, context: context)
    } else { requests.content = nil }
    configureApproval(state.approvalModes, editable: isEditable, restyle: restyle, in: context)
    let rebuild = layout != key
    if rebuild || configuration != state.configuration {
      configuration = state.configuration
      configureModel(key, in: context)
    }
    if rebuild {
      layout = key
      content = build()
    }
  }

  private func configureUsage(_ tray: ComposerTray?, restyle: Bool, in context: NativeViewContext) {
    let next = Usage(fraction: tray?.contextFraction, tokens: tray?.contextTokens)
    guard restyle || lastUsage != next else { return }
    lastUsage = next
    usage.content = next.fraction.map { fraction in
      kind == .cli
        ? CLIStatusLine.contextUsage(fraction, in: context)
        : ComposerTrayView.contextUsage(
          fraction, tokens: next.tokens,
          showsPercent: kind == .tray && context.layoutWidth != .compact, in: context)
    }
  }

  private func configureModel(_ layout: Layout, in context: NativeViewContext) {
    let cli = kind == .cli
    guard let configuration, kind != .tray, !cli || !context.showsModelInSessionToolbar else {
      model.content = nil
      return
    }
    let menu = ConfigurationMenu(
      configuration: configuration, actions: menus.forwarded,
      isCompact: !cli && context.layoutWidth == .compact,
      showsAgent: !cli && layout.purpose == .start)
    let values = context.setting(
      \.isEnabled, layout.isEditable && context.isEnabled && (!cli || !layout.readOnly))
    model.content = cli ? menu.statusLineView(in: values) : menu.makeView(in: values)
  }

  private func configureGoal(_ current: ComposerGoal?, restyle: Bool, in context: NativeViewContext)
  {
    let enabled = menus.current.extras.indicators.openGoal != nil
    guard restyle || lastGoal != current || canOpenGoal != enabled else { return }
    (lastGoal, canOpenGoal) = (current, enabled)
    let open: (@MainActor () -> Void)? =
      if enabled { { [weak menus] in menus?.current.extras.indicators.openGoal?() } } else { nil }
    goal.content = current.map { ComposerGoalButton(goal: $0, open: open).makeView(in: context) }
  }

  private func configureApproval(
    _ modes: ApprovalModes?, editable: Bool, restyle: Bool, in context: NativeViewContext
  ) {
    guard let modes, kind != .tray else {
      (approvalLabel, approvals.content) = (nil, nil)
      return
    }
    let select = menus.current.extras.selectApprovalMode
    if kind == .cli, select == nil, let mode = modes.selected {
      guard restyle || approvalLabel != mode else { return }
      approvalLabel = mode
      let palette = context.cliPalette
      approvals.content = contentLabel(
        mode.label, font: context.cliFont(),
        color: mode.risk == .fullAccess ? palette.needsYou.color : palette.dim.color, lines: 1)
      return
    }
    approvalLabel = nil
    let style: NativeApprovalMenu.Style =
      kind == .cli ? .statusLine(points: CLIFontSize(context).points) : .footer
    approvals.mount(
      NativeApprovalMenu(modes: modes, style: style, select: select),
      in: context.setting(\.isEnabled, context.isEnabled && (kind == .cli || editable) && select != nil))
  }
}

struct DeliveryBanner {
  let delivery: DeliveryState
  let acknowledge: (@MainActor () -> Void)?
  let dismiss: (@MainActor () -> Void)?
  var restore: (@MainActor () -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView? {
    switch delivery {
    case .idle, .sending: return nil
    case .uncertain(let message):
      var banner = StatusBanner(
        kind: .uncertain, title: "Delivery uncertain", detail: message,
        identifier: "composer-uncertain")
      if let acknowledge {
        let button = ContentAction("Allow another send", in: context, action: acknowledge)
        button.explain("You checked the conversation and the composer can send again.")
        banner.actions.append(button.named("composer-acknowledge-uncertain"))
      }
      return banner.makeView(in: context)
    case .failed(let message):
      return ErrorBanner(
        message: message, title: "Message not sent", dismiss: dismiss, retry: restore,
        dismissTitle: restore == nil ? "Dismiss" : "Discard message",
        retryTitle: "Restore message", identifier: "composer-delivery-error"
      ).makeView(in: context)
    }
  }
}

protocol PickedPhoto {
  var supportedContentTypes: [UTType] { get }
  func loadData() async throws -> Data?
}

struct ComposerAttachmentPickers {
  @NativeValue var isImporting: Bool
  @NativeValue var isPickingPhotos: Bool
  let loaded: @MainActor (AttachmentLoading.Result) -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    ObservedContent {
      guard isImporting || isPickingPhotos else { return nil }
      let files = isImporting
      return ComposerAttachmentPickerPresenter(
        kind: files ? .files : .photos, files: filesPicked, photos: photosPicked
      ) { if files { isImporting = false } else { isPickingPhotos = false } }.makeView(in: context)
    }
  }

  func filesPicked(_ result: Result<[URL], any Error>) {
    switch result {
    case .success(let urls): loaded(.init(inputs: urls.map { .file(url: $0) }))
    case .failure(let error):
      loaded(.init(failures: ["Could not open the files: \(error.localizedDescription)"]))
    }
  }

  private func photosPicked(_ items: [any PickedPhoto]) {
    guard !items.isEmpty else { return }
    Task { loaded(await AttachmentLoading.photos(items)) }
  }
}

enum AttachmentLoading {
  struct Result {
    var inputs: [ComposerAttachmentInput] = []
    var failures: [String] = []
  }

  static func photos(_ items: [any PickedPhoto]) async -> Result {
    var result = Result()
    for (offset, item) in items.enumerated() {
      let type = item.supportedContentTypes.first ?? .image
      do {
        guard let data = try await item.loadData() else {
          result.failures.append("Photo \(offset + 1) has no data this app can read.")
          continue
        }
        let name = "Photo \(offset + 1).\(type.preferredFilenameExtension ?? "dat")"
        result.inputs.append(.data(data, suggestedName: name, contentType: type))
      } catch { result.failures.append("Photo \(offset + 1): \(error.localizedDescription)") }
    }
    return result
  }

  static func unavailable(_ reason: String?) -> String {
    ["This conversation can't take attachments right now.", reason].compactMap { $0 }.joined(
      separator: " ")
  }

  static func providers(_ providers: [NSItemProvider]) async -> Result {
    var result = Result()
    for (offset, provider) in providers.enumerated() {
      do { result.inputs.append(try await ItemProviderLoader.load(provider, index: offset)) } catch {
        result.failures.append(error.localizedDescription)
      }
    }
    return result
  }
}

private struct PickedMediaProvider: PickedPhoto {
  let provider: NSItemProvider
  var supportedContentTypes: [UTType] {
    provider.registeredContentTypes.filter {
      $0.conforms(to: .image) || $0.conforms(to: .movie) || $0.conforms(to: .video)
    }
  }
  func loadData() async throws -> Data? {
    guard let type = supportedContentTypes.first else { return nil }
    return try await ItemProviderLoader.optionalData(from: provider, type: type)
  }
}

struct ComposerAttachmentPickerPresenter: NativeControlConfiguration {
  enum Kind { case files, photos }
  let kind: Kind
  let files: (Result<[URL], any Error>) -> Void
  let photos: ([any PickedPhoto]) -> Void
  let dismiss: () -> Void
  typealias Coordinator = Void
  typealias Control = Anchor

  func makeControl(context: Context) -> Anchor {
    let view = Anchor(frame: .zero)
    view.configureAccessibility(isElement: false)
    view.hideFromAccessibilityTree()
    return view
  }
  func refresh(_ view: Anchor, context: Context) { view.update(self) }
  static func releaseControl(_ view: Anchor, coordinator: Void) { view.stop() }

  static func makePhotoPicker() -> PHPickerViewController {
    var configuration = PHPickerConfiguration()
    (configuration.selectionLimit, configuration.filter) = (0, .any(of: [.images, .videos]))
    return PHPickerViewController(configuration: configuration)
  }

  func pickedMedia(_ providers: [NSItemProvider]) {
    if !providers.isEmpty { photos(providers.map(PickedMediaProvider.init)) }
  }

  final class Anchor: NativeLayoutView, PHPickerViewControllerDelegate {
    fileprivate var request: ComposerAttachmentPickerPresenter?
    private var scheduled = false
    #if os(macOS)
      private var started = false
      private var filePanel: NSOpenPanel?
      private var photoSheet: NSWindow?
    #else
      fileprivate var picker: UIViewController?
      fileprivate var finishing = false
    #endif

    override init(frame: CGRect) {
      super.init(frame: frame)
      hitTestBehavior = .ignoreAll
      attachmentDidChange = { [weak self] attached in if attached { self?.schedule() } }
    }

    func update(_ request: ComposerAttachmentPickerPresenter) {
      #if os(iOS)
        guard picker == nil else { return }
      #endif
      self.request = request
      schedule()
    }

    private func schedule() {
      #if os(macOS)
        let busy = started
      #else
        let busy = picker != nil
      #endif
      guard !busy, !scheduled, request != nil, isAttachedToWindow else { return }
      scheduled = true
      MainRunLoop.perform { [weak self] in MainActor.assumeIsolated { self?.present() } }
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
      finishPhotos(picker, providers: results.map(\.itemProvider))
    }

    #if os(macOS)
      private func present() {
        scheduled = false
        guard !started, let request, let owner = unsafe window else { return }
        started = true
        switch request.kind {
        case .files:
          let panel = NSOpenPanel()
          (panel.canChooseFiles, panel.canChooseDirectories, panel.allowsMultipleSelection) = (
            true, false, true
          )
          panel.allowedContentTypes = [.item]
          filePanel = panel
          panel.beginSheetModal(for: owner) { [weak self] response in
            guard let self, let request = self.request, let panel = self.filePanel else { return }
            self.filePanel = nil
            switch response {
            case .OK: request.files(.success(panel.urls))
            case .cancel: break
            default: request.files(.failure(CocoaError(.fileReadUnknown)))
            }
            request.dismiss()
          }
        case .photos:
          let picker = ComposerAttachmentPickerPresenter.makePhotoPicker()
          picker.delegate = self
          let sheet = NSWindow(contentViewController: picker)
          sheet.title = String(localized: "Photos")
          photoSheet = sheet
          owner.beginSheet(sheet) { [weak self] _ in
            guard let self, self.photoSheet === sheet else { return }
            self.photoSheet = nil
            self.request?.dismiss()
          }
        }
      }

      func finishPhotos(_ picker: PHPickerViewController, providers: [NSItemProvider]) {
        guard let sheet = photoSheet, sheet.contentViewController === picker,
          let owner = sheet.sheetParent
        else { return }
        picker.delegate = nil
        request?.pickedMedia(providers)
        owner.endSheet(sheet)
      }

      fileprivate func stop() {
        request = nil
        filePanel?.cancel(nil)
        filePanel = nil
        if let sheet = photoSheet {
          (sheet.contentViewController as? PHPickerViewController)?.delegate = nil
          sheet.sheetParent?.endSheet(sheet)
          photoSheet = nil
        }
      }
    #else
      private func present() {
        scheduled = false
        guard let request, picker == nil, window?.rootViewController != nil else { return }
        let controller: UIViewController
        switch request.kind {
        case .files:
          let documents = UIDocumentPickerViewController(
            forOpeningContentTypes: [.item], asCopy: false)
          (documents.allowsMultipleSelection, documents.delegate) = (true, self)
          controller = documents
        case .photos:
          let photos = ComposerAttachmentPickerPresenter.makePhotoPicker()
          photos.delegate = self
          controller = photos
        }
        picker = controller
        presentFromFront(controller)
        controller.presentationController?.delegate = self
      }

      func finishPhotos(_ controller: PHPickerViewController, providers: [NSItemProvider]) {
        guard controller === picker, !finishing else { return }
        request?.pickedMedia(providers)
        finish(controller)
      }

      fileprivate func finish(_ controller: UIViewController) {
        guard !finishing, controller === picker, let request else { return }
        finishing = true
        let dismissed = { [weak self] in
          guard let self, self.picker === controller else { return }
          (self.picker, self.request, self.finishing) = (nil, nil, false)
          request.dismiss()
        }
        if controller.presentingViewController != nil && !controller.isBeingDismissed {
          controller.dismiss(animated: true, completion: dismissed)
        } else { dismissed() }
      }

      fileprivate func stop() {
        request = nil
        if let picker, picker.presentingViewController != nil, !picker.isBeingDismissed {
          picker.dismiss(animated: false)
        }
        picker = nil
      }
    #endif
  }
}

#if os(iOS)
  extension ComposerAttachmentPickerPresenter.Anchor: UIDocumentPickerDelegate,
    UIAdaptivePresentationControllerDelegate
  {
    func documentPicker(
      _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
    ) {
      guard controller === picker, !finishing else { return }
      if !urls.isEmpty { request?.files(.success(urls)) }
      finish(controller)
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
      finish(controller)
    }
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
      finish(presentationController.presentedViewController)
    }
  }
#endif

@MainActor
func composerChipStrip<Element>(
  _ items: [Element], in context: NativeViewContext,
  build: (Element) -> (id: String, body: [(view: NativeView, width: CGFloat?)], remove: NativeView?)
) -> NativeView {
  let list = NativeStack(
    .horizontal, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.tiny))
  for item in items {
    let spec = build(item)
    let chip = NativeStack(
      .horizontal, spacing: Theme.Spacing.extraSmall,
      insets: .init(horizontal: Theme.Spacing.small, vertical: Theme.Spacing.extraSmall))
    chip.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
    for part in spec.body { chip.append(part.view, fixed: part.width) }
    if let remove = spec.remove { chip.append(remove) }
    list.append(chip.named(spec.id))
  }
  return NativeScrollPane(content: list, axis: .horizontal)
}

enum ComposerKeyboardKind { case url, numberPad }

class ComposerInteractiveRow: NativeLayoutView {
  var onRowActivate: (() -> Bool)?
  #if os(macOS)
    let button = MacPressButton()

    func installRowButton(restrictAccessibilityChildren: Bool = false) {
      (button.isBordered, button.title, button.target, button.action) = (
        false, "", self, #selector(triggerRowActivation)
      )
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
      if enabled { accessibilityTraits.remove(.notEnabled) } else {
        accessibilityTraits.insert(.notEnabled)
      }
    }

    func placeRowButton(in rect: CGRect) {}
    override func accessibilityActivate() -> Bool { onRowActivate?() ?? false }
  #endif
}

enum ComposerPlatform {
  #if os(macOS)
    static let layoutStyleDefault: ComposerLayoutStyle = .card
    static let requiresCommandForReturn = false
    static let prRowBottomGap: CGFloat = Theme.Spacing.small
    static let attachmentMinTarget: CGFloat = 20
    static let queueButtonMinHeight: CGFloat = 22
    static let completionMinButtonHeight: CGFloat = 24
    static var draftTextColor: NativeColor { .textColor }
    static func hidesExpandButton(_ button: NativeComposerEditorButton?) -> Bool { button == nil }
    static func startSystemDictation() -> Bool {
      NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil)
    }
    static func pasteFromGeneralPasteboard(_ paste: ([NSItemProvider]) -> Void) {
      _ = PasteboardImages.handlePaste(from: .general, paste: paste, pasteText: { _ in false })
    }
    static func configureProgressValue(_ view: NativeView, percent: Int) {
      view.setAccessibilityRole(.progressIndicator)
      view.setAccessibilityValue(percent)
      view.setAccessibilityMinValue(0)
      view.setAccessibilityMaxValue(100)
    }
    static func completionFontSizes(in context: NativeViewContext) -> (
      title: CGFloat, detail: CGFloat
    ) { (12, 10) }
    static func configureMenuTrigger(_ trigger: ContentAction) {}
    static func setKeyboardType(_ field: ContentField, kind: ComposerKeyboardKind) {}
    static func configureStartCardSurface(
      on card: NativeStack, background: ThemeBackdrop, radius: CGFloat, focused: Bool,
      in context: NativeViewContext
    ) {
      if let surface = card.backdrop as? NewSessionSurface {
        surface.configure(in: context, focused: focused)
      } else { card.backdrop = NewSessionSurface(.prompt, in: context, focused: focused) }
    }
    static func subagentFirstLine(name: NativeFont, status: NativeFont, busy: Bool) -> CGFloat { 15 }
    static func subagentHeight(
      hasSubtitle: Bool, busy: Bool, firstLine: CGFloat, tool: NativeFont
    ) -> CGFloat { hasSubtitle ? 46 : 31 }
  #else
    static let layoutStyleDefault: ComposerLayoutStyle = .touch
    static let requiresCommandForReturn = true
    static let prRowBottomGap: CGFloat = 0
    static let attachmentMinTarget: CGFloat = Theme.Control.target
    static let queueButtonMinHeight: CGFloat = 44
    static let completionMinButtonHeight: CGFloat = 44
    static var draftTextColor: NativeColor { .label }
    static func hidesExpandButton(_ button: NativeComposerEditorButton?) -> Bool {
      button?.shortcutOnly != false
    }
    static func startSystemDictation() -> Bool { false }
    static func pasteFromGeneralPasteboard(_ paste: ([NSItemProvider]) -> Void) {
      paste(UIPasteboard.general.itemProviders)
    }
    static func configureProgressValue(_ view: NativeView, percent: Int) {}
    static func completionFontSizes(in context: NativeViewContext) -> (
      title: CGFloat, detail: CGFloat
    ) { (context.font(.callout).pointSize, context.font(.caption1).pointSize) }
    static func configureMenuTrigger(_ trigger: ContentAction) { trigger.configuration = nil }
    static func setKeyboardType(_ field: ContentField, kind: ComposerKeyboardKind) {
      field.field.keyboardType = kind == .url ? .URL : .numberPad
    }
    static func configureStartCardSurface(
      on card: NativeStack, background: ThemeBackdrop, radius: CGFloat, focused: Bool,
      in context: NativeViewContext
    ) {
      background.configure(.card(), in: context, radius: radius)
      card.backdrop = background
    }
    static func subagentFirstLine(name: NativeFont, status: NativeFont, busy: Bool) -> CGFloat {
      ceil(max(name.lineHeight, status.lineHeight)) + (busy ? 9.5 : 0)
    }
    static func subagentHeight(
      hasSubtitle: Bool, busy: Bool, firstLine: CGFloat, tool: NativeFont
    ) -> CGFloat {
      firstLine + (hasSubtitle ? Theme.Spacing.tiny + round(tool.lineHeight) : 0) + 2
        * Theme.Spacing.small
    }
  #endif
}

#if os(macOS)
  typealias ComposerPanGesture = NSPanGestureRecognizer
  var composerIsDictating: Bool { false }
  extension NativeColor {
    static var composerSelectionFill: NativeColor {
      NSColor.selectedContentBackgroundColor.withAlphaComponent(0.18)
    }
  }
  extension NativeView {
    var composerLayer: CALayer? {
      wantsLayer = true
      return layer
    }
    func hideFromAccessibilityTree() { setAccessibilityChildren([]) }
    func hideControlCellAccessibility() { (self as? NSControl)?.cell?.setAccessibilityElement(false) }
    func clearAccessibilityLabel() { setAccessibilityLabel(nil) }
  }
  extension ContentButton { func cancelActivePress() { cancelPress() } }
  extension NativeButton { func setSymbolTint(_ color: NativeColor?) { contentTintColor = color } }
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
  extension NativeColor { static var composerSelectionFill: NativeColor { .tertiarySystemFill } }
  extension NativeView {
    var composerLayer: CALayer? { layer }
    func hideFromAccessibilityTree() {
      (isUserInteractionEnabled, accessibilityElementsHidden) = (false, true)
    }
    func hideControlCellAccessibility() {}
    func clearAccessibilityLabel() { accessibilityLabel = nil }
  }
  extension ContentButton { func cancelActivePress() {} }
  extension NativeButton {
    func setSymbolTint(_ color: NativeColor?) {
      tintColor = color
      configuration?.baseForegroundColor = color
    }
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
