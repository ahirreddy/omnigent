import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The commit picker and query stay mounted while the file and match counts change.
final class PullRequestChangesToolbar: NativeSlot {
  struct Controls {
    let sidebar: Bool
    let inline: Bool
    let toggleSidebar: @MainActor () -> Void
    let toggleInline: @MainActor () -> Void
    let focus: NativeValue<Bool>
  }

  private let mode = NativeSlot()
  private let since = NativeSlot()
  private let buttons = NativeSlot()
  private let progress = NativeSlot()
  private let options = NativeSlot()
  private let find = RequestFindBar(frame: .zero)
  private let divider = contentDivider()

  override init(frame: CGRect) {
    super.init(frame: frame)
    let row = FlowLayout(
      spacing: Theme.Spacing.small, views: [mode, since, buttons, progress, options])
    let controls = NativeStack(
      insets: .init(
        horizontal: Theme.Spacing.small,
        vertical: Theme.Spacing.extraSmall), views: [row])
    content = NativeStack(views: [controls, divider, find, contentDivider()])
    identify("pr-changes-toolbar")
  }

  func show(
    _ input: PullRequestChangesView, controls: Controls, in context: NativeViewContext
  ) {
    let state = input.state
    let actions = input.actions
    mode.isHidden = !state.offersCommits || actions.showCommits == nil
    if !mode.isHidden, let show = actions.showCommits {
      let selection = NativeValue(get: { state.showsCommitList ? 1 : 0 }, set: { show($0 == 1) })
      let segments = ContentSegments(
        "Show changes or commits", labels: ["Changes", "Commits"],
        selection: selection, in: context)
      segments.content?.identify("pr-changes-mode")
      mode.content = segments
    }
    since.isHidden = state.changesSince == nil
    if let value = state.changesSince {
      let picker = PullRequestChangesSincePicker(state: value, actions: actions)
      if let view = since.content {
        picker.update(view, in: context)
      } else {
        since.content = picker.makeView(in: context)
      }
    }
    buttons.content = leading(input, controls: controls, in: context)
    buttons.isHidden = buttons.content?.subviews.isEmpty == true
    progress.isHidden = state.progress == nil
    progress.content = state.progress.map {
      PullRequestViewedProgressView(progress: $0, setHide: actions.setHideViewed).makeView(
        in: context)
    }
    options.content = trailing(input, in: context)
    options.isHidden = options.content?.subviews.isEmpty == true
    find.isHidden = state.find?.isOpen != true
    divider.isHidden = find.isHidden
    if let state = state.find, state.isOpen {
      find.show(state, actions: actions, focused: controls.focus, in: context)
    } else {
      controls.focus.value = false
    }
    invalidateMeasurement()
  }

  private func leading(
    _ input: PullRequestChangesView, controls: Controls, in context: NativeViewContext
  ) -> NativeView {
    let state = input.state
    let actions = input.actions
    let bar = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    if state.showsFileControls {
      bar.append(
        ContentAction(
          controls.sidebar ? "Hide file list" : "Show file list",
          symbol: controls.sidebar
            ? "controls.sidebar.leading" : "controls.sidebar.squares.leading",
          iconOnly: true, in: context, action: controls.toggleSidebar))
    }
    if state.canNavigateThreads, let navigate = actions.navigateThread {
      bar.append(
        ContentAction(
          "Previous unresolved conversation", symbol: "chevron.up",
          iconOnly: true, in: context
        ) { navigate(false) })
      bar.append(
        ContentAction(
          "Next unresolved conversation", symbol: "chevron.down",
          iconOnly: true, in: context
        ) { navigate(true) })
    }
    if state.showsFileControls, !controls.sidebar, state.offersFilter, !input.showsCommits {
      bar.append(
        ContentAction(
          controls.inline ? "Hide file filter" : "Show file filter",
          symbol: "line.3.horizontal.decrease", iconOnly: true, in: context,
          action: controls.toggleInline))
    }
    if let find = state.find, !find.isOpen, let setOpen = actions.setFindOpen {
      bar.append(
        ContentAction(
          "Find in changes", symbol: "magnifyingglass", iconOnly: true,
          in: context
        ) {
          controls.focus.value = true
          setOpen(true)
        }.named("pr-find-open"))
    }
    return bar
  }

  private func trailing(_ input: PullRequestChangesView, in context: NativeViewContext)
    -> NativeView
  {
    let state = input.state
    let actions = input.actions
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    if state.isLoadingThreads {
      row.append(
        contentLabel("Loading review threads", font: context.font(.caption1), color: .secondaryText)
      )
      row.append(inspectorSpinner(compact: true))
    }
    if state.showsFileControls, !input.showsCommits {
      if let setLayout = actions.setLayout {
        let split = state.layout == .split
        row.append(
          ContentAction(
            split ? "Switch to unified view" : "Switch to split view",
            symbol: split ? "rectangle.split.1x2" : "rectangle.split.2x1", iconOnly: true,
            in: context
          ) { setLayout(split ? .unified : .split) }.named("pr-diff-layout"))
      }
      if let toggleAll = actions.toggleAll {
        row.append(
          ContentAction(
            state.allCollapsed ? "Expand all diffs" : "Collapse all diffs",
            symbol: state.allCollapsed
              ? "rectangle.expand.vertical" : "rectangle.compress.vertical",
            iconOnly: true, in: context, action: toggleAll))
      }
    }
    return row
  }
}

