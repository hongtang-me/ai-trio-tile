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
