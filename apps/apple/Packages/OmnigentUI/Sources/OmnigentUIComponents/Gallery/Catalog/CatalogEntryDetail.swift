import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The control pane and preview follow only the selection and rendering traits. Local edits
/// inside a page are observed by that page, without rebuilding its canvas.
final class CatalogEntryDetail: NativeSlot {
  private struct Display: Equatable {
    let selection: String?
    let state: String?
    let live: Bool
    let allStates: Bool
    let traits: [CatalogTraits]
    let frames: Bool
    let fit: Bool
  }

  private let session: CatalogSession
  private let context: NativeViewContext
  private let observation = NativeObservation()

  init(session: CatalogSession, in context: NativeViewContext) {
    self.session = session
    self.context = context
    super.init(frame: .zero)
    observation.bind {
      let settings = session.settings
      let screen = settings.screen(for: session.entry?.canvas ?? .anyDevice)
      return Display(
        selection: session.selection, state: session.step, live: session.live,
        allStates: settings.showsAllStates,
        traits: settings.appearance.schemes.map { settings.traits($0, screen: screen) },
        frames: settings.showsFrame, fit: settings.fitsPages)
    } update: { [weak self] _ in
      self?.refresh()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func refresh() {
    guard let entry = session.entry else {
      content = context.formSection(
        "Choose an Entry",
        views: [context.formDetail(CatalogSidebar.summary(GalleryCatalog.entries))])
      return
    }
    let all = entry.section == .components && session.settings.showsAllStates
    let column = NativeStack(views: [header(entry, showsPicker: !all), contentDivider()])
    let preview: NativeView
    if session.live, let live = entry.live {
      preview = session.liveView(
        live, screen: session.settings.screen(for: entry.canvas), in: context)
    } else {
      let selected = entry.state(session.step).map { [$0] } ?? []
      let grid = CatalogStateGrid(
        entry: entry, states: all ? entry.states : selected, settings: session.settings, in: context
      )
      if entry.section == .flows {
        preview = CatalogFlowDetail(entry: entry, session: session, canvas: grid, in: context)
      } else {
        preview = grid
      }
    }
    column.append(preview, share: 1)
    content = column
  }

  private func header(_ entry: CatalogEntry, showsPicker: Bool) -> NativeView {
    let column = NativeStack(
      spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.extraLarge, vertical: Theme.Spacing.medium))
    let title = contentLabel(entry.title, font: context.font(.title2, weight: .semibold))
    if entry.live != nil {
      let live = NativeValue<Int>(
        get: { [session] in session.live ? 1 : 0 }, set: { [session] in session.live = $0 == 1 })
      let mode = ContentSegments(
        "Mode", labels: [entry.section == .flows ? "Steps" : "States", "Live"], selection: live,
        in: context)
      mode.content?.identify("gallery-mode")
      column.append(ContentPair(title, mode))
    } else {
      column.append(title)
    }
    column.append(contentLabel(entry.summary, font: context.font(.body), color: .secondaryText))
    let metadata = NativeStack(.horizontal, spacing: 8)
    metadata.append(context.formDetail("\(entry.section.title) · \(entry.area.title)"))
    metadata.append(
      contentLabel(
        entry.id, font: .monospacedSystemFont(ofSize: 11, weight: .regular),
        color: .secondaryText, lines: 1), share: 1)
    column.append(metadata)
    if showsPicker, entry.section != .flows {
      if entry.states.count > 1, !session.live {
        let selected = NativeValue(
          get: { [session] in entry.state(session.step)?.id ?? "" },
          set: { [session] in session.step = $0 })
        column.append(
          context.formChoice(
            "State", selection: selected, options: entry.states.map { ($0.id, $0.title) },
            identifier: "gallery-state"))
      }
      if let note = entry.state(session.step)?.note {
        column.append(contentCaption(note, symbol: "lightbulb", in: context))
      }
    }
    return column
  }
}

/// Two-axis scrolling keeps fixed-size components at their natural widths.
private final class CatalogStateGrid: NativeLayoutView {
  private let document = NativeStack(
    spacing: Theme.Spacing.section, insets: .init(Theme.Spacing.extraLarge), alignment: .start)
  private let scroll = NativeScrollView(frame: .zero)
  private let page: CatalogLayout
  private let fit: Bool
  private let schemes: [InterfaceScheme]
  private var previews: [CatalogScaledCanvas] = []

  init(
    entry: CatalogEntry, states: [CatalogState], settings: CatalogSettings,
    in context: NativeViewContext
  ) {
    let screen = settings.screen(for: entry.canvas)
    page = CatalogLayout(canvas: entry.canvas, screen: screen, framed: settings.showsFrame)
    fit = page.isPage && settings.fitsPages
    schemes = settings.appearance.schemes
    super.init(frame: .zero)
    addSubview(scroll)
    #if os(macOS)
      scroll.hasVerticalScroller = true
      scroll.hasHorizontalScroller = true
      scroll.autohidesScrollers = true
      scroll.drawsBackground = false
      scroll.documentView = document
    #else
      scroll.contentInsetAdjustmentBehavior = .never
      scroll.addSubview(document)
    #endif
    document.sizeDidChange = { [weak self] in self?.requestLayout() }
    for state in states {
      let section = NativeStack(spacing: Theme.Spacing.small, alignment: .start)
      if states.count > 1 {
        section.append(context.formHeading(state.title))
        if let note = state.note { section.append(context.formDetail(note)) }
      }
      let row = NativeStack(
        page.isPage || page.width * 2 < 1500 ? .horizontal : .vertical,
        spacing: Theme.Spacing.extraLarge, alignment: .start)
      for scheme in schemes {
        row.append(preview(state, scheme: scheme, settings: settings, in: context))
      }
      section.append(row)
      document.append(section)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func preview(
    _ state: CatalogState, scheme: InterfaceScheme, settings: CatalogSettings,
    in context: NativeViewContext
  ) -> NativeView {
    let screen = page.screen
    let canvas = CatalogCanvasView(
      state: state, context: settings.context(screen, in: context),
      traits: settings.traits(scheme, screen: screen), layout: page)
    let preview = CatalogScaledCanvas(canvas)
    let layer = preview.catalogLayer
    if !page.isFramed {
      layer.masksToBounds = true
      layer.cornerRadius = page.isPage ? screen.cornerRadii.topLeading : Theme.Radius.medium
      layer.borderWidth = 0.5
      layer.borderColor = NativeColor.secondaryText.withAlphaComponent(0.4).cgColor
    }
    if page.isPage {
      layer.shadowColor = NativeColor.black.cgColor
      layer.shadowOpacity = 0.18
      layer.shadowRadius = 16
      layer.shadowOffset = CGSize(width: 0, height: 6)
    }
    previews.append(preview)
    let name = scheme == .dark ? "Dark" : "Light"
    let title =
      page.isPage
      ? contentCaption("\(screen.title) · \(name)", symbol: screen.device.systemImage, in: context)
      : context.formDetail(name)
    return NativeStack(spacing: Theme.Spacing.small, alignment: .start, views: [title, preview])
  }

  override func arrange(in rect: CGRect) {
    scroll.place(in: rect)
    let scale = fit ? page.fitScale(in: rect.size, columns: schemes.count) : 1
    for preview in previews { preview.scale = scale }
    let measured = document.contentSizeThatFits()
    let size = CGSize(
      width: max(rect.width, measured.width), height: max(rect.height, measured.height))
    document.place(in: CGRect(origin: .zero, size: size))
    #if os(iOS)
      scroll.contentSize = size
    #endif
  }
}
