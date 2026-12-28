import AppKit
import ImageViewCore

final class ImageCanvasView: NSView {
    static let trackpadNavigationThreshold: CGFloat = 80
    static let smoothWheelNavigationThreshold: CGFloat = 8
    static let discreteWheelNavigationCooldown: TimeInterval = 0.08
    static let smoothWheelNavigationCooldown: TimeInterval = 0.18
    static let smoothWheelResetInterval: TimeInterval = 0.35
    static let discreteWheelZoomLineMultiplier: CGFloat = 12
    static let discreteWheelPanLineMultiplier: CGFloat = 24
    static let minimumManualPixelScale: CGFloat = 0.1
    static let maximumManualPixelScale: CGFloat = 12

    enum DisplayMode: Equatable {
        case fit
        case fitWidth
        case manual
    }

    private enum TrackpadScrollAxis {
        case horizontal
        case vertical
    }

    var onNext: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onLogicalNext: (() -> Void)?
    var onLogicalPrevious: (() -> Void)?
    var onTransformChanged: ((CGFloat) -> Void)?
    var contextMenuProvider: (() -> NSMenu?)?
    private var lastDragLocation: CGPoint?
    private var trackpadScrollAxis: TrackpadScrollAxis?
    private var accumulatedTrackpadDeltaX: CGFloat = 0
    private var didNavigateDuringTrackpadScroll = false
    private var accumulatedSmoothWheelDeltaY: CGFloat = 0
    private var lastSmoothWheelEventTimestamp: TimeInterval?
    private var lastWheelNavigationTimestamp: TimeInterval?
    private var isApplyingDisplayMode = false
    private var lastManualPixelScale: CGFloat?

    private(set) var displayMode: DisplayMode = .fit

    var backgroundColor: NSColor = .black {
        didSet { needsDisplay = true }
    }

    var image: DecodedImage? {
        didSet {
            let preservedManualPixelScale = displayMode == .manual ? lastManualPixelScale : nil
            let normalizedManualOffset: CGPoint? = if displayMode == .manual,
                                                       let oldImage = oldValue,
                                                       oldImage.sourcePixelSize.width > 0,
                                                       oldImage.sourcePixelSize.height > 0 {
                CGPoint(
                    x: offset.x / oldImage.sourcePixelSize.width,
                    y: offset.y / oldImage.sourcePixelSize.height
                )
            } else {
                nil
            }
            animationPlayer.configure(image)
            if displayMode == .fitWidth {
                zoomToFitWidth()
            } else if let preservedManualPixelScale,
                      let fittedScale,
                      fittedScale > 0 {
                isApplyingDisplayMode = true
                scale = preservedManualPixelScale / fittedScale
                isApplyingDisplayMode = false
                let projectedOffset = normalizedManualOffset.map {
                    CGPoint(
                        x: $0.x * (image?.sourcePixelSize.width ?? 0),
                        y: $0.y * (image?.sourcePixelSize.height ?? 0)
                    )
                } ?? offset
                offset = clampedOffset(for: projectedOffset)
            }
            needsDisplay = true
            onTransformChanged?(scale)
        }
    }

    private lazy var animationPlayer: AnimationPlayer = {
        let player = AnimationPlayer()
        player.onFrameChanged = { [weak self] in self?.needsDisplay = true }
        return player
    }()
    var currentAnimationFrameIndex: Int { animationPlayer.currentIndex }
    var isAnimating: Bool { animationPlayer.isRunning }

    var scale: CGFloat = 1.0 {
        didSet {
            if !isApplyingDisplayMode {
                displayMode = .manual
                lastManualPixelScale = pixelScale
            }
            needsDisplay = true
            onTransformChanged?(scale)
        }
    }

