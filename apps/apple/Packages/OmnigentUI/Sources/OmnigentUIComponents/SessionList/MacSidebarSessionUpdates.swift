#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// Inputs to a session row that can change when its enclosing sidebar updates.
  struct MacSidebarSessionInputs: Equatable {
    var state: SidebarViewState
    var selection: SidebarDestination?
    struct Actions: Equatable {
      let rowSource: ObjectIdentifier?
      let canCollapseFamily: Bool
      let canCreateInProject: Bool

      init(_ actions: SidebarActions) {
        rowSource = actions.live.map { ObjectIdentifier($0.rowSource) }
        canCollapseFamily = actions.setFamilyCollapsed != nil
        canCreateInProject = actions.newSessionInProject != nil
      }
    }

    let actions: Actions
    let bulk: SidebarBulkSelection
    let editingID: String?
    let harness: HarnessIconStyle
    let search: String
  }

  /// Identify the session bindings that need to change when the sidebar updates.
  struct MacSidebarSessionUpdates {
    enum Changes {
      case all
      case familyDisclosure
      case navigation(from: SidebarDestination?, to: SidebarDestination?)

      func updatingMembership(_ changed: Bool) -> Self {
        if changed, case .navigation = self { return .all }
        return self
      }

      @MainActor func includes(
        _ index: Int, in outline: MacSidebarOutline, cell: MacSidebarSessionCell
      ) -> Bool {
        switch self {
        case .all: true
        case .familyDisclosure: !cell.retainsStandaloneSession(outline.ids[index])
        case .navigation(let old, let new):
          old != new && (old == outline.destinations[index] || new == outline.destinations[index])
        }
      }
    }

    private struct Appearance: Equatable {
      let theme: OmnigentTheme
      let scheme: InterfaceScheme
      let contrast: InterfaceContrast
      let scale: CGFloat
      let locale: Locale
      let direction: InterfaceDirection
      let size: InterfaceTextSize
      let weight: InterfaceTextWeight?
      let voiceOver: Bool
      let reduceMotion: Bool
      let appearsActive: Bool
      let windowIsActive: Bool
      let enabled: Bool
      let quickActions: Bool
    }

    private var inputs: MacSidebarSessionInputs?
    private var appearance: Appearance?
    private(set) var closedProjectRevision = 0

    mutating func affected(
      _ next: MacSidebarSessionInputs?, environment: NativeViewContext, quickActions: Bool
    ) -> Changes {
      let style = Appearance(
        theme: environment.omnigentTheme, scheme: environment.colorScheme,
        contrast: environment.colorSchemeContrast, scale: environment.displayScale,
        locale: environment.locale, direction: environment.layoutDirection,
        size: environment.dynamicTypeSize, weight: environment.legibilityWeight,
        voiceOver: environment.accessibilityVoiceOverEnabled,
        reduceMotion: environment.accessibilityReduceMotion,
        appearsActive: environment.appearsActive, windowIsActive: environment.windowIsActive,
        enabled: environment.isEnabled, quickActions: quickActions)
      defer {
        inputs = next
        appearance = style
      }
      guard let next, var previous = inputs, style == appearance else {
        closedProjectRevision &+= 1
        return .all
      }
      // Closed folders display their project, member activity and create action.
      if previous.state.list != next.state.list || previous.state.projects != next.state.projects
        || previous.state.rowInfo != next.state.rowInfo
        || previous.actions.rowSource != next.actions.rowSource
        || previous.actions.canCreateInProject != next.actions.canCreateInProject
      {
        closedProjectRevision &+= 1
      }
      if previous.state.collapsedFamilies != next.state.collapsedFamilies {
        previous.state.collapsedFamilies = next.state.collapsedFamilies
        return previous == next ? .familyDisclosure : .all
      }
      let old = previous.selection
      // Environment updates may repeat the same snapshot. Idle rows can pick up new
      // action closures on interaction, just as they do on selection changes.
      previous.selection = next.selection
      previous.state.inboxCount = next.state.inboxCount
      guard previous == next else { return .all }
      return .navigation(from: old, to: next.selection)
    }
  }

  extension MacSidebarTable.Coordinator {
    func configureSession(
      _ cell: MacSidebarSessionCell, at index: Int, in table: NSTableView,
      affected: MacSidebarSessionUpdates.Changes = .all
    ) {
      if !affected.includes(index, in: outline, cell: cell), cell.canDeferBinding {
        guard cell.bindBeforeInteraction == nil else { return }
        cell.bindBeforeInteraction = { [weak self, weak table, weak cell] in
          guard let self, let table, let cell else { return }
          let current = table.row(for: cell)
          guard self.outline.ids.indices.contains(current) else { return }
          self.configureSession(cell, at: current, in: table)
        }
        return
      }
      let row = outline[index]
      guard let source = row.session?() else { return }
      cell.quickActions = quickActions
      cell.show(source, id: row.id, environment: environment)
      guard ageTimer == nil else { return }
      ageTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak table] _ in
        MainActor.assumeIsolated {
          guard let table, unsafe table.window?.occlusionState.contains(.visible) == true else {
            return
          }
          table.enumerateAvailableRowViews { view, _ in
            (view.view(atColumn: 0) as? MacSidebarSessionCell)?.tick()
          }
        }
      }
      ageTimer?.tolerance = 5
    }

  }
#endif
