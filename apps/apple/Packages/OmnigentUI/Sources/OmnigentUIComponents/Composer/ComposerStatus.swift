import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import QuartzCore
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Menus can stay open while the host supplies a new set of actions for the same visible choices.
final class ComposerMenuBindings {
  private(set) var current = ComposerActions(send: {})

  func update(_ actions: ComposerActions) { current = actions }

  var forwarded: ComposerActions {
    var result = ComposerActions(send: {})
    if current.selectAgent != nil {
      result.selectAgent = { [weak self] in self?.current.selectAgent?($0) }
    }
    if current.selectModel != nil {
      result.selectModel = { [weak self] in self?.current.selectModel?($0) }
    }
    if current.selectEffort != nil {
      result.selectEffort = { [weak self] in self?.current.selectEffort?($0) }
    }
    let extras = current.extras
    if extras.createAgent != nil {
      result.extras.createAgent = { [weak self] in self?.current.extras.createAgent?() }
    }
    if extras.importAgentBundle != nil {
      result.extras.importAgentBundle = { [weak self] in self?.current.extras.importAgentBundle?() }
    }
    if extras.setSmartRouting != nil {
      result.extras.setSmartRouting = { [weak self] in self?.current.extras.setSmartRouting?($0) }
    }
    if extras.selectHost != nil {
      result.extras.selectHost = { [weak self] in self?.current.extras.selectHost?($0) }
    }
    if extras.connectHost != nil {
      result.extras.connectHost = { [weak self] in self?.current.extras.connectHost?() }
    }
    result.extras.isPlanOn = extras.isPlanOn
    if extras.togglePlan != nil {
      result.extras.togglePlan = { [weak self] in self?.current.extras.togglePlan?() }
    }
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
      agent = actions.selectAgent != nil
      model = actions.selectModel != nil
      effort = actions.selectEffort != nil
      create = actions.extras.createAgent != nil
      bundle = actions.extras.importAgentBundle != nil
      routing = actions.extras.setSmartRouting != nil
      host = actions.extras.selectHost != nil
      connect = actions.extras.connectHost != nil
      plan = actions.extras.isPlanOn
      canTogglePlan = actions.extras.togglePlan != nil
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
  let locale: Locale
  let flat: Bool
  let theme: OmnigentTheme
  let modelInToolbar: Bool
  let approvalsInToolbar: Bool
  let managesHosts: Bool

  init(_ context: NativeViewContext) {
    appearance = context.transcriptAppearance
    layout = context.composerLayoutStyle
    width = context.layoutWidth
    size = context.dynamicTypeSize
    dark = context.isDark
    rtl = context.isRightToLeft
    enabled = context.isEnabled
    portrait = context.usesPhonePortraitComposer
    locale = context.locale
    flat = context.flattensGlass
    theme = context.omnigentTheme
    modelInToolbar = context.showsModelInSessionToolbar
    approvalsInToolbar = context.showsApprovalsInSessionToolbar
    managesHosts = context.remoteHostProviderSource != nil
  }
}

/// A stable layout for the touch tray, desktop footer or CLI status line. The live regions
/// have independent content so activity changes do not replace menus or dismiss popovers.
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

