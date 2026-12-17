import AITileCore
import AppKit
import SwiftUI

/// Lightweight drag-preview store shared strictly between `QuadCanvasView`, split ratio readouts,
/// and fine-tune sliders. Parent views (`MenuBarPopoverView`, `SettingsWindowView`) hold this as a
/// non-observed `let` reference so 160Hz drag updates never rebuild the surrounding view hierarchy.
@MainActor
final class SplitDraftStore: ObservableObject {
    @Published var draftSplit: SplitConfiguration?

    func update(_ split: SplitConfiguration) {
        if draftSplit != split {
            draftSplit = split
        }
    }

    func clear() {
        if draftSplit != nil {
            draftSplit = nil
        }
    }
}

private enum CanvasDragAxis: Equatable {
    case vertical
    case horizontal
    case crosshair
    case columnDivider(Int)
}

@MainActor
private final class QuadCanvasDragState: ObservableObject {
    @Published var activeAxis: CanvasDragAxis?
    private var cursorPushed = false

    var isDraggingVertical: Bool { activeAxis == .vertical }
    var isDraggingHorizontal: Bool { activeAxis == .horizontal }
    var isDraggingCrosshair: Bool { activeAxis == .crosshair }

    func isDraggingColumnDivider(_ index: Int) -> Bool {
        activeAxis == .columnDivider(index)
    }

    func beginDrag(_ axis: CanvasDragAxis) {
        guard activeAxis != axis else { return }
        if cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
        activeAxis = axis
        let cursor: NSCursor
        switch axis {
        case .vertical, .columnDivider: cursor = .resizeLeftRight
        case .horizontal: cursor = .resizeUpDown
        case .crosshair: cursor = .closedHand
        }
        cursor.push()
        cursorPushed = true
    }

    func endDrag() {
        if cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
        if activeAxis != nil {
            activeAxis = nil
        }
    }

    func applyHoverCursor(_ cursor: NSCursor, inside: Bool) {
        guard activeAxis == nil else { return }
        if inside {
            cursor.set()
        } else {
            NSCursor.arrow.set()
        }
    }
}

@MainActor
private final class QuadSlotHoverState: ObservableObject {
    @Published var isHovered = false
}

/// Isolated quadrant card view so hovering a card redraws only that single card instead of
/// rebuilding the entire canvas or parent popover.
private struct QuadSlotCardView: View {
    let role: SlotRole
    let app: AppBinding?
    let isRunning: Bool
    let isCompact: Bool
    let isSelected: Bool
    let pixelRect: CGRect
    let cardSize: CGSize
    var onTap: ((SlotRole) -> Void)?

    @StateObject private var hoverState = QuadSlotHoverState()

    private var badgeAlignment: Alignment {
        switch role {
        case .topRight, .bottomRight:
            return .topTrailing
        case .topLeft, .bottomLeft, .left, .center, .right:
            return .topLeading
        }
    }

