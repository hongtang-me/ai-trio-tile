import AITileCore
import AppKit
import SwiftUI

@MainActor
private final class QuadCanvasDragState: ObservableObject {
    @Published var isDraggingVertical = false
    @Published var isDraggingHorizontal = false
    @Published var isDraggingCrosshair = false
    @Published var hoveredSlot: SlotRole?

    var isDragging: Bool {
        isDraggingVertical || isDraggingHorizontal || isDraggingCrosshair
    }
}

struct QuadCanvasView: View {
    let preset: TilePreset
    let displayRect: CGRect
    let runningBundleIDs: Set<String>
    let isCompact: Bool
    let canvasHeight: CGFloat
    var onSplitChanged: (SplitConfiguration) -> Void
    var onResetSplit: () -> Void
    var onSlotTapped: ((SlotRole) -> Void)?

    @StateObject private var dragState = QuadCanvasDragState()

    init(
        preset: TilePreset,
        displayRect: CGRect,
        runningBundleIDs: Set<String>,
        isCompact: Bool,
        canvasHeight: CGFloat? = nil,
        onSplitChanged: @escaping (SplitConfiguration) -> Void,
        onResetSplit: @escaping () -> Void,
        onSlotTapped: ((SlotRole) -> Void)? = nil
    ) {
        self.preset = preset
        self.displayRect = displayRect
        self.runningBundleIDs = runningBundleIDs
        self.isCompact = isCompact
        self.canvasHeight = canvasHeight ?? (isCompact ? 208 : 264)
        self.onSplitChanged = onSplitChanged
        self.onResetSplit = onResetSplit
        self.onSlotTapped = onSlotTapped
    }

    private var isDragging: Bool {
        dragState.isDragging
    }

    var body: some View {
        let effectiveDisplayRect = (displayRect.width > 0 && displayRect.height > 0)
            ? displayRect
            : CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let computedSlots = GeometryEngine.computeSlotRects(
            for: preset.layoutMode,
            split: preset.split,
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
                let baseGap: CGFloat = preset.layoutMode == .quad2x2
                    ? (isCompact ? 10 : 12)
                    : (isCompact ? 8 : 10)
                let visualPad = min(max(basePad, CGFloat(preset.split.outerPadding) * scale + basePad), min(w, h) * 0.14)
                let visualGap = min(max(baseGap, CGFloat(preset.split.gap) * scale + baseGap), min(w, h) * 0.16)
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
                            innerRect: innerRect,
                            visualGap: visualGap,
                            computedSlots: computedSlots
                        )
                    case .threeColumns:
                        columnsCanvasBody(
                            roles: [.left, .center, .right],
                            innerRect: innerRect,
                            visualGap: visualGap,
                            computedSlots: computedSlots
                        )
                    case .twoColumns:
                        columnsCanvasBody(
                            roles: [.left, .right],
                            innerRect: innerRect,
                            visualGap: visualGap,
                            computedSlots: computedSlots
                        )
                    }

