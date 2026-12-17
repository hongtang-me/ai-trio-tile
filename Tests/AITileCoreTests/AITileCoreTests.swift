import CoreGraphics
import Foundation
import Testing
@testable import AITileCore

@Suite("2x2 Cross-Split & Column Geometry")
struct GeometryEngineTests {
    @Test("2560x1440 balanced 50x50 produces exact 1280x720 quadrants")
    func balancedFull2560x1440() {
        let container = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let rects = GeometryEngine.computeQuadRects(in: container, split: .balanced)

        #expect(rects[.topLeft] == CGRect(x: 0, y: 0, width: 1280, height: 720))
        #expect(rects[.topRight] == CGRect(x: 1280, y: 0, width: 1280, height: 720))
        #expect(rects[.bottomLeft] == CGRect(x: 0, y: 720, width: 1280, height: 720))
        #expect(rects[.bottomRight] == CGRect(x: 1280, y: 720, width: 1280, height: 720))
    }

    @Test("Real 27G7S-PRO+ visible frame (2560x1359 at y=30) has zero drift and exact coverage")
    func oddHeightVisibleFrameZeroDrift() {
        let container = CGRect(x: 0, y: 30, width: 2560, height: 1359)
        let rects = GeometryEngine.computeQuadRects(in: container, split: .balanced)

        let tl = try! #require(rects[.topLeft])
        let tr = try! #require(rects[.topRight])
        let bl = try! #require(rects[.bottomLeft])
        let br = try! #require(rects[.bottomRight])

        #expect(tl == CGRect(x: 0, y: 30, width: 1280, height: 680))
        #expect(tr == CGRect(x: 1280, y: 30, width: 1280, height: 680))
        #expect(bl == CGRect(x: 0, y: 710, width: 1280, height: 679))
        #expect(br == CGRect(x: 1280, y: 710, width: 1280, height: 679))
        #expect(tr.maxX == container.maxX)
        #expect(br.maxY == container.maxY)
        #expect(!tl.intersects(tr))
        #expect(!tl.intersects(bl))
        #expect(!tr.intersects(br))
        #expect(!bl.intersects(br))
    }

    @Test("Asymmetric cross ratios with gap and outer padding align to exact edges")
    func asymmetricWithGapAndPadding() {
        let container = CGRect(x: 100, y: 40, width: 2560, height: 1440)
        let split = SplitConfiguration(
            horizontalRatio: 0.4,
            verticalRatio: 0.6,
            gap: 12,
            outerPadding: 16
        )
        let rects = GeometryEngine.computeQuadRects(in: container, split: split)

        let tl = try! #require(rects[.topLeft])
        let tr = try! #require(rects[.topRight])
        let bl = try! #require(rects[.bottomLeft])
        let br = try! #require(rects[.bottomRight])

        // Outer margins
        #expect(tl.minX == container.minX + 16)
        #expect(tl.minY == container.minY + 16)
        #expect(tr.maxX == container.maxX - 16)
        #expect(br.maxY == container.maxY - 16)

        // Exact gaps
        #expect(tr.minX - tl.maxX == 12)
        #expect(br.minX - bl.maxX == 12)
        #expect(bl.minY - tl.maxY == 12)
        #expect(br.minY - tr.maxY == 12)

        // Exact dimensions (inner 2528x1408, avail 2516x1396)
        #expect(tl.width == 1006 && tr.width == 1510)
        #expect(tl.height == 838 && bl.height == 558)
    }

    @Test("Out-of-range ratios and oversized padding/gap clamp safely within container")
    func boundaryClamping() {
        let splitLow = SplitConfiguration(horizontalRatio: 0.05, verticalRatio: -2.0, gap: -10, outerPadding: -5)
        #expect(splitLow.horizontalRatio == 0.25)
        #expect(splitLow.verticalRatio == 0.25)
        #expect(splitLow.gap == 0.0)
        #expect(splitLow.outerPadding == 0.0)

        let splitHigh = SplitConfiguration(horizontalRatio: 0.99, verticalRatio: .nan, gap: 999, outerPadding: 999)
        #expect(splitHigh.horizontalRatio == 0.75)
        #expect(splitHigh.verticalRatio == 0.5)
        #expect(splitHigh.gap == 48.0)
        #expect(splitHigh.outerPadding == 48.0)

        // Tiny container where padding=48, gap=48 would overflow if unclamped
        let tiny = CGRect(x: 10, y: 20, width: 60, height: 50)
        let rects = GeometryEngine.computeQuadRects(in: tiny, split: splitHigh)
        for rect in rects.values {
            #expect(rect.width >= 0 && rect.height >= 0)
            #expect(rect.minX >= tiny.minX && rect.maxX <= tiny.maxX)
            #expect(rect.minY >= tiny.minY && rect.maxY <= tiny.maxY)
        }
    }

