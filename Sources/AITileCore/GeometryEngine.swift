import CoreGraphics
import Foundation

public enum GeometryEngine {
    // MARK: - AppKit <-> Accessibility Coordinate Conversion

    /// Converts an AppKit screen rect (bottom-left origin, Y increases upward)
    /// into macOS Accessibility / CoreGraphics global coordinates (top-left origin
    /// of the primary display, Y increases downward).
    ///
    /// `primaryScreenMaxY` is the AppKit `frame.maxY` (equivalently `frame.height`)
    /// of the primary screen (the screen whose AppKit `frame.origin == .zero`).
    public static func appKitToAX(rect: CGRect, primaryScreenMaxY: CGFloat) -> CGRect {
        CGRect(
            x: round(rect.origin.x),
            y: round(primaryScreenMaxY - rect.maxY),
            width: round(rect.size.width),
            height: round(rect.size.height)
        )
    }

    /// Inverse conversion from Accessibility global coordinates back to AppKit coordinates.
    public static func axToAppKit(rect: CGRect, primaryScreenMaxY: CGFloat) -> CGRect {
        CGRect(
            x: round(rect.origin.x),
            y: round(primaryScreenMaxY - rect.maxY),
            width: round(rect.size.width),
            height: round(rect.size.height)
        )
    }

    // MARK: - 2x2 Cross-Split Geometry

    /// Computes exact pixel-aligned 2x2 quadrant frames in AX (top-left origin) coordinates.
    /// Guarantees:
    /// - Ratios clamped to [0.25, 0.75]
    /// - Gap and outerPadding clamped safely so no rectangle becomes negative or escapes `container`
    /// - Zero rounding drift: leftW + effectiveGapX + rightW == inner.width
    ///   and topH + effectiveGapY + bottomH == inner.height
    public static func computeQuadRects(
        in container: CGRect,
        split: SplitConfiguration = .balanced
    ) -> [SlotRole: CGRect] {
        guard container.width > 0, container.height > 0 else {
            return [
                .topLeft: .zero,
                .topRight: .zero,
                .bottomLeft: .zero,
                .bottomRight: .zero,
            ]
        }

        let clamped = split.clamped()
        let hRatio = CGFloat(clamped.horizontalRatio)
        let vRatio = CGFloat(clamped.verticalRatio)
        let requestedPadding = round(CGFloat(clamped.outerPadding))
        let requestedGap = round(CGFloat(clamped.gap))

        let maxSafePadding = max(0, floor((min(container.width, container.height) - 2) / 2))
        let padding = min(max(0, requestedPadding), maxSafePadding)

        let innerX = round(container.minX + padding)
        let innerY = round(container.minY + padding)
        let innerW = max(0, round(container.width - 2 * padding))
        let innerH = max(0, round(container.height - 2 * padding))

        let gapX = min(max(0, requestedGap), max(0, innerW - 2))
        let gapY = min(max(0, requestedGap), max(0, innerH - 2))

        let availW = max(0, innerW - gapX)
        let availH = max(0, innerH - gapY)

        let leftW = round(availW * hRatio)
        let rightW = max(0, availW - leftW)

        let topH = round(availH * vRatio)
        let bottomH = max(0, availH - topH)

        let rightX = innerX + leftW + gapX
        let bottomY = innerY + topH + gapY

        return [
            .topLeft: CGRect(x: innerX, y: innerY, width: leftW, height: topH),
            .topRight: CGRect(x: rightX, y: innerY, width: rightW, height: topH),
            .bottomLeft: CGRect(x: innerX, y: bottomY, width: leftW, height: bottomH),
            .bottomRight: CGRect(x: rightX, y: bottomY, width: rightW, height: bottomH),
        ]
    }

    // MARK: - Vertical Columns Geometry (2-Column / 3-Column)

