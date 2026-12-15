import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

final class InboxPane: NativeLayoutView {
  private let controller: InboxController
  private let observation = NativeObservation()
  private let background = ThemeBackdrop(.canvas, in: .init())
  private let column = NativeStack()
  private let heading = NativeStack(
    spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
  private let title = contentLabel("Inbox", font: NativeViewContext().font(.title2))
  private let count = contentLabel(
    "", font: NativeViewContext().font(.callout),
    color: .secondaryText, lines: 1)
  private let total = NativeStack(insets: .init(horizontal: Theme.Spacing.small, vertical: 2))
  private let mark = ContentAction("Mark All as Read", in: .init()) {}
  private let filter = NativeSlot(frame: .zero)
  private let needs = contentLabel("", font: NativeViewContext().font(.caption1), lines: 1)
  private let search = NativeSlot(frame: .zero)
  private let banners = NativeSlot(frame: .zero)
  private let list = NativeSlot(frame: .zero)
  private let placeholder = NativeSlot(frame: .zero)
  private var choices: [InboxFilter] = []
  private var context = NativeViewContext()

  init(_ source: InboxView, in environment: NativeViewContext) {
    controller = InboxController(source)
    super.init(frame: .zero)
    addSubview(background)
    addSubview(column)
    addSubview(placeholder)
    let first = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    first.append(title)
    total.append(count)
    first.append(total)
    first.appendSpace()
    first.append(mark)
    heading.append(first)
    let second = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    #if os(macOS)
      second.append(filter)
      title.setAccessibilityRole(.init(rawValue: "AXHeading"))
    #else
      second.append(filter, share: 1)
      title.accessibilityTraits.insert(.header)
    #endif
    second.append(needs)
    heading.append(second)
    heading.append(search)
    heading.append(banners)
    column.append(heading)
    column.append(list, share: 1)
    #if os(macOS)
      let hints = contentLabel(
        "J / K  Move    Return  Open    E or ⌘Return  Approve    E  Mark read    /  Search",
        font: environment.font(.caption1), color: .secondaryText)
      hints.identify("inbox-keyboard-hints")
      column.append(
        NativeStack(insets: .init(Theme.Spacing.small), alignment: .center, views: [hints]))
    #endif
    count.identify("inbox-count")
    mark.identify("inbox-mark-all-read")
    needs.identify("inbox-needs-you-count")
    show(source, in: environment)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ source: InboxView, in environment: NativeViewContext) {
    context = environment
    context.presentationAnchor = self
    background.configure(.canvas, in: context)
    controller.apply(source)
    styleHeader()
    context.pagePaletteActions(on: self) { [weak controller] in
      guard let controller else { return [] }
      return controller.paletteActions(
        for: controller.filtered,
        markAll: controller.markAll(in: controller.filtered))
    }
    observation.bind { [controller] in
      Inputs(controller)
    } update: { [weak self] _ in
      self?.render()
    }
  }

  private struct Inputs: Equatable {
    let filter: InboxFilter
    let search: String
    let selection: String?
    let expanded: Set<String>
    let requestedReply: String?
    let markingAll: Bool
    let commandReturn: Bool
    let searchFocused: Bool
    let focus: Int

    init(_ controller: InboxController) {
      filter = controller.filter
      search = controller.search
      selection = controller.selection
      expanded = controller.expanded
      requestedReply = controller.requestedReply
      markingAll = controller.markingAll
      commandReturn = controller.commandReturn.value
      searchFocused = controller.searchFocused
      focus = controller.listFocusRequest
    }
  }

  private func styleHeader() {
    let state = controller.state
    title.font = context.font(.title2)
    total.isHidden = state.items.isEmpty
    count.font = context.font(.callout, weight: .medium)
    count.setContent(String(state.items.count))
    let summary = InboxTriage.summary(
      state.items, unreadSuggestions: state.unreadSuggestionCount,
      unreadSuggestionsCapped: state.unreadSuggestionsCapped)
    count.explain(summary)
    #if os(macOS)
      count.setAccessibilityLabel(summary)
      total.wantsLayer = true
      total.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
      total.layer?.cornerRadius = 9
    #else
      count.accessibilityLabel = summary
      total.backgroundColor = .quaternarySystemFill
      total.layer.cornerRadius = 9
    #endif
    needs.isHidden = state.needsYouCount == nil
    needs.font = context.font(.caption1)
    needs.textColor = Theme.brandAccent.resolve(in: context)
    if let value = state.needsYouCount {
      needs.setContent("\(value) \(value == 1 ? "needs" : "need") you")
    }
  }

  private func render() {
    #if DEBUG
      RenderTally.count("inbox")
    #endif
    let feed = controller.feed()
    let text = controller.value(\.search)
    let query = SearchField(
      "Search Inbox", text: text, identifier: "inbox-search",
      isFocused: controller.value(\.searchFocused), submit: controller.focusList)
    search.mount(query, in: context)
    showFilters()
    updateMarkButton()
    banners.content = InboxFeedBanners(
      state: controller.state, actions: controller.actions, filter: controller.shownFilter
    ).makeView(in: context)
    banners.isHidden = banners.content == nil
    list.mount(feed, in: context)
    placeholder.content = controller.filtered.isEmpty ? emptyState() : nil
    placeholder.isHidden = placeholder.content == nil
    column.invalidateMeasurement()
  }

  private func showFilters() {
    let options = controller.offered
    guard choices != options else { return }
    choices = options
    let index = NativeValue(
      get: { [controller] in options.firstIndex(of: controller.shownFilter) ?? 0 },
      set: { [controller] index in
        if options.indices.contains(index) { controller.filter = options[index] }
      })
    let control = ContentSegments(
      "Filter", labels: options.map(\.title), selection: index, in: context)
    control.content?.identify("inbox-filter")
    filter.content = control
  }

  private func updateMarkButton() {
    let markAll = controller.markAll(in: controller.filtered)
    mark.invoke = markAll ?? {}
    mark.isHidden = markAll == nil
    mark.isEnabled = context.isEnabled && !controller.markingAll
    let label = controller.markAllTitle
    #if os(macOS)
      mark.title = label
      mark.setAccessibilityLabel(label)
    #else
      mark.configuration?.title = label
      mark.accessibilityLabel = label
    #endif
  }

  private func emptyState() -> NativeView? {
    let state = controller.state
    let searching = !controller.search.isEmpty
    if state.isAssembling || (controller.shownFilter == .advisor && state.advisorTab == .loading),
      !searching
    {
      return LoadingCaptionView(title: "Loading inbox…").named("inbox-loading")
    }
    guard state.failedSessionCount == 0 || searching else { return nil }
    let message = NativeStack(
      spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.large),
      alignment: .center)
    message.append(contentIcon("tray", size: 28))
    message.append(
      contentLabel(
        searching ? "No matching items" : controller.emptyTitle,
        font: context.font(.headline)))
    message.append(
      contentLabel(
        controller.emptyDescription, font: context.font(.body),
        color: .secondaryText))
    return message
  }

  override func arrange(in rect: CGRect) {
    background.place(in: rect)
    let width = min(rect.width, Theme.inboxWidth)
    column.place(
      in: CGRect(x: rect.midX - width / 2, y: rect.minY, width: width, height: rect.height))
    if !placeholder.isHidden {
      let height = heading.contentSizeThatFits(width: width).height
      let body = rect.divided(atDistance: height, from: .minYEdge).remainder
      let size = placeholder.contentSizeThatFits(width: width)
      let labelHeight = min(body.height, max(60, size.height))
      placeholder.place(
        in: CGRect(
          x: rect.midX - width / 2, y: body.midY - labelHeight / 2,
          width: width, height: labelHeight))
    }
  }
}