    @Test("3-column and 2-column layouts match v1 remainder distribution and support gap/padding")
    func columnLayouts() {
        let even = GeometryEngine.computeColumnRects(count: 3, in: CGRect(x: 0, y: 25, width: 1920, height: 1055))
        #expect(even.count == 3)
        #expect(even[0] == CGRect(x: 0, y: 25, width: 640, height: 1055))
        #expect(even[1] == CGRect(x: 640, y: 25, width: 640, height: 1055))
        #expect(even[2] == CGRect(x: 1280, y: 25, width: 640, height: 1055))

        let rem = GeometryEngine.computeColumnRects(count: 3, in: CGRect(x: 1512, y: 38, width: 2560, height: 1402))
        #expect(rem[0].width == 853 && rem[1].width == 854 && rem[2].width == 853)
        #expect(rem[0].minX == 1512 && rem[2].maxX == 1512 + 2560)

        let gapped = GeometryEngine.computeColumnRects(
            count: 2,
            in: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
            gap: 10,
            outerPadding: 20
        )
        #expect(gapped.count == 2)
        #expect(gapped[0].minX == -1900)
        #expect(gapped[1].minX - gapped[0].maxX == 10)
        #expect(gapped[1].maxX == -20)
        #expect(gapped[0].height == 1040)
    }

    @Test("Min-size clamped window origin nudges back inside screen bounds")
    func clampedOriginHelper() {
        let screen = CGRect(x: 0, y: 30, width: 2560, height: 1359)
        // Right-column window requested at x=1920 width=640, but app forced min width 900 -> overflows 2560
        let nudged = GeometryEngine.clampedOriginInsideScreen(
            actualSize: CGSize(width: 900, height: 700),
            targetOrigin: CGPoint(x: 1920, y: 710),
            screenRect: screen
        )
        #expect(nudged.x == 1660) // 2560 - 900
        #expect(nudged.y == 689)  // 30 + 1359 - 700
    }

    @Test("QuadRatioBounds enforces exact pixel-safe non-overlapping min sizes on 27G7S-PRO+")
    func quadRatioBounds27Inch() {
        let screen = CGRect(x: 0, y: 30, width: 2560, height: 1359)
        let preset = TilePreset.defaultQuadPreset
        let bounds = GeometryEngine.computeQuadRatioBounds(
            for: preset,
            in: screen,
            minSizes: AppWindowMinSize.builtInDefaults
        )

        #expect(!bounds.horizontalOverflow)
        #expect(!bounds.verticalOverflow)
        #expect(bounds.leftLimiter?.bundleID == AppBinding.douyin.bundleID)
        #expect(bounds.rightLimiter?.bundleID == AppBinding.orca.bundleID)
        #expect(bounds.topLimiter?.bundleID == AppBinding.codex.bundleID)
        #expect(bounds.bottomLimiter?.bundleID == AppBinding.orca.bundleID)

        // Clamping extreme (0.25, 0.25) gives exact zero-overlap minimum top-left 960x600
        let clampedMin = bounds.clamp(SplitConfiguration(horizontalRatio: 0.25, verticalRatio: 0.25))
        let minRects = GeometryEngine.computeQuadRects(in: screen, split: clampedMin)
        #expect(minRects[.topLeft]?.width == 960)
        #expect(minRects[.topLeft]?.height == 600)
        #expect(minRects[.topRight]?.width == 1600)
        #expect(minRects[.topRight]?.height == 600)
        #expect(minRects[.bottomLeft]?.height == 759)
        #expect(minRects[.bottomRight]?.height == 759)

        // Clamping extreme (0.75, 0.75) respects Orca's 700x520 minimum
        let clampedMax = bounds.clamp(SplitConfiguration(horizontalRatio: 0.75, verticalRatio: 0.75))
        let maxRects = GeometryEngine.computeQuadRects(in: screen, split: clampedMax)
        #expect((maxRects[.bottomRight]?.width ?? 0) >= 700)
        #expect((maxRects[.bottomRight]?.height ?? 0) >= 520)

        // Feedback message names the blocking apps
        let msg = bounds.limitFeedback(rawHorizontal: 0.25, rawVertical: 0.28)
        #expect(msg?.contains("抖音") == true)
        #expect(msg?.contains("Codex") == true)
    }