    var body: some View {
        let isHovered = hoverState.isHovered && onTap != nil
        let showBadge = cardSize.width >= 76 && cardSize.height >= 54
        let showDimensions = cardSize.width >= 96 && cardSize.height >= 74 && pixelRect.width > 0
        let showStatusDot = cardSize.width >= 64
        let iconSize: CGFloat = {
            if cardSize.width < 68 || cardSize.height < 64 { return 18 }
            if cardSize.width < 104 || cardSize.height < 82 { return 22 }
            return isCompact ? 28 : 34
        }()
        let nameFontSize: CGFloat = {
            if cardSize.width < 72 { return 10 }
            if cardSize.width < 96 { return 10.5 }
            if cardSize.width < 116 || cardSize.height < 78 { return 11.5 }
            return isCompact ? 12 : 13
        }()

        Button {
            onTap?(role)
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(isSelected ? Color.accentColor.opacity(0.09) : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(
                                (isSelected || isHovered) ? Color.accentColor : Color(nsColor: .separatorColor).opacity(0.75),
                                lineWidth: isSelected ? 2 : (isHovered ? 1.5 : 1)
                            )
                    )

                VStack(spacing: cardSize.height < 76 ? 2 : 3) {
                    if let app {
                        Image(nsImage: InstalledAppsCatalog.icon(for: app))
                            .resizable()
                            .frame(width: iconSize, height: iconSize)

                        HStack(spacing: 4) {
                            if showStatusDot {
                                Circle()
                                    .fill(isRunning ? Color.green : Color.secondary.opacity(0.35))
                                    .frame(width: 6.5, height: 6.5)
                            }
                            Text(app.label)
                                .font(.system(size: nameFontSize, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .padding(.horizontal, showStatusDot ? 6 : 3)
                    } else {
                        Image(systemName: "plus.app")
                            .font(.system(size: isCompact ? 18 : 22))
                            .foregroundStyle(.secondary)
                        Text("未绑定")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }

                    if showDimensions {
                        Text(verbatim: "\(Int(pixelRect.width))×\(Int(pixelRect.height))")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.top, showBadge && cardSize.height >= 84 ? 6 : 2)
                .padding(.horizontal, 4)

                if showBadge {
                    Text(role.displayName)
                        .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Color.white : Color.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule()
                                .fill(isSelected ? Color.accentColor : Color(nsColor: .windowBackgroundColor).opacity(0.92))
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    isSelected ? Color.clear : Color(nsColor: .separatorColor).opacity(0.45),
                                    lineWidth: 0.5
                                )
                        )
                        .padding(5)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: badgeAlignment)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(onTap == nil)
        .onHover { inside in
            if hoverState.isHovered != inside {
                hoverState.isHovered = inside
            }
        }
        .help(app.map { "\(role.displayName)：\($0.label)（\($0.bundleID)）" } ?? "\(role.displayName)：点击选择应用")
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            app.map { "\(role.displayName)，\($0.label)，\(isRunning ? "运行中" : "未运行")" }
                ?? "\(role.displayName)，未绑定应用"
        )
    }
}

struct QuadCanvasView: View {
    let preset: TilePreset
    let displayRect: CGRect
    let runningBundleIDs: Set<String>
    let isCompact: Bool
    let canvasHeight: CGFloat
    let ratioBounds: GeometryEngine.QuadRatioBounds
    let threeColumnBounds: GeometryEngine.ThreeColumnRatioBounds
    let selectedSlot: SlotRole?
    let appliesLiveToWindows: Bool
    @ObservedObject var draftStore: SplitDraftStore
    var onLivePreviewSplit: ((SplitConfiguration) -> Void)?
    var onCommitSplit: (SplitConfiguration) -> Void
    var onResetSplit: () -> Void
    var onSlotTapped: ((SlotRole) -> Void)?

    @StateObject private var dragState = QuadCanvasDragState()

    init(
        preset: TilePreset,
        displayRect: CGRect,
        runningBundleIDs: Set<String>,
        isCompact: Bool,
        canvasHeight: CGFloat? = nil,
        ratioBounds: GeometryEngine.QuadRatioBounds = .unconstrained,
        threeColumnBounds: GeometryEngine.ThreeColumnRatioBounds = .unconstrained,
        selectedSlot: SlotRole? = nil,
        appliesLiveToWindows: Bool = true,
        draftStore: SplitDraftStore,
        onLivePreviewSplit: ((SplitConfiguration) -> Void)? = nil,
        onCommitSplit: @escaping (SplitConfiguration) -> Void,
        onResetSplit: @escaping () -> Void,
        onSlotTapped: ((SlotRole) -> Void)? = nil
    ) {
        self.preset = preset
        self.displayRect = displayRect
        self.runningBundleIDs = runningBundleIDs
        self.isCompact = isCompact
        self.canvasHeight = canvasHeight ?? (isCompact ? 208 : 264)
        self.ratioBounds = ratioBounds
        self.threeColumnBounds = threeColumnBounds
        self.selectedSlot = selectedSlot
        self.appliesLiveToWindows = appliesLiveToWindows
        self.draftStore = draftStore
        self.onLivePreviewSplit = onLivePreviewSplit
        self.onCommitSplit = onCommitSplit
        self.onResetSplit = onResetSplit
        self.onSlotTapped = onSlotTapped
    }

    private var effectiveSplit: SplitConfiguration {
        let base = draftStore.draftSplit ?? preset.split
        switch preset.layoutMode {
        case .quad2x2, .twoColumns:
            return ratioBounds.clamp(base)
        case .threeColumns:
            return threeColumnBounds.clamp(base)
        }
    }

    var body: some View {
        let effectiveDisplayRect = (displayRect.width > 0 && displayRect.height > 0)
            ? displayRect
            : CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let activeSplit = effectiveSplit
        let computedSlots = GeometryEngine.computeSlotRects(
            for: preset.layoutMode,
            split: activeSplit,
            in: effectiveDisplayRect
        )

        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .underPageBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.85), lineWidth: 1)
                )

