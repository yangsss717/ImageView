import AppKit
import ImageViewCore

@MainActor
final class DirectoryTreeView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private static let rowCellIdentifier = NSUserInterfaceItemIdentifier("DirectoryTreeRowCell")
    private static let headerHeight: CGFloat = 38
    static let rowHeight: CGFloat = 32
    static let thumbnailSize: CGFloat = 24
    static let thumbnailDecodeMaxPixelSize: CGFloat = 64
    private static let indentationWidth: CGFloat = 14
    private static let resizeHandleWidth: CGFloat = 6

    var onNavigateUp: (() -> Void)?
    var onRefresh: (() -> Void)?
    var onToggleDock: (() -> Void)?
    var onClose: (() -> Void)?
    var onToggleDirectoryExpand: ((URL) -> Void)?
    var onSelectDirectory: ((URL) -> Void)?
    var onDoubleClickDirectory: ((URL) -> Void)?
    var onSelectImage: ((ImageItem) -> Void)?
    var onContextMenuRequested: ((DirectoryTreeRow) -> NSMenu?)?
    var onWidthChanged: ((CGFloat) -> Void)?
    var onWidthChangeEnded: ((CGFloat) -> Void)?

    private let backgroundView = NSView()
    private let headerContainer = NSView()
    private let headerIconView = NSImageView()
    private let headerTitleLabel = NSTextField(labelWithString: "")
    private let upButton = NonFocusingToolbarButton()
    private let refreshButton = NonFocusingToolbarButton()
    private let dockButton = NonFocusingToolbarButton()
    private let closeButton = NonFocusingToolbarButton()
    private let scrollView = OverlayScrollView()
    private let tableView = NonFocusingTreeTableView()
    private let loadingIndicator = NSProgressIndicator()
    private let resizeHandle = SidebarResizeHandleView()

    private let thumbnailProvider: ThumbnailProvider
    private let thumbnailCache = NSCache<NSString, NSImage>()
    private var rows: [DirectoryTreeRow] = []
    private var isDocked = false
    private var backgroundOpacity: Double = AppSettings.defaultFloatingPanelOpacity
    private var canNavigateUp = false

    init(
        frame frameRect: NSRect = .zero,
        thumbnailProvider: ThumbnailProvider = ThumbnailProvider(
            maxPixelSize: DirectoryTreeView.thumbnailDecodeMaxPixelSize
        )
    ) {
        self.thumbnailProvider = thumbnailProvider
        super.init(frame: frameRect)
        thumbnailCache.countLimit = 400
        wantsLayer = true
        buildView()
        applyChromeStyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyChromeStyle()
        tableView.reloadData()
    }

    override func layout() {
        super.layout()
        applyChromeStyle()
    }

    func apply(
        rootTitle: String,
        rootPathTooltip: String?,
        canNavigateUp: Bool,
        isDocked: Bool,
        backgroundOpacity: Double = AppSettings.defaultFloatingPanelOpacity,
        isRootLoading: Bool,
        rows: [DirectoryTreeRow]
    ) {
        headerTitleLabel.stringValue = rootTitle
        headerTitleLabel.toolTip = rootPathTooltip
        headerTitleLabel.setAccessibilityLabel(rootTitle)

        self.canNavigateUp = canNavigateUp
        upButton.isEnabled = canNavigateUp

        let clampedOpacity = AppSettings.clampedFloatingPanelOpacity(backgroundOpacity)
        if self.isDocked != isDocked || abs(self.backgroundOpacity - clampedOpacity) > 0.001 {
            self.isDocked = isDocked
            self.backgroundOpacity = clampedOpacity
            updateDockButtonPresentation()
            applyChromeStyle()
        }

        if isRootLoading {
            loadingIndicator.isHidden = false
            loadingIndicator.startAnimation(nil)
        } else {
            loadingIndicator.stopAnimation(nil)
            loadingIndicator.isHidden = true
        }

        if self.rows != rows {
            let previousRows = self.rows
            self.rows = rows
            if previousRows.count == rows.count,
               zip(previousRows, rows).allSatisfy({ $0.id == $1.id && $0.depth == $1.depth && $0.kind == $1.kind }) {
                var changedIndexes = IndexSet()
                for index in rows.indices where previousRows[index].isHighlighted != rows[index].isHighlighted {
                    changedIndexes.insert(index)
                }
                if !changedIndexes.isEmpty {
                    tableView.reloadData(forRowIndexes: changedIndexes, columnIndexes: IndexSet(integer: 0))
                }
            } else {
                tableView.reloadData()
            }
        }
    }

    func scrollToRow(at index: Int) {
        guard rows.indices.contains(index) else { return }
        let rowRect = tableView.rect(ofRow: index)
        let visibleRect = scrollView.documentVisibleRect
        guard visibleRect.height > 0 else {
            tableView.scrollRowToVisible(index)
            return
        }
        guard !visibleRect.contains(rowRect) else { return }
        let centeredOriginY = max(0, rowRect.midY - visibleRect.height / 2)
        let maxOriginY = max(0, tableView.bounds.height - visibleRect.height)
        tableView.scroll(NSPoint(x: 0, y: min(centeredOriginY, maxOriginY)))
    }

    // MARK: - NSTableViewDataSource

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    // MARK: - NSTableViewDelegate

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let item = rows[row]
        let cell = (tableView.makeView(withIdentifier: Self.rowCellIdentifier, owner: self) as? DirectoryTreeRowCellView)
            ?? DirectoryTreeRowCellView(identifier: Self.rowCellIdentifier)
        cell.configure(
            with: item,
            indentationWidth: Self.indentationWidth,
            thumbnailProvider: thumbnailProvider,
            thumbnailCache: thumbnailCache
        ) { [weak self] url in
            self?.onToggleDirectoryExpand?(url)
        }
        return cell
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        false
    }

    // MARK: - Setup

    private func buildView() {
        backgroundView.wantsLayer = true
        backgroundView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(backgroundView)

        headerContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(headerContainer)

        let folderSymbolConfig = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        headerIconView.image = NSImage(
            systemSymbolName: "folder.fill",
            accessibilityDescription: nil
        )?.withSymbolConfiguration(folderSymbolConfig)
        headerIconView.contentTintColor = .secondaryLabelColor
        headerIconView.translatesAutoresizingMaskIntoConstraints = false
        headerContainer.addSubview(headerIconView)

        headerTitleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        headerTitleLabel.textColor = .labelColor
        headerTitleLabel.lineBreakMode = .byTruncatingMiddle
        headerTitleLabel.maximumNumberOfLines = 1
        headerTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        headerTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        headerContainer.addSubview(headerTitleLabel)

        configureHeaderButton(
            upButton,
            symbolName: "arrow.up",
            label: AppStrings.text("directoryTree.parentFolder"),
            action: #selector(handleNavigateUp)
        )
        configureHeaderButton(
            refreshButton,
            symbolName: "arrow.clockwise",
            label: AppStrings.text("directoryTree.refresh"),
            action: #selector(handleRefresh)
        )
        configureHeaderButton(
            dockButton,
            symbolName: "pin",
            label: AppStrings.text("directoryTree.dock"),
            action: #selector(handleToggleDock)
        )
        configureHeaderButton(
            closeButton,
            symbolName: "xmark",
            label: AppStrings.text("directoryTree.close"),
            action: #selector(handleClose)
        )
        updateDockButtonPresentation()

        let actionsStack = NSStackView(views: [upButton, refreshButton, dockButton, closeButton])
        actionsStack.orientation = .horizontal
        actionsStack.alignment = .centerY
        actionsStack.spacing = 2
        actionsStack.translatesAutoresizingMaskIntoConstraints = false
        headerContainer.addSubview(actionsStack)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("TreeColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.style = .plain
        tableView.headerView = nil
        tableView.rowHeight = Self.rowHeight
        tableView.intercellSpacing = NSSize(width: 0, height: 1)
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.allowsEmptySelection = true
        tableView.allowsMultipleSelection = false
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.dataSource = self
        tableView.delegate = self
        tableView.onSingleClickRow = { [weak self] rowIndex in
            self?.handleRowSingleClick(at: rowIndex)
        }
        tableView.onDoubleClickRow = { [weak self] rowIndex in
            self?.handleRowDoubleClick(at: rowIndex)
        }
        tableView.contextMenuProvider = { [weak self] rowIndex in
            guard let self, self.rows.indices.contains(rowIndex) else { return nil }
            return self.onContextMenuRequested?(self.rows[rowIndex])
        }

        scrollView.documentView = tableView
        scrollView.scrollerStyle = .overlay
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsetsZero
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        loadingIndicator.style = .spinning
        loadingIndicator.controlSize = .small
        loadingIndicator.isDisplayedWhenStopped = false
        loadingIndicator.isHidden = true
        loadingIndicator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(loadingIndicator)

        resizeHandle.translatesAutoresizingMaskIntoConstraints = false
        resizeHandle.onDragDelta = { [weak self] deltaX in
            guard let self else { return }
            self.onWidthChanged?(self.frame.width + deltaX)
        }
        resizeHandle.onDragEnded = { [weak self] in
            guard let self else { return }
            self.onWidthChangeEnded?(self.frame.width)
        }
        addSubview(resizeHandle)

        NSLayoutConstraint.activate([
            backgroundView.leadingAnchor.constraint(equalTo: leadingAnchor),
            backgroundView.trailingAnchor.constraint(equalTo: trailingAnchor),
            backgroundView.topAnchor.constraint(equalTo: topAnchor),
            backgroundView.bottomAnchor.constraint(equalTo: bottomAnchor),

            headerContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerContainer.topAnchor.constraint(equalTo: topAnchor),
            headerContainer.heightAnchor.constraint(equalToConstant: Self.headerHeight),

            headerIconView.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor, constant: 14),
            headerIconView.centerYAnchor.constraint(equalTo: headerContainer.centerYAnchor),
            headerIconView.widthAnchor.constraint(equalToConstant: 14),
            headerIconView.heightAnchor.constraint(equalToConstant: 14),

            headerTitleLabel.leadingAnchor.constraint(equalTo: headerIconView.trailingAnchor, constant: 6),
            headerTitleLabel.centerYAnchor.constraint(equalTo: headerContainer.centerYAnchor),
            headerTitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: actionsStack.leadingAnchor, constant: -6),

            actionsStack.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor, constant: -10),
            actionsStack.centerYAnchor.constraint(equalTo: headerContainer.centerYAnchor),

            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: headerContainer.bottomAnchor, constant: 2),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),

            loadingIndicator.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            loadingIndicator.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),

            resizeHandle.trailingAnchor.constraint(equalTo: trailingAnchor),
            resizeHandle.topAnchor.constraint(equalTo: topAnchor),
            resizeHandle.bottomAnchor.constraint(equalTo: bottomAnchor),
            resizeHandle.widthAnchor.constraint(equalToConstant: Self.resizeHandleWidth)
        ])
    }

    private func configureHeaderButton(
        _ button: NonFocusingToolbarButton,
        symbolName: String,
        label: String,
        action: Selector
    ) {
        let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        button.title = ""
        button.imagePosition = .imageOnly
        button.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: label)?
            .withSymbolConfiguration(config)
        button.bezelStyle = .toolbar
        button.isBordered = false
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 22),
            button.heightAnchor.constraint(equalToConstant: 22)
        ])
    }

    private func updateDockButtonPresentation() {
        let symbolName = isDocked ? "pin.slash" : "pin"
        let label = AppStrings.text(isDocked ? "directoryTree.undock" : "directoryTree.dock")
        let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        dockButton.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: label)?
            .withSymbolConfiguration(config)
        dockButton.toolTip = label
        dockButton.setAccessibilityLabel(label)
    }

    private func applyChromeStyle() {
        let cornerRadius: CGFloat = isDocked ? 0 : 8
        let effectiveAlpha: CGFloat = isDocked ? 1 : CGFloat(backgroundOpacity)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.backgroundView.layer?.backgroundColor = MainWindowController.canvasBackgroundColor()
                .withAlphaComponent(effectiveAlpha)
                .cgColor
        }
        backgroundView.layer?.cornerRadius = cornerRadius
        backgroundView.layer?.masksToBounds = cornerRadius > 0
        layer?.cornerRadius = cornerRadius
        layer?.masksToBounds = cornerRadius > 0
        layer?.shadowOpacity = 0
    }

    private func handleRowSingleClick(at index: Int) {
        guard rows.indices.contains(index) else { return }
        switch rows[index].kind {
        case let .directory(url, _, _, _):
            onSelectDirectory?(url)
        case let .image(item):
            onSelectImage?(item)
        case .emptyPlaceholder, .errorPlaceholder:
            break
        }
    }

    private func handleRowDoubleClick(at index: Int) {
        guard rows.indices.contains(index) else { return }
        switch rows[index].kind {
        case let .directory(url, _, _, _):
            onDoubleClickDirectory?(url)
        case let .image(item):
            onSelectImage?(item)
        case .emptyPlaceholder, .errorPlaceholder:
            break
        }
    }

    @objc private func handleNavigateUp() {
        onNavigateUp?()
    }

    @objc private func handleRefresh() {
        onRefresh?()
    }

    @objc private func handleToggleDock() {
        onToggleDock?()
    }

    @objc private func handleClose() {
        onClose?()
    }

    // MARK: - Testing Helpers

    var testingRootTitle: String { headerTitleLabel.stringValue }
    var testingRowCount: Int { rows.count }
    var testingRows: [DirectoryTreeRow] { rows }
    var testingIsDocked: Bool { isDocked }
    var testingCanNavigateUp: Bool { upButton.isEnabled }
    var testingScrollerStyle: NSScroller.Style { scrollView.scrollerStyle }
    var testingBackgroundColor: CGColor? { backgroundView.layer?.backgroundColor }
    var testingBackgroundOpacity: Double { isDocked ? 1 : backgroundOpacity }

    func testingHasLoadedThumbnail(at index: Int) -> Bool {
        guard rows.indices.contains(index) else { return false }
        tableView.layoutSubtreeIfNeeded()
        guard let cell = tableView.view(atColumn: 0, row: index, makeIfNecessary: true) as? DirectoryTreeRowCellView else {
            return false
        }
        return cell.testingHasLoadedThumbnail
    }

    func testingClickRow(at index: Int) {
        handleRowSingleClick(at: index)
    }

    func testingDoubleClickRow(at index: Int) {
        handleRowDoubleClick(at: index)
    }

    func testingToggleExpand(at index: Int) {
        guard rows.indices.contains(index),
              case let .directory(url, _, _, _) = rows[index].kind else { return }
        onToggleDirectoryExpand?(url)
    }

    func testingContextMenu(at index: Int) -> NSMenu? {
        guard rows.indices.contains(index) else { return nil }
        return onContextMenuRequested?(rows[index])
    }

    func testingPerformNavigateUp() {
        handleNavigateUp()
    }

    func testingPerformToggleDock() {
        handleToggleDock()
    }

    func testingPerformClose() {
        handleClose()
    }
}

