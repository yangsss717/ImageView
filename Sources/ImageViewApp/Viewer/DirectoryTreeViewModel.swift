import Combine
import Foundation
import ImageViewCore

struct DirectoryTreeRow: Equatable, Identifiable {
    enum Kind: Equatable {
        case directory(url: URL, name: String, isExpanded: Bool, isLoading: Bool)
        case image(ImageItem)
        case emptyPlaceholder(parentDirectoryURL: URL)
        case errorPlaceholder(parentDirectoryURL: URL, message: String)
    }

    let id: String
    let depth: Int
    let kind: Kind
    let isHighlighted: Bool
}

@MainActor
final class DirectoryTreeViewModel: ObservableObject {
    typealias ScanChildren = @Sendable (URL) async throws -> [DirectoryTreeEntry]

    @Published private(set) var rootURL: URL?
    @Published private(set) var rows: [DirectoryTreeRow] = []
    @Published private(set) var isRootLoading = false
    @Published private(set) var revealRowIndex: Int?
    @Published private(set) var revealRequestID: UInt64 = 0

    static func rootTitle(for rootURL: URL?) -> String {
        guard let rootURL else { return AppStrings.text("directoryTree.title") }
        let name = rootURL.lastPathComponent
        return name.isEmpty ? rootURL.path : name
    }

    static func canNavigateUp(from rootURL: URL?) -> Bool {
        guard let rootURL else { return false }
        return DirectoryTreeScanner.parentDirectory(of: rootURL) != nil
    }

    var rootTitle: String {
        Self.rootTitle(for: rootURL)
    }

    var rootPathTooltip: String? {
        rootURL?.path
    }

    var canNavigateUp: Bool {
        Self.canNavigateUp(from: rootURL)
    }

    private let scanChildren: ScanChildren
    private var childrenByPath: [String: [DirectoryTreeEntry]] = [:]
    private var expandedPaths: Set<String> = []
    private var loadingPaths: Set<String> = []
    private var errorByPath: [String: String] = [:]
    private var directoryURLByPath: [String: URL] = [:]
    private var loadTasksByPath: [String: Task<Void, Never>] = [:]
    private var loadGenerationByPath: [String: UInt64] = [:]
    private var rootGeneration: UInt64 = 0
    private var highlightedImagePath: String?
    private var highlightedFolderPath: String?
    private var pendingRevealPath: String?

    init(
        scanChildren: @escaping ScanChildren = {
            try await DirectoryTreeScanner().scanChildren(of: $0)
        }
    ) {
        self.scanChildren = scanChildren
    }

    deinit {
        for task in loadTasksByPath.values {
            task.cancel()
        }
    }

    func syncForViewerImage(
        _ imageURL: URL,
        shouldLoad: Bool = true,
        revealInTree: Bool = true
    ) {
        let imagePath = DirectoryTreeScanner.canonicalPath(for: imageURL)
        let containingDirectory = normalizedDirectoryURL(imageURL.deletingLastPathComponent())
        highlightedImagePath = imagePath
        highlightedFolderPath = nil
        pendingRevealPath = revealInTree ? imagePath : nil

        if let rootURL,
           DirectoryTreeScanner.contains(rootDirectory: rootURL, descendantURL: containingDirectory) {
            let ancestors = DirectoryTreeScanner.ancestorDirectories(from: rootURL, to: imageURL)
            for ancestor in ancestors {
                let ancestorPath = DirectoryTreeScanner.canonicalPath(for: ancestor)
                expandedPaths.insert(ancestorPath)
                directoryURLByPath[ancestorPath] = normalizedDirectoryURL(ancestor)
            }
            if shouldLoad {
                ensureLoaded(directoryURL: rootURL)
                for ancestor in ancestors {
                    ensureLoaded(directoryURL: ancestor)
                }
                let parentPath = DirectoryTreeScanner.canonicalPath(for: containingDirectory)
                if let cached = childrenByPath[parentPath],
                   !cached.contains(where: { entryMatchesImagePath($0, imagePath) }) {
                    loadDirectory(containingDirectory, forceReload: true)
                }
            }
            rebuildRows()
            return
        }

        replaceRoot(with: containingDirectory, shouldLoad: shouldLoad)
    }

