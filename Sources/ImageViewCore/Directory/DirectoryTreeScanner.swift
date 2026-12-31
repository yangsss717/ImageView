import Foundation

public struct DirectoryTreeEntry: Equatable, Identifiable, Sendable {
    public enum Kind: Equatable, Sendable {
        case directory(URL)
        case image(ImageItem)
    }

    public let kind: Kind

    public init(directoryURL: URL) {
        self.kind = .directory(directoryURL.standardizedFileURL)
    }

    public init(imageItem: ImageItem) {
        self.kind = .image(imageItem)
    }

    public var id: URL {
        url.standardizedFileURL
    }

    public var url: URL {
        switch kind {
        case let .directory(url):
            return url
        case let .image(item):
            return item.url
        }
    }

    public var displayName: String {
        switch kind {
        case let .directory(url):
            return url.lastPathComponent
        case let .image(item):
            return item.displayFilename
        }
    }

    public var isDirectory: Bool {
        if case .directory = kind {
            return true
        }
        return false
    }

    public var imageItem: ImageItem? {
        if case let .image(item) = kind {
            return item
        }
        return nil
    }
}

public final class DirectoryTreeScanner: @unchecked Sendable {
    private let fileManager: FileManager

    public init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    public func scanChildren(of directory: URL) async throws -> [DirectoryTreeEntry] {
        let targetDirectory = directory.standardizedFileURL
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let resourceKeys: Set<URLResourceKey> = [
                        .isDirectoryKey,
                        .isPackageKey,
                        .isRegularFileKey,
                        .contentModificationDateKey,
                        .fileSizeKey
                    ]
                    let urls = try self.fileManager.contentsOfDirectory(
                        at: targetDirectory,
                        includingPropertiesForKeys: Array(resourceKeys),
                        options: [.skipsHiddenFiles]
                    )

                    var directories: [URL] = []
                    var images: [ImageItem] = []

                    for url in urls {
                        guard let values = try? url.resourceValues(forKeys: resourceKeys) else {
                            continue
                        }
                        if values.isDirectory == true, values.isPackage != true {
                            directories.append(url.standardizedFileURL)
                        } else if values.isRegularFile == true,
                                  let format = SupportedImageFormat(fileExtension: url.pathExtension) {
                            images.append(
                                ImageItem(
                                    url: url.standardizedFileURL,
                                    format: format,
                                    contentModificationDate: values.contentModificationDate ?? .distantPast,
                                    fileSize: Int64(values.fileSize ?? 0)
                                )
                            )
                        }
                    }

                    directories.sort { NaturalSort.compare($0.lastPathComponent, $1.lastPathComponent) }
                    images.sort { NaturalSort.compare($0.url.lastPathComponent, $1.url.lastPathComponent) }
                    let collapsedImages = DirectoryScanner.collapsingRawJPEGPairings(in: images)

                    let entries = directories.map(DirectoryTreeEntry.init(directoryURL:))
                        + collapsedImages.map(DirectoryTreeEntry.init(imageItem:))
                    continuation.resume(returning: entries)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public static func canonicalPath(for url: URL) -> String {
        var path = url.standardizedFileURL.path
        while path.count > 1, path.hasSuffix("/") {
            path.removeLast()
        }
        for prefix in ["/private/var", "/private/tmp", "/private/etc"] {
            if path == prefix {
                return String(path.dropFirst("/private".count))
            }
            if path.hasPrefix(prefix + "/") {
                return String(path.dropFirst("/private".count))
            }
        }
        return path
    }

    public static func contains(rootDirectory: URL, descendantURL: URL) -> Bool {
        let rootComponents = canonicalPathComponents(for: rootDirectory)
        let descendantComponents = canonicalPathComponents(for: descendantURL)
        guard descendantComponents.count >= rootComponents.count else {
            return false
        }
        return zip(rootComponents, descendantComponents).allSatisfy(==)
    }

    public static func ancestorDirectories(
        from rootDirectory: URL,
        to targetURL: URL
    ) -> [URL] {
        guard contains(rootDirectory: rootDirectory, descendantURL: targetURL) else {
            return []
        }

        let canonicalRoot = URL(fileURLWithPath: canonicalPath(for: rootDirectory), isDirectory: true)
        let rootComponents = canonicalPathComponents(for: canonicalRoot)
        let targetComponents = canonicalPathComponents(for: targetURL)
        let lastExpandableIndex = targetComponents.count - 1

        guard lastExpandableIndex > rootComponents.count else {
            return []
        }

        var result: [URL] = []
        var current = canonicalRoot
        for index in rootComponents.count..<lastExpandableIndex {
            current = current.appendingPathComponent(targetComponents[index], isDirectory: true).standardizedFileURL
            result.append(current)
        }
        return result
    }

    public static func parentDirectory(of directory: URL) -> URL? {
        let normalized = URL(fileURLWithPath: canonicalPath(for: directory), isDirectory: true)
        let parent = normalized.deletingLastPathComponent().standardizedFileURL
        return canonicalPath(for: parent) == canonicalPath(for: normalized) ? nil : parent
    }

    private static func canonicalPathComponents(for url: URL) -> [String] {
        URL(fileURLWithPath: canonicalPath(for: url)).pathComponents
    }
}