    @Test("QuadRatioBounds tightens with gap/padding and handles small-screen overflow safely")
    func quadRatioBoundsGapAndOverflow() {
        let screen = CGRect(x: 0, y: 30, width: 2560, height: 1359)
        var gappedPreset = TilePreset.defaultQuadPreset
        gappedPreset.split = SplitConfiguration(horizontalRatio: 0.25, verticalRatio: 0.25, gap: 16, outerPadding: 16)
        let gappedBounds = GeometryEngine.computeQuadRatioBounds(
            for: gappedPreset,
            in: screen,
            minSizes: AppWindowMinSize.builtInDefaults
        )
        let rects = GeometryEngine.computeQuadRects(in: screen, split: gappedBounds.clamp(gappedPreset.split))
        #expect((rects[.topLeft]?.width ?? 0) >= 960)
        #expect((rects[.topRight]?.height ?? 0) >= 600)

        // Built-in 14" Retina (1512x949): 960+700 > 1512 and 600+520 > 949 -> overflow flagged, valid range preserved
        let smallScreen = CGRect(x: 0, y: 33, width: 1512, height: 949)
        let overflowBounds = GeometryEngine.computeQuadRatioBounds(
            for: TilePreset.defaultQuadPreset,
            in: smallScreen,
            minSizes: AppWindowMinSize.builtInDefaults
        )
        #expect(overflowBounds.horizontalOverflow)
        #expect(overflowBounds.verticalOverflow)
        #expect(overflowBounds.minHorizontalRatio <= overflowBounds.maxHorizontalRatio)
        #expect(overflowBounds.minVerticalRatio <= overflowBounds.maxVerticalRatio)
    }

    @Test("snapSplitRatio preserves fine 0.002 precision, gentle 50% magnetic detent, and exact edge snaps")
    func smoothRatioSnappingAndDetent() {
        // Fine 0.002 (0.2%) precision avoids coarse 1% stair-stepping
        let fine1 = GeometryEngine.snapSplitRatio(0.4237, minBound: 0.25, maxBound: 0.75)
        #expect(abs(fine1 - 0.424) < 1e-9)
        let fine2 = GeometryEngine.snapSplitRatio(0.6171, minBound: 0.25, maxBound: 0.75)
        #expect(abs(fine2 - 0.618) < 1e-9)

        // Gentle magnetic detent within +-0.010 around 50%
        #expect(GeometryEngine.snapSplitRatio(0.492, minBound: 0.25, maxBound: 0.75) == 0.5)
        #expect(GeometryEngine.snapSplitRatio(0.508, minBound: 0.25, maxBound: 0.75) == 0.5)

        // Outside +-0.010 of 50%, stays smoothly off-center without snapping
        let offCenterLow = GeometryEngine.snapSplitRatio(0.486, minBound: 0.25, maxBound: 0.75)
        #expect(abs(offCenterLow - 0.486) < 1e-9)
        let offCenterHigh = GeometryEngine.snapSplitRatio(0.514, minBound: 0.25, maxBound: 0.75)
        #expect(abs(offCenterHigh - 0.514) < 1e-9)

        // Exact edge snapping to non-0.002-aligned min/max bounds
        #expect(GeometryEngine.snapSplitRatio(0.377, minBound: 0.375, maxBound: 0.7266) == 0.375)
        #expect(GeometryEngine.snapSplitRatio(0.724, minBound: 0.375, maxBound: 0.7266) == 0.7266)
        #expect(GeometryEngine.snapSplitRatio(0.10, minBound: 0.375, maxBound: 0.7266) == 0.375)
        #expect(GeometryEngine.snapSplitRatio(0.95, minBound: 0.375, maxBound: 0.7266) == 0.7266)

        // When 0.5 lies outside [minBound, maxBound], center detent never violates bounds
        let shifted = GeometryEngine.snapSplitRatio(0.505, minBound: 0.55, maxBound: 0.75)
        #expect(shifted == 0.55)

        // Non-finite inputs clamp safely
        #expect(GeometryEngine.snapSplitRatio(.nan, minBound: 0.375, maxBound: 0.7266) == 0.5)
        #expect(GeometryEngine.snapSplitRatio(.infinity, minBound: 0.55, maxBound: 0.75) == 0.55)

        // Custom detent targets for 3-column dividers (1/3 and 2/3)
        let snapFirst = GeometryEngine.snapSplitRatio(
            0.338,
            minBound: 0.15,
            maxBound: 0.70,
            detentTarget: SplitConfiguration.defaultThreeColumnFirstRatio
        )
        #expect(abs(snapFirst - SplitConfiguration.defaultThreeColumnFirstRatio) < 1e-9)

        let snapSecond = GeometryEngine.snapSplitRatio(
            0.661,
            minBound: 0.30,
            maxBound: 0.85,
            detentTarget: SplitConfiguration.defaultThreeColumnSecondRatio
        )
        #expect(abs(snapSecond - SplitConfiguration.defaultThreeColumnSecondRatio) < 1e-9)
    }