    func syncForFolderBrowser(
        _ folderURL: URL,
        shouldLoad: Bool = true,
        revealInTree: Bool = true
    ) {
        let normalizedFolder = normalizedDirectoryURL(folderURL)
        let folderPath = DirectoryTreeScanner.canonicalPath(for: normalizedFolder)
        highlightedImagePath = nil
        highlightedFolderPath = folderPath
        pendingRevealPath = revealInTree ? folderPath : nil

        if let rootURL,
           DirectoryTreeScanner.contains(rootDirectory: rootURL, descendantURL: normalizedFolder) {
            let ancestors = DirectoryTreeScanner.ancestorDirectories(from: rootURL, to: normalizedFolder)
            for ancestor in ancestors {
                let ancestorPath = DirectoryTreeScanner.canonicalPath(for: ancestor)
                expandedPaths.insert(ancestorPath)
                directoryURLByPath[ancestorPath] = normalizedDirectoryURL(ancestor)
            }
            if shouldLoad {
                ensureLoaded(directoryURL: rootURL)
                for ancestor in ancestors {
                    ensureLoaded(directoryURL: ancestor)
                }
            }
            rebuildRows()
            return
        }

        replaceRoot(with: normalizedFolder, shouldLoad: shouldLoad)
    }

    func setRoot(_ folderURL: URL, shouldLoad: Bool = true) {
        let normalizedFolder = normalizedDirectoryURL(folderURL)
        let folderPath = DirectoryTreeScanner.canonicalPath(for: normalizedFolder)
        if let rootURL,
           DirectoryTreeScanner.canonicalPath(for: rootURL) == folderPath {
            if shouldLoad {
                ensureLoaded(directoryURL: normalizedFolder)
            }
            rebuildRows()
            return
        }

        // Preserve cached subtrees that remain descendants of the new root so
        // navigating deeper or higher keeps expanded state intact.
        let retainedChildren = childrenByPath.filter { path, _ in
            DirectoryTreeScanner.contains(
                rootDirectory: normalizedFolder,
                descendantURL: URL(fileURLWithPath: path, isDirectory: true)
            )
        }
        let retainedExpanded = expandedPaths.filter { path in
            path != folderPath && DirectoryTreeScanner.contains(
                rootDirectory: normalizedFolder,
                descendantURL: URL(fileURLWithPath: path, isDirectory: true)
            )
        }
        let retainedURLs = directoryURLByPath.filter { path, _ in
            DirectoryTreeScanner.contains(
                rootDirectory: normalizedFolder,
                descendantURL: URL(fileURLWithPath: path, isDirectory: true)
            )
        }

        cancelAllLoadTasks()
        rootGeneration &+= 1
        rootURL = normalizedFolder
        childrenByPath = retainedChildren
        expandedPaths = retainedExpanded
        directoryURLByPath = retainedURLs
        directoryURLByPath[folderPath] = normalizedFolder
        loadingPaths.removeAll()
        errorByPath.removeAll()

        if let highlightedImagePath,
           !DirectoryTreeScanner.contains(
               rootDirectory: normalizedFolder,
               descendantURL: URL(fileURLWithPath: highlightedImagePath)
           ) {
            pendingRevealPath = nil
        }

        if shouldLoad {
            ensureLoaded(directoryURL: normalizedFolder)
        }
        rebuildRows()
    }

    func navigateUp(shouldLoad: Bool = true) {
        guard let currentRoot = rootURL,
              let parent = DirectoryTreeScanner.parentDirectory(of: currentRoot) else {
            return
        }
        let normalizedParent = normalizedDirectoryURL(parent)
        let currentRootPath = DirectoryTreeScanner.canonicalPath(for: currentRoot)
        let parentPath = DirectoryTreeScanner.canonicalPath(for: normalizedParent)

        rootGeneration &+= 1
        rootURL = normalizedParent
        directoryURLByPath[parentPath] = normalizedParent
        directoryURLByPath[currentRootPath] = currentRoot
        expandedPaths.insert(currentRootPath)
        pendingRevealPath = highlightedImagePath ?? highlightedFolderPath ?? currentRootPath

        if shouldLoad {
            loadDirectory(normalizedParent, forceReload: true)
        }
        rebuildRows()
    }