    /// Computes vertical column rects in AX coordinates, supporting gap & outerPadding.
    /// When `gap == 0` and `outerPadding == 0`, matches v1.0.0 exact remainder distribution
    /// (center column absorbs the extra pixel when width isn't evenly divisible).
    public static func computeColumnRects(
        count: Int,
        in container: CGRect,
        gap: Double = 0.0,
        outerPadding: Double = 0.0
    ) -> [CGRect] {
        guard count > 0, container.width > 0, container.height > 0 else { return [] }

        let requestedPadding = round(CGFloat(SplitConfiguration.clampOuterPadding(outerPadding)))
        let maxSafePadding = max(0, floor((min(container.width, container.height) - CGFloat(count)) / 2))
        let padding = min(max(0, requestedPadding), maxSafePadding)

        let innerX = round(container.minX + padding)
        let innerY = round(container.minY + padding)
        let innerW = max(0, round(container.width - 2 * padding))
        let innerH = max(0, round(container.height - 2 * padding))

        let gapSlots = CGFloat(max(0, count - 1))
        let requestedGap = round(CGFloat(SplitConfiguration.clampGap(gap)))
        let effectiveGap: CGFloat
        if gapSlots > 0 {
            let maxGapPerSlot = max(0, floor((innerW - CGFloat(count)) / gapSlots))
            effectiveGap = min(max(0, requestedGap), maxGapPerSlot)
        } else {
            effectiveGap = 0
        }

        let totalGap = effectiveGap * gapSlots
        let availW = max(0, innerW - totalGap)
        let baseW = floor(availW / CGFloat(count))
        let remainder = availW - baseW * CGFloat(count)

        var rects: [CGRect] = []
        var curX = innerX
        for idx in 0..<count {
            let extra: CGFloat = (idx == count / 2) ? remainder : 0
            let w = baseW + extra
            rects.append(CGRect(x: curX, y: innerY, width: w, height: innerH))
            curX += w + effectiveGap
        }
        return rects
    }

    // MARK: - Per-Display App Minimum-Size Safe Ratio Bounds

    public struct SplitBoundLimiter: Equatable, Sendable {
        public let role: SlotRole
        public let appLabel: String
        public let bundleID: String
        public let requiredPoints: CGFloat

        public init(role: SlotRole, appLabel: String, bundleID: String, requiredPoints: CGFloat) {
            self.role = role
            self.appLabel = appLabel
            self.bundleID = bundleID
            self.requiredPoints = requiredPoints
        }
    }

    public struct QuadRatioBounds: Equatable, Sendable {
        public let minHorizontalRatio: Double
        public let maxHorizontalRatio: Double
        public let minVerticalRatio: Double
        public let maxVerticalRatio: Double

        public let leftLimiter: SplitBoundLimiter?
        public let rightLimiter: SplitBoundLimiter?
        public let topLimiter: SplitBoundLimiter?
        public let bottomLimiter: SplitBoundLimiter?

        /// True if left + right required minimum widths exceed available container width.
        public let horizontalOverflow: Bool
        /// True if top + bottom required minimum heights exceed available container height.
        public let verticalOverflow: Bool

        public static let unconstrained = QuadRatioBounds(
            minHorizontalRatio: SplitConfiguration.minRatio,
            maxHorizontalRatio: SplitConfiguration.maxRatio,
            minVerticalRatio: SplitConfiguration.minRatio,
            maxVerticalRatio: SplitConfiguration.maxRatio,
            leftLimiter: nil,
            rightLimiter: nil,
            topLimiter: nil,
            bottomLimiter: nil,
            horizontalOverflow: false,
            verticalOverflow: false
        )

        public var hasHorizontalConstraint: Bool {
            minHorizontalRatio > SplitConfiguration.minRatio + 0.0005
                || maxHorizontalRatio < SplitConfiguration.maxRatio - 0.0005
                || horizontalOverflow
        }

        public var hasVerticalConstraint: Bool {
            minVerticalRatio > SplitConfiguration.minRatio + 0.0005
                || maxVerticalRatio < SplitConfiguration.maxRatio - 0.0005
                || verticalOverflow
        }

        public var hasAnyConstraint: Bool {
            hasHorizontalConstraint || hasVerticalConstraint
        }

        public var canAdjustHorizontal: Bool {
            maxHorizontalRatio - minHorizontalRatio >= 0.005
        }

        public var canAdjustVertical: Bool {
            maxVerticalRatio - minVerticalRatio >= 0.005
        }