@MainActor
private final class OverlayScrollView: NSScrollView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        super.scrollerStyle = .overlay
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        super.scrollerStyle = .overlay
    }

    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }

    override func tile() {
        super.scrollerStyle = .overlay
        super.tile()
    }
}

@MainActor
private final class NonFocusingToolbarButton: NSButton {
    override var acceptsFirstResponder: Bool { false }
}

@MainActor
private final class NonFocusingTreeTableView: NSTableView {
    var onSingleClickRow: ((Int) -> Void)?
    var onDoubleClickRow: ((Int) -> Void)?
    var contextMenuProvider: ((Int) -> NSMenu?)?

    override var acceptsFirstResponder: Bool { false }

    override func mouseDown(with event: NSEvent) {
        let localPoint = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: localPoint)
        guard clickedRow >= 0 else {
            super.mouseDown(with: event)
            return
        }

        if let cellView = view(atColumn: 0, row: clickedRow, makeIfNecessary: false) as? DirectoryTreeRowCellView,
           cellView.isPointInsideDisclosureButton(event.locationInWindow) {
            super.mouseDown(with: event)
            return
        }

        if event.clickCount == 2 {
            onDoubleClickRow?(clickedRow)
        } else if event.clickCount == 1 {
            onSingleClickRow?(clickedRow)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let localPoint = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: localPoint)
        guard clickedRow >= 0 else { return nil }
        return contextMenuProvider?(clickedRow)
    }
}