    func toggleExpanded(_ directoryURL: URL) {
        let normalized = normalizedDirectoryURL(directoryURL)
        let path = DirectoryTreeScanner.canonicalPath(for: normalized)
        directoryURLByPath[path] = normalized
        if expandedPaths.contains(path) {
            expandedPaths.remove(path)
            rebuildRows()
        } else {
            expandedPaths.insert(path)
            ensureLoaded(directoryURL: normalized)
            rebuildRows()
        }
    }

    func expand(_ directoryURL: URL) {
        let normalized = normalizedDirectoryURL(directoryURL)
        let path = DirectoryTreeScanner.canonicalPath(for: normalized)
        directoryURLByPath[path] = normalized
        guard !expandedPaths.contains(path) else {
            ensureLoaded(directoryURL: normalized)
            return
        }
        expandedPaths.insert(path)
        ensureLoaded(directoryURL: normalized)
        rebuildRows()
    }

    func ensureVisibleContentLoaded() {
        guard let rootURL else { return }
        ensureLoaded(directoryURL: rootURL)
        for path in expandedPaths {
            let url = directoryURLByPath[path] ?? URL(fileURLWithPath: path, isDirectory: true)
            if DirectoryTreeScanner.contains(rootDirectory: rootURL, descendantURL: url) {
                ensureLoaded(directoryURL: url)
            }
        }
        rebuildRows()
    }

    func refreshAllLoadedDirectories() {
        guard let rootURL else { return }
        let rootPath = DirectoryTreeScanner.canonicalPath(for: rootURL)
        var directoriesToReload: [(String, URL)] = [(rootPath, rootURL)]
        for path in expandedPaths where path != rootPath {
            let url = directoryURLByPath[path] ?? URL(fileURLWithPath: path, isDirectory: true)
            if DirectoryTreeScanner.contains(rootDirectory: rootURL, descendantURL: url) {
                directoriesToReload.append((path, url))
            }
        }
        for (_, url) in directoriesToReload {
            loadDirectory(url, forceReload: true)
        }
        rebuildRows()
    }

    func refreshOrInvalidateDirectories(_ directoryURLs: Set<URL>, isVisible: Bool) {
        guard let rootURL else { return }
        let rootPath = DirectoryTreeScanner.canonicalPath(for: rootURL)

        for rawURL in directoryURLs {
            let normalized = normalizedDirectoryURL(rawURL)
            let path = DirectoryTreeScanner.canonicalPath(for: normalized)
            guard DirectoryTreeScanner.contains(rootDirectory: rootURL, descendantURL: normalized) else {
                continue
            }
            let isRelevant = path == rootPath || childrenByPath[path] != nil || expandedPaths.contains(path)
            guard isRelevant else { continue }

            if isVisible {
                loadDirectory(normalized, forceReload: true)
            } else {
                childrenByPath.removeValue(forKey: path)
                errorByPath.removeValue(forKey: path)
            }
        }
    }

    func clear() {
        cancelAllLoadTasks()
        rootGeneration &+= 1
        rootURL = nil
        childrenByPath.removeAll()
        expandedPaths.removeAll()
        loadingPaths.removeAll()
        errorByPath.removeAll()
        directoryURLByPath.removeAll()
        highlightedImagePath = nil
        highlightedFolderPath = nil
        pendingRevealPath = nil
        isRootLoading = false
        revealRowIndex = nil
        rows = []
    }

    func waitForAllLoadsForTesting() async {
        while !loadTasksByPath.isEmpty {
            let activeTasks = Array(loadTasksByPath.values)
            for task in activeTasks {
                await task.value
            }
        }
    }

    private func replaceRoot(with directoryURL: URL, shouldLoad: Bool) {
        cancelAllLoadTasks()
        rootGeneration &+= 1
        let rootPath = DirectoryTreeScanner.canonicalPath(for: directoryURL)
        rootURL = directoryURL
        childrenByPath.removeAll()
        expandedPaths.removeAll()
        loadingPaths.removeAll()
        errorByPath.removeAll()
        directoryURLByPath = [rootPath: directoryURL]
        if shouldLoad {
            loadDirectory(directoryURL, forceReload: true)
        }
        rebuildRows()
    }

