import AITileCore
import AppKit
import SwiftUI

@MainActor
private final class MenuBarPopoverUIState: ObservableObject {
    @Published var showFineTune: Bool
    @Published var showResultDetails: Bool
    @Published var editingSlot: SlotRole?
    @Published var appSearchText: String = ""
    @Published var runningApps: [RunningAppItem] = []
    @Published var isLoadingRunningApps: Bool = false

    // Non-@Published shared draft store so 160Hz canvas/slider drags never trigger MenuBarPopoverView.body rebuilds
    let draftStore = SplitDraftStore()
    var runningAppsGeneration: Int = 0

    init(
        showFineTune: Bool = false,
        showResultDetails: Bool = false,
        editingSlot: SlotRole? = nil
    ) {
        self.showFineTune = showFineTune
        self.showResultDetails = showResultDetails
        self.editingSlot = editingSlot
    }
}

@MainActor
private final class RowHoverState: ObservableObject {
    @Published var isHovered = false
}

@MainActor
private final class SliderEditTracker: ObservableObject {
    var isEditing = false
}

/// Leaf view for a single recommended slot app row so hover redraws ONLY the hovered row.
/// Stores `presetID` and `targetRole` as value properties so SwiftUI structural diffing never
/// retains a stale `onSelect` closure when the user switches editing from one slot to another.
private struct RecommendedSlotAppRowView: View {
    let presetID: UUID
    let targetRole: SlotRole
    let item: SlotRecommendationItem
    let otherRole: SlotRole?
    var onSelect: (UUID, SlotRole) -> Void

    @StateObject private var hoverState = RowHoverState()

    var body: some View {
        Button {
            onSelect(presetID, targetRole)
        } label: {
            HStack(spacing: 8) {
                Image(nsImage: InstalledAppsCatalog.icon(for: item.binding))
                    .resizable()
                    .frame(width: 20, height: 20)

                HStack(spacing: 4) {
                    Text(item.binding.label)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if item.isRunning {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 5.5, height: 5.5)
                    }
                }

                Spacer(minLength: 6)

                if let otherRole {
                    Text("在\(otherRole.displayName) · 互换")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                } else {
                    Text(item.reason)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hoverState.isHovered ? Color.accentColor.opacity(0.10) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if hoverState.isHovered != inside {
                hoverState.isHovered = inside
            }
        }
    }
}

/// Compact, Apple HIG contextual recommendation card ("✨ 猜你想要").
/// Reuses 64×64 pre-downsampled icons with zero `.interpolation(.high)` and zero height animation jitter.
private struct HabitRecommendationCardView: View {
    let recommendation: LayoutRecommendation
    let currentLayoutMode: LayoutMode
    let slotBindings: [AppBinding]
    let isTiling: Bool
    var onApply: (LayoutRecommendation) -> Void
    var onDismiss: (LayoutRecommendation) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text("猜你想要")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: true, vertical: false)
                }

                HStack(spacing: 3) {
                    ForEach(slotBindings.prefix(4)) { binding in
                        Image(nsImage: InstalledAppsCatalog.icon(for: binding))
                            .resizable()
                            .frame(width: 16, height: 16)
                    }
                }

                if recommendation.layoutMode != currentLayoutMode {
                    Text(recommendation.layoutMode.shortName)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                }

                Spacer(minLength: 4)

                Button("一键应用") {
                    onApply(recommendation)
                }
                .font(.system(size: 11, weight: .medium))
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .fixedSize()
                .disabled(isTiling)

                Button("忽略") {
                    onDismiss(recommendation)
                }
                    .font(.system(size: 11))
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .help("忽略本次推荐并降低该组合推荐权重")
            }

            HStack(spacing: 6) {
                Text(recommendation.reason)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 6)

                if let golden = recommendation.goldenRatio {
                    Text(golden.formattedSummary)
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.accentColor.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.24), lineWidth: 1)
        )
    }
}