        public func clampHorizontal(_ ratio: Double) -> Double {
            guard ratio.isFinite else { return min(max(0.5, minHorizontalRatio), maxHorizontalRatio) }
            return min(max(ratio, minHorizontalRatio), maxHorizontalRatio)
        }

        public func clampVertical(_ ratio: Double) -> Double {
            guard ratio.isFinite else { return min(max(0.5, minVerticalRatio), maxVerticalRatio) }
            return min(max(ratio, minVerticalRatio), maxVerticalRatio)
        }

        public func clamp(_ split: SplitConfiguration) -> SplitConfiguration {
            var copy = split.clamped()
            copy.horizontalRatio = clampHorizontal(copy.horizontalRatio)
            copy.verticalRatio = clampVertical(copy.verticalRatio)
            return copy
        }

        /// Returns a concise human-readable reason if `rawH` or `rawV` was blocked by a known app min size.
        public func limitFeedback(rawHorizontal: Double? = nil, rawVertical: Double? = nil) -> String? {
            var parts: [String] = []
            if let rawH = rawHorizontal {
                if rawH < minHorizontalRatio - 0.003, let lim = leftLimiter {
                    parts.append("\(lim.appLabel)最小宽 \(Int(round(lim.requiredPoints)))pt")
                } else if rawH > maxHorizontalRatio + 0.003, let lim = rightLimiter {
                    parts.append("\(lim.appLabel)最小宽 \(Int(round(lim.requiredPoints)))pt")
                }
            }
            if let rawV = rawVertical {
                if rawV < minVerticalRatio - 0.003, let lim = topLimiter {
                    parts.append("\(lim.appLabel)最小高 \(Int(round(lim.requiredPoints)))pt")
                } else if rawV > maxVerticalRatio + 0.003, let lim = bottomLimiter {
                    parts.append("\(lim.appLabel)最小高 \(Int(round(lim.requiredPoints)))pt")
                }
            }
            guard !parts.isEmpty else { return nil }
            return "已达 " + parts.joined(separator: " · ")
        }
    }