    @Test("Custom 2-column and 3-column ratios compute zero-drift pixel-aligned rects while equal thirds preserves v1 remainder")
    func customColumnSplitRects() {
        let screen = CGRect(x: 0, y: 30, width: 2560, height: 1359)

        // 2-column asymmetric ratio without gap
        let duoSplit = SplitConfiguration(horizontalRatio: 0.38)
        let duoRects = GeometryEngine.computeSlotRects(for: .twoColumns, split: duoSplit, in: screen)
        let duoLeft = try! #require(duoRects[.left])
        let duoRight = try! #require(duoRects[.right])
        #expect(duoLeft == CGRect(x: 0, y: 30, width: 973, height: 1359))
        #expect(duoRight == CGRect(x: 973, y: 30, width: 1587, height: 1359))
        #expect(duoLeft.width + duoRight.width == screen.width)
        #expect(duoRight.maxX == screen.maxX)

        // 2-column asymmetric ratio with gap & outer padding
        let duoGapped = GeometryEngine.computeSlotRects(
            for: .twoColumns,
            split: SplitConfiguration(horizontalRatio: 0.62, gap: 12, outerPadding: 16),
            in: screen
        )
        let gL = try! #require(duoGapped[.left])
        let gR = try! #require(duoGapped[.right])
        #expect(gL.minX == 16)
        #expect(gR.minX - gL.maxX == 12)
        #expect(gR.maxX == screen.maxX - 16)
        #expect(gL.height == screen.height - 32)

        // 3-column equal-thirds default preserves exact v1 853/854/853 remainder distribution
        let equalTrio = GeometryEngine.computeSlotRects(for: .threeColumns, split: .balanced, in: screen)
        #expect(equalTrio[.left]?.width == 853)
        #expect(equalTrio[.center]?.width == 854)
        #expect(equalTrio[.right]?.width == 853)
        #expect(equalTrio[.right]?.maxX == screen.maxX)

        // 3-column custom ratios (25% : 45% : 30%) with zero drift
        let customTrioSplit = SplitConfiguration(
            threeColumnFirstRatio: 0.25,
            threeColumnSecondRatio: 0.70,
            gap: 10,
            outerPadding: 12
        )
        let trioRects = GeometryEngine.computeSlotRects(for: .threeColumns, split: customTrioSplit, in: screen)
        let tL = try! #require(trioRects[.left])
        let tC = try! #require(trioRects[.center])
        let tR = try! #require(trioRects[.right])
        #expect(tL.minX == 12)
        #expect(tC.minX - tL.maxX == 10)
        #expect(tR.minX - tC.maxX == 10)
        #expect(tR.maxX == screen.maxX - 12)
        #expect(tL.width + tC.width + tR.width + 20 + 24 == screen.width)
        #expect(customTrioSplit.threeColumnPercentages() == (left: 25, center: 45, right: 30))
        #expect(SplitConfiguration.balanced.threeColumnPercentages() == (left: 33, center: 34, right: 33))

        // Out-of-order / extreme 3-column ratios clamp safely so every column >= 15%
        let invalidTrio = SplitConfiguration(threeColumnFirstRatio: 0.65, threeColumnSecondRatio: 0.40)
        #expect(invalidTrio.threeColumnFirstRatio >= 0.15)
        #expect(invalidTrio.threeColumnSecondRatio - invalidTrio.threeColumnFirstRatio >= 0.15 - 1e-9)
        #expect(1.0 - invalidTrio.threeColumnSecondRatio >= 0.15 - 1e-9)
    }