struct PullRequestViewedProgressView {
  let progress: PullRequestViewedProgress
  let setHide: (@MainActor (Bool) -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    let row = FlowLayout(spacing: Theme.Spacing.small)
    row.addSubview(
      contentLabel(progress.label, font: context.font(.caption1), color: .secondaryText))
    let fraction = Double(progress.viewed) / Double(max(progress.total, 1))
    #if os(macOS)
      let bar = NSProgressIndicator()
      bar.isIndeterminate = false
      bar.style = .bar
      bar.maxValue = 1
      bar.doubleValue = fraction
    #else
      let bar = UIProgressView(progressViewStyle: .default)
      bar.progress = Float(fraction)
    #endif
    bar.describeContent("Files viewed")
    let track = NativeStack(alignment: .center, views: [SizedContent(bar, width: 48)])
    row.addSubview(track)
    if let setHide {
      row.addSubview(
        PullRequestCheckbox(title: "Hide viewed", isOn: progress.hideViewed) {
          setHide(!progress.hideViewed)
        }.makeView(in: context))
    }
    return row.named("pr-viewed-progress")
  }
}

/// A checkbox on the Mac or a highlighted button on touch devices.
struct PullRequestCheckbox {
  let title: String
  let isOn: Bool
  var accessibilityLabel: String?
  let toggle: @MainActor () -> Void

  func makeView(buttonStyle: Bool = false, in context: NativeViewContext) -> ContentAction {
    let button = ContentAction(title, in: context, action: toggle)
    button.describeContent(accessibilityLabel ?? title)
    #if os(macOS)
      button.setButtonType(buttonStyle ? .pushOnPushOff : .switch)
      button.isBordered = buttonStyle
      button.controlSize = .small
      button.state = isOn ? .on : .off
      button.contentTintColor = nil
      if buttonStyle {
        button.font = .monospacedSystemFont(
          ofSize: context.font(.caption1).pointSize, weight: .semibold)
      }
    #else
      button.isSelected = isOn
      button.configuration?.background.backgroundColor =
        isOn ? context.controlAccent.withAlphaComponent(0.17) : nil
      button.accessibilityValue = isOn ? "On" : "Off"
    #endif
    return button
  }
}

private final class RequestFindBar: NativeSlot {
  private let field = NativeSlot()
  private let status = NativeSlot()
  private let controls = NativeSlot()

  override init(frame: CGRect) {
    super.init(frame: frame)
    let row = FlowLayout(
      spacing: Theme.Spacing.small, views: [SizedContent(field, width: 160), status, controls])
    content = NativeStack(
      insets: .init(
        horizontal: Theme.Spacing.small,
        vertical: Theme.Spacing.extraSmall), views: [row])
    identify("pr-find-bar")
  }

  func show(
    _ state: PullRequestFindState, actions: PullRequestChangesActions,
    focused: NativeValue<Bool>, in context: NativeViewContext
  ) {
    let search = SearchField(
      "Find in changes…",
      text: NativeValue(get: { state.query }, set: { actions.setFindQuery?($0) }),
      identifier: "pr-find-field", isFocused: focused,
      submit: { actions.stepFind?(!Self.shiftHeld) },
      escape: {
        focused.value = false
        actions.setFindOpen?(false)
        return true
      })
    field.mount(search, in: context)
    (field.content as? BoundControl<SearchField>)?.control.describeContent("Find in changes")
    let font = NativeFont.monospacedDigitSystemFont(
      ofSize: context.font(.caption1).pointSize, weight: .regular)
    let label = contentLabel(state.status, font: font, color: .secondaryText).named(
      "pr-find-status")
    let messages = NativeStack(
      .horizontal, spacing: Theme.Spacing.small, alignment: .center, views: [label])
    if let hidden = state.hidden {
      messages.append(contentLabel(hidden, font: context.font(.caption1), color: .secondaryText))
      if let show = actions.showHidden {
        messages.append(ContentAction("Show", in: context, action: show))
      }
    }
    status.content = messages
    showButtons(state, actions: actions, in: context)
  }

  private func showButtons(
    _ state: PullRequestFindState, actions: PullRequestChangesActions,
    in context: NativeViewContext
  ) {
    let buttons = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    func option(
      _ title: String, _ label: String, _ selected: Bool, _ toggle: (@MainActor () -> Void)?
    ) {
      let control = PullRequestCheckbox(title: title, isOn: selected, accessibilityLabel: label) {
        toggle?()
      }.makeView(buttonStyle: true, in: context)
      control.isEnabled = context.isEnabled && toggle != nil
      control.explain(label)
      buttons.append(control)
    }
    option("Aa", "Match case", state.matchCase, actions.toggleMatchCase)
    option(".*", "Regular expression", state.regex, actions.toggleRegex)
    for next in [false, true] {
      let step = ContentAction(
        next ? "Next match" : "Previous match",
        symbol: next ? "chevron.down" : "chevron.up", iconOnly: true, in: context
      ) { actions.stepFind?(next) }
      step.isEnabled = context.isEnabled && state.total > 0
      buttons.append(step)
    }
    buttons.append(
      ContentAction(
        "Close find", symbol: "xmark", iconOnly: true,
        in: context
      ) { actions.setFindOpen?(false) })
    controls.content = buttons
  }

  private static var shiftHeld: Bool {
    #if os(macOS)
      NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
    #else
      false
    #endif
  }
}