    /// Computes exact zero-overlap horizontal & vertical split ratio bounds for a 2x2 preset
    /// in `container` given known per-bundleID minimum window dimensions.
    ///
    /// Guarantees:
    /// - `minHorizontalRatio <= maxHorizontalRatio` and `minVerticalRatio <= maxVerticalRatio` always hold
    /// - Any ratio inside `[min, max]` produces pixel-rounded quadrants satisfying each slot's minWidth/minHeight
    ///   (unless `horizontalOverflow` / `verticalOverflow` indicates the screen itself is too small).
    public static func computeQuadRatioBounds(
        for preset: TilePreset,
        in container: CGRect,
        minSizes: [String: AppWindowMinSize]
    ) -> QuadRatioBounds {
        guard preset.layoutMode == .quad2x2, container.width > 0, container.height > 0 else {
            return .unconstrained
        }

        let clampedSplit = preset.split.clamped()
        let requestedPadding = round(CGFloat(clampedSplit.outerPadding))
        let requestedGap = round(CGFloat(clampedSplit.gap))
        let maxSafePadding = max(0, floor((min(container.width, container.height) - 2) / 2))
        let padding = min(max(0, requestedPadding), maxSafePadding)
        let innerW = max(1, round(container.width - 2 * padding))
        let innerH = max(1, round(container.height - 2 * padding))
        let gapX = min(max(0, requestedGap), max(0, innerW - 2))
        let gapY = min(max(0, requestedGap), max(0, innerH - 2))
        let availW = max(1, innerW - gapX)
        let availH = max(1, innerH - gapY)

        func dominantLimiter(roles: [SlotRole], axisWidth: Bool) -> SplitBoundLimiter? {
            var best: SplitBoundLimiter?
            for role in roles {
                guard let app = preset.app(for: role),
                      let sz = minSizes[app.bundleID] else { continue }
                let req = CGFloat(axisWidth ? sz.minWidth : sz.minHeight)
                guard req > 0 else { continue }
                if best == nil || req > best!.requiredPoints {
                    best = SplitBoundLimiter(
                        role: role,
                        appLabel: app.label,
                        bundleID: app.bundleID,
                        requiredPoints: req
                    )
                }
            }
            return best
        }

        /// Finds the smallest ratio in [0.25, 0.75] (rounded to 0.0001) such that `round(avail * ratio) >= required`.
        func exactMinRatio(required: CGFloat, avail: CGFloat) -> Double {
            guard required > 0, avail > 0 else { return SplitConfiguration.minRatio }
            var r = ceil(Double(required) / Double(avail) * 10000.0) / 10000.0
            while round(avail * CGFloat(r)) < required && r < 1.0 {
                r += 0.0001
            }
            return min(max(r, SplitConfiguration.minRatio), SplitConfiguration.maxRatio)
        }

        /// Finds the largest ratio in [0.25, 0.75] (rounded to 0.0001) such that `avail - round(avail * ratio) >= required`.
        func exactMaxRatio(requiredSecond: CGFloat, avail: CGFloat) -> Double {
            guard requiredSecond > 0, avail > 0 else { return SplitConfiguration.maxRatio }
            var r = floor(Double(avail - requiredSecond) / Double(avail) * 10000.0) / 10000.0
            while (avail - round(avail * CGFloat(r))) < requiredSecond && r > 0.0 {
                r -= 0.0001
            }
            return min(max(r, SplitConfiguration.minRatio), SplitConfiguration.maxRatio)
        }

        let leftLim = dominantLimiter(roles: [.topLeft, .bottomLeft], axisWidth: true)
        let rightLim = dominantLimiter(roles: [.topRight, .bottomRight], axisWidth: true)
        let topLim = dominantLimiter(roles: [.topLeft, .topRight], axisWidth: false)
        let bottomLim = dominantLimiter(roles: [.bottomLeft, .bottomRight], axisWidth: false)

        let leftReq = leftLim?.requiredPoints ?? 0
        let rightReq = rightLim?.requiredPoints ?? 0
        let topReq = topLim?.requiredPoints ?? 0
        let bottomReq = bottomLim?.requiredPoints ?? 0

        let hOverflow = (leftReq + rightReq) > availW
        let vOverflow = (topReq + bottomReq) > availH

        let minH: Double
        let maxH: Double
        if hOverflow {
            // Screen is narrower than leftReq + rightReq: allow standard range while flagging overflow
            minH = SplitConfiguration.minRatio
            maxH = SplitConfiguration.maxRatio
        } else {
            let lo = exactMinRatio(required: leftReq, avail: availW)
            let hi = exactMaxRatio(requiredSecond: rightReq, avail: availW)
            if lo <= hi {
                minH = lo
                maxH = hi
            } else {
                let eq = SplitConfiguration.clampRatio(Double(leftReq) / Double(max(leftReq + rightReq, 1)))
                minH = eq
                maxH = eq
            }
        }

        let minV: Double
        let maxV: Double
        if vOverflow {
            minV = SplitConfiguration.minRatio
            maxV = SplitConfiguration.maxRatio
        } else {
            let lo = exactMinRatio(required: topReq, avail: availH)
            let hi = exactMaxRatio(requiredSecond: bottomReq, avail: availH)
            if lo <= hi {
                minV = lo
                maxV = hi
            } else {
                let eq = SplitConfiguration.clampRatio(Double(topReq) / Double(max(topReq + bottomReq, 1)))
                minV = eq
                maxV = eq
            }
        }

        return QuadRatioBounds(
            minHorizontalRatio: minH,
            maxHorizontalRatio: maxH,
            minVerticalRatio: minV,
            maxVerticalRatio: maxV,
            leftLimiter: leftLim,
            rightLimiter: rightLim,
            topLimiter: topLim,
            bottomLimiter: bottomLim,
            horizontalOverflow: hOverflow,
            verticalOverflow: vOverflow
        )
    }

    // MARK: - Smooth Split Ratio Snapping (Fine-Grained + Gentle 50% Detent)