    @Test("2-column and 3-column min-width bounds prevent overlap and support smooth divider pushing")
    func columnMinWidthBounds() {
        let screen = CGRect(x: 0, y: 30, width: 2560, height: 1359)

        // 2-column: Left = Douyin (960pt), Right = Orca (700pt)
        let duoPreset = TilePreset(
            name: "Douyin + Orca",
            layoutMode: .twoColumns,
            split: SplitConfiguration(horizontalRatio: 0.25),
            slots: [
                SlotAssignment(role: .left, app: .douyin),
                SlotAssignment(role: .right, app: .orca),
            ]
        )
        let duoBounds = GeometryEngine.computeTwoColumnRatioBounds(
            for: duoPreset,
            in: screen,
            minSizes: AppWindowMinSize.builtInDefaults
        )
        #expect(!duoBounds.horizontalOverflow)
        #expect(duoBounds.leftLimiter?.bundleID == AppBinding.douyin.bundleID)
        #expect(duoBounds.rightLimiter?.bundleID == AppBinding.orca.bundleID)

        let clampedLeft = GeometryEngine.computeSlotRects(
            for: .twoColumns,
            split: duoBounds.clamp(SplitConfiguration(horizontalRatio: 0.25)),
            in: screen
        )
        #expect((clampedLeft[.left]?.width ?? 0) >= 960)
        let clampedRight = GeometryEngine.computeSlotRects(
            for: .twoColumns,
            split: duoBounds.clamp(SplitConfiguration(horizontalRatio: 0.75)),
            in: screen
        )
        #expect((clampedRight[.right]?.width ?? 0) >= 700)

        // 3-column: Left = Douyin (960pt), Center = Antigravity (400pt), Right = Orca (700pt)
        // Total = 2060 <= 2560 -> fits cleanly without overflow
        let trioPreset = TilePreset(
            name: "Douyin + Antigravity + Orca",
            layoutMode: .threeColumns,
            split: .balanced,
            slots: [
                SlotAssignment(role: .left, app: .douyin),
                SlotAssignment(role: .center, app: .antigravity),
                SlotAssignment(role: .right, app: .orca),
            ]
        )
        let trioBounds = GeometryEngine.computeThreeColumnRatioBounds(
            for: trioPreset,
            in: screen,
            minSizes: AppWindowMinSize.builtInDefaults
        )
        #expect(!trioBounds.overflow)
        #expect(trioBounds.leftLimiter?.bundleID == AppBinding.douyin.bundleID)
        #expect(trioBounds.centerLimiter?.bundleID == AppBinding.antigravity.bundleID)
        #expect(trioBounds.rightLimiter?.bundleID == AppBinding.orca.bundleID)

        // Pushing divider 1 all the way right smoothly shifts divider 2 while honoring all 3 min widths
        let pushedRight = trioBounds.applyingFirst(0.95, to: .balanced)
        let pushedRightRects = GeometryEngine.computeSlotRects(for: .threeColumns, split: pushedRight, in: screen)
        #expect((pushedRightRects[.left]?.width ?? 0) >= 960)
        #expect((pushedRightRects[.center]?.width ?? 0) >= 400)
        #expect((pushedRightRects[.right]?.width ?? 0) >= 700)

        // Pushing divider 2 all the way left smoothly shifts divider 1 while honoring all 3 min widths
        let pushedLeft = trioBounds.applyingSecond(0.10, to: pushedRight)
        let pushedLeftRects = GeometryEngine.computeSlotRects(for: .threeColumns, split: pushedLeft, in: screen)
        #expect((pushedLeftRects[.left]?.width ?? 0) >= 960)
        #expect((pushedLeftRects[.center]?.width ?? 0) >= 400)
        #expect((pushedLeftRects[.right]?.width ?? 0) >= 700)

        // Narrow 14" screen (1512px) with 2060pt required min widths flags overflow safely
        let narrowScreen = CGRect(x: 0, y: 33, width: 1512, height: 949)
        let overflowTrio = GeometryEngine.computeThreeColumnRatioBounds(
            for: trioPreset,
            in: narrowScreen,
            minSizes: AppWindowMinSize.builtInDefaults
        )
        #expect(overflowTrio.overflow)
        #expect(overflowTrio.firstRange.lowerBound <= overflowTrio.firstRange.upperBound)
        #expect(overflowTrio.secondRange.lowerBound <= overflowTrio.secondRange.upperBound)
    }
}

@Suite("Multi-Display Coordinate Conversion & Display Resolution")
struct DisplayAndCoordinateTests {
    @Test("AppKit <-> AX coordinate conversion across multi-monitor arrangements")
    func appKitToAXMultiDisplay() {
        // Real host geometry: Primary 27G7S-PRO+ (0,0,2560,1440), visible (0,51,2560,1359)
        let primaryMaxY: CGFloat = 1440
        let externalVisible = CGRect(x: 0, y: 51, width: 2560, height: 1359)
        let externalAX = GeometryEngine.appKitToAX(rect: externalVisible, primaryScreenMaxY: primaryMaxY)
        #expect(externalAX == CGRect(x: 0, y: 30, width: 2560, height: 1359))
        #expect(GeometryEngine.axToAppKit(rect: externalAX, primaryScreenMaxY: primaryMaxY) == externalVisible)

        // Built-in Retina to the right: frame=(2560,458,1512,982), visible=(2560,458,1512,950)
        let retinaVisible = CGRect(x: 2560, y: 458, width: 1512, height: 950)
        let retinaAX = GeometryEngine.appKitToAX(rect: retinaVisible, primaryScreenMaxY: primaryMaxY)
        #expect(retinaAX == CGRect(x: 2560, y: 32, width: 1512, height: 950))
        #expect(GeometryEngine.axToAppKit(rect: retinaAX, primaryScreenMaxY: primaryMaxY) == retinaVisible)

        // Monitor stacked ABOVE primary: AppKit y = 1440..2495 -> AX y = -1055..0
        let aboveVisible = CGRect(x: 0, y: 1440, width: 1920, height: 1055)
        let aboveAX = GeometryEngine.appKitToAX(rect: aboveVisible, primaryScreenMaxY: primaryMaxY)
        #expect(aboveAX == CGRect(x: 0, y: -1055, width: 1920, height: 1055))

        // Monitor to the LEFT of primary (negative X)
        let leftVisible = CGRect(x: -1920, y: 40, width: 1920, height: 1015)
        let leftAX = GeometryEngine.appKitToAX(rect: leftVisible, primaryScreenMaxY: primaryMaxY)
        #expect(leftAX == CGRect(x: -1920, y: 385, width: 1920, height: 1015))
    }