  init(_ kind: Kind) {
    self.kind = kind
    indicators = ComposerIndicatorsView.Body(wraps: kind == .footer)
    super.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private struct Usage: Equatable {
    let fraction: Double?
    let tokens: ContextTokens?
  }

  private struct Layout: Equatable {
    let style: ComposerBarStyle
    let options: ComposerMenuBindings.Options
    let purpose: ComposerPurpose
    let hosts: ComposerHosts?
    let hasModel: Bool
    let context: ExecutionContext?
    let directory: String?
    let branch: String?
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
    isEditable: Bool, details: Bool = false, warnings: [String] = [],
    build: () -> NativeView
  ) {
    menus.update(actions)
    let tray = state.tray
    let links = actions.extras.indicators
    let cli = kind == .cli
    var items = tray?.indicators ?? .init()
    if cli { items.goal = nil }
    let key = Layout(
      style: ComposerBarStyle(context), options: .init(actions), purpose: state.purpose,
      hosts: state.hosts, hasModel: state.configuration != nil, context: state.context,
      directory: tray?.directory, branch: tray?.branch, hasIndicators: !items.isEmpty,
      hasRequests: tray?.pullRequest != nil, hasUsage: tray?.contextFraction != nil,
      hasGoal: cli && tray?.indicators.goal != nil,
      hasApproval: cli ? state.approvalModes?.selected != nil : state.approvalModes != nil,
      isEditable: isEditable, readOnly: state.isReadOnly,
      running: cli && state.isRunning, fillsWindow: context.composerFillsWindow,
      details: details, warnings: warnings, palette: cli ? context.cliPalette : nil)
    let restyle = layout?.style != key.style || layout?.palette != key.palette
    configureUsage(tray, restyle: restyle, in: context)
    if cli { configureGoal(tray?.indicators.goal, restyle: restyle, in: context) }
    indicators.apply(.init(indicators: items, actions: links, wraps: kind == .footer), in: context)
    if let tray, let label = tray.pullRequest {
      ComposerPullRequestChip(
        label: label, status: tray.pullRequestStatus, preview: tray.pullRequestPreview,
        open: links.openPullRequests, openOne: links.openPullRequest
      ).mount(in: requests, context: context)
    } else {
      requests.content = nil
    }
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
      if kind == .cli { return CLIStatusLine.contextUsage(fraction, in: context) }
      return ComposerTrayView.contextUsage(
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
    let enabled = layout.isEditable && context.isEnabled && (!cli || !layout.readOnly)
    let values = context.setting(\.isEnabled, enabled)
    if menu.showsAgent {
      model.content = menu.makeView(in: values)
      return
    }
    mountModelMenu(menu, cli: cli, in: values)
  }

  private func configureGoal(_ current: ComposerGoal?, restyle: Bool, in context: NativeViewContext)
  {
    let enabled = menus.current.extras.indicators.openGoal != nil
    guard restyle || lastGoal != current || canOpenGoal != enabled else { return }
    lastGoal = current
    canOpenGoal = enabled
    var open: (@MainActor () -> Void)?
    if enabled { open = { [weak menus] in menus?.current.extras.indicators.openGoal?() } }
    goal.content = current.map {
      ComposerGoalButton(goal: $0, open: open).makeView(in: context)
    }
  }

  private var approvalLabel: ApprovalModeOption?

  private func configureApproval(
    _ modes: ApprovalModes?, editable: Bool, restyle: Bool, in context: NativeViewContext
  ) {
    guard let modes, kind != .tray else {
      approvalLabel = nil
      approvals.content = nil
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
    } else {
      approvalLabel = nil
      let style: NativeApprovalMenu.Style =
        kind == .cli
        ? .statusLine(points: CLIFontSize(context).points) : .footer
      let enabled = context.isEnabled && (kind == .cli || editable) && select != nil
      approvals.mount(
        NativeApprovalMenu(modes: modes, style: style, select: select),
        in: context.setting(\.isEnabled, enabled))
    }
  }
}

/// The delivery state above the composer: an uncertain send (blocking until acknowledged) or a
/// failed one. A failed message that could not return to the field, as the user had typed since,
/// is offered here: Restore puts it back and Discard drops it.
struct DeliveryBanner {
  let delivery: DeliveryState
  let acknowledge: (@MainActor () -> Void)?
  let dismiss: (@MainActor () -> Void)?
  /// Puts the offered message back in the field; `nil` when none is offered.
  var restore: (@MainActor () -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView? {
    switch delivery {
    case .idle, .sending:
      return nil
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

/// A photo the system picker returned, which the app reads on demand.
protocol PickedPhoto {
  var supportedContentTypes: [UTType] { get }
  func loadData() async throws -> Data?
}

/// The composer's file importer and photo picker. What they return, read or not, goes to `loaded`.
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
      ) {
        if files { isImporting = false } else { isPickingPhotos = false }
      }.makeView(in: context)
    }
  }

  func filesPicked(_ result: Result<[URL], any Error>) {
    switch result {
    case .success(let urls):
      loaded(AttachmentLoading.Result(inputs: urls.map { .file(url: $0) }))
    case .failure(let error):
      let message = "Could not open the files: \(error.localizedDescription)"
      loaded(AttachmentLoading.Result(failures: [message]))
    }
  }

  private func photosPicked(_ items: [any PickedPhoto]) {
    guard !items.isEmpty else { return }
    Task { loaded(await AttachmentLoading.photos(items)) }
  }
}

/// Loads picked photos and pasted items into attachment inputs, collecting every failure.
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
      } catch {
        result.failures.append("Photo \(offset + 1): \(error.localizedDescription)")
      }
    }
    return result
  }

  /// Why a paste attached nothing: the composer takes no attachments now.
  static func unavailable(_ reason: String?) -> String {
    ["This conversation can't take attachments right now.", reason]
      .compactMap { $0 }.joined(separator: " ")
  }

  static func providers(_ providers: [NSItemProvider]) async -> Result {
    var result = Result()
    for (offset, provider) in providers.enumerated() {
      do {
        result.inputs.append(try await ItemProviderLoader.load(provider, index: offset))
      } catch {
        result.failures.append(error.localizedDescription)
      }
    }
    return result
  }
}

