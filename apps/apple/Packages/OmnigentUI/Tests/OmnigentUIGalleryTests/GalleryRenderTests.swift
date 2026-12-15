#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// Renders every gallery surface in light and dark, at Mac and compact widths, through a real
  /// AppKit window. Each render must produce a correctly sized, non-blank image, and dark must
  /// differ from light. With `OMNIGENT_UI_RENDER_DIR` set, the images are written as
  /// `ui-<surface>-<width>-<scheme>.png` for review.
  @Suite("Gallery rendering", .serialized)
  struct GalleryRenderTests {
    nonisolated struct Surface: CustomTestStringConvertible, Sendable {
      let name: String
      let regular: CGSize
      let compactHeight: CGFloat?
      let make: @MainActor @Sendable (NativeViewContext) -> NSView

      var testDescription: String { name }
    }

    nonisolated static let surfaces: [Surface] = [
      Surface(name: "app", regular: CGSize(width: 1_280, height: 860), compactHeight: 844) {
        GalleryAppLayout(inlineInspector: true).makeView(in: $0)
      },
      Surface(name: "transcript", regular: CGSize(width: 820, height: 0), compactHeight: nil) {
        NativeStack(insets: .init(20), views: [GalleryTranscript().makeView(in: $0)])
      },
      Surface(name: "decisions", regular: CGSize(width: 760, height: 0), compactHeight: nil) {
        NativeStack(insets: .init(20), views: [GalleryDecisions().makeView(in: $0)])
      },
      Surface(name: "composer", regular: CGSize(width: 760, height: 0), compactHeight: nil) {
        NativeStack(insets: .init(20), views: [GalleryComposer().makeView(in: $0)])
      },
      Surface(
        name: "reading-column", regular: CGSize(width: 834, height: 0), compactHeight: nil
      ) { input in
        var context = input
        context.omnigentTheme = .omni
        let sample = NativeStack(
          spacing: Theme.Spacing.row,
          insets: .init(horizontal: 0, vertical: Theme.Spacing.extraLarge))
        let messages = NativeStack(
          spacing: Theme.Spacing.row,
          views: [
            MessageRowView(
              row: Row(id: "short", role: .user, text: "Looks good."),
              decoration: MessageDecoration()
            ).makeView(in: context),
            MessageRowView(
              row: Row(id: "answer", role: .assistant, text: PreviewData.assistantMarkdown),
              decoration: MessageDecoration(showsActions: true)
            ).makeView(in: context),
          ])
        sample.append(ContentColumn(messages, maximum: Theme.transcriptWidth))
        sample.append(
          ComposerView(
            draft: .constant(""), state: PreviewData.idleSessionComposer,
            actions: ComposerActions(send: {})
          ).makeView(in: context))
        sample.backdrop = ThemeBackdrop(.canvas, in: context)
        return sample
      },
      Surface(name: "sessions", regular: CGSize(width: 300, height: 860), compactHeight: 844) {
        GallerySessionList().makeView(in: $0)
      },
      Surface(name: "new-session", regular: CGSize(width: 560, height: 760), compactHeight: 844) {
        GalleryNewSession().makeView(in: $0)
      },
      Surface(name: "landing", regular: CGSize(width: 1_024, height: 768), compactHeight: 600) {
        NewSessionPage(
          draft: .constant(""), composer: PreviewData.startComposer,
          actions: ComposerActions(send: {})
        ).makeView(in: $0)
      },
      Surface(name: "inspector", regular: CGSize(width: 340, height: 1_560), compactHeight: nil) {
        GalleryPageContent(page: .inspector).makeView(in: $0)
      },
      Surface(
        name: "inspector-open-files", regular: CGSize(width: 340, height: 600), compactHeight: nil
      ) {
        WorkspaceInspector(
          state: PreviewData.shellConversation, actions: ConversationActions(),
          slots: WorkspaceSlots(
            documents: InspectorDocuments(
              tabs: [
                InspectorDocumentTab(
                  id: "file:README.md", title: "README.md", detail: "README.md",
                  systemImage: "doc.text"),
                InspectorDocumentTab(
                  id: "diff:src/main.rs", title: "main.rs", detail: "src/main.rs",
                  systemImage: "plus.forwardslash.minus"),
              ],
              selected: "diff:src/main.rs", select: { _ in }, close: { _ in }, showPanel: {},
              content: contentLabel(
                "fn main() {}", font: .monospacedSystemFont(ofSize: 12, weight: .regular))),
            openNew: {
              [
                InspectorMenuSection(
                  id: "new",
                  items: [
                    InspectorMenuItem(id: "shell", title: "Shell", systemImage: "terminal") {}
                  ])
              ]
            }),
          tab: .constant(.files), maximized: .constant(false)
        ).makeView(in: $0)
      },
      Surface(
        name: "inspector-pull-requests", regular: CGSize(width: 340, height: 600),
        compactHeight: nil
      ) {
        WorkspaceInspector(
          state: PreviewData.shellConversation, actions: ConversationActions(),
          slots: WorkspaceSlots(
            pullRequests: .loaded(PreviewData.pullRequests, synced: true)),
          tab: .constant(.pullRequests)
        ).makeView(in: $0)
      },
      Surface(name: "markdown", regular: CGSize(width: 760, height: 0), compactHeight: nil) {
        NativeStack(
          insets: .init(20), views: [GalleryPageContent(page: .markdown).makeView(in: $0)])
      },
      Surface(name: "inbox", regular: CGSize(width: 760, height: 700), compactHeight: 844) {
        InboxView(state: PreviewData.inbox, actions: InboxActions()).makeView(in: $0)
      },
      Surface(name: "themes", regular: CGSize(width: 1_000, height: 0), compactHeight: nil) {
        SizedContent(ThemeGalleryView().makeView(in: $0), height: 1_100)
      },
      Surface(name: "server-settings", regular: CGSize(width: 900, height: 560), compactHeight: 844)
      {
        ServerSettingsView(
          state: PreviewData.serverSettings, selectedServer: .constant("dbx"),
          actions: ServerSettingsActions()
        ).makeView(in: $0)
      },
    ]

    @Test("long permission labels wrap within a compact column")
    func wrappingLabels() throws {
      let label = contentLabel(
        "Approve and allow all directories in this workspace for the rest of this session",
        font: .systemFont(ofSize: 24))
      let content = FlowLayout(views: [
        label, contentLabel("Reject", font: .systemFont(ofSize: 14)),
      ])
      _ = try RenderSupport.render(content, width: 280, scheme: .light, layout: .compact)
      let measured = label.frame.size
      #expect(measured.width <= 280)
      #expect(measured.height > 40)
    }

    @Test("conversation surfaces support every theme and accessibility sizing")
    func accessibleThemes() throws {
      for theme in OmnigentTheme.builtIn + [CustomTheme.default.theme()] {
        for scheme in [InterfaceScheme.light, .dark] {
          let rendered = try RenderSupport.render(
            width: 390, scheme: scheme, layout: .compact, increasedContrast: true
          ) { input in
            var context = input
            context.omnigentTheme = theme
            context.dynamicTypeSize = CatalogTextSize.accessibility3.native
            let gutter = ContentInsets(horizontal: Theme.Spacing.compactGutter, vertical: 0)
            let stack = NativeStack(spacing: Theme.Spacing.extraLarge)
            let markdown = MarkdownView(
              "A readable reply.\n\n```swift\nlet message = \"A longer code line that wraps inside a compact conversation\"\n```"
            ).makeView(in: context)
            stack.append(NativeStack(insets: gutter, views: [markdown]))
            let decision = DecisionCardView(
              card: PreviewData.codexCommand, respond: { _ in }
            ).makeView(in: context)
            stack.append(NativeStack(insets: gutter, views: [decision]))
            stack.append(
              ComposerView(
                draft: .constant("A draft with\nseveral lines"), state: PreviewData.sessionComposer,
                actions: ComposerActions(send: {})
              ).makeView(in: context))
            stack.backdrop = ThemeBackdrop(.canvas, in: context)
            return stack
          }
          #expect(RenderSupport.inkCoverage(rendered) > 0.01)
          try RenderSupport.write(rendered, name: "ui-accessible-\(theme.id)-\(scheme)")
        }
      }
    }

    @Test(
      "renders in light and dark at Mac and compact widths", .tags(.slowLane), .slowLane,
      arguments: surfaces)
    func render(surface: Surface) throws {
      for layout in [LayoutWidth.regular, .compact] {
        let width = layout == .regular ? surface.regular.width : 390
        let fixedHeight = layout == .regular ? surface.regular.height : (surface.compactHeight ?? 0)
        let height: CGFloat? = fixedHeight > 0 ? fixedHeight : nil
        var coverage: [InterfaceScheme: Double] = [:]
        var averages: [InterfaceScheme: Double] = [:]
        for scheme in [InterfaceScheme.light, .dark] {
          let rendered = try RenderSupport.render(
            width: width, height: height, scheme: scheme, layout: layout, content: surface.make)
          #expect(rendered.size.width >= width, "\(surface.name) rendered narrower than requested")
          if let height { #expect(rendered.size.height >= height) }
          coverage[scheme] = RenderSupport.inkCoverage(rendered)
          averages[scheme] = RenderSupport.averageLuminance(rendered)
          let widthName = layout == .regular ? "mac" : "compact"
          let schemeName = scheme == .light ? "light" : "dark"
          try RenderSupport.write(rendered, name: "ui-\(surface.name)-\(widthName)-\(schemeName)")
        }
        for scheme in [InterfaceScheme.light, .dark] {
          #expect(
            (coverage[scheme] ?? 0) > 0.01,
            "\(surface.name) \(layout) \(scheme) looks blank")
        }
        #expect(
          (averages[.light] ?? 0) > (averages[.dark] ?? 1),
          "\(surface.name) \(layout): dark should be darker than light")
      }
    }
  }
#endif