/// Leaf view for a single running app row so hover transitions redraw ONLY the hovered row
/// instead of rebuilding the entire popover or canvas.
/// Stores `presetID` and `targetRole` as value properties so SwiftUI structural diffing always
/// updates the row when the user switches target slot (e.g. Left -> Right in 2-column mode).
private struct RunningAppRowView: View {
    let presetID: UUID
    let targetRole: SlotRole
    let item: RunningAppItem
    let isCurrent: Bool
    let otherRole: SlotRole?
    var onSelect: (UUID, SlotRole) -> Void

    @StateObject private var hoverState = RowHoverState()

    var body: some View {
        Button {
            onSelect(presetID, targetRole)
        } label: {
            HStack(spacing: 8) {
                Image(nsImage: InstalledAppsCatalog.icon(for: item.binding))
                    .resizable()
                    .frame(width: 20, height: 20)

                Text(item.label)
                    .font(.system(size: 12, weight: isCurrent ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 6)

                if isCurrent {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.accentColor)
                } else if let otherRole {
                    Text("在\(otherRole.displayName) · 互换")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                } else {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(item.windowState == .onScreen ? Color.green : (item.windowState == .openWindow ? Color.secondary.opacity(0.65) : Color.secondary.opacity(0.3)))
                            .frame(width: 5.5, height: 5.5)
                        Text(item.windowState.shortLabel)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        isCurrent
                            ? Color.accentColor.opacity(0.14)
                            : (hoverState.isHovered ? Color.primary.opacity(0.06) : Color.clear)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if hoverState.isHovered != inside {
                hoverState.isHovered = inside
            }
        }
    }
}

/// Leaf status bar below the canvas that observes `draftStore` so ratio text & Reset button stay
/// 100% live during 160Hz drags without invalidating `MenuBarPopoverView.body`.
private struct PopoverSplitStatusRowView: View {
    let presetID: UUID
    let layoutMode: LayoutMode
    let committedSplit: SplitConfiguration
    let showFineTune: Bool
    @ObservedObject var draftStore: SplitDraftStore
    var onToggleFineTune: () -> Void
    var onReset: (UUID) -> Void

    var body: some View {
        let activeSplit = draftStore.draftSplit ?? committedSplit
        HStack(spacing: 6) {
            switch layoutMode {
            case .quad2x2:
                let hPct = Int(round(activeSplit.horizontalRatio * 100))
                let vPct = Int(round(activeSplit.verticalRatio * 100))
                Text("左右 \(hPct)%:\(100 - hPct)%")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                Text("·")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
                Text("上下 \(vPct)%:\(100 - vPct)%")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
            case .twoColumns:
                let hPct = Int(round(activeSplit.horizontalRatio * 100))
                Text("左右 \(hPct)%:\(100 - hPct)%")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
            case .threeColumns:
                let pcts = activeSplit.threeColumnPercentages()
                Text("三列 \(pcts.left)%:\(pcts.center)%:\(pcts.right)%")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 6)

            Button(action: onToggleFineTune) {
                Label(
                    showFineTune ? "收起" : "精调",
                    systemImage: showFineTune ? "chevron.up" : "slider.horizontal.3"
                )
                .font(.system(size: 11))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button(layoutMode == .threeColumns ? "重置等宽" : "重置 50%") {
                onReset(presetID)
            }
            .font(.system(size: 11))
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(activeSplit.isDefaultRatio(for: layoutMode))
        }
    }
}

/// Fine-tune sliders observing `draftStore` so dragging sliders updates only the canvas, readout,
/// and sliders at 160Hz, committing to `TilingCoordinator` once on release.
private struct PopoverFineTuneControlsView: View {
    let presetID: UUID
    let layoutMode: LayoutMode
    let committedSplit: SplitConfiguration
    let bounds: GeometryEngine.QuadRatioBounds
    let threeColumnBounds: GeometryEngine.ThreeColumnRatioBounds
    @ObservedObject var draftStore: SplitDraftStore
    var onLivePreviewSplit: (UUID, SplitConfiguration) -> Void
    var onCommitSplit: (UUID, SplitConfiguration) -> Void

    @StateObject private var editTracker = SliderEditTracker()

    private var activeSplit: SplitConfiguration {
        draftStore.draftSplit ?? committedSplit
    }

    private func handleSliderChange(_ updated: SplitConfiguration) {
        guard updated != activeSplit else { return }
        if editTracker.isEditing {
            draftStore.update(updated)
            onLivePreviewSplit(presetID, updated)
        } else {
            onCommitSplit(presetID, updated)
            draftStore.clear()
        }
    }

    private func handleEditingChanged(_ editing: Bool) {
        editTracker.isEditing = editing
        if !editing, let finalSplit = draftStore.draftSplit {
            onCommitSplit(presetID, finalSplit)
            draftStore.clear()
        }
    }

    var body: some View {
        let current = activeSplit
        let hRange = bounds.minHorizontalRatio...max(bounds.maxHorizontalRatio, bounds.minHorizontalRatio + 0.001)
        let vRange = bounds.minVerticalRatio...max(bounds.maxVerticalRatio, bounds.minVerticalRatio + 0.001)
        let fRange = threeColumnBounds.firstRange
        let sRange = threeColumnBounds.secondRange
        let safeFRange = fRange.lowerBound...max(fRange.upperBound, fRange.lowerBound + 0.001)
        let safeSRange = sRange.lowerBound...max(sRange.upperBound, sRange.lowerBound + 0.001)
        let threePcts = current.threeColumnPercentages()

        VStack(alignment: .leading, spacing: 7) {
            if layoutMode == .quad2x2 || layoutMode == .twoColumns {
                HStack(spacing: 8) {
                    Text("左右")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { current.horizontalRatio },
                            set: { val in
                                var s = current
                                s.horizontalRatio = GeometryEngine.snapSplitRatio(
                                    val,
                                    minBound: bounds.minHorizontalRatio,
                                    maxBound: bounds.maxHorizontalRatio,
                                    detentTarget: 0.5
                                )
                                handleSliderChange(s)
                            }
                        ),
                        in: hRange,
                        onEditingChanged: handleEditingChanged
                    )
                    .controlSize(.small)
                    .disabled(!bounds.canAdjustHorizontal)
                    Text("\(Int(round(current.horizontalRatio * 100)))%")
                        .font(.system(size: 11.5).monospacedDigit())
                        .frame(width: 36, alignment: .trailing)
                }
            }

            if layoutMode == .quad2x2 {
                HStack(spacing: 8) {
                    Text("上下")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { current.verticalRatio },
                            set: { val in
                                var s = current
                                s.verticalRatio = GeometryEngine.snapSplitRatio(
                                    val,
                                    minBound: bounds.minVerticalRatio,
                                    maxBound: bounds.maxVerticalRatio,
                                    detentTarget: 0.5
                                )
                                handleSliderChange(s)
                            }
                        ),
                        in: vRange,
                        onEditingChanged: handleEditingChanged
                    )
                    .controlSize(.small)
                    .disabled(!bounds.canAdjustVertical)
                    Text("\(Int(round(current.verticalRatio * 100)))%")
                        .font(.system(size: 11.5).monospacedDigit())
                        .frame(width: 36, alignment: .trailing)
                }
            }

            if layoutMode == .threeColumns {
                HStack(spacing: 8) {
                    Text("左/中")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { current.threeColumnFirstRatio },
                            set: { val in
                                let snapped = GeometryEngine.snapSplitRatio(
                                    val,
                                    minBound: fRange.lowerBound,
                                    maxBound: fRange.upperBound,
                                    detentTarget: SplitConfiguration.defaultThreeColumnFirstRatio
                                )
                                handleSliderChange(threeColumnBounds.applyingFirst(snapped, to: current))
                            }
                        ),
                        in: safeFRange,
                        onEditingChanged: handleEditingChanged
                    )
                    .controlSize(.small)
                    .disabled(!threeColumnBounds.canAdjust)
                    Text("左 \(threePcts.left)%")
                        .font(.system(size: 11.5).monospacedDigit())
                        .frame(width: 44, alignment: .trailing)
                }

