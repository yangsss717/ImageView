import Combine
import Foundation

enum AppAppearance: String, CaseIterable {
    case system
    case light
    case dark
}

enum ReadingDirection: String, CaseIterable {
    case leftToRight
    case rightToLeft
}

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    static let defaultDirectoryTreeWidth: CGFloat = 240
    static let minimumDirectoryTreeWidth: CGFloat = 180
    static let maximumDirectoryTreeWidth: CGFloat = 420
    static let defaultFloatingPanelOpacity: Double = 0.75
    static let minimumFloatingPanelOpacity: Double = 0
    static let maximumFloatingPanelOpacity: Double = 1

    private let defaults: UserDefaults

    @Published var showsFilmstrip: Bool {
        didSet { defaults.set(showsFilmstrip, forKey: Self.showsFilmstripKey) }
    }

    @Published var showsInspector: Bool {
        didSet { defaults.set(showsInspector, forKey: Self.showsInspectorKey) }
    }

    @Published var showsDirectoryTree: Bool {
        didSet { defaults.set(showsDirectoryTree, forKey: Self.showsDirectoryTreeKey) }
    }

    @Published var isDirectoryTreeDocked: Bool {
        didSet { defaults.set(isDirectoryTreeDocked, forKey: Self.isDirectoryTreeDockedKey) }
    }

    @Published var directoryTreeWidth: CGFloat {
        didSet {
            let clamped = Self.clampedDirectoryTreeWidth(directoryTreeWidth)
            if clamped != directoryTreeWidth {
                directoryTreeWidth = clamped
                return
            }
            defaults.set(Double(clamped), forKey: Self.directoryTreeWidthKey)
        }
    }

    @Published var floatingPanelOpacity: Double {
        didSet {
            let clamped = Self.clampedFloatingPanelOpacity(floatingPanelOpacity)
            if clamped != floatingPanelOpacity {
                floatingPanelOpacity = clamped
                return
            }
            defaults.set(clamped, forKey: Self.floatingPanelOpacityKey)
        }
    }

    @Published var showsPageControls: Bool {
        didSet { defaults.set(showsPageControls, forKey: Self.showsPageControlsKey) }
    }

    @Published var confirmsDelete: Bool {
        didSet { defaults.set(confirmsDelete, forKey: Self.confirmsDeleteKey) }
    }

    @Published var animatesNavigationTransitions: Bool {
        didSet { defaults.set(animatesNavigationTransitions, forKey: Self.animatesNavigationTransitionsKey) }
    }

    @Published var usesContinuousReading: Bool {
        didSet { defaults.set(usesContinuousReading, forKey: Self.usesContinuousReadingKey) }
    }

    @Published var appearance: AppAppearance {
        didSet { defaults.set(appearance.rawValue, forKey: Self.appearanceKey) }
    }

    @Published var readingDirection: ReadingDirection {
        didSet { defaults.set(readingDirection.rawValue, forKey: Self.readingDirectionKey) }
    }

    @Published var hasShownUsageHint: Bool {
        didSet { defaults.set(hasShownUsageHint, forKey: Self.hasShownUsageHintKey) }
    }

    init(defaults: UserDefaults = .standard, showsFilmstripOverride: Bool? = nil) {
        self.defaults = defaults
        showsFilmstrip = showsFilmstripOverride ?? defaults.bool(forKey: Self.showsFilmstripKey)
        showsInspector = defaults.bool(forKey: Self.showsInspectorKey)
        showsDirectoryTree = defaults.bool(forKey: Self.showsDirectoryTreeKey)
        isDirectoryTreeDocked = defaults.bool(forKey: Self.isDirectoryTreeDockedKey)
        if let storedWidth = defaults.object(forKey: Self.directoryTreeWidthKey) as? Double,
           storedWidth.isFinite {
            directoryTreeWidth = Self.clampedDirectoryTreeWidth(CGFloat(storedWidth))
        } else {
            directoryTreeWidth = Self.defaultDirectoryTreeWidth
        }
        if let storedOpacity = defaults.object(forKey: Self.floatingPanelOpacityKey) as? Double,
           storedOpacity.isFinite {
            floatingPanelOpacity = Self.clampedFloatingPanelOpacity(storedOpacity)
        } else {
            floatingPanelOpacity = Self.defaultFloatingPanelOpacity
        }
        showsPageControls = defaults.object(forKey: Self.showsPageControlsKey) as? Bool ?? true
        confirmsDelete = defaults.object(forKey: Self.confirmsDeleteKey) as? Bool ?? true
        animatesNavigationTransitions = defaults.object(forKey: Self.animatesNavigationTransitionsKey) as? Bool ?? true
        usesContinuousReading = defaults.bool(forKey: Self.usesContinuousReadingKey)
        appearance = AppAppearance(rawValue: defaults.string(forKey: Self.appearanceKey) ?? "") ?? .system
        readingDirection = ReadingDirection(
            rawValue: defaults.string(forKey: Self.readingDirectionKey) ?? ""
        ) ?? .leftToRight
        hasShownUsageHint = defaults.bool(forKey: Self.hasShownUsageHintKey)
    }

    static func clampedDirectoryTreeWidth(_ width: CGFloat) -> CGFloat {
        guard width.isFinite else { return defaultDirectoryTreeWidth }
        return min(max(width, minimumDirectoryTreeWidth), maximumDirectoryTreeWidth)
    }

    static func clampedFloatingPanelOpacity(_ opacity: Double) -> Double {
        guard opacity.isFinite else { return defaultFloatingPanelOpacity }
        return min(max(opacity, minimumFloatingPanelOpacity), maximumFloatingPanelOpacity)
    }
}

private extension AppSettings {
    static let showsFilmstripKey = "showsFilmstrip"
    static let showsInspectorKey = "showsInspector"
    static let showsDirectoryTreeKey = "showsDirectoryTree"
    static let isDirectoryTreeDockedKey = "isDirectoryTreeDocked"
    static let directoryTreeWidthKey = "directoryTreeWidth"
    static let floatingPanelOpacityKey = "floatingPanelOpacity"
    static let showsPageControlsKey = "showsPageControls"
    static let confirmsDeleteKey = "confirmsDelete"
    static let animatesNavigationTransitionsKey = "animatesNavigationTransitions"
    static let usesContinuousReadingKey = "usesContinuousReading"
    static let appearanceKey = "appearance"
    static let readingDirectionKey = "readingDirection"
    static let hasShownUsageHintKey = "hasShownUsageHint"
}