#if os(macOS)
  typealias ComposerPanGesture = NSPanGestureRecognizer

  extension ComposerStatus {
    fileprivate func mountModelMenu(
      _ menu: ConfigurationMenu, cli: Bool, in values: NativeViewContext
    ) {
      // Let the footer measure the full label before deciding whether to use a second row.
      let style: MacConfigurationMenu.Style =
        cli ? .statusLine(points: CLIFontSize(values).points) : .footer(modelWidth: nil)
      model.mount(MacConfigurationMenu(menu: menu, style: style), in: values)
    }
  }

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
    func setAccessibilityGroup(children: [NativeView]? = nil) {
      configureAccessibility(role: .group, isElement: true)
      if let children { setAccessibilityChildren(children) }
    }
    func hideControlCellAccessibility() {
      (self as? NSControl)?.cell?.setAccessibilityElement(false)
    }
    func layoutNow() { layoutSubtreeIfNeeded() }
  }

  extension ContentButton {
    func setButtonTint(_ color: NativeColor?) { contentTintColor = color }
    func cancelActivePress() { cancelPress() }
  }

  extension NativeSpinner {
    func setIndicatorTint(_ color: NativeColor) {}
  }

  extension NativeIcon {
    func scaleDown() { imageScaling = .scaleProportionallyDown }
  }

  extension NativeScrollPane {
    func hideHorizontalScroller() {
      scrollView.hasHorizontalScroller = false
      scrollView.scrollerStyle = .overlay
    }
  }

  var composerIsDictating: Bool { false }
#else
  typealias ComposerPanGesture = UIPanGestureRecognizer

  extension ComposerStatus {
    fileprivate func mountModelMenu(
      _ menu: ConfigurationMenu, cli: Bool, in values: NativeViewContext
    ) {
      model.content = cli ? CLIStatusLine.model(menu, in: values) : menu.makeView(in: values)
    }
  }

  extension NativeColor {
    static var composerSelectionFill: NativeColor { .tertiarySystemFill }
  }

  extension NativeView {
    var composerLayer: CALayer? { layer }
    func hideFromAccessibilityTree() {
      isUserInteractionEnabled = false
      accessibilityElementsHidden = true
    }
    func setAccessibilityGroup(children: [NativeView]? = nil) {
      accessibilityContainerType = .semanticGroup
      if let children { accessibilityElements = children }
    }
    func hideControlCellAccessibility() {}
    func layoutNow() { layoutIfNeeded() }
  }

  extension ContentButton {
    func setButtonTint(_ color: NativeColor?) { tintColor = color }
    func cancelActivePress() {}
  }

  extension NativeSpinner {
    func setIndicatorTint(_ color: NativeColor) {
      (subviews.first as? UIActivityIndicatorView)?.color = color
    }
  }

  extension NativeIcon {
    func scaleDown() {}
  }

  extension NativeScrollPane {
    func hideHorizontalScroller() {
      scrollView.showsHorizontalScrollIndicator = false
    }
  }

  var composerIsDictating: Bool { SpeechDictation.shared.isListening }
#endif