                HStack(spacing: 8) {
                    Text("中/右")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { current.threeColumnSecondRatio },
                            set: { val in
                                let snapped = GeometryEngine.snapSplitRatio(
                                    val,
                                    minBound: sRange.lowerBound,
                                    maxBound: sRange.upperBound,
                                    detentTarget: SplitConfiguration.defaultThreeColumnSecondRatio
                                )
                                handleSliderChange(threeColumnBounds.applyingSecond(snapped, to: current))
                            }
                        ),
                        in: safeSRange,
                        onEditingChanged: handleEditingChanged
                    )
                    .controlSize(.small)
                    .disabled(!threeColumnBounds.canAdjust)
                    Text("右 \(threePcts.right)%")
                        .font(.system(size: 11.5).monospacedDigit())
                        .frame(width: 44, alignment: .trailing)
                }
            }

            HStack(spacing: 14) {
                HStack(spacing: 6) {
                    Text("间距")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                    Slider(
                        value: Binding(
                            get: { current.gap },
                            set: { val in
                                var s = current
                                s.gap = val.rounded()
                                handleSliderChange(s)
                            }
                        ),
                        in: 0...32,
                        onEditingChanged: handleEditingChanged
                    )
                    .controlSize(.small)
                    Text("\(Int(current.gap))")
                        .font(.system(size: 11).monospacedDigit())
                        .frame(width: 22, alignment: .trailing)
                }

                HStack(spacing: 6) {
                    Text("边距")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                    Slider(
                        value: Binding(
                            get: { current.outerPadding },
                            set: { val in
                                var s = current
                                s.outerPadding = val.rounded()
                                handleSliderChange(s)
                            }
                        ),
                        in: 0...32,
                        onEditingChanged: handleEditingChanged
                    )
                    .controlSize(.small)
                    Text("\(Int(current.outerPadding))")
                        .font(.system(size: 11).monospacedDigit())
                        .frame(width: 22, alignment: .trailing)
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.75))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 1)
        )
    }
}