    var offset: CGPoint = .zero {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func menu(for event: NSEvent) -> NSMenu? {
        contextMenuProvider?()
    }

    /// The rendered size of one image pixel in screen logical points.
    var pixelScale: CGFloat? {
        guard let fittedScale else { return nil }
        return fittedScale * scale
    }

    private var fittedScale: CGFloat? {
        guard let image, bounds.width > 0, bounds.height > 0 else { return nil }
        return min(
            bounds.width / image.sourcePixelSize.width,
            bounds.height / image.sourcePixelSize.height
        )
    }

    var imageDrawRect: CGRect? {
        guard let image,
              bounds.width > 0,
              bounds.height > 0 else {
            return nil
        }

        let imageSize = image.sourcePixelSize
        guard let fittedScale else { return nil }
        let drawSize = CGSize(width: imageSize.width * fittedScale * scale, height: imageSize.height * fittedScale * scale)
        return CGRect(
            x: (bounds.width - drawSize.width) / 2 + offset.x,
            y: (bounds.height - drawSize.height) / 2 + offset.y,
            width: drawSize.width,
            height: drawSize.height
        )
    }

    func pixelCropRect(for canvasRect: CGRect) -> CGRect? {
        guard let image,
              let drawRect = imageDrawRect else {
            return nil
        }

        let visibleRect = canvasRect.standardized.intersection(drawRect)
        guard visibleRect.width > 0, visibleRect.height > 0 else {
            return nil
        }

        let scaleX = CGFloat(image.cgImage.width) / drawRect.width
        let scaleY = CGFloat(image.cgImage.height) / drawRect.height
        let pixelRect = CGRect(
            x: (visibleRect.minX - drawRect.minX) * scaleX,
            y: (visibleRect.minY - drawRect.minY) * scaleY,
            width: visibleRect.width * scaleX,
            height: visibleRect.height * scaleY
        ).integral
        let sourceBounds = CGRect(x: 0, y: 0, width: image.cgImage.width, height: image.cgImage.height)
        let clippedRect = pixelRect.intersection(sourceBounds)
        return clippedRect.width > 0 && clippedRect.height > 0 ? clippedRect : nil
    }

    func resetViewTransform() {
        isApplyingDisplayMode = true
        displayMode = .fit
        scale = 1.0
        isApplyingDisplayMode = false
        offset = .zero
    }

    func zoomToActualSize() {
        setManualPixelScale(1)
    }

    func zoomToFitWidth() {
        guard let image, let fittedScale, fittedScale > 0, bounds.width > 0 else { return }
        let widthPixelScale = bounds.width / image.sourcePixelSize.width
        isApplyingDisplayMode = true
        displayMode = .fitWidth
        scale = widthPixelScale / fittedScale
        isApplyingDisplayMode = false
        offset = clampedOffset(for: .zero)
    }

    func setManualPixelScale(_ requestedPixelScale: CGFloat, around point: CGPoint? = nil) {
        guard let fittedScale, fittedScale > 0 else { return }
        let previousScale = scale
        let clampedPixelScale = min(
            max(requestedPixelScale, Self.minimumManualPixelScale),
            Self.maximumManualPixelScale
        )
        let targetScale = clampedPixelScale / fittedScale
        isApplyingDisplayMode = true
        displayMode = .manual
        lastManualPixelScale = fittedScale * targetScale
        scale = targetScale
        isApplyingDisplayMode = false

        if let point, previousScale > 0 {
            let ratio = targetScale / previousScale
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            let anchor = CGPoint(x: point.x - center.x, y: point.y - center.y)
            offset = clampedOffset(for: CGPoint(
                x: anchor.x - (anchor.x - offset.x) * ratio,
                y: anchor.y - (anchor.y - offset.y) * ratio
            ))
        } else {
            offset = .zero
        }
    }

    func setManualPercentage(_ percentage: CGFloat, around point: CGPoint? = nil) {
        setManualPixelScale(percentage / 100, around: point)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let previousMode = displayMode
        let preservedPixelScale = displayMode == .manual ? (lastManualPixelScale ?? pixelScale) : nil
        super.setFrameSize(newSize)
        if previousMode == .fitWidth {
            zoomToFitWidth()
            return
        }
        if previousMode == .fit {
            needsDisplay = true
            onTransformChanged?(scale)
            return
        }
        guard let preservedPixelScale, let fittedScale, fittedScale > 0 else { return }
        isApplyingDisplayMode = true
        scale = preservedPixelScale / fittedScale
        isApplyingDisplayMode = false
        offset = clampedOffset(for: offset)
    }

    func zoom(by delta: CGFloat, around point: CGPoint) {
        if let pixelScale {
            setManualPixelScale(pixelScale * delta, around: point)
            return
        }

        // Keep the transform helpers useful before an image is assigned. Once an
        // image exists, zoom limits are expressed in real image-pixel scale above.
        let previousScale = scale
        let targetScale = min(max(previousScale * delta, 0.1), 12)
        scale = targetScale
        guard previousScale > 0 else { return }
        let ratio = targetScale / previousScale
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let anchor = CGPoint(x: point.x - center.x, y: point.y - center.y)
        offset = clampedOffset(for: CGPoint(
            x: anchor.x - (anchor.x - offset.x) * ratio,
            y: anchor.y - (anchor.y - offset.y) * ratio
        ))
    }

    func pan(by delta: CGPoint) {
        offset = clampedOffset(for: CGPoint(x: offset.x + delta.x, y: offset.y + delta.y))
    }

    func clampedOffset(for proposedOffset: CGPoint) -> CGPoint {
        guard let image,
              bounds.width > 0,
              bounds.height > 0 else { return proposedOffset }
        let imageSize = image.sourcePixelSize
        guard let fittedScale else { return proposedOffset }
        let drawSize = CGSize(width: imageSize.width * fittedScale * scale, height: imageSize.height * fittedScale * scale)
        let horizontalLimit = max(0, (drawSize.width - bounds.width) / 2)
        let verticalLimit = max(0, (drawSize.height - bounds.height) / 2)
        return CGPoint(
            x: min(max(proposedOffset.x, -horizontalLimit), horizontalLimit),
            y: min(max(proposedOffset.y, -verticalLimit), verticalLimit)
        )
    }

    func handleScroll(
        deltaX: CGFloat,
        deltaY: CGFloat,
        at point: CGPoint,
        modifierFlags: NSEvent.ModifierFlags = [],
        phase: NSEvent.Phase = [],
        momentumPhase: NSEvent.Phase = [],
        hasPreciseScrollingDeltas: Bool = true,
        isDirectionInvertedFromDevice: Bool = false,
        timestamp: TimeInterval? = nil
    ) {
        let eventTimestamp = timestamp ?? ProcessInfo.processInfo.systemUptime
        let physicalDeltaY = isDirectionInvertedFromDevice ? -deltaY : deltaY

        if modifierFlags.contains(.control) {
            resetTrackpadScrollState()
            resetWheelNavigationState()
            let minimumZoomDelta: CGFloat = hasPreciseScrollingDeltas ? 0.1 : 0.0001
            guard abs(physicalDeltaY) > minimumZoomDelta else { return }
            let scaledDeltaY: CGFloat
            if hasPreciseScrollingDeltas {
                scaledDeltaY = physicalDeltaY
            } else {
                let effectiveLines = copysign(max(abs(physicalDeltaY), 0.5), physicalDeltaY)
                scaledDeltaY = effectiveLines * Self.discreteWheelZoomLineMultiplier
            }
            let zoomDelta = max(0.7, min(1.3, 1.0 + (scaledDeltaY * 0.01)))
            zoom(by: zoomDelta, around: point)
            return
        }

        if modifierFlags.contains(.option) || modifierFlags.contains(.command) {
            resetTrackpadScrollState()
            resetWheelNavigationState()
            return
        }

        if scale > 1.01 {
            resetTrackpadScrollState()
            resetWheelNavigationState()
            let panScale: CGFloat = hasPreciseScrollingDeltas ? 1 : Self.discreteWheelPanLineMultiplier
            pan(by: CGPoint(x: -deltaX * panScale, y: -deltaY * panScale))
            return
        }

        if !momentumPhase.isEmpty {
            resetTrackpadScrollState()
            resetWheelNavigationState()
            return
        }

        if !hasPreciseScrollingDeltas {
            resetTrackpadScrollState()
            guard phase.isEmpty,
                  abs(deltaY) > abs(deltaX),
                  abs(physicalDeltaY) > 0.0001 else {
                resetWheelNavigationState()
                return
            }
            if let lastNavigation = lastWheelNavigationTimestamp,
               eventTimestamp >= lastNavigation,
               eventTimestamp - lastNavigation < Self.discreteWheelNavigationCooldown {
                return
            }
            lastWheelNavigationTimestamp = eventTimestamp
            resetWheelNavigationState()
            triggerLogicalWheelNavigation(physicalDeltaY: physicalDeltaY)
            return
        }

        if phase.isEmpty,
           trackpadScrollAxis == nil,
           abs(deltaY) > abs(deltaX) {
            guard abs(physicalDeltaY) > 0.001 else { return }
            if let lastNavigation = lastWheelNavigationTimestamp,
               eventTimestamp >= lastNavigation,
               eventTimestamp - lastNavigation < Self.smoothWheelNavigationCooldown {
                resetWheelNavigationState()
                return
            }
            if let lastEvent = lastSmoothWheelEventTimestamp,
               eventTimestamp - lastEvent > Self.smoothWheelResetInterval {
                accumulatedSmoothWheelDeltaY = 0
            }
            if (accumulatedSmoothWheelDeltaY > 0 && physicalDeltaY < 0) ||
               (accumulatedSmoothWheelDeltaY < 0 && physicalDeltaY > 0) {
                accumulatedSmoothWheelDeltaY = 0
            }
            lastSmoothWheelEventTimestamp = eventTimestamp
            accumulatedSmoothWheelDeltaY += physicalDeltaY
            guard abs(accumulatedSmoothWheelDeltaY) >= Self.smoothWheelNavigationThreshold else {
                return
            }
            let accumulatedDeltaY = accumulatedSmoothWheelDeltaY
            lastWheelNavigationTimestamp = eventTimestamp
            resetWheelNavigationState()
            triggerLogicalWheelNavigation(physicalDeltaY: accumulatedDeltaY)
            return
        }

        resetWheelNavigationState()

        if phase.contains(.began) {
            resetTrackpadScrollState()
        }
        defer {
            if phase.contains(.ended) || phase.contains(.cancelled) {
                resetTrackpadScrollState()
            }
        }

        if trackpadScrollAxis == nil, abs(deltaX) > 0.1 || abs(deltaY) > 0.1 {
            trackpadScrollAxis = abs(deltaX) > abs(deltaY) ? .horizontal : .vertical
        }
        guard trackpadScrollAxis == .horizontal else { return }

        accumulatedTrackpadDeltaX += deltaX
        guard !didNavigateDuringTrackpadScroll,
              abs(accumulatedTrackpadDeltaX) >= Self.trackpadNavigationThreshold else {
            return
        }

        didNavigateDuringTrackpadScroll = true
        accumulatedTrackpadDeltaX > 0 ? onPrevious?() : onNext?()
    }

    private func triggerLogicalWheelNavigation(physicalDeltaY: CGFloat) {
        if physicalDeltaY < 0 {
            (onLogicalNext ?? onNext)?()
        } else {
            (onLogicalPrevious ?? onPrevious)?()
        }
    }

    private func resetTrackpadScrollState() {
        trackpadScrollAxis = nil
        accumulatedTrackpadDeltaX = 0
        didNavigateDuringTrackpadScroll = false
    }

    private func resetWheelNavigationState() {
        accumulatedSmoothWheelDeltaY = 0
        lastSmoothWheelEventTimestamp = nil
    }

    func beginMouseDrag(at point: CGPoint) {
        lastDragLocation = point
    }

    func continueMouseDrag(to point: CGPoint) {
        guard scale > 1.01,
              let lastDragLocation else {
            self.lastDragLocation = point
            return
        }

        pan(by: CGPoint(x: point.x - lastDragLocation.x, y: point.y - lastDragLocation.y))
        self.lastDragLocation = point
    }

    func endMouseDrag() {
        lastDragLocation = nil
    }

    func toggleFitOrActualSize() {
        if displayMode == .fit || displayMode == .fitWidth {
            setManualPixelScale(lastManualPixelScale ?? 1)
        } else {
            resetViewTransform()
        }
    }

    override func mouseDown(with event: NSEvent) {
        beginMouseDrag(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseDragged(with event: NSEvent) {
        continueMouseDrag(to: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        endMouseDrag()
    }

    static func resolvedWheelDelta(
        scrollingDelta: CGFloat,
        legacyDelta: CGFloat,
        hasPreciseScrollingDeltas: Bool
    ) -> CGFloat {
        if !hasPreciseScrollingDeltas, scrollingDelta == 0 {
            return legacyDelta
        }
        return scrollingDelta
    }

    override func scrollWheel(with event: NSEvent) {
        let deltaX = Self.resolvedWheelDelta(
            scrollingDelta: event.scrollingDeltaX,
            legacyDelta: event.deltaX,
            hasPreciseScrollingDeltas: event.hasPreciseScrollingDeltas
        )
        let deltaY = Self.resolvedWheelDelta(
            scrollingDelta: event.scrollingDeltaY,
            legacyDelta: event.deltaY,
            hasPreciseScrollingDeltas: event.hasPreciseScrollingDeltas
        )
        handleScroll(
            deltaX: deltaX,
            deltaY: deltaY,
            at: convert(event.locationInWindow, from: nil),
            modifierFlags: event.modifierFlags,
            phase: event.phase,
            momentumPhase: event.momentumPhase,
            hasPreciseScrollingDeltas: event.hasPreciseScrollingDeltas,
            isDirectionInvertedFromDevice: event.isDirectionInvertedFromDevice,
            timestamp: event.timestamp
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        backgroundColor.setFill()
        bounds.fill()
        guard let image else { return }

        guard let drawRect = imageDrawRect else { return }

        let displayedImage = animationPlayer.currentFrame?.cgImage ?? image.cgImage
        let appKitImage = NSImage(cgImage: displayedImage, size: drawRect.size)
        appKitImage.draw(in: drawRect)
    }

    func advanceAnimationFrame() { animationPlayer.advance() }
}