    private func ensureLoaded(directoryURL: URL) {
        let normalized = normalizedDirectoryURL(directoryURL)
        let path = DirectoryTreeScanner.canonicalPath(for: normalized)
        directoryURLByPath[path] = normalized
        if childrenByPath[path] == nil && !loadingPaths.contains(path) {
            loadDirectory(normalized, forceReload: false)
        }
    }

    private func loadDirectory(_ directoryURL: URL, forceReload: Bool) {
        let normalized = normalizedDirectoryURL(directoryURL)
        let path = DirectoryTreeScanner.canonicalPath(for: normalized)
        directoryURLByPath[path] = normalized

        if !forceReload, childrenByPath[path] != nil {
            return
        }

        loadTasksByPath[path]?.cancel()
        let nextGeneration = (loadGenerationByPath[path] ?? 0) &+ 1
        loadGenerationByPath[path] = nextGeneration
        let capturedRootGeneration = rootGeneration
        loadingPaths.insert(path)
        errorByPath.removeValue(forKey: path)
        updateRootLoadingState()

        let scanChildren = self.scanChildren
        loadTasksByPath[path] = Task { [weak self] in
            do {
                let entries = try await scanChildren(normalized)
                guard !Task.isCancelled, let self else { return }
                guard self.rootGeneration == capturedRootGeneration,
                      self.loadGenerationByPath[path] == nextGeneration else {
                    return
                }
                self.finishDirectoryLoad(path: path, entries: entries)
            } catch is CancellationError {
                return
            } catch {
                guard let self,
                      self.rootGeneration == capturedRootGeneration,
                      self.loadGenerationByPath[path] == nextGeneration else {
                    return
                }
                self.failDirectoryLoad(path: path, error: error)
            }
        }
    }

    private func finishDirectoryLoad(path: String, entries: [DirectoryTreeEntry]) {
        loadingPaths.remove(path)
        loadTasksByPath.removeValue(forKey: path)
        errorByPath.removeValue(forKey: path)

        let previousEntries = childrenByPath[path] ?? []
        childrenByPath[path] = entries

        let validSubdirectoryPaths = Set(
            entries.compactMap { entry -> String? in
                guard entry.isDirectory else { return nil }
                let childPath = DirectoryTreeScanner.canonicalPath(for: entry.url)
                directoryURLByPath[childPath] = normalizedDirectoryURL(entry.url)
                return childPath
            }
        )
        let removedSubdirectoryPaths = previousEntries.compactMap { entry -> String? in
            guard entry.isDirectory else { return nil }
            let childPath = DirectoryTreeScanner.canonicalPath(for: entry.url)
            return validSubdirectoryPaths.contains(childPath) ? nil : childPath
        }
        for removedPath in removedSubdirectoryPaths {
            pruneSubtree(atPath: removedPath)
        }

        updateRootLoadingState()
        rebuildRows()
    }

    private func failDirectoryLoad(path: String, error: Error) {
        loadingPaths.remove(path)
        loadTasksByPath.removeValue(forKey: path)
        errorByPath[path] = error.localizedDescription
        updateRootLoadingState()
        rebuildRows()
    }

    private func pruneSubtree(atPath removedPath: String) {
        let removedURL = URL(fileURLWithPath: removedPath, isDirectory: true)
        expandedPaths = expandedPaths.filter {
            !DirectoryTreeScanner.contains(
                rootDirectory: removedURL,
                descendantURL: URL(fileURLWithPath: $0, isDirectory: true)
            )
        }
        childrenByPath = childrenByPath.filter { path, _ in
            !DirectoryTreeScanner.contains(
                rootDirectory: removedURL,
                descendantURL: URL(fileURLWithPath: path, isDirectory: true)
            )
        }
        errorByPath = errorByPath.filter { path, _ in
            !DirectoryTreeScanner.contains(
                rootDirectory: removedURL,
                descendantURL: URL(fileURLWithPath: path, isDirectory: true)
            )
        }
    }

    private func cancelAllLoadTasks() {
        for task in loadTasksByPath.values {
            task.cancel()
        }
        loadTasksByPath.removeAll()
        loadingPaths.removeAll()
    }

