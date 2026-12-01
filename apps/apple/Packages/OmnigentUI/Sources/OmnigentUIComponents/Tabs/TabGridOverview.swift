#if os(iOS)
  import SwiftUI

  /// Safari's tab overview on iPhone and iPad: the shown tab zooms out into a grid of cards, one
  /// per tab of the shown session, and the chosen card zooms back in. Cards show the picture
  /// ``TabThumbnails`` kept for the tab, never a live tab.
  struct TabGridOverview: View {
    private let state: TabsState
    private let actions: TabActions
    /// Removes the overview without an animation of its own; the zoom has already run.
    private let dismiss: @MainActor () -> Void

    @State private var grid = MobileTabGridReference()
    @State private var isClosing = false
    @State private var query = ""

    init(state: TabsState, actions: TabActions, dismiss: @escaping @MainActor () -> Void) {
      self.state = state
      self.actions = actions
      self.dismiss = dismiss
    }

    var body: some View {
      let matches = state.overviewTabs(matching: query)
      MobileTabGrid(
        state: state, matches: matches, actions: actions, reference: grid, open: open, move: move
      )
      .overlay {
        if matches.isEmpty && !query.isEmpty { ContentUnavailableView.search(text: query) }
      }
      .background(Color(uiColor: .systemGroupedBackground))
      .safeAreaInset(edge: .top) {
        SearchField(
          "Search tabs", text: $query, identifier: "tab-overview-search",
          submit: {
            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let first = matches.first
            {
              open(first.id)
            }
          }
        )
        .frame(height: 36)
        .padding(.horizontal, TabGridLayout.spacing)
        .padding(.vertical, Theme.Spacing.small)
        .background(.bar)
      }
      .safeAreaInset(edge: .bottom) { bottomBar(matchCount: matches.count) }
      // A container element, so the cards keep their own identifiers.
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("tab-overview-sheet")
    }

    @discardableResult
    func move(_ source: String, onto target: String) -> Bool {
      state.reorder(source, onto: target, using: actions)
    }

    private func bottomBar(matchCount: Int) -> some View {
      HStack {
        Button("New Tab", systemImage: "plus") {
          actions.newTab()
          dismiss()
        }
        .labelStyle(.iconOnly)
        .font(.title3)
        .accessibilityIdentifier("tab-overview-new")
        .contextMenu {
          if let reopen = actions.reopenClosed, !state.recentlyClosed.isEmpty {
            // coverage:off chosen from a long press's menu; iOS flow backlog: reopen a tab
            Button("Reopen Closed Tab", systemImage: "arrow.uturn.backward") {
              reopen()
              dismiss()
            }
            // coverage:on
          }
        }
        Spacer()
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          Text(state.tabs.count == 1 ? "1 Tab" : "\(state.tabs.count) Tabs").font(.headline)
        } else {
          Text("\(matchCount) of \(state.tabs.count) Tabs").font(.headline)
        }
        Spacer()
        Button("Done") { open(state.selectedID ?? state.tabs.first?.id) }
          .fontWeight(.semibold)
          .accessibilityIdentifier("tab-overview-done")
      }
      .padding(.horizontal, 20)
      .padding(.vertical, 12)
      .background(.bar)
    }

    /// Shows a tab: its card zooms up to fill the screen, then the overview goes.
    private func open(_ tabID: String?) {
      guard !isClosing else { return }
      isClosing = true
      guard let tabID, state.overviewTabs(matching: query).contains(where: { $0.id == tabID })
      else {
        dismiss()
        return
      }
      if tabID != state.selectedID { actions.select(tabID) }
      guard let controller = grid.controller else {
        dismiss()
        return
      }
      controller.zoom(id: tabID, opening: false, completion: dismiss)
    }
  }
#endif
