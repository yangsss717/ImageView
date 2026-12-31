import XCTest
@testable import ImageViewApp

@MainActor
final class AppSettingsTests: XCTestCase {
    func testDefaultsFavorPreviewLikeSafetyAndHiddenFilmstrip() {
        let defaults = makeIsolatedDefaults()
        let settings = AppSettings(defaults: defaults)

        XCTAssertFalse(settings.showsFilmstrip)
        XCTAssertFalse(settings.showsInspector)
        XCTAssertFalse(settings.showsDirectoryTree)
        XCTAssertFalse(settings.isDirectoryTreeDocked)
        XCTAssertEqual(settings.directoryTreeWidth, AppSettings.defaultDirectoryTreeWidth)
        XCTAssertTrue(settings.confirmsDelete)
        XCTAssertTrue(settings.animatesNavigationTransitions)
        XCTAssertEqual(settings.readingDirection, .leftToRight)
        XCTAssertFalse(settings.usesContinuousReading)
    }

    func testSettingsPersistAcrossInstances() {
        let defaults = makeIsolatedDefaults()
        let first = AppSettings(defaults: defaults)
        first.showsFilmstrip = true
        first.showsInspector = true
        first.showsDirectoryTree = true
        first.isDirectoryTreeDocked = true
        first.directoryTreeWidth = 312
        first.confirmsDelete = false
        first.animatesNavigationTransitions = false
        first.readingDirection = .rightToLeft
        first.usesContinuousReading = true

        let second = AppSettings(defaults: defaults)
        XCTAssertTrue(second.showsFilmstrip)
        XCTAssertTrue(second.showsInspector)
        XCTAssertTrue(second.showsDirectoryTree)
        XCTAssertTrue(second.isDirectoryTreeDocked)
        XCTAssertEqual(second.directoryTreeWidth, 312)
        XCTAssertFalse(second.confirmsDelete)
        XCTAssertFalse(second.animatesNavigationTransitions)
        XCTAssertEqual(second.readingDirection, .rightToLeft)
        XCTAssertTrue(second.usesContinuousReading)
    }

    func testAppearanceDefaultsToSystem() {
        XCTAssertEqual(AppSettings(defaults: makeIsolatedDefaults()).appearance, .system)
    }

    func testAppearancePersistsAcrossInstances() {
        let defaults = makeIsolatedDefaults()
        AppSettings(defaults: defaults).appearance = .dark

        XCTAssertEqual(AppSettings(defaults: defaults).appearance, .dark)
    }

    func testUnknownAppearanceFallsBackToSystem() {
        let defaults = makeIsolatedDefaults()
        defaults.set("sepia", forKey: "appearance")

        XCTAssertEqual(AppSettings(defaults: defaults).appearance, .system)
    }

    func testDirectoryTreeWidthClampsOutOfRangeValues() {
        let defaults = makeIsolatedDefaults()
        let settings = AppSettings(defaults: defaults)

        settings.directoryTreeWidth = 40
        XCTAssertEqual(settings.directoryTreeWidth, AppSettings.minimumDirectoryTreeWidth)

        settings.directoryTreeWidth = 999
        XCTAssertEqual(settings.directoryTreeWidth, AppSettings.maximumDirectoryTreeWidth)
    }

    private func makeIsolatedDefaults() -> UserDefaults {
        let suiteName = "ImageViewAppTests.AppSettings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }
}