                    // Live floating ratio pill while dragging the cross split
                    if isDragging && preset.layoutMode == .quad2x2 {
                        let leftPct = Int(round(preset.split.horizontalRatio * 100))
                        let topPct = Int(round(preset.split.verticalRatio * 100))
                        Text("左右 \(leftPct)%:\(100 - leftPct)%  ·  上下 \(topPct)%:\(100 - topPct)%")
                            .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.ultraThickMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1))
                            .shadow(color: .black.opacity(0.16), radius: 6, y: 2)
                            .position(x: w / 2, y: 20)
                            .allowsHitTesting(false)
                    }
                }
                .coordinateSpace(name: "quadCanvas")
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: canvasHeight)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - 2x2 Interactive Cross-Split Canvas

    @ViewBuilder
    private func quadCanvasBody(
        innerRect: CGRect,
        visualGap: CGFloat,
        computedSlots: [SlotRole: CGRect]
    ) -> some View {
        let availW = max(innerRect.width - visualGap, 10)
        let availH = max(innerRect.height - visualGap, 10)
        let leftW = availW * CGFloat(preset.split.horizontalRatio)
        let rightW = max(availW - leftW, 0)
        let topH = availH * CGFloat(preset.split.verticalRatio)
        let bottomH = max(availH - topH, 0)

        let splitCenterX = innerRect.minX + leftW + visualGap / 2
        let splitCenterY = innerRect.minY + topH + visualGap / 2

        let frames: [(SlotRole, CGRect)] = [
            (.topLeft, CGRect(x: innerRect.minX, y: innerRect.minY, width: leftW, height: topH)),
            (.topRight, CGRect(x: innerRect.minX + leftW + visualGap, y: innerRect.minY, width: rightW, height: topH)),
            (.bottomLeft, CGRect(x: innerRect.minX, y: innerRect.minY + topH + visualGap, width: leftW, height: bottomH)),
            (.bottomRight, CGRect(x: innerRect.minX + leftW + visualGap, y: innerRect.minY + topH + visualGap, width: rightW, height: bottomH)),
        ]

        // 4 quadrant tiles
        ForEach(frames, id: \.0) { role, frame in
            slotCard(
                role: role,
                pixelRect: computedSlots[role] ?? .zero,
                cardSize: frame.size
            )
            .frame(width: frame.width, height: frame.height)
            .position(x: frame.midX, y: frame.midY)
        }

        // Draggable vertical divider bar
        let vActive = dragState.isDraggingVertical || dragState.isDraggingCrosshair
        Rectangle()
            .fill(Color.clear)
            .contentShape(Rectangle())
            .overlay(
                Capsule()
                    .fill(vActive ? Color.accentColor : Color(nsColor: .tertiaryLabelColor).opacity(0.65))
                    .frame(width: vActive ? 3 : 2)
                    .padding(.vertical, 6)
            )
            .frame(width: max(visualGap + 6, 16), height: innerRect.height)
            .position(x: splitCenterX, y: innerRect.midY)
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("quadCanvas"))
                    .onChanged { value in
                        dragState.isDraggingVertical = true
                        let raw = Double((value.location.x - innerRect.minX) / max(innerRect.width, 1))
                        let snapped = snapRatio(raw)
                        var updated = preset.split
                        updated.horizontalRatio = snapped
                        onSplitChanged(updated)
                    }
                    .onEnded { _ in
                        dragState.isDraggingVertical = false
                    }
            )
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
            }

        // Draggable horizontal divider bar
        let hActive = dragState.isDraggingHorizontal || dragState.isDraggingCrosshair
        Rectangle()
            .fill(Color.clear)
            .contentShape(Rectangle())
            .overlay(
                Capsule()
                    .fill(hActive ? Color.accentColor : Color(nsColor: .tertiaryLabelColor).opacity(0.65))
                    .frame(height: hActive ? 3 : 2)
                    .padding(.horizontal, 6)
            )
            .frame(width: innerRect.width, height: max(visualGap + 6, 16))
            .position(x: innerRect.midX, y: splitCenterY)
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("quadCanvas"))
                    .onChanged { value in
                        dragState.isDraggingHorizontal = true
                        let raw = Double((value.location.y - innerRect.minY) / max(innerRect.height, 1))
                        let snapped = snapRatio(raw)
                        var updated = preset.split
                        updated.verticalRatio = snapped
                        onSplitChanged(updated)
                    }
                    .onEnded { _ in
                        dragState.isDraggingHorizontal = false
                    }
            )
            .onHover { inside in
                if inside { NSCursor.resizeUpDown.set() } else { NSCursor.arrow.set() }
            }

        // Center 2D crosshair handle (drag both axes, double-click resets 50%x50%)
        let handleDiameter: CGFloat = isCompact ? 22 : 26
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
        .frame(width: handleDiameter + 4, height: handleDiameter + 4)
        .contentShape(Circle())
        .position(x: splitCenterX, y: splitCenterY)
        .help("拖拽十字中心可同时调整左右与上下比例，双击重置为 50%×50%")
        .accessibilityLabel("十字比例调节手柄")
        .onTapGesture(count: 2) {
            onResetSplit()
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named("quadCanvas"))
                .onChanged { value in
                    dragState.isDraggingCrosshair = true
                    let rawX = Double((value.location.x - innerRect.minX) / max(innerRect.width, 1))
                    let rawY = Double((value.location.y - innerRect.minY) / max(innerRect.height, 1))
                    var updated = preset.split
                    updated.horizontalRatio = snapRatio(rawX)
                    updated.verticalRatio = snapRatio(rawY)
                    onSplitChanged(updated)
                }
                .onEnded { _ in
                    dragState.isDraggingCrosshair = false
                }
        )
        .onHover { inside in
            if inside { NSCursor.openHand.set() } else { NSCursor.arrow.set() }
        }
    }

    // MARK: - 3-Column / 2-Column Preview Canvas

    @ViewBuilder
    private func columnsCanvasBody(
        roles: [SlotRole],
        innerRect: CGRect,
        visualGap: CGFloat,
        computedSlots: [SlotRole: CGRect]
    ) -> some View {
        let count = CGFloat(max(roles.count, 1))
        let totalGap = visualGap * CGFloat(max(roles.count - 1, 0))
        let colW = max((innerRect.width - totalGap) / count, 10)

        ForEach(Array(roles.enumerated()), id: \.element) { idx, role in
            let x = innerRect.minX + CGFloat(idx) * (colW + visualGap)
            let frame = CGRect(x: x, y: innerRect.minY, width: colW, height: innerRect.height)
            slotCard(
                role: role,
                pixelRect: computedSlots[role] ?? .zero,
                cardSize: frame.size
            )
            .frame(width: frame.width, height: frame.height)
            .position(x: frame.midX, y: frame.midY)
        }
    }

    // MARK: - Individual Slot Card

    private func badgeAlignment(for role: SlotRole) -> Alignment {
        switch role {
        case .topRight, .bottomRight:
            return .topTrailing
        case .topLeft, .bottomLeft, .left, .center, .right:
            return .topLeading
        }
    }

    @ViewBuilder
    private func slotCard(role: SlotRole, pixelRect: CGRect, cardSize: CGSize) -> some View {
        let app = preset.app(for: role)
        let isRunning = app.map { runningBundleIDs.contains($0.bundleID) } ?? false
        let isHovered = dragState.hoveredSlot == role && onSlotTapped != nil

        let showBadge = cardSize.width >= 76 && cardSize.height >= 54
        let showDimensions = cardSize.width >= 96 && cardSize.height >= 82 && pixelRect.width > 0
        let iconSize: CGFloat = {
            if cardSize.height < 64 { return 18 }
            if cardSize.width < 100 || cardSize.height < 80 { return 22 }
            return isCompact ? 28 : 34
        }()
        let nameFontSize: CGFloat = {
            if cardSize.width < 96 { return 10.5 }
            return isCompact ? 12 : 13
        }()

        Button {
            onSlotTapped?(role)
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .shadow(color: Color.black.opacity(0.08), radius: 2, x: 0, y: 1)
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(
                                isHovered ? Color.accentColor : Color(nsColor: .separatorColor).opacity(0.75),
                                lineWidth: isHovered ? 1.5 : 1
                            )
                    )

                VStack(spacing: cardSize.height < 68 ? 2 : 3) {
                    if let app {
                        Image(nsImage: InstalledAppsCatalog.icon(for: app))
                            .resizable()
                            .interpolation(.high)
                            .frame(width: iconSize, height: iconSize)

                        HStack(spacing: 4) {
                            Circle()
                                .fill(isRunning ? Color.green : Color.secondary.opacity(0.35))
                                .frame(width: 6.5, height: 6.5)
                            Text(app.label)
                                .font(.system(size: nameFontSize, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .padding(.horizontal, 6)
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
                .padding(.top, showBadge && cardSize.height >= 78 ? 6 : 2)
                .padding(.horizontal, 4)

                // Outer-corner slot badge (placed away from the center crosshair handle)
                if showBadge {
                    Text(role.displayName)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule()
                                .fill(Color(nsColor: .windowBackgroundColor).opacity(0.92))
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.5)
                        )
                        .padding(6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: badgeAlignment(for: role))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(onSlotTapped == nil)
        .onHover { inside in
            dragState.hoveredSlot = inside ? role : (dragState.hoveredSlot == role ? nil : dragState.hoveredSlot)
        }
        .help(app.map { "\(role.displayName)：\($0.label)（\($0.bundleID)）" } ?? "\(role.displayName)：点击选择应用")
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            app.map { "\(role.displayName)，\($0.label)，\(isRunning ? "运行中" : "未运行")" }
                ?? "\(role.displayName)，未绑定应用"
        )
    }

    private func snapRatio(_ raw: Double) -> Double {
        let clamped = SplitConfiguration.clampRatio(raw)
        // Magnetic detent at 50% for effortless balanced alignment
        if abs(clamped - 0.5) < 0.015 {
            return 0.5
        }
        return (clamped * 100).rounded() / 100.0
    }
}
