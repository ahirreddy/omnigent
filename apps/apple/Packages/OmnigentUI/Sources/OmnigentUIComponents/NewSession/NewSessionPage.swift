public import SwiftUI

/// The web's new-session page, in the detail column: Otto with tracking eyes, "What should we
/// work on?" (the empty conversation's heading too), and the composer in start mode with the
/// context tray (where it will run, the folder and worktree), the Host and approval-mode chips
/// and the agent, model and effort picker. On a phone the composer stays on the keyboard. An
/// unavailable destination shows in the context row before the first send. Start creates the
/// session and sends the first message immediately.
public struct NewSessionPage: View {
  @Binding private var draft: String
  private let composer: ComposerViewState
  private let actions: ComposerActions
  private let heading: String
  private let subtitle: String?
  private let importSessions: (@MainActor () -> Void)?
  private let showsContextDetails: Bool
  private let options: NewSessionOptions?
  private let optionActions: NewSessionOptionActions
  private let isFloating: Bool
  private let workflow: NewSessionWorkflowControls?

  @State private var gaze: CGSize = .zero
  @Environment(\.layoutWidth) private var layoutWidth
  @Environment(\.hasDeviceHinge) private var hasHinge
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.composerLayoutStyle) private var composerLayout
  @Environment(\.isActiveTabPane) private var isActivePane
  @Environment(\.appBranding) private var branding
  @Environment(\.composerFillsWindow) private var fillsWindow

  /// A phone: the composer stays on the keyboard.
  private var pinsComposer: Bool {
    (layoutWidth == .compact || hasHinge) && composerLayout == .touch
  }

  /// Creates the page.
  /// - Parameters:
  ///   - draft: The first message.
  ///   - composer: The composer (purpose `.start`), with its tray, hosts and modes.
  ///   - actions: Composer actions; `send` starts the session.
  ///   - heading: The heading; servers and projects can replace it.
  ///   - subtitle: A line under the heading, such as the session a nested agent joins.
  ///   - importSessions: "Import your recent sessions", shown when the list is empty.
  ///   - showsContextDetails: Open the execution-context details (playground captures).
  ///   - options: The folder, worktree and repository chips under the composer.
  ///   - optionActions: Their actions.
  ///   - isFloating: Only the composer and its chips, floated over another page (a project's
  ///     board), without the heading.
  ///   - workflow: A saved workflow's run or planning chat: its review choice and Cancel.
  public init(
    draft: Binding<String>, composer: ComposerViewState, actions: ComposerActions,
    heading: String = Self.defaultHeading, subtitle: String? = nil,
    importSessions: (@MainActor () -> Void)? = nil, showsContextDetails: Bool = false,
    options: NewSessionOptions? = nil, optionActions: NewSessionOptionActions = .init(),
    isFloating: Bool = false, workflow: NewSessionWorkflowControls? = nil
  ) {
    self.isFloating = isFloating
    self.workflow = workflow
    self.options = options
    self.optionActions = optionActions
    _draft = draft
    self.composer = composer
    self.actions = actions
    self.heading = heading
    self.subtitle = subtitle
    self.importSessions = importSessions
    self.showsContextDetails = showsContextDetails
  }

  /// The composer's widest: the transcript's column plus the card's own margins.
  static let composerWidth = Theme.transcriptWidth + 2 * Theme.Spacing.extraLarge

  /// The web's new-session heading, when the server's branding sets none.
  public static let defaultHeading = "What should we build?"

  /// The page.
  public var body: some View {
    if isFloating {
      composerView
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("new-session-floating")
    } else {
      page
    }
  }

  private var page: some View {
    Group {
      // A phone keeps the composer on the keyboard, as ChatGPT does; Otto and the heading
      // center in the space above it.
      if pinsComposer {
        GeometryReader { geometry in
          ScrollView { hero(in: geometry.size).frame(minHeight: geometry.size.height) }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
          // About 10 pt from the keyboard with the composer's own padding.
          composerView.padding(.bottom, Theme.Spacing.extraSmall)
        }
      } else {
        GeometryReader { geometry in
          ScrollView {
            VStack(spacing: Theme.Spacing.extraLarge) {
              hero(in: geometry.size)
              composerView
              importButton
              if branding?.poweredBy == true { PoweredByFooter() }
            }
            .padding(.vertical, Theme.Spacing.section)
            .frame(minHeight: geometry.size.height)
          }
          .scrollBounceBehavior(.basedOnSize)
        }
      }
    }
    .themeCanvas()
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("new-session-page")
    .navigationTitle("New session")
  }

  private var composerView: some View {
    VStack(spacing: Theme.Spacing.small) {
      ComposerView(
        draft: $draft, state: composerState, actions: actions,
        showsContextDetails: showsContextDetails
      )
      // A reading column in the middle of a wide window, as a conversation's composer is.
      .frame(maxWidth: pinsComposer ? nil : Self.composerWidth)
      if let options {
        let bar = NewSessionOptionsBar(options: options, actions: optionActions)
        if hasHinge {
          bar.transcriptColumn()
        } else {
          bar.frame(maxWidth: Theme.transcriptWidth).padding(.horizontal, Theme.Spacing.extraLarge)
        }
      }
    }
  }

  /// The composer's state; the New Agent panel sends with Command-Return, and Return adds a
  /// line there, as the web's panel.
  private var composerState: ComposerViewState {
    guard fillsWindow else { return composer }
    var state = composer
    state.submitWithCommandReturn = true
    return state
  }

  @ViewBuilder private var importButton: some View {
    if let importSessions {
      Button(
        "Import your recent sessions", systemImage: "square.and.arrow.down",
        action: importSessions
      )
      .buttonStyle(.borderless)
      .foregroundStyle(.secondary)
      .accessibilityIdentifier("new-session-import")
    }
  }

  /// The server's logo, else Otto with tracking eyes.
  @ViewBuilder private var mark: some View {
    if let logo = branding?.logoImage {
      logo.resizable().scaledToFit()
        .accessibilityLabel(branding?.name ?? AppBranding.defaultAppName)
        .accessibilityIdentifier("new-session-logo")
    } else {
      OttoView(gaze: gaze)
    }
  }

  /// Otto (or the server's logo) and the heading (and, on a phone, the import button).
  private func hero(in size: CGSize) -> some View {
    VStack(spacing: Theme.Spacing.large) {
      // Once per window: a split's other pane keeps the space but not the mascot.
      mark
        .frame(width: Theme.Control.mascot, height: Theme.Control.mascot)
        .opacity(isActivePane ? 1 : 0)
      // A server's branding can hide the heading with an empty one.
      if !heading.isEmpty {
        Text(heading)
          .font(layoutWidth == .compact ? Theme.Typography.title : .largeTitle.weight(.medium))
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityAddTraits(.isHeader)
      }
      if let subtitle {
        Text(subtitle)
          .font(.body)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("new-session-subtitle")
      }
      if let workflow { workflow }
      if pinsComposer { importButton }
    }
    .padding(.horizontal, Theme.Spacing.extraLarge)
    .padding(.vertical, pinsComposer ? Theme.Spacing.large : 0)
    .frame(maxWidth: .infinity)
    .onContinuousHover(coordinateSpace: .local) { phase in
      guard !reduceMotion else { return }
      switch phase {
      case .active(let location):
        gaze = Self.gaze(at: location, in: size)
      case .ended: gaze = .zero
      }
    }
  }

  /// Where the mascot looks for a pointer at `location`, each axis from -1 to 1 across `size`.
  static func gaze(at location: CGPoint, in size: CGSize) -> CGSize {
    CGSize(
      width: (location.x / max(size.width, 1) - 0.5) * 2,
      height: (location.y / max(size.height, 1) - 0.5) * 2)
  }
}
