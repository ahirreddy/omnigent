public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Short profile lists fit in the tray. Longer catalogs open a searchable picker.
public struct SandboxProfilePicker {
  let state: SandboxProfilesState
  let actions: SandboxProfilesActions

  /// Creates the picker.
  public init(state: SandboxProfilesState, actions: SandboxProfilesActions) {
    self.state = state
    self.actions = actions
  }

  /// The chip.
  public func makeView(in context: NativeViewContext) -> NativeView {
    button(in: context) { _, _ in }
  }

  func button(
    in context: NativeViewContext,
    onOpen: @escaping @MainActor (NativeView, NativeViewContext) -> Void
  ) -> NativeView {
    if let choices = inlineChoices(in: context) { return choices }
    let button = ContentAction(state.label, symbol: "shippingbox", in: context) {
      context.presentSheet("Sandbox Profile", size: CGSize(width: 380, height: 390)) { sheet in
        let view = SandboxProfileList(state: state, actions: actions, close: sheet.dismiss)
          .makeView(in: sheet)
        onOpen(view, sheet)
        return view
      }
    }
    button.explain("Sandbox profile")
    button.describeContent("Sandbox profile, \(state.label)")
    return button.named("sandbox-profile")
  }

  private func inlineChoices(in context: NativeViewContext) -> NativeView? {
    let profiles = state.profiles
    guard !state.isLoading, state.error == nil, !state.hasMore, !state.isStale,
      (2...3).contains(profiles.count), Set(profiles.map(\.name)).count == profiles.count,
      profiles.allSatisfy({ !$0.name.isEmpty && $0.name.count <= 14 }),
      let selected = state.selected,
      let index = profiles.firstIndex(where: {
        $0.id == selected.id && $0.revision == selected.revision
      })
    else { return nil }
    let selection = NativeValue(
      get: { index },
      set: { choice in
        guard profiles.indices.contains(choice) else { return }
        actions.select(profiles[choice])
      })
    let segments = ContentSegments(
      "Sandbox profile", labels: profiles.map(\.name), selection: selection, in: context)
    #if os(macOS)
      if let picker = segments.content as? NSSegmentedControl {
        picker.controlSize = .small
        for (position, profile) in profiles.enumerated() where !profile.description.isEmpty {
          picker.setToolTip(profile.description, forSegment: position)
        }
      }
    #else
      (segments.content as? UISegmentedControl)?.apportionsSegmentWidthsByContent = true
    #endif
    guard segments.contentSizeThatFits().width <= 250 else { return nil }
    return segments.named("sandbox-profile")
  }
}

struct SandboxProfileList {
  let state: SandboxProfilesState
  let actions: SandboxProfilesActions
  let close: () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    ProfileResults(self, in: context)
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ProfileResults)?.refresh(self, in: context)
  }
}

private final class ProfileResults: NativeSlot {
  private let search = NativeValue.local("")
  private let area = NativeSlot(frame: .zero)
  private var model: SandboxProfileList
  private var actions: SandboxProfilesActions { model.actions }
  private var state: SandboxProfilesState { model.state }

  init(_ model: SandboxProfileList, in context: NativeViewContext) {
    self.model = model
    super.init(frame: .zero)
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
    if actions.search != nil {
      let field = ContentField("Search profiles", text: search, in: context)
      field.field.identify("sandbox-profile-search")
      stack.append(field)
    }
    stack.append(area, share: 1)
    content = stack
    refresh(model, in: context)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func refresh(_ next: SandboxProfileList, in context: NativeViewContext) {
    let previous = state
    model = next
    if area.content != nil && (previous == state || !search.value.isEmpty) { return }
    area.content = ObservedContent(
      reading: { [search] in
        search.value.trimmingCharacters(in: .whitespaces)
      },
      render: { [weak self] text in
        guard let self else { return nil }
        guard !text.isEmpty, let find = actions.search else {
          return results(state.profiles, error: state.error, searching: false, in: context)
        }
        return ContentLoad(LoadingCaptionView(title: "Loading profiles…")) { [weak self] present in
          do { try await Task.sleep(for: Theme.Timing.pause(.milliseconds(200))) } catch { return }
          let found = await find(text)
          guard let self, !Task.isCancelled else { return }
          switch found {
          case .success(let values):
            present(results(values, error: nil, searching: true, in: context))
          case .failure(let issue):
            present(results([], error: issue.message, searching: true, in: context))
          }
        }
      })
  }

  private func results(
    _ rows: [SandboxProfileOption], error: String?, searching: Bool, in context: NativeViewContext
  ) -> NativeView {
    let stack = NativeStack(.vertical, spacing: Theme.Spacing.medium)
    for profile in rows {
      let item = NativeStack(.vertical, spacing: 2)
      item.append(contentLabel(profile.name, font: context.font(.body)))
      if !profile.description.isEmpty {
        item.append(
          contentLabel(
            profile.description, font: context.font(.caption1), color: .secondaryText, lines: 2))
      }
      let choice = PressableContent(item, label: profile.name, in: context) { [weak self] in
        self?.actions.select(profile)
        self?.model.close()
      }
      stack.append(choice)
    }
    if let error {
      stack.append(context.formDetail(error, color: Theme.failure.resolve(in: context)))
      if let retry = actions.retry, !searching {
        stack.append(ContentAction("Try Again", in: context, action: retry))
      }
    } else if !searching && state.isLoading {
      stack.append(LoadingCaptionView(title: "Loading profiles…"))
    } else if rows.isEmpty {
      stack.append(
        context.formDetail(
          searching ? "No matching profiles." : "No sandbox profiles available for this provider."))
    } else if !searching && state.hasMore {
      stack.append(context.formDetail("Showing the first profiles. Search to find others."))
    }
    return NativeScrollPane(content: stack)
  }
}
