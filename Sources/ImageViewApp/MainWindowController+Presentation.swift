import AppKit
import ImageViewCore
import SwiftUI

extension MainWindowController {
    func syncFilmstripContent(navigationState: NavigationState?) {
        guard settings.showsFilmstrip else {
            filmstripView.apply(items: [], current: nil)
            return
        }
        filmstripView.apply(
            items: navigationState?.items ?? [],
            current: navigationState?.currentItem
        )
    }

    func updateContinuousReadingPresentation() {
        let shouldShow = settings.usesContinuousReading
            && viewModel.currentImage != nil
            && !isFolderBrowserMode
        continuousReadingView.isHidden = !shouldShow
        canvas.isHidden = shouldShow || isFolderBrowserMode
        if shouldShow {
            refreshContinuousReadingWindow()
        } else {
            continuousReadingTask?.cancel()
            continuousReadingTask = nil
        }
        bottomZoomLabel.isHidden = shouldShow || isFolderBrowserMode || viewModel.currentImage == nil
    }

    func refreshContinuousReadingWindow() {
        continuousReadingTask?.cancel()
        let viewModel = viewModel
        let focusedItemID = continuousReadingFocusID ?? viewModel.navigationState?.currentItem?.id
        continuousReadingTask = Task { [weak self, viewModel] in
            let pages = await viewModel.continuousReadingPages(centeredAt: focusedItemID)
            guard !Task.isCancelled, let self, self.settings.usesContinuousReading else { return }
            self.continuousReadingView.apply(
                pages: pages,
                currentItemID: focusedItemID
            )
        }
    }

    func updateInspector(metadata: ImageMetadata?) {
        inspectorView.rootView = InspectorView(
            metadata: metadata,
            isDocked: isInspectorDocked,
            backgroundOpacity: settings.floatingPanelOpacity,
            onToggleDock: { [weak self] in self?.toggleInspectorDock() },
            onClose: { [weak self] in self?.settings.showsInspector = false }
        )
    }

    func toggleInspectorDock() {
        isInspectorDocked.toggle()
        updateInspector(metadata: viewModel.currentMetadata)
        updateInspectorLayout()
    }

    func updateInspectorLayout() {
        let shouldReserveSidebar = isInspectorDocked
            && settings.showsInspector
            && viewModel.currentImage != nil
            && !isFolderBrowserMode
        canvasTrailingConstraint?.constant = shouldReserveSidebar ? -252 : 0
        inspectorView.layer?.cornerRadius = shouldReserveSidebar ? 0 : 8
        rootView.layoutSubtreeIfNeeded()
    }

    func toggleDirectoryTreeDock() {
        settings.isDirectoryTreeDocked.toggle()
        renderDirectoryTree()
        updateDirectoryTreeLayout()
    }

    func previewDirectoryTreeWidth(_ proposedWidth: CGFloat) {
        activeDirectoryTreeWidth = clampedDirectoryTreeWidthForCurrentWindow(proposedWidth)
        updateDirectoryTreeLayout()
    }

    func commitDirectoryTreeWidth(_ finalWidth: CGFloat) {
        let clamped = clampedDirectoryTreeWidthForCurrentWindow(finalWidth)
        activeDirectoryTreeWidth = clamped
        settings.directoryTreeWidth = clamped
        updateDirectoryTreeLayout()
    }

    func renderDirectoryTree(
        rootURL: URL? = nil,
        rows: [DirectoryTreeRow]? = nil,
        isRootLoading: Bool? = nil
    ) {
        let resolvedRootURL = rootURL ?? directoryTreeViewModel.rootURL
        directoryTreeView.apply(
            rootTitle: DirectoryTreeViewModel.rootTitle(for: resolvedRootURL),
            rootPathTooltip: resolvedRootURL?.path,
            canNavigateUp: DirectoryTreeViewModel.canNavigateUp(from: resolvedRootURL),
            isDocked: settings.isDirectoryTreeDocked,
            backgroundOpacity: settings.floatingPanelOpacity,
            isRootLoading: isRootLoading ?? directoryTreeViewModel.isRootLoading,
            rows: rows ?? directoryTreeViewModel.rows
        )
    }