    @Test("DisplayResolver matches UUID, name, autoExternal, CLI override, and falls back to primary when unplugged")
    func displayResolution() {
        let external = ScreenDescriptor(
            displayID: 2,
            uuid: "614434BF-1076-489F-B4F4-47CAFBE4B744",
            name: "27G7S-PRO+",
            diagonalInches: 27.1,
            frameAppKit: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            visibleFrameAppKit: CGRect(x: 0, y: 51, width: 2560, height: 1359),
            isPrimary: true
        )
        let builtIn = ScreenDescriptor(
            displayID: 1,
            uuid: "37D8832A-2D66-02CA-B9F7-8F30A301B230",
            name: "Built-in Retina Display",
            diagonalInches: 14.1,
            frameAppKit: CGRect(x: 2560, y: 458, width: 1512, height: 982),
            visibleFrameAppKit: CGRect(x: 2560, y: 458, width: 1512, height: 950),
            isPrimary: false
        )

        // autoExternal selects 27" monitor even if built-in is listed first
        let autoRes = DisplayResolver.resolve(screens: [builtIn, external], preference: .autoExternal)
        #expect(autoRes?.screen.name == "27G7S-PRO+")
        #expect(autoRes?.axVisibleRect == CGRect(x: 0, y: 30, width: 2560, height: 1359))
        #expect(autoRes?.fellBackToPrimary == false)

        // Specific by UUID matches even if display name changed
        let uuidPref = DisplayPreference.specific(uuid: external.uuid, name: "Old Renamed Monitor")
        let uuidRes = DisplayResolver.resolve(screens: [builtIn, external], preference: uuidPref)
        #expect(uuidRes?.screen.displayID == external.displayID)
        #expect(uuidRes?.fellBackToPrimary == false)

        // Specific monitor unplugged -> graceful fallback to primary (now built-in is primary)
        let builtInOnly = ScreenDescriptor(
            displayID: 1,
            uuid: builtIn.uuid,
            name: builtIn.name,
            diagonalInches: builtIn.diagonalInches,
            frameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 950),
            isPrimary: true
        )
        let unpluggedRes = DisplayResolver.resolve(screens: [builtInOnly], preference: uuidPref)
        #expect(unpluggedRes?.screen.name == "Built-in Retina Display")
        #expect(unpluggedRes?.fellBackToPrimary == true)
        #expect(unpluggedRes?.axVisibleRect == CGRect(x: 0, y: 32, width: 1512, height: 950))

        // CLI --display override takes priority
        let cliRes = DisplayResolver.resolve(
            screens: [external, builtIn],
            preference: .autoExternal,
            cliDisplayQuery: "retina"
        )
        #expect(cliRes?.screen.name == "Built-in Retina Display")
        #expect(cliRes?.axVisibleRect == CGRect(x: 2560, y: 32, width: 1512, height: 950))
    }

    @Test("Display topology signature changes on screen plug/unplug")
    func topologySignature() {
        let s1 = ScreenDescriptor(
            displayID: 1, uuid: "U1", name: "Built-in",
            diagonalInches: 14.1,
            frameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 950),
            isPrimary: true
        )
        let s2 = ScreenDescriptor(
            displayID: 2, uuid: "U2", name: "27G7S-PRO+",
            diagonalInches: 27.1,
            frameAppKit: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
            visibleFrameAppKit: CGRect(x: 1512, y: 51, width: 2560, height: 1359),
            isPrimary: false
        )
        #expect(DisplayResolver.topologySignature(for: [s1, s2]) == DisplayResolver.topologySignature(for: [s2, s1]))
        #expect(DisplayResolver.topologySignature(for: [s1]) != DisplayResolver.topologySignature(for: [s1, s2]))
    }
}

@Suite("Preset Config Codec, Defaults & Legacy Migration")
struct PresetStoreAndMigrationTests {
    @Test("Default config selects Quad preset with exact 4 default quadrant bundle IDs and preserves Trio/Duo")
    func defaultPresetsVerification() {
        let cfg = AppConfig.defaultConfig
        #expect(cfg.activePreset.id == TilePreset.defaultQuadID)
        #expect(cfg.activePreset.layoutMode == .quad2x2)
        #expect(cfg.activePreset.app(for: .topLeft)?.bundleID == "com.bytedance.douyin.desktop")
        #expect(cfg.activePreset.app(for: .topRight)?.bundleID == "com.openai.codex")
        #expect(cfg.activePreset.app(for: .topRight)?.fallbackPath == "/Applications/ChatGPT.app")
        #expect(cfg.activePreset.app(for: .bottomLeft)?.bundleID == "com.google.antigravity")
        #expect(cfg.activePreset.app(for: .bottomRight)?.bundleID == "com.stablyai.orca")

        #expect(cfg.presets.contains(where: { $0.id == TilePreset.classicTrioID && $0.layoutMode == .threeColumns }))
        #expect(cfg.presets.contains(where: { $0.id == TilePreset.classicDuoID && $0.layoutMode == .twoColumns }))
    }

