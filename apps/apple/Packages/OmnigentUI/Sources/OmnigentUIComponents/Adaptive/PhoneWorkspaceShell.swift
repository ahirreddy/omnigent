#if os(iOS)
  import SwiftUI

  enum PhoneSidebarLayout: Equatable {
    case folded, drawer, columns

    init(posture: HingePosture, width: CGFloat) {
      if posture == .closed {
        self = .folded
      } else {
        // A keyboard changes height. Keep the two columns while they both have room.
        self = width >= 760 ? .columns : .drawer
      }
    }

    func sidebarWidth(in width: CGFloat) -> CGFloat {
      switch self {
      case .folded: max(0, width - 24)
      case .drawer: min(320, (width * 0.48).rounded())
      case .columns: min(320, width)
      }
    }
  }

  struct PhoneSidebarVisibility {
    var temporary = false
    var columns = true

    subscript(layout: PhoneSidebarLayout) -> Bool {
      get { layout == .columns ? columns : temporary }
      set {
        if layout == .columns { columns = newValue } else { temporary = newValue }
      }
    }
  }

  /// The active chat supplies its title through the side toolbar.
  enum PhoneSessionTitleOnSide: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
      value = nextValue() || value
    }
  }

  /// One navigation stack keeps the conversation and system toolbar across display changes.
  struct PhoneWorkspaceShell<Sidebar: View, Detail: View>: View {
    let posture: HingePosture
    @Binding var selection: SidebarDestination?
    @ViewBuilder let sidebar:
      (Binding<SidebarDestination?>, Binding<PhoneSidebarSection>, @escaping () -> Void) -> Sidebar
    @ViewBuilder let detail: () -> Detail

    @Environment(\.usesVerticalSessionToolbar) private var verticalToolbar
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.sidebarToggle) private var sidebarToggle
    @State private var section = PhoneSidebarSection.home
    @State private var visibility = PhoneSidebarVisibility()
    @State private var sessionTitleOnSide = false

    var body: some View {
      NavigationStack {
        GeometryReader { viewport in
          let layout = PhoneSidebarLayout(posture: posture, width: viewport.size.width)
          panes(layout, width: viewport.size.width)
            .toolbar {
              ToolbarItem(placement: .topBarLeading) {
                toggleButton(layout).imageScale(.small).tint(.primary)
              }
              if layout == .folded, verticalToolbar || selection == nil {
                ToolbarItem(placement: .topBarLeading) {
                  Button("Projects", systemImage: "folder") {
                    section = .projects
                    setShown(true, in: layout)
                  }
                  .tint(.primary)
                  .accessibilityIdentifier("phone-folded-projects")
                }
              }
            }
            .onChange(of: layout, initial: true) { _, current in
              let visibility = $visibility
              let animation = current == .columns || reduceMotion ? nil : Theme.Motion.disclosure
              sidebarToggle?.toggle = {
                withAnimation(animation) { visibility.wrappedValue[current].toggle() }
              }
            }
        }
        .ignoresSafeArea(.container, edges: sessionTitleOnSide ? .top : [])
        .onPreferenceChange(PhoneSessionTitleOnSide.self) { sessionTitleOnSide = $0 }
        .navigationBarTitleDisplayMode(.inline)
      }
      .onChange(of: selection, initial: true) { _, destination in
        visibility.temporary = destination == nil
      }
    }

    private func panes(_ layout: PhoneSidebarLayout, width: CGFloat) -> some View {
      let shown = visibility[layout]
      let sidebarWidth = layout.sidebarWidth(in: width)
      let leading: CGFloat = direction == .leftToRight ? 1 : -1
      let detailOffset = shown && layout != .drawer ? sidebarWidth : 0
      let detailWidth = layout == .columns ? width - detailOffset : width
      let obscured = shown && layout != .columns
      return ZStack(alignment: .leading) {
        sidebarPane(layout)
          .frame(width: sidebarWidth)
          .background(PhoneSidebarStyle.surface)
          .overlay(alignment: .trailing) {
            Rectangle().fill(PhoneSidebarStyle.divider).frame(width: 1).allowsHitTesting(false)
          }
          .offset(x: layout == .drawer && !shown ? -sidebarWidth * leading : 0)
          .allowsHitTesting(shown)
          .accessibilityHidden(!shown)
          .zIndex(layout == .drawer ? 1 : 0)

        ZStack {
          detail()
            .allowsHitTesting(!obscured)
            .accessibilityHidden(obscured)
          if obscured {
            dismissalOverlay(layout)
          }
        }
        .frame(width: detailWidth)
        .background(.background)
        .overlay(alignment: .leading) {
          if layout == .folded && shown {
            Rectangle().fill(.black.opacity(0.12)).frame(width: 1)
              .shadow(color: .black.opacity(0.25), radius: 3)
              .allowsHitTesting(false)
          }
        }
        .offset(x: detailOffset * leading)
      }
      .frame(width: width, alignment: .leading)
      .clipped()
      .background(alignment: .leading) {
        if layout == .columns && shown {
          PhoneSidebarStyle.surface.frame(width: sidebarWidth)
            .ignoresSafeArea(.container, edges: .vertical)
        }
      }
      .accessibilityAction(.escape) { if obscured { setShown(false, in: layout) } }
    }

    private func dismissalOverlay(_ layout: PhoneSidebarLayout) -> some View {
      Button {
        setShown(false, in: layout)
      } label: {
        Color.black.opacity(layout == .drawer ? 0.24 : 0.06)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Close sidebar")
      .accessibilityIdentifier("phone-sidebar-dismiss")
    }

    private func sidebarPane(_ layout: PhoneSidebarLayout) -> some View {
      let destination = Binding(
        get: { selection },
        set: { value in
          selection = value
          if value != nil && layout != .columns { setShown(false, in: layout) }
        })
      return sidebar(destination, $section) { setShown(false, in: layout) }
    }

    private func toggleButton(_ layout: PhoneSidebarLayout) -> some View {
      Button(
        visibility[layout] ? "Close sidebar" : "Open sidebar", systemImage: "sidebar.leading"
      ) {
        setShown(!visibility[layout], in: layout)
      }
      .accessibilityIdentifier("phone-sidebar-toggle")
    }

    private func setShown(_ shown: Bool, in layout: PhoneSidebarLayout) {
      withAnimation(reduceMotion || layout == .columns ? nil : Theme.Motion.disclosure) {
        visibility[layout] = shown
      }
    }
  }
#endif
