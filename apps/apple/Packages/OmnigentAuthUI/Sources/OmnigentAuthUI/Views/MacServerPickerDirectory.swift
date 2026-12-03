#if os(macOS)
  import AppKit

  /// The picker has one scrolling owner. Keep each server button attached while its status changes.
  final class MacServerPickerDirectory: NSView {
    var choose: ((String, ServerReachability?) -> Void)?
    var forget: ((String) -> Void)?
    private var organization: Section?
    private var recent: Section?
    private var directory: ServerDirectory?
    private var enabled = true
    private var check: (@MainActor (String) async -> ServerReachability)?
    private var statuses: [String: ServerReachability] = [:]
    private var probes: [String: Task<Void, Never>] = [:]

    override var isFlipped: Bool { true }
    var contentHeight: CGFloat { (organization?.height ?? 0) + (recent?.height ?? 0) }

    deinit { for probe in probes.values { probe.cancel() } }

    func update(
      _ directory: ServerDirectory,
      check: @escaping @MainActor (String) async -> ServerReachability, enabled: Bool,
      direction: NSUserInterfaceLayoutDirection
    ) {
      self.check = check
      let changed = self.directory != directory
      if changed {
        self.directory = directory
        let urls = Set(directory.recentServers)
        for url in Set(probes.keys).subtracting(urls) { probes.removeValue(forKey: url)?.cancel() }
        statuses = statuses.filter { urls.contains($0.key) }
        if !directory.managed.isEmpty && organization == nil {
          let section = Section(title: String(localized: "Provided by your organization"))
          addSubview(section)
          organization = section
        }
        organization?.update(
          directory.managed.map { ($0.url, ServerPickerOption(managed: $0)) },
          footer: directory.serversAreForced
        ) { [weak self] url in
          self?.choose?(url, self?.statuses[url])
        } forget: { _ in
        }
        let options = directory.recentServers.enumerated().map { index, url in
          (url, ServerPickerOption(url: url, reachability: statuses[url], isLastUsed: index == 0))
        }
        if !options.isEmpty && recent == nil {
          let section = Section(title: String(localized: "Recent servers"))
          addSubview(section)
          recent = section
        }
        recent?.update(options, footer: false) { [weak self] url in
          self?.choose?(url, self?.statuses[url])
        } forget: { [weak self] in
          self?.forget?($0)
        }
        probeIfNeeded()
        needsLayout = true
      }
      if changed || self.enabled != enabled || userInterfaceLayoutDirection != direction {
        self.enabled = enabled
        userInterfaceLayoutDirection = direction
        organization?.apply(enabled: enabled, direction: direction)
        recent?.apply(enabled: enabled, direction: direction)
      }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if unsafe window == nil {
        for probe in probes.values { probe.cancel() }
        probes.removeAll()
      } else {
        probeIfNeeded()
      }
    }

    private func probeIfNeeded() {
      guard unsafe window != nil, let directory, let check else { return }
      for url in directory.recentServers where probes[url] == nil && statuses[url] == nil {
        probes[url] = Task { @MainActor [weak self] in
          let status = await check(url)
          guard !Task.isCancelled, let self else { return }
          self.probes[url] = nil
          self.statuses[url] = status
          self.recent?.row(for: url)?.show(
            .init(
              url: url, reachability: status, isLastUsed: self.directory?.recentServers.first == url
            ))
        }
      }
    }

    override func layout() {
      super.layout()
      if let organization {
        organization.frame = CGRect(x: 0, y: 0, width: bounds.width, height: organization.height)
      }
      if let recent {
        recent.frame = CGRect(
          x: 0, y: organization?.frame.maxY ?? 0, width: bounds.width, height: recent.height)
      }
    }

    private final class Section: NSView {
      private let heading: NSTextField
      private let box = NSView()
      private let footer = NSTextField(
        labelWithString: String(localized: "Your organization manages this list."))
      private var rows: [MacServerPickerRow] = []
      private var byURL: [String: MacServerPickerRow] = [:]
      private var rowsHeight: CGFloat = 0
      override var isFlipped: Bool { true }
      var height: CGFloat {
        guard !rows.isEmpty else { return 0 }
        return AuthMetrics.sectionSpacing + heading.intrinsicContentSize.height + 6
          + rowsHeight + (footer.isHidden ? 0 : 6 + footer.intrinsicContentSize.height)
      }

      init(title: String) {
        heading = NSTextField(labelWithString: title.localizedUppercase)
        super.init(frame: .zero)
        heading.font = .systemFont(
          ofSize: NSFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .semibold)
        heading.setAccessibilityRole(.init(rawValue: "AXHeading"))
        heading.cell?.setAccessibilityRole(.init(rawValue: "AXHeading"))
        footer.font = .preferredFont(forTextStyle: .caption1)
        for label in [heading, footer] {
          label.textColor = .secondaryLabelColor
          addSubview(label)
        }
        box.wantsLayer = true
        box.layer?.cornerRadius = AuthMetrics.radius
        box.layer?.borderWidth = 0.5
        addSubview(box)
        updateColors()
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

      override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
      }

      private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
          box.layer?.borderColor = NSColor.separatorColor.cgColor
          box.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        }
      }

      func row(for url: String) -> MacServerPickerRow? { byURL[url] }

      func update(
        _ entries: [(String, ServerPickerOption)], footer showsFooter: Bool,
        choose: @escaping (String) -> Void, forget: @escaping (String) -> Void
      ) {
        var previous = byURL
        byURL.removeAll(keepingCapacity: true)
        rows.removeAll(keepingCapacity: true)
        for (url, option) in entries {
          let row = previous.removeValue(forKey: url) ?? MacServerPickerRow(frame: .zero)
          row.choose = { choose(url) }
          row.forget = { forget(url) }
          row.show(option)
          if unsafe row.superview == nil { addSubview(row) }
          rows.append(row)
          byURL[url] = row
        }
        for row in previous.values { row.removeFromSuperview() }
        rowsHeight = rows.reduce(0) { $0 + $1.height }
        isHidden = rows.isEmpty
        footer.isHidden = !showsFooter
        needsLayout = true
      }

      func apply(enabled: Bool, direction: NSUserInterfaceLayoutDirection) {
        userInterfaceLayoutDirection = direction
        for row in rows { row.apply(enabled: enabled, direction: direction) }
      }

      override func layout() {
        super.layout()
        let width = bounds.width
        let height = heading.intrinsicContentSize.height
        heading.alignment = userInterfaceLayoutDirection == .rightToLeft ? .right : .left
        footer.alignment = heading.alignment
        heading.frame = CGRect(x: 0, y: AuthMetrics.sectionSpacing, width: width, height: height)
        let start = heading.frame.maxY + 6
        var top = start
        for row in rows {
          row.frame = CGRect(x: 0, y: top, width: width, height: row.height)
          top += row.height
        }
        box.frame = CGRect(x: 0, y: start, width: width, height: top - start)
        if !footer.isHidden {
          footer.frame = CGRect(
            x: 0, y: top + 6, width: width, height: footer.intrinsicContentSize.height)
        }
      }
    }
  }
#endif