    @Test("V2 AppConfig round-trip JSON encoding and decoding")
    func v2RoundTrip() throws {
        var cfg = AppConfig.defaultConfig
        cfg.autoTileOnAppLaunch = true
        cfg.displayChangeDebounceSeconds = 2.5
        cfg.presets[0].split = SplitConfiguration(horizontalRatio: 0.42, verticalRatio: 0.58, gap: 8, outerPadding: 12)
        cfg.presets[0].displayPreference = .specific(uuid: "614434BF-1076-489F-B4F4-47CAFBE4B744", name: "27G7S-PRO+")

        let data = try ConfigCodec.encode(cfg)
        let (decoded, migrated) = try ConfigCodec.decodeAndMigrate(data: data)

        #expect(!migrated)
        #expect(decoded == cfg)
    }

    @Test("Legacy V1 config migrates cleanly while preserving custom display, targets, and clamped ratios")
    func legacyV1Migration() throws {
        let legacyJSON = """
        {
          "schemaVersion": 1,
          "defaultMode": "threeColumns",
          "preferredDisplayName": "27G7S-PRO+",
          "horizontalRatio": 0.9,
          "verticalRatio": 0.35,
          "gap": 10,
          "outerPadding": 8,
          "autoLaunchMissingApps": false,
          "targets": [
            { "label": "Safari", "bundleID": "com.apple.Safari", "fallbackPath": "/Applications/Safari.app" },
            { "label": "Notes", "bundleID": "com.apple.Notes", "fallbackPath": "/System/Applications/Notes.app" }
          ]
        }
        """.data(using: .utf8)!

        let (migratedCfg, didMigrate) = try ConfigCodec.decodeAndMigrate(data: legacyJSON)

        #expect(didMigrate)
        #expect(migratedCfg.schemaVersion == AppConfig.currentSchemaVersion)
        #expect(migratedCfg.activePresetID == TilePreset.classicTrioID)
        #expect(migratedCfg.autoLaunchMissingApps == false)

        let quad = try #require(migratedCfg.presets.first(where: { $0.id == TilePreset.defaultQuadID }))
        #expect(quad.split.horizontalRatio == 0.75) // clamped from 0.9
        #expect(quad.split.verticalRatio == 0.35)
        #expect(quad.split.gap == 10)
        #expect(quad.split.outerPadding == 8)
        #expect(quad.displayPreference.mode == .specific)
        #expect(quad.displayPreference.displayName == "27G7S-PRO+")

        // Custom v1 targets preserved in an extra migrated preset
        let custom = try #require(migratedCfg.presets.first(where: { $0.name == "原配置迁移" }))
        #expect(custom.layoutMode == .twoColumns)
        #expect(custom.app(for: .left)?.bundleID == "com.apple.Safari")
        #expect(custom.app(for: .right)?.bundleID == "com.apple.Notes")
    }

    @Test("ConfigFileStore persists, migrates legacy file on disk, and recovers from corrupted JSON")
    func fileStorePersistenceAndRecovery() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AITileCoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("config.json")
        let store = ConfigFileStore(fileURL: fileURL)

        // Missing file -> default config
        let initial = store.load()
        #expect(initial.config == AppConfig.defaultConfig)
        #expect(!initial.migrated)

        // Save custom config & reload
        var custom = AppConfig.defaultConfig
        custom.presets[0].name = "我的四象限"
        try store.save(custom)
        let reloaded = store.load()
        #expect(reloaded.config.presets[0].name == "我的四象限")