    func updateDirectoryTreeLayout(rootURLOverride: URL?? = nil) {
        let effectiveRootURL = rootURLOverride ?? directoryTreeViewModel.rootURL
        let hasContext = hasDirectoryTreeContext(effectiveRootURL: effectiveRootURL)
        let shouldShow = Self.shouldDisplayDirectoryTree(
            isEnabled: settings.showsDirectoryTree,
            hasDirectoryContext: hasContext
        )
        directoryTreeView.isHidden = !shouldShow
        bottomTreeButton.isHidden = !hasContext
        bottomTreeButton.state = settings.showsDirectoryTree ? .on : .off

        let width = clampedDirectoryTreeWidthForCurrentWindow(activeDirectoryTreeWidth)
        directoryTreeWidthConstraint?.constant = width

        let isDocked = settings.isDirectoryTreeDocked
        let reserveDockedSidebar = shouldShow && isDocked
        let containerHeight = rootView.bounds.height > 0 ? rootView.bounds.height : 760
        let availableHeight = max(200, containerHeight - Self.titleBarHeight - Self.bottomBarHeight)
        directoryTreeHeightConstraint?.constant = floor(availableHeight * Self.directoryTreeHeightRatio)

        if isDocked {
            directoryTreeLeadingConstraint?.constant = 0
            directoryTreeTopConstraint?.constant = Self.titleBarHeight
            directoryTreeMaxBottomConstraint?.constant = -Self.bottomBarHeight
        } else {
            directoryTreeLeadingConstraint?.constant = 16
            directoryTreeTopConstraint?.constant = Self.titleBarHeight + 16
            directoryTreeMaxBottomConstraint?.constant = -(Self.bottomBarHeight + 16)
        }

        canvasLeadingConstraint?.constant = reserveDockedSidebar ? width : 0
        folderBrowserLeadingConstraint?.constant = reserveDockedSidebar ? width : 0

        let floatingArrowOffset: CGFloat = (shouldShow && !isDocked && !isFolderBrowserMode) ? (width + 16) : 0
        pageNavigationOverlayView.setLeadingControlOffset(floatingArrowOffset)
        rootView.layoutSubtreeIfNeeded()
    }

    func syncDirectoryTreeForViewer(url: URL, revealInTree: Bool = true) {
        directoryTreeViewModel.syncForViewerImage(
            url,
            shouldLoad: settings.showsDirectoryTree,
            revealInTree: revealInTree
        )
        updateDirectoryTreeLayout()
    }

    func syncDirectoryTreeForFolderBrowser(url: URL, revealInTree: Bool = true) {
        directoryTreeViewModel.syncForFolderBrowser(
            url,
            shouldLoad: settings.showsDirectoryTree,
            revealInTree: revealInTree
        )
        updateDirectoryTreeLayout()
    }

    func refreshDirectoryTreeDirectories(_ directoryURLs: Set<URL>) {
        guard !directoryURLs.isEmpty else { return }
        directoryTreeViewModel.refreshOrInvalidateDirectories(
            directoryURLs,
            isVisible: settings.showsDirectoryTree && !directoryTreeView.isHidden
        )
    }

    func handleDirectoryTreeDirectoryClicked(_ folderURL: URL) {
        if isFolderBrowserMode {
            openFolderFromDirectoryTree(folderURL)
        } else {
            directoryTreeViewModel.toggleExpanded(folderURL)
        }
    }

    func openFolderFromDirectoryTree(_ folderURL: URL) {
        let normalizedFolder = folderURL.standardizedFileURL
        if isFolderBrowserMode,
           folderBrowserViewModel.session?.folderURL.standardizedFileURL == normalizedFolder {
            syncDirectoryTreeForFolderBrowser(url: normalizedFolder, revealInTree: false)
            return
        }
        openFolder(url: normalizedFolder)
    }

    func openImageFromDirectoryTree(_ item: ImageItem) {
        let targetPath = DirectoryTreeScanner.canonicalPath(for: item.url)
        if !isFolderBrowserMode,
           let matchedItem = viewModel.navigationState?.items.first(where: {
               DirectoryTreeScanner.canonicalPath(for: $0.url) == targetPath
           }) {
            selectImage(matchedItem)
            return
        }
        open(url: item.url)
    }

