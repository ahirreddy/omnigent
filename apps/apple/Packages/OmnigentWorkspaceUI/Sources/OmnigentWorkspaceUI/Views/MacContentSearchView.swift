#if os(macOS)
  public import AppKit
  import SwiftUI

  struct MacContentSearchPanel: NSViewRepresentable {
    let panel: ContentSearchPanel
    func makeNSView(context: Context) -> MacContentSearchView { MacContentSearchView() }
    func updateNSView(_ view: MacContentSearchView, context: Context) {
      panel.update(view, environment: context.environment)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MacContentSearchView, context: Context)
      -> CGSize?
    {
      proposal.replacingUnspecifiedDimensions(by: .zero)
    }
  }

  /// The content search fields, search status and file results for an AppKit inspector.
  public final class MacContentSearchView: NSView {
    private let form = MacContentSearchForm()
    private let divider = NSBox()
    private let symbol = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let spinner = NSProgressIndicator()
    private let count = NSTextField(labelWithString: "")
    private let warning = NSTextField(wrappingLabelWithString: "")
    private let warningBar = NSView()
    private let warningIcon = NSImageView()
    private var results: MacSearchResultsTable.Coordinator?
    private var showingResults = false
    private var hasWarning = false
    private var mode: Status?

    public override var isFlipped: Bool { true }

    public override init(frame: NSRect) {
      super.init(frame: frame)
      divider.boxType = .separator
      symbol.contentTintColor = .secondaryLabelColor
      symbol.setAccessibilityElement(false)
      title.alignment = .center
      title.font = .systemFont(ofSize: 15, weight: .semibold)
      message.textColor = .secondaryLabelColor
      message.alignment = .center
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.isDisplayedWhenStopped = false
      spinner.setAccessibilityLabel("Searching")
      count.font = .preferredFont(forTextStyle: .caption1)
      count.textColor = .secondaryLabelColor
      warning.font = .preferredFont(forTextStyle: .caption1)
      warning.textColor = .secondaryLabelColor
      warningBar.wantsLayer = true
      warningIcon.image = NSImage(
        systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
      warningIcon.contentTintColor = .secondaryLabelColor
      warningIcon.setAccessibilityElement(false)
      warningBar.addSubview(warningIcon)
      warningBar.addSubview(warning)
      for view in [form, divider, symbol, title, message, spinner, count, warningBar] as [NSView] {
        addSubview(view)
      }
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      setAccessibilityIdentifier("workspace.search")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      model: ContentSearchModel, source: any WorkspaceDataSource, actions: WorkspaceActions,
      onOpen: @escaping (ContentMatch) -> Void, environment: EnvironmentValues
    ) {
      form.show(
        model, enabled: environment.isEnabled,
        rightToLeft: environment.layoutDirection == .rightToLeft)
      warningBar.layer?.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.12).cgColor
      let direction: NSUserInterfaceLayoutDirection =
        environment.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
      if userInterfaceLayoutDirection != direction {
        userInterfaceLayoutDirection = direction
        count.alignment = direction == .rightToLeft ? .right : .left
        warning.alignment = count.alignment
        needsLayout = true
      }
      if case .loaded(let result) = model.state, !result.files.isEmpty {
        showStatus(nil)
        let table = results ?? MacSearchResultsTable.Coordinator()
        if results == nil {
          results = table
          addSubview(table.scroll)
        }
        table.update(
          .init(result: result, model: model, source: source, actions: actions, onOpen: onOpen),
          environment: environment)
        let total = "\(result.matchCount) results in \(result.files.count) files"
        if count.stringValue != total { count.stringValue = total }
        let notice = result.warning ?? (result.truncated ? "Results are partial." : nil)
        if warning.stringValue != notice ?? "" || hasWarning != (notice != nil) {
          hasWarning = notice != nil
          warning.stringValue = notice ?? ""
          needsLayout = true
        }
        setResultsVisible(true)
      } else {
        setResultsVisible(false)
        showStatus(Status(model))
      }
    }

    private func setResultsVisible(_ visible: Bool) {
      if showingResults != visible {
        showingResults = visible
        needsLayout = true
      }
      results?.scroll.isHidden = !visible
      count.isHidden = !visible
      warningBar.isHidden = !visible || !hasWarning
    }

    private struct Status: Equatable {
      var symbol: String?
      var title = ""
      var message = ""
      var busy = false
      var selectable = false

      init(_ model: ContentSearchModel) {
        switch model.state {
        case .idle:
          symbol = "text.magnifyingglass"
          title = "Search File Contents"
          message = "Find text across the session's workspace."
        case .loading:
          busy = true
          title = "Searching"
        case .failed(let error):
          symbol = error.symbol
          title = error.presentationTitle
          message = error.displayMessage
          selectable = true
        case .loaded(let result):
          symbol = "magnifyingglass"
          title = "No Matches"
          message =
            result.truncated
            ? "The search stopped early, so a match may still exist."
            : "Nothing matches \"\(model.searchedQuery?.query ?? "")\"."
        }
      }
    }

    private func showStatus(_ next: Status?) {
      if mode == next, symbol.isHidden == (next?.symbol == nil), title.isHidden == (next == nil) {
        return
      }
      mode = next
      symbol.isHidden = next?.symbol == nil
      if let name = next?.symbol {
        symbol.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
      }
      title.isHidden = next == nil
      title.stringValue = next?.title ?? ""
      message.isHidden = next?.message.isEmpty != false
      message.stringValue = next?.message ?? ""
      message.isSelectable = next?.selectable == true
      if next?.busy == true { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
      needsLayout = true
    }

    public override func layout() {
      super.layout()
      let width = bounds.width
      let formHeight = min(bounds.height, form.intrinsicContentSize.height)
      form.frame = NSRect(x: 0, y: 0, width: width, height: formHeight)
      divider.frame = NSRect(x: 0, y: formHeight, width: width, height: 1)
      var top = formHeight + 1
      let inner = max(0, width - 20)
      if showingResults {
        if hasWarning {
          let textWidth = max(0, inner - 20)
          let height = max(14, labelHeight(warning, width: textWidth))
          warningBar.frame = NSRect(x: 0, y: top, width: width, height: height + 10)
          let rtl = userInterfaceLayoutDirection == .rightToLeft
          warningIcon.frame = NSRect(
            x: rtl ? width - 24 : 10, y: (height - 14) / 2 + 5, width: 14, height: 14)
          warning.frame = NSRect(x: rtl ? 10 : 30, y: 5, width: textWidth, height: height)
          top += height + 10
        }
        let height = count.intrinsicContentSize.height
        count.frame = NSRect(x: 10, y: top + 4, width: inner, height: height)
        top += height + 8
        results?.scroll.frame = NSRect(
          x: 0, y: top, width: width, height: max(0, bounds.height - top))
      } else {
        let descriptionHeight = message.isHidden ? 0 : labelHeight(message, width: inner)
        let iconHeight: CGFloat = mode?.busy == true ? 16 : 28
        let titleHeight = title.intrinsicContentSize.height
        let stack =
          iconHeight + 6 + titleHeight + (descriptionHeight == 0 ? 0 : 4 + descriptionHeight)
        let stackTop = top + max(0, (bounds.height - top - stack) / 2)
        let iconFrame = NSRect(
          x: (width - iconHeight) / 2, y: stackTop, width: iconHeight, height: iconHeight)
        spinner.frame = iconFrame
        symbol.frame = iconFrame
        title.frame = NSRect(x: 10, y: stackTop + iconHeight + 6, width: inner, height: titleHeight)
        message.frame = NSRect(
          x: 10, y: title.frame.maxY + 4, width: inner, height: descriptionHeight)
      }
    }

    private func labelHeight(_ field: NSTextField, width: CGFloat) -> CGFloat {
      ceil(
        field.cell?.cellSize(
          forBounds: NSRect(x: 0, y: 0, width: width, height: CGFloat.greatestFiniteMagnitude)
        ).height ?? 0)
    }
  }
#endif