    private func updateRootLoadingState() {
        guard let rootURL else {
            isRootLoading = false
            return
        }
        let rootPath = DirectoryTreeScanner.canonicalPath(for: rootURL)
        isRootLoading = loadingPaths.contains(rootPath) && childrenByPath[rootPath] == nil
    }

    private func rebuildRows() {
        guard let rootURL else {
            rows = []
            revealRowIndex = nil
            return
        }

        let rootPath = DirectoryTreeScanner.canonicalPath(for: rootURL)
        var built: [DirectoryTreeRow] = []
        appendChildren(ofPath: rootPath, directoryURL: rootURL, depth: 0, into: &built)
        rows = built

        if let targetPath = pendingRevealPath,
           let matchedIndex = built.firstIndex(where: { rowMatchesCanonicalPath($0, targetPath) }) {
            pendingRevealPath = nil
            revealRowIndex = matchedIndex
            revealRequestID &+= 1
        }
    }

    private func appendChildren(
        ofPath directoryPath: String,
        directoryURL: URL,
        depth: Int,
        into built: inout [DirectoryTreeRow]
    ) {
        if let errorMessage = errorByPath[directoryPath] {
            built.append(
                DirectoryTreeRow(
                    id: "error:\(directoryPath)",
                    depth: depth,
                    kind: .errorPlaceholder(parentDirectoryURL: directoryURL, message: errorMessage),
                    isHighlighted: false
                )
            )
            return
        }

        guard let entries = childrenByPath[directoryPath] else {
            return
        }

        if entries.isEmpty {
            built.append(
                DirectoryTreeRow(
                    id: "empty:\(directoryPath)",
                    depth: depth,
                    kind: .emptyPlaceholder(parentDirectoryURL: directoryURL),
                    isHighlighted: false
                )
            )
            return
        }

        for entry in entries {
            switch entry.kind {
            case let .directory(url):
                let childPath = DirectoryTreeScanner.canonicalPath(for: url)
                let isExpanded = expandedPaths.contains(childPath)
                let isLoading = loadingPaths.contains(childPath)
                built.append(
                    DirectoryTreeRow(
                        id: "dir:\(childPath)",
                        depth: depth,
                        kind: .directory(
                            url: url,
                            name: entry.displayName,
                            isExpanded: isExpanded,
                            isLoading: isLoading
                        ),
                        isHighlighted: highlightedFolderPath == childPath
                    )
                )
                if isExpanded {
                    appendChildren(ofPath: childPath, directoryURL: url, depth: depth + 1, into: &built)
                }

            case let .image(item):
                let isHighlighted = highlightedImagePath.map { entryMatchesImagePath(entry, $0) } ?? false
                built.append(
                    DirectoryTreeRow(
                        id: "img:\(DirectoryTreeScanner.canonicalPath(for: item.url))",
                        depth: depth,
                        kind: .image(item),
                        isHighlighted: isHighlighted
                    )
                )
            }
        }
    }

    private func entryMatchesImagePath(_ entry: DirectoryTreeEntry, _ targetPath: String) -> Bool {
        guard let item = entry.imageItem else { return false }
        if DirectoryTreeScanner.canonicalPath(for: item.url) == targetPath {
            return true
        }
        if let pairedRawURL = item.pairedRawURL,
           DirectoryTreeScanner.canonicalPath(for: pairedRawURL) == targetPath {
            return true
        }
        return false
    }

    private func rowMatchesCanonicalPath(_ row: DirectoryTreeRow, _ targetPath: String) -> Bool {
        switch row.kind {
        case let .directory(url, _, _, _):
            return DirectoryTreeScanner.canonicalPath(for: url) == targetPath
        case let .image(item):
            if DirectoryTreeScanner.canonicalPath(for: item.url) == targetPath {
                return true
            }
            if let pairedRawURL = item.pairedRawURL,
               DirectoryTreeScanner.canonicalPath(for: pairedRawURL) == targetPath {
                return true
            }
            return false
        case .emptyPlaceholder, .errorPlaceholder:
            return false
        }
    }

    private func normalizedDirectoryURL(_ url: URL) -> URL {
        URL(fileURLWithPath: DirectoryTreeScanner.canonicalPath(for: url), isDirectory: true)
    }
}