    private func clampedDirectoryTreeWidthForCurrentWindow(_ width: CGFloat) -> CGFloat {
        let baseClamped = AppSettings.clampedDirectoryTreeWidth(width)
        let availableWidth = rootView.bounds.width
        guard availableWidth > 0 else { return baseClamped }
        let windowBoundMax = max(
            AppSettings.minimumDirectoryTreeWidth,
            min(AppSettings.maximumDirectoryTreeWidth, floor(availableWidth * 0.45))
        )
        return min(max(baseClamped, AppSettings.minimumDirectoryTreeWidth), windowBoundMax)
    }

    func revealFilmstripOverlay() {
        guard filmstripIsEligible(pointerIsActive: true) else {
            hideFilmstripOverlay(immediately: true)
            return
        }
        cancelFilmstripAutoHide()
        filmstripOverlayView.isHidden = false

        if filmstripOverlayView.alphaValue < 1 {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                filmstripOverlayView.animator().alphaValue = 1
            }
        }

        scheduleFilmstripAutoHide()
    }

    func cancelFilmstripAutoHide() {
        filmstripAutoHide.cancel()
    }

    func filmstripIsEligible(pointerIsActive: Bool) -> Bool {
        Self.shouldDisplayFilmstripOverlay(
            isEnabled: settings.showsFilmstrip,
            hasLoadedImage: viewModel.currentImage != nil,
            canvasScale: canvas.scale,
            pointerIsActive: pointerIsActive
        )
    }

    func scheduleFilmstripAutoHide() {
        guard Self.shouldAutoHideFilmstrip(
            isEnabled: settings.showsFilmstrip,
            pointerIsOverOverlay: isPointerOverFilmstrip
        ) else { return }
        filmstripAutoHide.schedule(after: Self.overlayAutoHideDelay) { [weak self] in
            self?.hideFilmstripOverlay()
        }
    }

    func hideFilmstripOverlay(immediately: Bool = false) {
        cancelFilmstripAutoHide()
        guard !filmstripOverlayView.isHidden else { return }

        if immediately {
            isPointerOverFilmstrip = false
            filmstripOverlayView.alphaValue = 0
            filmstripOverlayView.isHidden = true
            return
        }

        let generation = filmstripAutoHide.generation
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.overlayFadeOutDuration
            filmstripOverlayView.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.filmstripAutoHide.generation == generation else { return }
                self.filmstripOverlayView.isHidden = true
            }
        }
    }

    func revealPageControls() {
        guard Self.shouldDisplayPageControls(
            isEnabled: settings.showsPageControls,
            itemCount: viewModel.navigationState?.items.count ?? 0,
            isCropping: cropOverlay.isCropping
        ) else {
            hidePageControls(immediately: true)
            return
        }

        cancelPageControlsAutoHide()
        pageNavigationOverlayView.isHidden = false
        if pageNavigationOverlayView.alphaValue < 1 {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                pageNavigationOverlayView.animator().alphaValue = 1
            }
        }
        schedulePageControlsAutoHide()
    }

    func cancelPageControlsAutoHide() {
        pageControlsAutoHide.cancel()
    }

    func schedulePageControlsAutoHide() {
        guard Self.shouldAutoHidePageControls(
            pointerIsOverControls: isPointerOverPageControls
        ) else { return }
        pageControlsAutoHide.schedule(after: Self.overlayAutoHideDelay) { [weak self] in
            self?.hidePageControls()
        }
    }

    func hidePageControls(immediately: Bool = false) {
        cancelPageControlsAutoHide()
        guard !pageNavigationOverlayView.isHidden else { return }

        if immediately {
            pageNavigationOverlayView.alphaValue = 0
            pageNavigationOverlayView.isHidden = true
            return
        }

        let generation = pageControlsAutoHide.generation
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.overlayFadeOutDuration
            pageNavigationOverlayView.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.pageControlsAutoHide.generation == generation else { return }
                self.pageNavigationOverlayView.isHidden = true
            }
        }
    }

    func showUsageHintIfNeeded() {
        guard !settings.hasShownUsageHint, usageHintView.isHidden else { return }
        settings.hasShownUsageHint = true
        usageHintView.alphaValue = 1
        usageHintView.isHidden = false
        NSAccessibility.post(element: usageHintView, notification: .announcementRequested)
        usageHintTimer?.invalidate()
        usageHintTimer = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.hideUsageHint() }
        }
    }

    func hideUsageHint() {
        usageHintTimer?.invalidate()
        usageHintTimer = nil
        usageHintView.isHidden = true
    }

    func handlePointerMoved(at point: NSPoint) {
        hideUsageHint()
        updateChromeForPointerLocation(point)
        guard !isFolderBrowserMode else { return }
        revealFilmstripOverlay()
        revealPageControls()
    }

    func handlePointerExitedWindow() {
        guard isImmersiveChromeModeActive else { return }
        isPointerInChromeRevealZone = false
        if !titleBarView.isHidden || !bottomBarView.isHidden {
            scheduleChromeAutoHide()
        }
    }

    func updateChromePresentation(forceHideInImmersive: Bool = false, forceSync: Bool = false) {
        let shouldUseImmersive = usesImmersiveAutoHideChrome
        guard forceSync || forceHideInImmersive || shouldUseImmersive != isImmersiveChromeModeActive else {
            return
        }
        let wasImmersive = isImmersiveChromeModeActive
        isImmersiveChromeModeActive = shouldUseImmersive

        if shouldUseImmersive {
            canvasTopConstraint.constant = 0
            canvasBottomConstraint.constant = 0
            if !wasImmersive || forceHideInImmersive {
                fullScreenChromeHideTimer?.invalidate()
                fullScreenChromeHideTimer = nil
                isPointerInChromeRevealZone = false
                setFullScreenChromeVisible(false)
            } else {
                setFullScreenChromeVisible(!titleBarView.isHidden)
            }
        } else {
            fullScreenChromeHideTimer?.invalidate()
            fullScreenChromeHideTimer = nil
            isPointerInChromeRevealZone = false
            canvasTopConstraint.constant = Self.titleBarHeight
            canvasBottomConstraint.constant = -Self.bottomBarHeight
            setFullScreenChromeVisible(true)
        }
        rootView.needsLayout = true
    }

    private func updateChromeForPointerLocation(_ point: NSPoint) {
        guard isImmersiveChromeModeActive else { return }
        let inRevealZone = Self.isPointInChromeRevealZone(point, in: rootView.bounds)
        isPointerInChromeRevealZone = inRevealZone
        if inRevealZone {
            fullScreenChromeHideTimer?.invalidate()
            fullScreenChromeHideTimer = nil
            setFullScreenChromeVisible(true)
        } else if (!titleBarView.isHidden || !bottomBarView.isHidden), fullScreenChromeHideTimer == nil {
            scheduleChromeAutoHide()
        }
    }

    func revealFullScreenChromeIfNeeded() {
        guard isImmersiveChromeModeActive || isInFullScreen else { return }
        setFullScreenChromeVisible(true)
        scheduleChromeAutoHide()
    }

    private func scheduleChromeAutoHide() {
        fullScreenChromeHideTimer?.invalidate()
        fullScreenChromeHideTimer = Timer.scheduledTimer(
            withTimeInterval: Self.overlayAutoHideDelay,
            repeats: false
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isImmersiveChromeModeActive, !self.isPointerInChromeRevealZone else {
                    return
                }
                self.setFullScreenChromeVisible(false)
                self.fullScreenChromeHideTimer = nil
            }
        }
    }

    func setFullScreenChromeVisible(_ visible: Bool) {
        let showStandardButtons = visible || isInFullScreen
        titleBarView.isHidden = !visible
        titleBarDivider.isHidden = !visible
        bottomBarView.isHidden = !visible
        bottomBarDivider.isHidden = !visible
        if let window {
            for buttonType in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                window.standardWindowButton(buttonType)?.isHidden = !showStandardButtons
            }
        }
    }

    func announceLoadedImageIfNeeded(hasImage: Bool, loadPhase: ImageLoadPhase) {
        guard hasImage, loadPhase == .full,
              let url = viewModel.navigationState?.currentItem?.url.standardizedFileURL else {
            if !hasImage { lastAnnouncedLoadedURL = nil }
            return
        }
        guard lastAnnouncedLoadedURL != url else { return }
        lastAnnouncedLoadedURL = url
        let message = String(
            format: AppStrings.text("viewer.announcement.loaded"),
            url.lastPathComponent
        )
        if let accessibilityAnnouncementHandlerForTesting {
            accessibilityAnnouncementHandlerForTesting(message)
            return
        }
        NSAccessibility.post(
            element: canvas,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue
            ]
        )
    }

}