    /// Clamps and finely quantizes a raw pointer/slider split ratio into `[minBound, maxBound]`.
    /// Uses fine `0.002` (0.2%) granularity so 160Hz canvas dragging glides smoothly without
    /// coarse 1% stair-stepping, while preserving crisp edge hits and a gentle magnetic detent at 50%.
    public static func snapSplitRatio(
        _ raw: Double,
        minBound: Double,
        maxBound: Double,
        step: Double = 0.002,
        centerDetentTolerance: Double = 0.010,
        edgeSnapTolerance: Double = 0.004
    ) -> Double {
        let lo = min(minBound, maxBound)
        let hi = max(minBound, maxBound)
        guard raw.isFinite else {
            return min(max(0.5, lo), hi)
        }
        if raw <= lo + edgeSnapTolerance {
            return lo
        }
        if raw >= hi - edgeSnapTolerance {
            return hi
        }
        let clamped = min(max(raw, lo), hi)
        if lo <= 0.5 && hi >= 0.5 && abs(clamped - 0.5) < centerDetentTolerance {
            return 0.5
        }
        guard step > 0 else {
            return clamped
        }
        let stepped = (clamped / step).rounded() * step
        return min(max(stepped, lo), hi)
    }

    // MARK: - Unified Preset Slot Computation

    public static func computeSlotRects(
        for mode: LayoutMode,
        split: SplitConfiguration,
        in container: CGRect
    ) -> [SlotRole: CGRect] {
        switch mode {
        case .quad2x2:
            return computeQuadRects(in: container, split: split)
        case .threeColumns:
            let cols = computeColumnRects(count: 3, in: container, gap: split.gap, outerPadding: split.outerPadding)
            guard cols.count == 3 else { return [:] }
            return [.left: cols[0], .center: cols[1], .right: cols[2]]
        case .twoColumns:
            let cols = computeColumnRects(count: 2, in: container, gap: split.gap, outerPadding: split.outerPadding)
            guard cols.count == 2 else { return [:] }
            return [.left: cols[0], .right: cols[1]]
        }
    }

    // MARK: - Frame Verification & Clamping Helpers

    public struct FrameDelta: Equatable, Sendable {
        public let dx: CGFloat
        public let dy: CGFloat
        public let dw: CGFloat
        public let dh: CGFloat

        public var maxDelta: CGFloat {
            max(dx, dy, dw, dh)
        }

        public init(actual: CGRect, target: CGRect) {
            self.dx = abs(actual.minX - target.minX)
            self.dy = abs(actual.minY - target.minY)
            self.dw = abs(actual.width - target.width)
            self.dh = abs(actual.height - target.height)
        }
    }

    public static func framesMatchSlots(
        _ frames: [CGRect],
        slots: [CGRect],
        tolerance: CGFloat = 35.0
    ) -> Bool {
        guard frames.count == slots.count, !frames.isEmpty else { return false }
        for (frame, slot) in zip(frames, slots) {
            if FrameDelta(actual: frame, target: slot).maxDelta > tolerance {
                return false
            }
        }
        return true
    }

    /// If a window refused to shrink below its minimum width/height and therefore overflows
    /// the right or bottom edge of `screenRect`, computes an adjusted origin that keeps it
    /// inside `screenRect` while preserving as much of the intended quadrant placement as possible.
    public static func clampedOriginInsideScreen(
        actualSize: CGSize,
        targetOrigin: CGPoint,
        screenRect: CGRect
    ) -> CGPoint {
        let maxX = max(screenRect.minX, screenRect.maxX - actualSize.width)
        let maxY = max(screenRect.minY, screenRect.maxY - actualSize.height)
        let x = min(max(targetOrigin.x, screenRect.minX), maxX)
        let y = min(max(targetOrigin.y, screenRect.minY), maxY)
        return CGPoint(x: round(x), y: round(y))
    }

    public static func isStripButtonVisible(_ rect: CGRect, in screenRect: CGRect) -> Bool {
        rect.width > 10 && rect.height > 10
            && rect.minX >= screenRect.minX + 8
            && rect.minX < screenRect.minX + 360
    }

    public static func resolveTwoColumnMode(
        forceTwo: Bool,
        forceThree: Bool,
        currentlyThreeColumn: Bool
    ) -> Bool {
        if forceTwo { return true }
        if forceThree { return false }
        return currentlyThreeColumn
    }
}