            GeometryReader { geo in
                let w = max(geo.size.width, 1)
                let h = max(geo.size.height, 1)
                let scaleX = w / max(effectiveDisplayRect.width, 1)
                let scaleY = h / max(effectiveDisplayRect.height, 1)
                let scale = min(scaleX, scaleY)

                let basePad: CGFloat = isCompact ? 8 : 10
                let baseGap: CGFloat = isCompact ? 10 : 12
                let visualPad = min(max(basePad, CGFloat(activeSplit.outerPadding) * scale + basePad), min(w, h) * 0.14)
                let visualGap = min(max(baseGap, CGFloat(activeSplit.gap) * scale + baseGap), min(w, h) * 0.16)
                let innerRect = CGRect(
                    x: visualPad,
                    y: visualPad,
                    width: max(w - visualPad * 2, 20),
                    height: max(h - visualPad * 2, 20)
                )

                ZStack(alignment: .topLeading) {
                    switch preset.layoutMode {
                    case .quad2x2:
                        quadCanvasBody(
                            activeSplit: activeSplit,
                            innerRect: innerRect,
                            visualGap: visualGap,
                            computedSlots: computedSlots
                        )
                    case .threeColumns:
                        columnsCanvasBody(
                            roles: [.left, .center, .right],
                            activeSplit: activeSplit,
                            innerRect: innerRect,
                            visualGap: visualGap,
                            computedSlots: computedSlots
                        )
                    case .twoColumns:
                        columnsCanvasBody(
                            roles: [.left, .right],
                            activeSplit: activeSplit,
                            innerRect: innerRect,
                            visualGap: visualGap,
                            computedSlots: computedSlots
                        )
                    }
                }
                .frame(width: w, height: h, alignment: .topLeading)
                .coordinateSpace(name: "quadCanvas")
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: canvasHeight)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onDisappear {
            dragState.endDrag()
        }
    }

    // MARK: - 2x2 Interactive Cross-Split Canvas

    @ViewBuilder
    private func quadCanvasBody(
        activeSplit: SplitConfiguration,
        innerRect: CGRect,
        visualGap: CGFloat,
        computedSlots: [SlotRole: CGRect]
    ) -> some View {
        let availW = max(innerRect.width - visualGap, 10)
        let availH = max(innerRect.height - visualGap, 10)
        let leftW = availW * CGFloat(activeSplit.horizontalRatio)
        let rightW = max(availW - leftW, 0)
        let topH = availH * CGFloat(activeSplit.verticalRatio)
        let bottomH = max(availH - topH, 0)

        let splitCenterX = innerRect.minX + leftW + visualGap / 2
        let splitCenterY = innerRect.minY + topH + visualGap / 2

        let frames: [(SlotRole, CGRect)] = [
            (.topLeft, CGRect(x: innerRect.minX, y: innerRect.minY, width: leftW, height: topH)),
            (.topRight, CGRect(x: innerRect.minX + leftW + visualGap, y: innerRect.minY, width: rightW, height: topH)),
            (.bottomLeft, CGRect(x: innerRect.minX, y: innerRect.minY + topH + visualGap, width: leftW, height: bottomH)),
            (.bottomRight, CGRect(x: innerRect.minX + leftW + visualGap, y: innerRect.minY + topH + visualGap, width: rightW, height: bottomH)),
        ]

        // 4 quadrant tiles (positioned via .offset from topLeading so hit regions never expand to cover siblings)
        ForEach(frames, id: \.0) { role, frame in
            let app = preset.app(for: role)
            let isRunning = app.map { runningBundleIDs.contains($0.bundleID) } ?? false
            QuadSlotCardView(
                role: role,
                app: app,
                isRunning: isRunning,
                isCompact: isCompact,
                isSelected: selectedSlot == role,
                pixelRect: computedSlots[role] ?? .zero,
                cardSize: frame.size,
                onTap: onSlotTapped
            )
            .frame(width: frame.width, height: frame.height)
            .offset(x: frame.minX, y: frame.minY)
        }

        // Draggable vertical divider bar (gestures strictly bounded to the narrow gutter strip)
        let vActive = dragState.isDraggingVertical || dragState.isDraggingCrosshair
        let vHitW = max(visualGap + 4, 14)
        Rectangle()
            .fill(Color.clear)
            .overlay(
                Capsule()
                    .fill(vActive ? Color.accentColor : Color(nsColor: .tertiaryLabelColor).opacity(0.65))
                    .frame(width: vActive ? 3 : 2)
                    .padding(.vertical, 6)
            )
            .frame(width: vHitW, height: innerRect.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("quadCanvas"))
                    .onChanged { value in
                        dragState.beginDrag(.vertical)
                        let raw = Double((value.location.x - innerRect.minX - visualGap / 2) / max(availW, 1))
                        let snapped = GeometryEngine.snapSplitRatio(
                            raw,
                            minBound: ratioBounds.minHorizontalRatio,
                            maxBound: ratioBounds.maxHorizontalRatio
                        )
                        var updated = activeSplit
                        updated.horizontalRatio = snapped
                        handleDraftDragUpdate(updated, current: activeSplit)
                    }
                    .onEnded { _ in
                        finishDraftDrag()
                    }
            )
            .onHover { inside in
                dragState.applyHoverCursor(.resizeLeftRight, inside: inside)
            }
            .offset(x: splitCenterX - vHitW / 2, y: innerRect.minY)

        // Draggable horizontal divider bar (gestures strictly bounded to the narrow gutter strip)
        let hActive = dragState.isDraggingHorizontal || dragState.isDraggingCrosshair
        let hHitH = max(visualGap + 4, 14)
        Rectangle()
            .fill(Color.clear)
            .overlay(
                Capsule()
                    .fill(hActive ? Color.accentColor : Color(nsColor: .tertiaryLabelColor).opacity(0.65))
                    .frame(height: hActive ? 3 : 2)
                    .padding(.horizontal, 6)
            )
            .frame(width: innerRect.width, height: hHitH)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("quadCanvas"))
                    .onChanged { value in
                        dragState.beginDrag(.horizontal)
                        let raw = Double((value.location.y - innerRect.minY - visualGap / 2) / max(availH, 1))
                        let snapped = GeometryEngine.snapSplitRatio(
                            raw,
                            minBound: ratioBounds.minVerticalRatio,
                            maxBound: ratioBounds.maxVerticalRatio
                        )
                        var updated = activeSplit
                        updated.verticalRatio = snapped
                        handleDraftDragUpdate(updated, current: activeSplit)
                    }
                    .onEnded { _ in
                        finishDraftDrag()
                    }
            )
            .onHover { inside in
                dragState.applyHoverCursor(.resizeUpDown, inside: inside)
            }
            .offset(x: innerRect.minX, y: splitCenterY - hHitH / 2)

        // Center 2D crosshair handle (gestures strictly bounded to the center circle, never stealing quadrant clicks)
        let handleDiameter: CGFloat = isCompact ? 22 : 26
        let handleHitSize: CGFloat = handleDiameter + 4
        ZStack {
            Circle()
                .fill(dragState.isDraggingCrosshair ? Color.accentColor : Color(nsColor: .windowBackgroundColor))
                .frame(width: handleDiameter, height: handleDiameter)
                .shadow(color: .black.opacity(0.20), radius: 3.5, y: 1)
                .overlay(
                    Circle()
                        .strokeBorder(
                            dragState.isDraggingCrosshair ? Color.white.opacity(0.85) : Color.accentColor.opacity(0.85),
                            lineWidth: 1.5
                        )
                )

            Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                .font(.system(size: isCompact ? 9.5 : 11, weight: .bold))
                .foregroundStyle(dragState.isDraggingCrosshair ? Color.white : Color.accentColor)
        }
        .frame(width: handleHitSize, height: handleHitSize)
        .contentShape(Circle())
        .help("拖拽十字中心可同时调整左右与上下比例，双击重置为 50%×50%")
        .accessibilityLabel("十字比例调节手柄")
        .onTapGesture(count: 2) {
            draftStore.clear()
            onResetSplit()
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named("quadCanvas"))
                .onChanged { value in
                    dragState.beginDrag(.crosshair)
                    let rawX = Double((value.location.x - innerRect.minX - visualGap / 2) / max(availW, 1))
                    let rawY = Double((value.location.y - innerRect.minY - visualGap / 2) / max(availH, 1))
                    var updated = activeSplit
                    updated.horizontalRatio = GeometryEngine.snapSplitRatio(
                        rawX,
                        minBound: ratioBounds.minHorizontalRatio,
                        maxBound: ratioBounds.maxHorizontalRatio
                    )
                    updated.verticalRatio = GeometryEngine.snapSplitRatio(
                        rawY,
                        minBound: ratioBounds.minVerticalRatio,
                        maxBound: ratioBounds.maxVerticalRatio
                    )
                    handleDraftDragUpdate(updated, current: activeSplit)
                }
                .onEnded { _ in
                    finishDraftDrag()
                }
        )
        .onHover { inside in
            dragState.applyHoverCursor(.openHand, inside: inside)
        }
        .offset(x: splitCenterX - handleHitSize / 2, y: splitCenterY - handleHitSize / 2)
    }

    private func handleDraftDragUpdate(_ updated: SplitConfiguration, current: SplitConfiguration) {
        guard updated != current else { return }
        draftStore.update(updated)
        onLivePreviewSplit?(updated)
    }

    private func finishDraftDrag() {
        let finalSplit = draftStore.draftSplit
        dragState.endDrag()
        if let finalSplit {
            onCommitSplit(finalSplit)
            draftStore.clear()
        }
    }

    // MARK: - 3-Column / 2-Column Interactive Split Canvas

    @ViewBuilder
    private func columnsCanvasBody(
        roles: [SlotRole],
        activeSplit: SplitConfiguration,
        innerRect: CGRect,
        visualGap: CGFloat,
        computedSlots: [SlotRole: CGRect]
    ) -> some View {
        if roles.count == 2 {
            let availW = max(innerRect.width - visualGap, 10)
            let leftW = availW * CGFloat(activeSplit.horizontalRatio)
            let rightW = max(availW - leftW, 0)
            let dividerCenterX = innerRect.minX + leftW + visualGap / 2

            let frames: [(SlotRole, CGRect)] = [
                (.left, CGRect(x: innerRect.minX, y: innerRect.minY, width: leftW, height: innerRect.height)),
                (.right, CGRect(x: innerRect.minX + leftW + visualGap, y: innerRect.minY, width: rightW, height: innerRect.height)),
            ]

            ForEach(frames, id: \.0) { role, frame in
                let app = preset.app(for: role)
                let isRunning = app.map { runningBundleIDs.contains($0.bundleID) } ?? false
                QuadSlotCardView(
                    role: role,
                    app: app,
                    isRunning: isRunning,
                    isCompact: isCompact,
                    isSelected: selectedSlot == role,
                    pixelRect: computedSlots[role] ?? .zero,
                    cardSize: frame.size,
                    onTap: onSlotTapped
                )
                .frame(width: frame.width, height: frame.height)
                .offset(x: frame.minX, y: frame.minY)
            }

            columnDividerControl(
                index: 0,
                centerX: dividerCenterX,
                innerRect: innerRect,
                visualGap: visualGap,
                helpText: "拖拽可调整左右列宽，双击重置为 50%:50%",
                accessibilityLabel: "两列宽度调节分割线"
            ) { locationX in
                let current = effectiveSplit
                let raw = Double((locationX - innerRect.minX - visualGap / 2) / max(availW, 1))
                let snapped = GeometryEngine.snapSplitRatio(
                    raw,
                    minBound: ratioBounds.minHorizontalRatio,
                    maxBound: ratioBounds.maxHorizontalRatio,
                    detentTarget: 0.5
                )
                var updated = current
                updated.horizontalRatio = snapped
                handleDraftDragUpdate(updated, current: current)
            }
        } else if roles.count == 3 {
            let availW = max(innerRect.width - visualGap * 2, 15)
            let leftW = availW * CGFloat(activeSplit.threeColumnFirstRatio)
            let secondEdge = availW * CGFloat(activeSplit.threeColumnSecondRatio)
            let centerW = max(secondEdge - leftW, 0)
            let rightW = max(availW - leftW - centerW, 0)

            let div0CenterX = innerRect.minX + leftW + visualGap / 2
            let div1CenterX = innerRect.minX + leftW + visualGap + centerW + visualGap / 2

            let frames: [(SlotRole, CGRect)] = [
                (.left, CGRect(x: innerRect.minX, y: innerRect.minY, width: leftW, height: innerRect.height)),
                (.center, CGRect(x: innerRect.minX + leftW + visualGap, y: innerRect.minY, width: centerW, height: innerRect.height)),
                (.right, CGRect(x: innerRect.minX + leftW + visualGap + centerW + visualGap, y: innerRect.minY, width: rightW, height: innerRect.height)),
            ]

            ForEach(frames, id: \.0) { role, frame in
                let app = preset.app(for: role)
                let isRunning = app.map { runningBundleIDs.contains($0.bundleID) } ?? false
                QuadSlotCardView(
                    role: role,
                    app: app,
                    isRunning: isRunning,
                    isCompact: isCompact,
                    isSelected: selectedSlot == role,
                    pixelRect: computedSlots[role] ?? .zero,
                    cardSize: frame.size,
                    onTap: onSlotTapped
                )
                .frame(width: frame.width, height: frame.height)
                .offset(x: frame.minX, y: frame.minY)
            }

            columnDividerControl(
                index: 0,
                centerX: div0CenterX,
                innerRect: innerRect,
                visualGap: visualGap,
                helpText: "拖拽可调整左列与中列宽度，双击重置为三列等宽",
                accessibilityLabel: "左列与中列宽度调节分割线"
            ) { locationX in
                let current = effectiveSplit
                let raw = Double((locationX - innerRect.minX - visualGap / 2) / max(availW, 1))
                let fRange = threeColumnBounds.firstRange
                let snapped = GeometryEngine.snapSplitRatio(
                    raw,
                    minBound: fRange.lowerBound,
                    maxBound: fRange.upperBound,
                    detentTarget: SplitConfiguration.defaultThreeColumnFirstRatio
                )
                let updated = threeColumnBounds.applyingFirst(snapped, to: current)
                handleDraftDragUpdate(updated, current: current)
            }

            columnDividerControl(
                index: 1,
                centerX: div1CenterX,
                innerRect: innerRect,
                visualGap: visualGap,
                helpText: "拖拽可调整中列与右列宽度，双击重置为三列等宽",
                accessibilityLabel: "中列与右列宽度调节分割线"
            ) { locationX in
                let current = effectiveSplit
                let raw = Double((locationX - innerRect.minX - visualGap * 1.5) / max(availW, 1))
                let sRange = threeColumnBounds.secondRange
                let snapped = GeometryEngine.snapSplitRatio(
                    raw,
                    minBound: sRange.lowerBound,
                    maxBound: sRange.upperBound,
                    detentTarget: SplitConfiguration.defaultThreeColumnSecondRatio
                )
                let updated = threeColumnBounds.applyingSecond(snapped, to: current)
                handleDraftDragUpdate(updated, current: current)
            }
        }
    }

    @ViewBuilder
    private func columnDividerControl(
        index: Int,
        centerX: CGFloat,
        innerRect: CGRect,
        visualGap: CGFloat,
        helpText: String,
        accessibilityLabel: String,
        onDragX: @escaping (CGFloat) -> Void
    ) -> some View {
        let isActive = dragState.isDraggingColumnDivider(index)
        let hitW = max(visualGap + 4, 14)
        let handleDiameter: CGFloat = isCompact ? 20 : 24
        let handleHitSize: CGFloat = handleDiameter + 4
        let centerY = innerRect.midY

        let dragGesture = DragGesture(minimumDistance: 1, coordinateSpace: .named("quadCanvas"))
            .onChanged { value in
                dragState.beginDrag(.columnDivider(index))
                onDragX(value.location.x)
            }
            .onEnded { _ in
                finishDraftDrag()
            }

        // Full-height narrow gutter drag strip
        Rectangle()
            .fill(Color.clear)
            .overlay(
                Capsule()
                    .fill(isActive ? Color.accentColor : Color(nsColor: .tertiaryLabelColor).opacity(0.65))
                    .frame(width: isActive ? 3 : 2)
                    .padding(.vertical, 6)
            )
            .frame(width: hitW, height: innerRect.height)
            .contentShape(Rectangle())
            .help(helpText)
            .onTapGesture(count: 2) {
                draftStore.clear()
                onResetSplit()
            }
            .gesture(dragGesture)
            .onHover { inside in
                dragState.applyHoverCursor(.resizeLeftRight, inside: inside)
            }
            .offset(x: centerX - hitW / 2, y: innerRect.minY)

        // Centered circular drag knob matching quad2x2 handle visual language
        ZStack {
            Circle()
                .fill(isActive ? Color.accentColor : Color(nsColor: .windowBackgroundColor))
                .frame(width: handleDiameter, height: handleDiameter)
                .shadow(color: .black.opacity(0.20), radius: 3.5, y: 1)
                .overlay(
                    Circle()
                        .strokeBorder(
                            isActive ? Color.white.opacity(0.85) : Color.accentColor.opacity(0.85),
                            lineWidth: 1.5
                        )
                )

            Image(systemName: "arrow.left.and.right")
                .font(.system(size: isCompact ? 8.5 : 10, weight: .bold))
                .foregroundStyle(isActive ? Color.white : Color.accentColor)
        }
        .frame(width: handleHitSize, height: handleHitSize)
        .contentShape(Circle())
        .help(helpText)
        .accessibilityLabel(accessibilityLabel)
        .onTapGesture(count: 2) {
            draftStore.clear()
            onResetSplit()
        }
        .gesture(dragGesture)
        .onHover { inside in
            dragState.applyHoverCursor(.resizeLeftRight, inside: inside)
        }
        .offset(x: centerX - handleHitSize / 2, y: centerY - handleHitSize / 2)
    }
}