@MainActor
private final class DirectoryTreeRowCellView: NSTableCellView {
    private let highlightPill = NSView()
    private let disclosureButton = NonFocusingToolbarButton()
    private let spinner = NSProgressIndicator()
    private let iconSlot = NSView()
    private let thumbnailView = NSView()
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var leadingConstraint: NSLayoutConstraint!
    private var onToggleDisclosure: ((URL) -> Void)?
    private var directoryURL: URL?
    private var representedImageCacheKey: String?
    private var thumbnailRequest: ThumbnailRequest?
    private weak var thumbnailCache: NSCache<NSString, NSImage>?

    var testingHasLoadedThumbnail: Bool {
        !thumbnailView.isHidden && thumbnailView.layer?.contents != nil
    }

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        buildView()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cancelThumbnailRequest()
        representedImageCacheKey = nil
        directoryURL = nil
        thumbnailCache = nil
        thumbnailView.layer?.contents = nil
        thumbnailView.isHidden = true
    }

    func isPointInsideDisclosureButton(_ locationInWindow: NSPoint) -> Bool {
        guard !disclosureButton.isHidden else { return false }
        let point = disclosureButton.convert(locationInWindow, from: nil)
        return disclosureButton.bounds.contains(point)
    }

    func configure(
        with row: DirectoryTreeRow,
        indentationWidth: CGFloat,
        thumbnailProvider: ThumbnailProvider,
        thumbnailCache: NSCache<NSString, NSImage>,
        onToggleDisclosure: @escaping (URL) -> Void
    ) {
        self.onToggleDisclosure = onToggleDisclosure
        self.thumbnailCache = thumbnailCache
        leadingConstraint.constant = 8 + CGFloat(row.depth) * indentationWidth

        highlightPill.isHidden = !row.isHighlighted
        if row.isHighlighted {
            highlightPill.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
        }

        let folderSymbolConfig = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        let placeholderSymbolConfig = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
        let chevronConfig = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)

        switch row.kind {
        case let .directory(url, name, isExpanded, isLoading):
            cancelThumbnailRequest()
            representedImageCacheKey = nil
            directoryURL = url
            disclosureButton.isHidden = isLoading
            let chevronSymbol = isExpanded ? "chevron.down" : "chevron.right"
            disclosureButton.image = NSImage(
                systemSymbolName: chevronSymbol,
                accessibilityDescription: AppStrings.text(isExpanded ? "directoryTree.collapse" : "directoryTree.expand")
            )?.withSymbolConfiguration(chevronConfig)
            disclosureButton.contentTintColor = .secondaryLabelColor

            if isLoading {
                spinner.isHidden = false
                spinner.startAnimation(nil)
            } else {
                spinner.stopAnimation(nil)
                spinner.isHidden = true
            }

            thumbnailView.layer?.contents = nil
            thumbnailView.isHidden = true
            iconView.isHidden = false
            iconView.image = NSImage(
                systemSymbolName: isExpanded ? "folder.fill" : "folder",
                accessibilityDescription: nil
            )?.withSymbolConfiguration(folderSymbolConfig)
            iconView.contentTintColor = row.isHighlighted ? .controlAccentColor : .secondaryLabelColor

            label.stringValue = name
            label.font = .systemFont(ofSize: 12, weight: row.isHighlighted ? .semibold : .regular)
            label.textColor = .labelColor
            toolTip = url.path

        case let .image(item):
            directoryURL = nil
            disclosureButton.isHidden = true
            spinner.stopAnimation(nil)
            spinner.isHidden = true

            let cacheKey = Self.thumbnailCacheKey(for: item)
            thumbnailView.isHidden = false
            thumbnailView.layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.18).cgColor

            if let cachedImage = thumbnailCache.object(forKey: cacheKey as NSString) {
                cancelThumbnailRequest()
                representedImageCacheKey = cacheKey
                thumbnailView.layer?.contents = cachedImage
                iconView.isHidden = true
            } else if representedImageCacheKey != cacheKey || thumbnailView.layer?.contents == nil {
                cancelThumbnailRequest()
                representedImageCacheKey = cacheKey
                thumbnailView.layer?.contents = nil
                iconView.isHidden = false
                iconView.image = NSImage(
                    systemSymbolName: "photo",
                    accessibilityDescription: nil
                )?.withSymbolConfiguration(placeholderSymbolConfig)
                iconView.contentTintColor = .tertiaryLabelColor

                thumbnailRequest = thumbnailProvider.loadThumbnail(for: item) { [weak self, cacheKey] result in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.representedImageCacheKey == cacheKey else { return }
                        self.thumbnailRequest = nil
                        if case let .success(image) = result {
                            self.thumbnailCache?.setObject(image, forKey: cacheKey as NSString)
                            self.thumbnailView.layer?.contents = image
                            self.iconView.isHidden = true
                        }
                    }
                }
            }

            label.stringValue = item.displayFilename
            label.font = .systemFont(ofSize: 12, weight: row.isHighlighted ? .semibold : .regular)
            label.textColor = .labelColor
            toolTip = item.url.path

        case .emptyPlaceholder:
            cancelThumbnailRequest()
            representedImageCacheKey = nil
            directoryURL = nil
            disclosureButton.isHidden = true
            spinner.stopAnimation(nil)
            spinner.isHidden = true
            thumbnailView.layer?.contents = nil
            thumbnailView.isHidden = true
            iconView.isHidden = true
            label.stringValue = AppStrings.text("directoryTree.emptyFolder")
            label.font = .systemFont(ofSize: 11, weight: .regular)
            label.textColor = .tertiaryLabelColor
            toolTip = nil

        case let .errorPlaceholder(_, message):
            cancelThumbnailRequest()
            representedImageCacheKey = nil
            directoryURL = nil
            disclosureButton.isHidden = true
            spinner.stopAnimation(nil)
            spinner.isHidden = true
            thumbnailView.layer?.contents = nil
            thumbnailView.isHidden = true
            iconView.isHidden = false
            iconView.image = NSImage(
                systemSymbolName: "exclamationmark.triangle",
                accessibilityDescription: nil
            )?.withSymbolConfiguration(folderSymbolConfig)
            iconView.contentTintColor = .secondaryLabelColor
            label.stringValue = message
            label.font = .systemFont(ofSize: 11, weight: .regular)
            label.textColor = .secondaryLabelColor
            toolTip = message
        }
    }

    private func cancelThumbnailRequest() {
        thumbnailRequest?.cancel()
        thumbnailRequest = nil
    }

    private static func thumbnailCacheKey(for item: ImageItem) -> String {
        let path = DirectoryTreeScanner.canonicalPath(for: item.url)
        return "\(path)|\(item.fileSize)|\(item.contentModificationDate.timeIntervalSinceReferenceDate)"
    }

    private func buildView() {
        highlightPill.wantsLayer = true
        highlightPill.layer?.cornerRadius = 6
        highlightPill.translatesAutoresizingMaskIntoConstraints = false
        addSubview(highlightPill)

        disclosureButton.title = ""
        disclosureButton.imagePosition = .imageOnly
        disclosureButton.bezelStyle = .toolbar
        disclosureButton.isBordered = false
        disclosureButton.target = self
        disclosureButton.action = #selector(handleDisclosurePressed)
        disclosureButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(disclosureButton)

        spinner.style = .spinning
        spinner.controlSize = .mini
        spinner.isDisplayedWhenStopped = false
        spinner.isHidden = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(spinner)

        iconSlot.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconSlot)

        thumbnailView.wantsLayer = true
        thumbnailView.layer?.cornerRadius = 4
        thumbnailView.layer?.masksToBounds = true
        thumbnailView.layer?.contentsGravity = .resizeAspectFill
        thumbnailView.isHidden = true
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        iconSlot.addSubview(thumbnailView)

        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconSlot.addSubview(iconView)

        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        leadingConstraint = disclosureButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8)
        NSLayoutConstraint.activate([
            highlightPill.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            highlightPill.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            highlightPill.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            highlightPill.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),

            leadingConstraint,
            disclosureButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            disclosureButton.widthAnchor.constraint(equalToConstant: 16),
            disclosureButton.heightAnchor.constraint(equalToConstant: 16),

            spinner.centerXAnchor.constraint(equalTo: disclosureButton.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: disclosureButton.centerYAnchor),

            iconSlot.leadingAnchor.constraint(equalTo: disclosureButton.trailingAnchor, constant: 2),
            iconSlot.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconSlot.widthAnchor.constraint(equalToConstant: DirectoryTreeView.thumbnailSize),
            iconSlot.heightAnchor.constraint(equalToConstant: DirectoryTreeView.thumbnailSize),

            thumbnailView.leadingAnchor.constraint(equalTo: iconSlot.leadingAnchor),
            thumbnailView.trailingAnchor.constraint(equalTo: iconSlot.trailingAnchor),
            thumbnailView.topAnchor.constraint(equalTo: iconSlot.topAnchor),
            thumbnailView.bottomAnchor.constraint(equalTo: iconSlot.bottomAnchor),

            iconView.centerXAnchor.constraint(equalTo: iconSlot.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconSlot.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),

            label.leadingAnchor.constraint(equalTo: iconSlot.trailingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @objc private func handleDisclosurePressed() {
        guard let directoryURL else { return }
        onToggleDisclosure?(directoryURL)
    }
}

@MainActor
private final class SidebarResizeHandleView: NSView {
    var onDragDelta: ((CGFloat) -> Void)?
    var onDragEnded: (() -> Void)?

    private var lastWindowX: CGFloat?
    private var trackingArea: NSTrackingArea?

    override var acceptsFirstResponder: Bool { false }

    override func updateTrackingAreas() {
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseEnteredAndExited, .cursorUpdate],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.resizeLeftRight.set()
    }

    override func mouseEntered(with event: NSEvent) {
        NSCursor.resizeLeftRight.set()
        super.mouseEntered(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        if lastWindowX == nil {
            NSCursor.arrow.set()
        }
        super.mouseExited(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        lastWindowX = event.locationInWindow.x
        NSCursor.resizeLeftRight.push()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let previousX = lastWindowX else { return }
        let currentX = event.locationInWindow.x
        let delta = currentX - previousX
        lastWindowX = currentX
        if abs(delta) > 0.01 {
            onDragDelta?(delta)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if lastWindowX != nil {
            lastWindowX = nil
            NSCursor.pop()
            onDragEnded?()
        }
    }
}
