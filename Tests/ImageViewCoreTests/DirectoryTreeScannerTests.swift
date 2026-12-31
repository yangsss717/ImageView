import Foundation
import XCTest
@testable import ImageViewCore

final class DirectoryTreeScannerTests: XCTestCase {
    private final class RecordingFileManager: FileManager {
        private(set) var enumeratedOnMainThread = false

        override func contentsOfDirectory(
            at url: URL,
            includingPropertiesForKeys keys: [URLResourceKey]?,
            options mask: FileManager.DirectoryEnumerationOptions = []
        ) throws -> [URL] {
            enumeratedOnMainThread = Thread.isMainThread
            return try super.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: mask)
        }
    }

    func testScansSubfoldersFirstThenSupportedImagesInNaturalSortOrderAndSkipsHiddenAndPackages() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try FileManager.default.createDirectory(at: root.appendingPathComponent("Folder 10", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Folder 2", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".hiddenFolder", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Sample.app", isDirectory: true), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: root.appendingPathComponent("img-10.png").path, contents: Data())
        FileManager.default.createFile(atPath: root.appendingPathComponent("img-2.jpg").path, contents: Data())
        FileManager.default.createFile(atPath: root.appendingPathComponent(".secret.png").path, contents: Data())
        FileManager.default.createFile(atPath: root.appendingPathComponent("notes.txt").path, contents: Data())

        let entries = try await DirectoryTreeScanner().scanChildren(of: root)

        XCTAssertEqual(
            entries.map(\.displayName),
            ["Folder 2", "Folder 10", "img-2.jpg", "img-10.png"]
        )
        XCTAssertEqual(entries.map(\.isDirectory), [true, true, false, false])
    }

    func testCollapsesRawAndJPEGPairsLikeDirectoryScanner() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        FileManager.default.createFile(atPath: root.appendingPathComponent("DSC001.ARW").path, contents: Data())
        FileManager.default.createFile(atPath: root.appendingPathComponent("DSC001.JPG").path, contents: Data())
        FileManager.default.createFile(atPath: root.appendingPathComponent("DSC002.NEF").path, contents: Data())

        let entries = try await DirectoryTreeScanner().scanChildren(of: root)

        XCTAssertEqual(entries.map(\.displayName), ["DSC001.ARW / DSC001.JPG", "DSC002.NEF"])
        XCTAssertEqual(entries.first?.imageItem?.pairedRawURL?.lastPathComponent, "DSC001.ARW")
    }

    @MainActor
    func testTreeEnumerationRunsOffMainThread() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        FileManager.default.createFile(atPath: root.appendingPathComponent("a.png").path, contents: Data())
        let fileManager = RecordingFileManager()

        _ = try await DirectoryTreeScanner(fileManager: fileManager).scanChildren(of: root)

        XCTAssertFalse(fileManager.enumeratedOnMainThread)
    }

    func testContainsAndAncestorDirectoriesHandlePathBoundariesAndPrivatePrefix() {
        let root = URL(fileURLWithPath: "/var/folders/trip", isDirectory: true)
        let nestedImage = URL(fileURLWithPath: "/private/var/folders/trip/day1/sub/photo.jpg")
        let siblingDirectory = URL(fileURLWithPath: "/var/folders/trip-2/photo.jpg")

        XCTAssertTrue(DirectoryTreeScanner.contains(rootDirectory: root, descendantURL: nestedImage))
        XCTAssertFalse(DirectoryTreeScanner.contains(rootDirectory: root, descendantURL: siblingDirectory))

        let ancestors = DirectoryTreeScanner.ancestorDirectories(from: root, to: nestedImage)
        XCTAssertEqual(
            ancestors.map(DirectoryTreeScanner.canonicalPath(for:)),
            ["/var/folders/trip/day1", "/var/folders/trip/day1/sub"]
        )

        let directChildImage = URL(fileURLWithPath: "/var/folders/trip/direct.png")
        XCTAssertTrue(DirectoryTreeScanner.ancestorDirectories(from: root, to: directChildImage).isEmpty)

        let nestedFolder = URL(fileURLWithPath: "/var/folders/trip/day1/sub", isDirectory: true)
        XCTAssertEqual(
            DirectoryTreeScanner.ancestorDirectories(from: root, to: nestedFolder).map(DirectoryTreeScanner.canonicalPath(for:)),
            ["/var/folders/trip/day1"]
        )
    }

    func testParentDirectoryStopsAtFilesystemRoot() {
        XCTAssertNil(DirectoryTreeScanner.parentDirectory(of: URL(fileURLWithPath: "/", isDirectory: true)))
        XCTAssertEqual(
            DirectoryTreeScanner.parentDirectory(of: URL(fileURLWithPath: "/Users/test/Photos", isDirectory: true))
                .map(DirectoryTreeScanner.canonicalPath(for:)),
            "/Users/test"
        )
    }
}