struct MenuBarPopoverView: View {
    @ObservedObject var coordinator: TilingCoordinator
    var onOpenSettings: (SlotRole?) -> Void
    var onQuit: () -> Void

    @StateObject private var ui: MenuBarPopoverUIState

    init(
        coordinator: TilingCoordinator,
        initialShowFineTune: Bool = false,
        initialShowResultDetails: Bool = false,
        initialEditingSlot: SlotRole? = nil,
        onOpenSettings: @escaping (SlotRole?) -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.coordinator = coordinator
        self.onOpenSettings = onOpenSettings
        self.onQuit = onQuit
        self._ui = StateObject(
            wrappedValue: MenuBarPopoverUIState(
                showFineTune: initialShowFineTune,
                showResultDetails: initialShowResultDetails,
                editingSlot: initialEditingSlot
            )
        )
    }

    private var preset: TilePreset {
        coordinator.activePreset
    }

    private var resolvedDisplay: ResolvedDisplay? {
        coordinator.activeResolvedDisplay
    }

    private func loadRunningAppsAsync() {
        ui.runningAppsGeneration += 1
        let generation = ui.runningAppsGeneration
        if ui.runningApps.isEmpty {
            ui.isLoadingRunningApps = true
        }
        InstalledAppsCatalog.discoverRunningAppsAsync { items in
            guard ui.runningAppsGeneration == generation else { return }
            if ui.runningApps != items {
                ui.runningApps = items
            }
            if ui.isLoadingRunningApps {
                ui.isLoadingRunningApps = false
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection

            if !coordinator.axTrusted {
                accessibilityWarningCard
            }

            presetPickerSection

            primaryActionSection

            if coordinator.config.habitLearningEnabled,
               ui.editingSlot == nil,
               let recommendation = coordinator.currentRecommendation {
                HabitRecommendationCardView(
                    recommendation: recommendation,
                    currentLayoutMode: preset.layoutMode,
                    slotBindings: recommendation.slots.map { coordinator.resolvedBinding(for: $0.bundleID) },
                    isTiling: coordinator.isTiling,
                    onApply: { rec in
                        ui.draftStore.clear()
                        coordinator.applyRecommendation(rec)
                    },
                    onDismiss: { rec in
                        coordinator.dismissRecommendation(rec)
                    }
                )
            }

            canvasSection

            quickTogglesSection

            Divider()

            footerSection
        }
        .padding(16)
        .frame(width: 400)
        .onAppear {
            if ui.editingSlot != nil {
                loadRunningAppsAsync()
            }
        }
        .onChange(of: coordinator.runningBundleIDs) { _ in
            if ui.editingSlot != nil {
                loadRunningAppsAsync()
            }
        }
        .onChange(of: coordinator.config.activePresetID) { _ in
            ui.draftStore.clear()
            ui.editingSlot = nil
            ui.appSearchText = ""
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 9) {
            Image(systemName: preset.layoutMode.symbolName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 2) {
                Text("AI分屏")
                    .font(.system(size: 14, weight: .semibold))
                if let disp = resolvedDisplay {
                    HStack(spacing: 4) {
                        Image(systemName: disp.fellBackToPrimary ? "exclamationmark.triangle.fill" : "display")
                            .font(.system(size: 10))
                            .foregroundStyle(disp.fellBackToPrimary ? .orange : .secondary)
                        Text("\(disp.screen.name) · \(disp.screen.visibleSummary)")
                            .font(.system(size: 11))
                            .foregroundStyle(disp.fellBackToPrimary ? .orange : .secondary)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 5) {
                Circle()
                    .fill(coordinator.axTrusted ? Color.green : Color.orange)
                    .frame(width: 7, height: 7)
                Text(coordinator.axTrusted ? "权限正常" : "待授权")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
            .overlay(Capsule().strokeBorder(Color(nsColor: .separatorColor).opacity(0.75), lineWidth: 1))
        }
    }

    // MARK: - Accessibility Banner

    private var accessibilityWarningCard: some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.raised.circle.fill")
                .font(.system(size: 20))
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 2) {
                Text("需要「辅助功能」权限")
                    .font(.system(size: 12, weight: .semibold))
                Text("授权后即可自动移动和调整窗口位置")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 6)

            Button("去开启") {
                coordinator.requestAccessibilityPermission()
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
            .tint(.orange)
        }
        .padding(10)
        .background(Color.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }

    // MARK: - Preset Switcher

    private func compactPresetTitle(for preset: TilePreset) -> String {
        if preset.id == TilePreset.defaultQuadID && preset.name == "四分屏默认" {
            return "四分屏"
        }
        if preset.id == TilePreset.classicTrioID && preset.name == "AI 三等分（经典）" {
            return "三等分"
        }
        if preset.id == TilePreset.classicDuoID && preset.name == "AI 两等分（经典）" {
            return "两等分"
        }
        return preset.name
    }

    private var canUseSegmentedControl: Bool {
        let presets = coordinator.config.presets
        guard presets.count >= 2 && presets.count <= 3 else { return false }
        return presets.allSatisfy { compactPresetTitle(for: $0).count <= 7 }
    }

    @ViewBuilder
    private var presetPickerSection: some View {
        if canUseSegmentedControl {
            Picker(
                "场景预设",
                selection: Binding(
                    get: { coordinator.config.activePresetID },
                    set: { coordinator.selectPreset($0) }
                )
            ) {
                ForEach(coordinator.config.presets) { item in
                    Text(compactPresetTitle(for: item))
                        .tag(item.id)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: .infinity)
        } else {
            HStack(spacing: 8) {
                Text("当前场景")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Picker(
                    "场景预设",
                    selection: Binding(
                        get: { coordinator.config.activePresetID },
                        set: { coordinator.selectPreset($0) }
                    )
                ) {
                    ForEach(coordinator.config.presets) { item in
                        Text("\(item.name)（\(item.layoutMode.shortName)）")
                            .tag(item.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: - Interactive Canvas & Split Controls

    private var canvasSection: some View {
        let currentPreset = preset
        let targetRect = resolvedDisplay?.axVisibleRect ?? CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let bounds = coordinator.ratioBounds(for: currentPreset)
        let threeBounds = coordinator.threeColumnBounds(for: currentPreset)
        let activeSplit: SplitConfiguration
        if coordinator.config.enforceMinSizeBounds {
            switch currentPreset.layoutMode {
            case .quad2x2, .twoColumns:
                activeSplit = bounds.clamp(currentPreset.split)
            case .threeColumns:
                activeSplit = threeBounds.clamp(currentPreset.split)
            }
        } else {
            activeSplit = currentPreset.split.clamped()
        }

        return VStack(alignment: .leading, spacing: 10) {
            QuadCanvasView(
                preset: currentPreset,
                displayRect: targetRect,
                runningBundleIDs: coordinator.runningBundleIDs,
                isCompact: true,
                canvasHeight: 208,
                ratioBounds: bounds,
                threeColumnBounds: threeBounds,
                selectedSlot: ui.editingSlot,
                draftStore: ui.draftStore,
                onLivePreviewSplit: { updatedSplit in
                    coordinator.previewLiveSplit(updatedSplit, for: currentPreset.id)
                },
                onCommitSplit: { finalSplit in
                    coordinator.commitSplit(finalSplit, for: currentPreset.id, applyToWindows: true)
                },
                onResetSplit: {
                    ui.draftStore.clear()
                    coordinator.resetSplit(for: currentPreset.id, liveApply: true)
                },
                onSlotTapped: { role in
                    if ui.editingSlot == role {
                        ui.editingSlot = nil
                        ui.appSearchText = ""
                    } else {
                        ui.showFineTune = false
                        ui.editingSlot = role
                        ui.appSearchText = ""
                        loadRunningAppsAsync()
                    }
                }
            )

            PopoverSplitStatusRowView(
                presetID: currentPreset.id,
                layoutMode: currentPreset.layoutMode,
                committedSplit: activeSplit,
                showFineTune: ui.showFineTune,
                draftStore: ui.draftStore,
                onToggleFineTune: {
                    ui.showFineTune.toggle()
                    if ui.showFineTune {
                        ui.editingSlot = nil
                    }
                },
                onReset: { presetID in
                    ui.draftStore.clear()
                    coordinator.resetSplit(for: presetID, liveApply: true)
                }
            )

            if let editingRole = ui.editingSlot,
               currentPreset.layoutMode.orderedRoles.contains(editingRole) {
                inlineRunningAppPicker(for: editingRole)
            } else if ui.showFineTune {
                PopoverFineTuneControlsView(
                    presetID: currentPreset.id,
                    layoutMode: currentPreset.layoutMode,
                    committedSplit: activeSplit,
                    bounds: bounds,
                    threeColumnBounds: threeBounds,
                    draftStore: ui.draftStore,
                    onLivePreviewSplit: { presetID, updatedSplit in
                        coordinator.previewLiveSplit(updatedSplit, for: presetID)
                    },
                    onCommitSplit: { presetID, finalSplit in
                        coordinator.commitSplit(finalSplit, for: presetID, applyToWindows: true)
                    }
                )
            }
        }
    }

    // MARK: - Inline Running-App Picker (Direct In-Popover Slot Selection)

    private var filteredRunningApps: [RunningAppItem] {
        let query = ui.appSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return ui.runningApps }
        return ui.runningApps.filter { item in
            item.label.localizedCaseInsensitiveContains(query)
                || item.bundleID.localizedCaseInsensitiveContains(query)
        }
    }

    private func otherSlotRole(for bundleID: String, excluding role: SlotRole) -> SlotRole? {
        preset.slots.first(where: { $0.role != role && $0.app?.bundleID == bundleID })?.role
    }

    private func assignRunningApp(_ item: RunningAppItem, to role: SlotRole, presetID: UUID) {
        coordinator.assignAppToSlot(
            presetID: presetID,
            role: role,
            app: item.binding,
            swapExisting: true
        )
    }

    private func inlineRunningAppPicker(for role: SlotRole) -> some View {
        let currentApp = preset.app(for: role)
        let isSearching = !ui.appSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let slotRecs: [SlotRecommendationItem] = isSearching
            ? []
            : coordinator.slotRecommendations(for: preset, role: role, excludingCurrentSlot: true, limit: 3)
        let recIDs = Set(slotRecs.map(\.id))
        let items = isSearching
            ? filteredRunningApps
            : filteredRunningApps.filter { !recIDs.contains($0.bundleID) }
        let hasEmptySlots = preset.slots.contains { $0.app == nil }

        return VStack(alignment: .leading, spacing: 8) {
            // Header
            HStack(spacing: 6) {
                Text("选择「\(role.displayName)」应用")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)

                if ui.isLoadingRunningApps && ui.runningApps.isEmpty {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Text("\(ui.runningApps.count) 个已打开")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 6)

                Button {
                    loadRunningAppsAsync()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("刷新当前打开的应用列表")
                .accessibilityLabel("刷新当前打开的应用")

                Button("完成") {
                    ui.editingSlot = nil
                    ui.appSearchText = ""
                }
                .font(.system(size: 11))
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            // Search bar
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField("搜索当前打开的应用…", text: $ui.appSearchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                if !ui.appSearchText.isEmpty {
                    Button {
                        ui.appSearchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(nsColor: .textBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 1)
            )

            // Scrollable running app list (with optional "猜你想放" Top-3 section)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if !slotRecs.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                            Text("猜你想放")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.top, 2)
                        .padding(.bottom, 2)

                        ForEach(slotRecs) { rec in
                            RecommendedSlotAppRowView(
                                presetID: preset.id,
                                targetRole: role,
                                item: rec,
                                otherRole: otherSlotRole(for: rec.binding.bundleID, excluding: role),
                                onSelect: { presetID, targetRole in
                                    coordinator.assignAppToSlot(
                                        presetID: presetID,
                                        role: targetRole,
                                        app: rec.binding,
                                        swapExisting: true
                                    )
                                }
                            )
                        }

                        if !items.isEmpty {
                            Divider()
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)

                            Text("正在运行")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.bottom, 2)
                        }
                    }

                    if ui.isLoadingRunningApps && items.isEmpty && slotRecs.isEmpty {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在读取已打开的应用…")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    } else if items.isEmpty && slotRecs.isEmpty {
                        Text(ui.runningApps.isEmpty ? "当前没有检测到已打开的常规应用" : "没有匹配的已打开应用")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                    } else {
                        ForEach(items) { item in
                            RunningAppRowView(
                                presetID: preset.id,
                                targetRole: role,
                                item: item,
                                isCurrent: currentApp?.bundleID == item.bundleID,
                                otherRole: otherSlotRole(for: item.bundleID, excluding: role),
                                onSelect: { presetID, targetRole in
                                    assignRunningApp(item, to: targetRole, presetID: presetID)
                                }
                            )
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(height: slotRecs.isEmpty ? 184 : 216)

            Divider()

            // Footer actions
            HStack(spacing: 10) {
                if currentApp != nil {
                    Button("清空此格位") {
                        coordinator.assignAppToSlot(
                            presetID: preset.id,
                            role: role,
                            app: nil,
                            swapExisting: false
                        )
                    }
                    .font(.system(size: 11))
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                if coordinator.config.habitLearningEnabled {
                    Button {
                        ui.draftStore.clear()
                        _ = coordinator.applySmartFill(for: preset.id, fillEmptyOnly: hasEmptySlots)
                    } label: {
                        Label("智能补位", systemImage: "sparkles")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Color.accentColor)
                    .help(hasEmptySlots ? "按常用习惯自动填充空缺格位" : "按当前运行应用与习惯一键优化全部格位")
                }

                Button("选择未打开的应用…") {
                    ui.editingSlot = nil
                    onOpenSettings(role)
                }
                .font(.system(size: 11))
                .buttonStyle(.borderless)
                .foregroundStyle(Color.accentColor)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.82))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.75), lineWidth: 1)
        )
    }

    // MARK: - Primary Tile CTA & Verification Summary

    private var primaryActionSymbol: String {
        switch preset.layoutMode {
        case .quad2x2: return "rectangle.grid.2x2.fill"
        case .threeColumns: return "rectangle.split.3x1.fill"
        case .twoColumns: return "rectangle.split.2x1.fill"
        }
    }

    private var primaryActionSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            Button {
                ui.editingSlot = nil
                ui.appSearchText = ""
                coordinator.tileActivePreset()
            } label: {
                HStack(spacing: 8) {
                    if coordinator.isTiling {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.8)
                    } else {
                        Image(systemName: primaryActionSymbol)
                    }
                    Text(coordinator.isTiling ? "正在排布窗口…" : "立即排布「\(preset.name)」")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if let combo = coordinator.config.globalHotkey {
                        Text(combo.displayString)
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.22), in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(coordinator.isTiling)

            if let report = coordinator.lastReport {
                VStack(alignment: .leading, spacing: 5) {
                    Button {
                        ui.showResultDetails.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: report.axTrusted && report.placedCount == report.totalCount ? "checkmark.circle.fill" : "info.circle.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(report.axTrusted && report.placedCount == report.totalCount ? .green : .orange)
                            Text(report.shortSummary)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 6)
                            Image(systemName: ui.showResultDetails ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if ui.showResultDetails && !report.results.isEmpty {
                        VStack(spacing: 4) {
                            ForEach(report.results) { r in
                                HStack(spacing: 6) {
                                    Text(r.role.displayName)
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 30, alignment: .leading)
                                    Text(r.app.label)
                                        .font(.system(size: 11, weight: .medium))
                                        .lineLimit(1)
                                    Spacer(minLength: 6)
                                    if let actual = r.actualRect {
                                        Text(verbatim: "\(Int(actual.width))×\(Int(actual.height))")
                                            .font(.system(size: 10.5).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(r.status.summaryLabel)
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(r.status.isSuccess ? .green : .orange)
                                }
                            }
                        }
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.75))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 1)
                        )
                    }
                }
            }
        }
    }

    // MARK: - Quick Toggles (Standard macOS Grouped Rows)

    private var quickTogglesSection: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("自动拉起未运行的应用")
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Toggle(
                    "",
                    isOn: Binding(
                        get: { coordinator.config.autoLaunchMissingApps },
                        set: { newVal in
                            guard coordinator.config.autoLaunchMissingApps != newVal else { return }
                            coordinator.config.autoLaunchMissingApps = newVal
                            coordinator.persistConfig(immediate: true)
                        }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel("自动拉起未运行的应用")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()
                .padding(.leading, 12)

            HStack(spacing: 10) {
                Text("显示器插拔/分辨率变化时自动归位")
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Toggle(
                    "",
                    isOn: Binding(
                        get: { coordinator.config.autoTileOnDisplayChange },
                        set: { newVal in
                            guard coordinator.config.autoTileOnDisplayChange != newVal else { return }
                            coordinator.config.autoTileOnDisplayChange = newVal
                            coordinator.persistConfig(immediate: true)
                        }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel("显示器插拔/分辨率变化时自动归位")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.65))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 1)
        )
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack {
            Button {
                onOpenSettings(nil)
            } label: {
                Label("设置与场景管理…", systemImage: "gearshape")
                    .font(.system(size: 12))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.primary)

            Spacer()

            Button("退出") {
                onQuit()
            }
            .font(.system(size: 12))
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
        }
    }
}