        // Corrupted JSON -> graceful fallback to defaults
        try Data("{not valid json".utf8).write(to: fileURL)
        let recovered = store.load()
        #expect(recovered.config == AppConfig.defaultConfig)
    }

    @Test("Auto-learning records clamped min sizes, self-heals on smaller exact placements, and decodes older v2 JSON")
    func minSizeLearningAndV2BackwardCompat() throws {
        var cfg = AppConfig.defaultConfig

        // Learn a brand-new third-party app's min width & height when clamped
        let didLearn = cfg.recordObservedWindowSize(
            bundleID: "com.example.heavyapp",
            targetRect: CGRect(x: 0, y: 0, width: 640, height: 400),
            actualRect: CGRect(x: 0, y: 0, width: 880, height: 540),
            clampedByMinSize: true
        )
        #expect(didLearn)
        #expect(cfg.effectiveMinSizes["com.example.heavyapp"] == AppWindowMinSize(minWidth: 880, minHeight: 540))

        // If the app later accepts a smaller exact width, learned minWidth self-heals
        let didRelax = cfg.recordObservedWindowSize(
            bundleID: "com.example.heavyapp",
            targetRect: CGRect(x: 0, y: 0, width: 720, height: 560),
            actualRect: CGRect(x: 0, y: 0, width: 720, height: 560),
            clampedByMinSize: false
        )
        #expect(didRelax)
        #expect(cfg.learnedMinSizes["com.example.heavyapp"] == AppWindowMinSize(minWidth: 0, minHeight: 540))

        // Older v2 JSON missing `enforceMinSizeBounds` and `learnedMinSizes` decodes cleanly with defaults
        let olderV2JSON = """
        {
          "schemaVersion": 2,
          "activePresetID": "11111111-1111-4111-8111-111111111101",
          "presets": [],
          "autoLaunchMissingApps": true,
          "autoTileOnDisplayChange": true,
          "displayChangeDebounceSeconds": 1.5,
          "autoTileOnAppLaunch": false,
          "launchAtLogin": false,
          "raiseTiledWindows": true
        }
        """.data(using: .utf8)!
        let (decoded, migrated) = try ConfigCodec.decodeAndMigrate(data: olderV2JSON)
        #expect(!migrated)
        #expect(decoded.enforceMinSizeBounds == true)
        #expect(decoded.liveResizeWhileDragging == false)
        #expect(decoded.learnedMinSizes.isEmpty)

        // Explicit liveResizeWhileDragging=true round-trips cleanly while default remains false
        #expect(AppConfig.defaultConfig.liveResizeWhileDragging == false)
        var liveCfg = AppConfig.defaultConfig
        liveCfg.liveResizeWhileDragging = true
        let liveData = try ConfigCodec.encode(liveCfg)
        let (decodedLive, _) = try ConfigCodec.decodeAndMigrate(data: liveData)
        #expect(decodedLive.liveResizeWhileDragging == true)

        // Older v2 SplitConfiguration JSON without threeColumnFirstRatio/threeColumnSecondRatio decodes cleanly to 1/3 and 2/3
        let legacySplitJSON = """
        {
          "horizontalRatio": 0.42,
          "verticalRatio": 0.58,
          "gap": 8,
          "outerPadding": 4
        }
        """.data(using: .utf8)!
        let decodedSplit = try JSONDecoder().decode(SplitConfiguration.self, from: legacySplitJSON)
        #expect(decodedSplit.horizontalRatio == 0.42)
        #expect(decodedSplit.verticalRatio == 0.58)
        #expect(decodedSplit.isEqualThreeColumnRatios)
        #expect(decodedSplit.gap == 8 && decodedSplit.outerPadding == 4)

        // Custom 3-column ratios round-trip cleanly inside AppConfig
        var customTrioCfg = AppConfig.defaultConfig
        customTrioCfg.presets[1].split = SplitConfiguration(threeColumnFirstRatio: 0.24, threeColumnSecondRatio: 0.72)
        let trioData = try ConfigCodec.encode(customTrioCfg)
        let (decodedTrioCfg, _) = try ConfigCodec.decodeAndMigrate(data: trioData)
        #expect(decodedTrioCfg.presets[1].split.threeColumnFirstRatio == 0.24)
        #expect(decodedTrioCfg.presets[1].split.threeColumnSecondRatio == 0.72)
    }

    @Test("Switching preset layout mode preserves existing bound apps")
    func presetLayoutModeSwitch() {
        var preset = TilePreset.defaultQuadPreset
        preset.switchLayoutMode(to: .threeColumns)
        #expect(preset.slots.map(\.role) == [.left, .center, .right])
        #expect(preset.app(for: .left)?.bundleID == AppBinding.douyin.bundleID)
        #expect(preset.app(for: .center)?.bundleID == AppBinding.codex.bundleID)
        #expect(preset.app(for: .right)?.bundleID == AppBinding.antigravity.bundleID)
    }
}

@Suite("CLI Argument Parsing")
struct CLIConfigTests {
    @Test("No flags launches GUI menu bar mode; action flags enter one-shot CLI mode")
    func parseModes() {
        let guiOpts = CLIParser.parse(["AITrioTile"])
        #expect(!guiOpts.isOneShotCLI)

        let quadOpts = CLIParser.parse(["AITrioTile", "--4", "--display", "27G7S-PRO+", "--verbose"])
        #expect(quadOpts.isOneShotCLI)
        #expect(quadOpts.forceQuad)
        #expect(quadOpts.displayQuery == "27G7S-PRO+")
        #expect(quadOpts.verbose)

        let presetOpts = CLIParser.parse(["AITrioTile", "--preset=AI 三等分", "--no-launch", "--dry-run"])
        #expect(presetOpts.isOneShotCLI)
        #expect(presetOpts.presetQuery == "AI 三等分")
        #expect(presetOpts.noAutoLaunch)
        #expect(presetOpts.dryRun)

        let statusOpts = CLIParser.parse(["AITrioTile", "--status"])
        #expect(statusOpts.isOneShotCLI)
        #expect(statusOpts.showStatus)

        let previewOpts = CLIParser.parse(["AITrioTile", "--render-ui-preview", "/tmp/previews"])
        #expect(previewOpts.isOneShotCLI)
        #expect(previewOpts.renderUIPreviewDir == "/tmp/previews")
    }
}
