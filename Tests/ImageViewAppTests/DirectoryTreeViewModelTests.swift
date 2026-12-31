import Foundation
import ImageViewCore
import XCTest
@testable import ImageViewApp

@MainActor
final class DirectoryTreeViewModelTests: XCTestCase {
    private final class ScanRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var scannedPaths: [String] = []
        var childrenByPath: [String: [DirectoryTreeEntry]] = [:]

        func recordAndReturn(_ url: URL) -> [DirectoryTreeEntry] {
            let path = DirectoryTreeScanner.canonicalPath(for: url)
            return lock.withLock {
                scannedPaths.append(path)
                return childrenByPath[path] ?? []
            }
        }
    }

    func testSyncForViewerImageLoadsOnlyRootLazilyAndExpandsSubdirectoryOnDemand() async {
        let root = URL(fileURLWithPath: "/tmp/tree-lazy", isDirectory: true)
        let sub = root.appendingPathComponent("Day1", isDirectory: true)
        let emptySub = root.appendingPathComponent("Empty", isDirectory: true)
        let rootImage = ImageItem(url: root.appendingPathComponent("cover.png"), format: .png)
        let subImage = ImageItem(url: sub.appendingPathComponent("inside.jpg"), format: .jpeg)

        let recorder = ScanRecorder()
        recorder.childrenByPath[DirectoryTreeScanner.canonicalPath(for: root)] = [
            DirectoryTreeEntry(directoryURL: sub),
            DirectoryTreeEntry(directoryURL: emptySub),
            DirectoryTreeEntry(imageItem: rootImage)
        ]
        recorder.childrenByPath[DirectoryTreeScanner.canonicalPath(for: sub)] = [
            DirectoryTreeEntry(imageItem: subImage)
        ]
        recorder.childrenByPath[DirectoryTreeScanner.canonicalPath(for: emptySub)] = []

        let viewModel = DirectoryTreeViewModel { url in
            recorder.recordAndReturn(url)
        }

        viewModel.syncForViewerImage(rootImage.url, shouldLoad: true)
        await viewModel.waitForAllLoadsForTesting()

        XCTAssertEqual(recorder.scannedPaths, [DirectoryTreeScanner.canonicalPath(for: root)])
        XCTAssertEqual(viewModel.rows.count, 3)
        XCTAssertTrue(viewModel.rows[2].isHighlighted)

        viewModel.toggleExpanded(sub)
        await viewModel.waitForAllLoadsForTesting()

        XCTAssertEqual(viewModel.rows.count, 4)
        XCTAssertEqual(viewModel.rows[1].depth, 1)
        if case let .image(item) = viewModel.rows[1].kind {
            XCTAssertEqual(item.url.lastPathComponent, "inside.jpg")
        } else {
            XCTFail("Expected expanded child image row")
        }

        viewModel.toggleExpanded(emptySub)
        await viewModel.waitForAllLoadsForTesting()

        XCTAssertTrue(viewModel.rows.contains {
            if case .emptyPlaceholder = $0.kind { return true }
            return false
        })
    }

    func testSelectingSubdirectoryImageKeepsRootUnchangedExpandsAncestorsAndRevealsItem() async {
        let root = URL(fileURLWithPath: "/tmp/tree-keep-root", isDirectory: true)
        let sub = root.appendingPathComponent("Trip", isDirectory: true)
        let deep = sub.appendingPathComponent("Day2", isDirectory: true)
        let rootImage = ImageItem(url: root.appendingPathComponent("01.png"), format: .png)
        let deepImage = ImageItem(url: deep.appendingPathComponent("02.jpg"), format: .jpeg)
        let outsideImage = ImageItem(url: URL(fileURLWithPath: "/tmp/other-root/99.png"), format: .png)

        let recorder = ScanRecorder()
        recorder.childrenByPath[DirectoryTreeScanner.canonicalPath(for: root)] = [
            DirectoryTreeEntry(directoryURL: sub),
            DirectoryTreeEntry(imageItem: rootImage)
        ]
        recorder.childrenByPath[DirectoryTreeScanner.canonicalPath(for: sub)] = [
            DirectoryTreeEntry(directoryURL: deep)
        ]
        recorder.childrenByPath[DirectoryTreeScanner.canonicalPath(for: deep)] = [
            DirectoryTreeEntry(imageItem: deepImage)
        ]
        recorder.childrenByPath[DirectoryTreeScanner.canonicalPath(for: outsideImage.url.deletingLastPathComponent())] = [
            DirectoryTreeEntry(imageItem: outsideImage)
        ]

        let viewModel = DirectoryTreeViewModel { url in
            recorder.recordAndReturn(url)
        }

        viewModel.syncForViewerImage(rootImage.url, shouldLoad: true)
        await viewModel.waitForAllLoadsForTesting()
        let initialRevealID = viewModel.revealRequestID

        viewModel.syncForViewerImage(deepImage.url, shouldLoad: true)
        await viewModel.waitForAllLoadsForTesting()

        XCTAssertEqual(
            viewModel.rootURL.map(DirectoryTreeScanner.canonicalPath(for:)),
            DirectoryTreeScanner.canonicalPath(for: root)
        )
        XCTAssertGreaterThan(viewModel.revealRequestID, initialRevealID)
        XCTAssertEqual(viewModel.revealRowIndex, 2)
        XCTAssertTrue(viewModel.rows[2].isHighlighted)

        // Opening an image outside current root replaces the root automatically.
        viewModel.syncForViewerImage(outsideImage.url, shouldLoad: true)
        await viewModel.waitForAllLoadsForTesting()

        XCTAssertEqual(
            viewModel.rootURL.map(DirectoryTreeScanner.canonicalPath(for:)),
            DirectoryTreeScanner.canonicalPath(for: outsideImage.url.deletingLastPathComponent())
        )
        XCTAssertEqual(viewModel.rows.count, 1)
        XCTAssertTrue(viewModel.rows[0].isHighlighted)
    }

    func testNavigateUpKeepsOldRootExpandedAndHighlightsActiveItem() async {
        let parent = URL(fileURLWithPath: "/tmp/tree-parent", isDirectory: true)
        let child = parent.appendingPathComponent("Album", isDirectory: true)
        let sibling = parent.appendingPathComponent("Other", isDirectory: true)
        let image = ImageItem(url: child.appendingPathComponent("photo.png"), format: .png)

        let recorder = ScanRecorder()
        recorder.childrenByPath[DirectoryTreeScanner.canonicalPath(for: parent)] = [
            DirectoryTreeEntry(directoryURL: child),
            DirectoryTreeEntry(directoryURL: sibling)
        ]
        recorder.childrenByPath[DirectoryTreeScanner.canonicalPath(for: child)] = [
            DirectoryTreeEntry(imageItem: image)
        ]

        let viewModel = DirectoryTreeViewModel { url in
            recorder.recordAndReturn(url)
        }

        viewModel.syncForViewerImage(image.url, shouldLoad: true)
        await viewModel.waitForAllLoadsForTesting()

        viewModel.navigateUp()
        await viewModel.waitForAllLoadsForTesting()

        XCTAssertEqual(
            viewModel.rootURL.map(DirectoryTreeScanner.canonicalPath(for:)),
            DirectoryTreeScanner.canonicalPath(for: parent)
        )
        XCTAssertEqual(viewModel.rows.count, 3)
        if case let .directory(_, name, isExpanded, _) = viewModel.rows[0].kind {
            XCTAssertEqual(name, "Album")
            XCTAssertTrue(isExpanded)
        } else {
            XCTFail("Expected old root to remain expanded")
        }
        XCTAssertTrue(viewModel.rows[1].isHighlighted)
        XCTAssertEqual(viewModel.rows[1].depth, 1)
    }

    func testHiddenSyncSkipsScanningUntilTreeBecomesVisibleAndRefreshesOnMutation() async {
        let root = URL(fileURLWithPath: "/tmp/tree-hidden", isDirectory: true)
        let first = ImageItem(url: root.appendingPathComponent("a.png"), format: .png)
        let second = ImageItem(url: root.appendingPathComponent("b.png"), format: .png)

        let recorder = ScanRecorder()
        recorder.childrenByPath[DirectoryTreeScanner.canonicalPath(for: root)] = [
            DirectoryTreeEntry(imageItem: first)
        ]

        let viewModel = DirectoryTreeViewModel { url in
            recorder.recordAndReturn(url)
        }

        viewModel.syncForViewerImage(first.url, shouldLoad: false)
        await viewModel.waitForAllLoadsForTesting()
        XCTAssertTrue(recorder.scannedPaths.isEmpty)

        viewModel.ensureVisibleContentLoaded()
        await viewModel.waitForAllLoadsForTesting()
        XCTAssertEqual(viewModel.rows.count, 1)

        recorder.childrenByPath[DirectoryTreeScanner.canonicalPath(for: root)] = [
            DirectoryTreeEntry(imageItem: first),
            DirectoryTreeEntry(imageItem: second)
        ]
        viewModel.refreshOrInvalidateDirectories([root], isVisible: true)
        await viewModel.waitForAllLoadsForTesting()
        XCTAssertEqual(viewModel.rows.count, 2)
    }
}
