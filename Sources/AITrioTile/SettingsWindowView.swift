import AITileCore
import AppKit
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case presets
    case automation
    case general

    var id: String { rawValue }

    var title: String {
        switch self {
        case .presets: return "场景与布局"
        case .automation: return "快捷键与自动化"
        case .general: return "权限与通用"
        }
    }

    var icon: String {
        switch self {
        case .presets: return "rectangle.split.2x2"
        case .automation: return "command"
        case .general: return "checkmark.shield"
        }
    }
}

@MainActor
private final class SettingsUIState: ObservableObject {
    @Published var selectedTab: SettingsTab
    @Published var selectedPresetID: UUID
    @Published var pickingSlotRole: SlotRole?
    @Published var confirmResetAll = false
    @Published var confirmClearHabits = false

    // Non-@Published shared draft store so 160Hz canvas/slider drags never rebuild SettingsWindowView
    let draftStore = SplitDraftStore()

    init(activePresetID: UUID, initialTab: SettingsTab = .presets) {
        self.selectedPresetID = activePresetID
        self.selectedTab = initialTab
    }
}

@MainActor
private final class SettingsSliderEditTracker: ObservableObject {
    var isEditing = false
}

private struct SettingsSplitReadoutView: View {
    let layoutMode: LayoutMode
    let committedSplit: SplitConfiguration
    @ObservedObject var draftStore: SplitDraftStore

    var body: some View {
        let activeSplit = draftStore.draftSplit ?? committedSplit
        switch layoutMode {
        case .quad2x2:
            let hPct = Int(round(activeSplit.horizontalRatio * 100))
            let vPct = Int(round(activeSplit.verticalRatio * 100))
            Text("左右 \(hPct)%:\(100 - hPct)% · 上下 \(vPct)%:\(100 - vPct)%")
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
    }
}

private struct SettingsFineTuneSlidersView: View {
    let presetID: UUID
    let isActivePreset: Bool
    let layoutMode: LayoutMode
    let committedSplit: SplitConfiguration
    let bounds: GeometryEngine.QuadRatioBounds
    let threeColumnBounds: GeometryEngine.ThreeColumnRatioBounds
    @ObservedObject var draftStore: SplitDraftStore
    var onLivePreviewSplit: (UUID, Bool, SplitConfiguration) -> Void
    var onCommitSplit: (UUID, Bool, SplitConfiguration) -> Void

    @StateObject private var editTracker = SettingsSliderEditTracker()

    private var activeSplit: SplitConfiguration {
        draftStore.draftSplit ?? committedSplit
    }

    private func handleSliderChange(_ updated: SplitConfiguration) {
        guard updated != activeSplit else { return }
        if editTracker.isEditing {
            draftStore.update(updated)
            onLivePreviewSplit(presetID, isActivePreset, updated)
        } else {
            onCommitSplit(presetID, isActivePreset, updated)
            draftStore.clear()
        }
    }

    private func handleEditingChanged(_ editing: Bool) {
        editTracker.isEditing = editing
        if !editing, let finalSplit = draftStore.draftSplit {
            onCommitSplit(presetID, isActivePreset, finalSplit)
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

        VStack(alignment: .leading, spacing: 10) {
            if layoutMode == .quad2x2 || layoutMode == .twoColumns {
                HStack(spacing: 10) {
                    Text("左右比例")
                        .frame(width: 68, alignment: .leading)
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
                    .disabled(!bounds.canAdjustHorizontal)
                    let hPct = Int(round(current.horizontalRatio * 100))
                    Text("\(hPct)% / \(100 - hPct)%")
                        .font(.system(size: 12).monospacedDigit())
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(width: 78, alignment: .trailing)
                }
            }

            if layoutMode == .quad2x2 {
                HStack(spacing: 10) {
                    Text("上下比例")
                        .frame(width: 68, alignment: .leading)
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
                    .disabled(!bounds.canAdjustVertical)
                    let vPct = Int(round(current.verticalRatio * 100))
                    Text("\(vPct)% / \(100 - vPct)%")
                        .font(.system(size: 12).monospacedDigit())
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(width: 78, alignment: .trailing)
                }
            }

            if layoutMode == .threeColumns {
                HStack(spacing: 10) {
                    Text("左 / 中分界")
                        .frame(width: 68, alignment: .leading)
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
                    .disabled(!threeColumnBounds.canAdjust)
                    Text("左 \(threePcts.left)%")
                        .font(.system(size: 12).monospacedDigit())
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(width: 78, alignment: .trailing)
                }

                HStack(spacing: 10) {
                    Text("中 / 右分界")
                        .frame(width: 68, alignment: .leading)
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
                    .disabled(!threeColumnBounds.canAdjust)
                    Text("右 \(threePcts.right)%")
                        .font(.system(size: 12).monospacedDigit())
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(width: 78, alignment: .trailing)
                }
            }

            HStack(spacing: 18) {
                HStack(spacing: 8) {
                    Text("窗口间距")
                        .frame(width: 68, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { current.gap },
                            set: { val in
                                var s = current
                                s.gap = val.rounded()
                                handleSliderChange(s)
                            }
                        ),
                        in: SplitConfiguration.minGap...SplitConfiguration.maxGap,
                        onEditingChanged: handleEditingChanged
                    )
                    Text("\(Int(current.gap)) pt")
                        .font(.system(size: 12).monospacedDigit())
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(width: 44, alignment: .trailing)
                }

                HStack(spacing: 8) {
                    Text("屏幕边距")
                        .frame(width: 60, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { current.outerPadding },
                            set: { val in
                                var s = current
                                s.outerPadding = val.rounded()
                                handleSliderChange(s)
                            }
                        ),
                        in: SplitConfiguration.minOuterPadding...SplitConfiguration.maxOuterPadding,
                        onEditingChanged: handleEditingChanged
                    )
                    Text("\(Int(current.outerPadding)) pt")
                        .font(.system(size: 12).monospacedDigit())
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(width: 44, alignment: .trailing)
                }
            }
        }
    }
}

struct SettingsWindowView: View {
    @ObservedObject var coordinator: TilingCoordinator
    @ObservedObject var windowState: SettingsWindowState

    @StateObject private var ui: SettingsUIState

    init(
        coordinator: TilingCoordinator,
        windowState: SettingsWindowState,
        initialTab: SettingsTab = .presets
    ) {
        self.coordinator = coordinator
        self.windowState = windowState
        self._ui = StateObject(
            wrappedValue: SettingsUIState(
                activePresetID: coordinator.config.activePresetID,
                initialTab: initialTab
            )
        )
    }

    init(
        coordinator: TilingCoordinator,
        initialSlotToEdit: Binding<SlotRole?>,
        initialTab: SettingsTab = .presets
    ) {
        self.init(
            coordinator: coordinator,
            windowState: SettingsWindowState(initialSlotToEdit: initialSlotToEdit.wrappedValue),
            initialTab: initialTab
        )
    }

    private var selectedPreset: TilePreset {
        coordinator.config.presets.first(where: { $0.id == ui.selectedPresetID })
            ?? coordinator.activePreset
    }

    var body: some View {
        VStack(spacing: 0) {
            settingsHeaderBar

            Divider()

            Group {
                switch ui.selectedTab {
                case .presets:
                    presetsTab
                case .automation:
                    automationTab
                case .general:
                    generalTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 780, minHeight: 560)
        .onAppear {
            coordinator.refreshLightweightState()
            if ui.selectedTab == .general {
                coordinator.refreshLoginItemStatusAsync()
            }
            ui.selectedPresetID = coordinator.config.activePresetID
            if let slot = windowState.initialSlotToEdit {
                ui.selectedTab = .presets
                ui.pickingSlotRole = slot
                windowState.initialSlotToEdit = nil
            }
        }
        .onChange(of: ui.selectedPresetID) { _ in
            ui.draftStore.clear()
        }
        .onChange(of: ui.selectedTab) { newTab in
            if newTab == .general {
                coordinator.refreshLoginItemStatusAsync()
            }
        }
        .onChange(of: windowState.initialSlotToEdit) { newSlot in
            if let slot = newSlot {
                ui.selectedTab = .presets
                ui.selectedPresetID = coordinator.config.activePresetID
                ui.pickingSlotRole = slot
                windowState.initialSlotToEdit = nil
            }
        }
        .sheet(item: $ui.pickingSlotRole) { role in
            AppPickerSheet(
                slotRole: role,
                currentBinding: selectedPreset.app(for: role),
                recommendations: coordinator.slotRecommendations(
                    for: selectedPreset,
                    role: role,
                    excludingCurrentSlot: true,
                    limit: 3
                ),
                onSelect: { newBinding in
                    coordinator.assignAppToSlot(
                        presetID: selectedPreset.id,
                        role: role,
                        app: newBinding,
                        swapExisting: true
                    )
                    ui.pickingSlotRole = nil
                },
                onCancel: {
                    ui.pickingSlotRole = nil
                }
            )
        }
    }

    // MARK: - Top Preferences Tab Bar

    private var settingsHeaderBar: some View {
        HStack(spacing: 8) {
            Spacer()
            ForEach(SettingsTab.allCases) { tab in
                let isSelected = ui.selectedTab == tab
                Button {
                    ui.selectedTab = tab
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 17, weight: isSelected ? .semibold : .regular))
                        Text(tab.title)
                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                    }
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .frame(minWidth: 108)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(isSelected ? Color.accentColor.opacity(0.28) : Color.clear, lineWidth: 1)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Tab 1: Presets & Layout

    private var presetsTab: some View {
        HStack(spacing: 0) {
            // Left preset list sidebar
            VStack(spacing: 0) {
                List(selection: $ui.selectedPresetID) {
                    ForEach(coordinator.config.presets) { preset in
                        presetSidebarRow(preset)
                            .tag(preset.id)
                    }
                }
                .listStyle(.sidebar)

                Divider()

                HStack(spacing: 6) {
                    Menu {
                        Button("新建四分屏场景 (2×2)") {
                            let created = coordinator.addPreset(mode: .quad2x2)
                            ui.selectedPresetID = created.id
                        }
                        Button("新建三等分场景 (3列)") {
                            let created = coordinator.addPreset(mode: .threeColumns)
                            ui.selectedPresetID = created.id
                        }
                        Button("新建两等分场景 (2列)") {
                            let created = coordinator.addPreset(mode: .twoColumns)
                            ui.selectedPresetID = created.id
                        }
                    } label: {
                        Image(systemName: "plus")
                            .frame(width: 22, height: 22)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("新建场景预设")

                    Button {
                        if let dup = coordinator.duplicatePreset(selectedPreset.id) {
                            ui.selectedPresetID = dup.id
                        }
                    } label: {
                        Image(systemName: "plus.square.on.square")
                    }
                    .buttonStyle(.borderless)
                    .help("复制当前选中的场景")

                    Button {
                        let idToDelete = selectedPreset.id
                        coordinator.deletePreset(idToDelete)
                        ui.selectedPresetID = coordinator.config.activePresetID
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .disabled(coordinator.config.presets.count <= 1)
                    .help("删除选中场景")

                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .frame(width: 218)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))

            Divider()

            // Right preset detail editor
            ScrollView {
                presetDetailEditor(for: selectedPreset)
                    .padding(18)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func presetSidebarRow(_ preset: TilePreset) -> some View {
        let isActive = preset.id == coordinator.config.activePresetID
        return HStack(spacing: 8) {
            Image(systemName: preset.layoutMode.symbolName)
                .font(.system(size: 13))
                .foregroundStyle(isActive ? Color.accentColor : .secondary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(preset.name)
                        .font(.system(size: 12.5, weight: isActive ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if isActive {
                        Text("当前")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.12), in: Capsule())
                    }
                }
                Text(preset.layoutMode.shortName + " · " + displayShortTag(preset.displayPreference))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 3)
    }

    private func displayShortTag(_ pref: DisplayPreference) -> String {
        switch pref.mode {
        case .autoExternal: return "自动外接屏"
        case .primary: return "主屏"
        case .specific: return pref.displayName ?? "指定显示器"
        }
    }

    @ViewBuilder
    private func presetDetailEditor(for preset: TilePreset) -> some View {
        let resolvedDisp = coordinator.resolvedDisplay(for: preset)
        let previewRect = resolvedDisp?.axVisibleRect ?? CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let isActive = preset.id == coordinator.config.activePresetID
        let bounds = coordinator.ratioBounds(for: preset)
        let threeBounds = coordinator.threeColumnBounds(for: preset)
        let activeSplit: SplitConfiguration = {
            guard coordinator.config.enforceMinSizeBounds else {
                return preset.split.clamped()
            }
            switch preset.layoutMode {
            case .quad2x2, .twoColumns:
                return bounds.clamp(preset.split)
            case .threeColumns:
                return threeBounds.clamp(preset.split)
            }
        }()
        let canvasHintText: String = {
            switch preset.layoutMode {
            case .quad2x2:
                return "拖拽十字分割线可平滑调节比例（自动贴合应用最小尺寸防重叠），松手即精准排布，双击中心点重置 50%×50%，点击任意格位可更换绑定应用。"
            case .twoColumns:
                return "拖拽中间分割线可平滑调节左右列宽（自动贴合应用最小宽度防重叠），松手即精准排布，双击分割线重置 50%:50%，点击任意格位可更换绑定应用。"
            case .threeColumns:
                return "拖拽两条竖向分割线可平滑调节三列宽度（自动贴合应用最小宽度防重叠），松手即精准排布，双击分割线重置为三列等宽，点击任意格位可更换绑定应用。"
            }
        }()
        let resetButtonTitle: String = {
            switch preset.layoutMode {
            case .quad2x2: return "一键重置为 50% × 50%"
            case .twoColumns: return "一键重置为 50% : 50%"
            case .threeColumns: return "一键重置为三列等宽"
            }
        }()

        VStack(alignment: .leading, spacing: 16) {
            // Top bar: Name, Layout Mode, Activate & Tile buttons
            HStack(alignment: .center, spacing: 10) {
                TextField(
                    "场景名称",
                    text: Binding(
                        get: { preset.name },
                        set: { newName in
                            var updated = preset
                            updated.name = newName
                            coordinator.updatePreset(updated)
                        }
                    )
                )
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 14, weight: .semibold))
                .frame(minWidth: 130, maxWidth: 190)

                Picker(
                    "",
                    selection: Binding(
                        get: { preset.layoutMode },
                        set: { newMode in
                            var updated = preset
                            updated.switchLayoutMode(to: newMode)
                            coordinator.updatePreset(updated)
                        }
                    )
                ) {
                    ForEach(LayoutMode.allCases) { mode in
                        Text(mode.shortName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 140)

                Spacer(minLength: 8)

                if !isActive {
                    Button("设为当前") {
                        coordinator.selectPreset(preset.id)
                    }
                    .fixedSize()
                }

                Button {
                    coordinator.selectPreset(preset.id)
                    coordinator.tilePreset(preset)
                } label: {
                    Label("立即排布", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .fixedSize()
                .disabled(coordinator.isTiling)
            }

            // Interactive Canvas
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("交互布局画布")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    SettingsSplitReadoutView(
                        layoutMode: preset.layoutMode,
                        committedSplit: activeSplit,
                        draftStore: ui.draftStore
                    )
                }

                Text(canvasHintText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)

                QuadCanvasView(
                    preset: preset,
                    displayRect: previewRect,
                    runningBundleIDs: coordinator.runningBundleIDs,
                    isCompact: false,
                    canvasHeight: 260,
                    ratioBounds: bounds,
                    threeColumnBounds: threeBounds,
                    appliesLiveToWindows: isActive,
                    draftStore: ui.draftStore,
                    onLivePreviewSplit: isActive ? { updatedSplit in
                        coordinator.previewLiveSplit(updatedSplit, for: preset.id)
                    } : nil,
                    onCommitSplit: { finalSplit in
                        coordinator.commitSplit(finalSplit, for: preset.id, applyToWindows: isActive)
                    },
                    onResetSplit: {
                        ui.draftStore.clear()
                        coordinator.resetSplit(for: preset.id, liveApply: isActive)
                    },
                    onSlotTapped: { role in
                        ui.pickingSlotRole = role
                    }
                )
            }

            // Split Ratios & Spacing Card
            GroupBox("分割比例与间距") {
                VStack(alignment: .leading, spacing: 10) {
                    SettingsFineTuneSlidersView(
                        presetID: preset.id,
                        isActivePreset: isActive,
                        layoutMode: preset.layoutMode,
                        committedSplit: activeSplit,
                        bounds: bounds,
                        threeColumnBounds: threeBounds,
                        draftStore: ui.draftStore,
                        onLivePreviewSplit: { presetID, active, updatedSplit in
                            if active {
                                coordinator.previewLiveSplit(updatedSplit, for: presetID)
                            }
                        },
                        onCommitSplit: { presetID, active, finalSplit in
                            coordinator.commitSplit(finalSplit, for: presetID, applyToWindows: active)
                        }
                    )

                    Divider()

                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("按应用最小尺寸自动限位（防窗口重叠）")
                                .font(.system(size: 12.5, weight: .medium))
                            Text(minSizeBoundsSummary(mode: preset.layoutMode, bounds: bounds, threeColumnBounds: threeBounds))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Toggle(
                            "",
                            isOn: Binding(
                                get: { coordinator.config.enforceMinSizeBounds },
                                set: { val in
                                    guard coordinator.config.enforceMinSizeBounds != val else { return }
                                    coordinator.config.enforceMinSizeBounds = val
                                    coordinator.persistConfig(immediate: true)
                                }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .accessibilityLabel("按应用最小尺寸自动限位")
                    }

                    HStack {
                        Button(resetButtonTitle) {
                            ui.draftStore.clear()
                            coordinator.resetSplit(for: preset.id, liveApply: isActive)
                        }
                        .controlSize(.small)
                        .disabled(activeSplit.isDefaultRatio(for: preset.layoutMode))

                        if !coordinator.config.learnedMinSizes.isEmpty {
                            Button("清除已学习最小尺寸 (\(coordinator.config.learnedMinSizes.count))") {
                                coordinator.clearLearnedMinSizes()
                            }
                            .controlSize(.small)
                        }
                        Spacer()
                        Button("清零间距与边距") {
                            var s = activeSplit
                            s.gap = 0
                            s.outerPadding = 0
                            ui.draftStore.clear()
                            coordinator.commitSplit(s, for: preset.id, applyToWindows: isActive)
                        }
                        .controlSize(.small)
                        .disabled(activeSplit.gap == 0 && activeSplit.outerPadding == 0)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Target Display Binding Card
            GroupBox("目标显示器与专属快捷键") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("目标显示器")
                            .frame(width: 82, alignment: .leading)

                        Picker(
                            "",
                            selection: Binding<String>(
                                get: { displayPickerTag(for: preset.displayPreference) },
                                set: { tag in
                                    var updated = preset
                                    updated.displayPreference = displayPreference(fromTag: tag)
                                    coordinator.updatePreset(updated)
                                }
                            )
                        ) {
                            Text("自动选择外接大屏（优先 ≥24\"，无外接则回退主屏）").tag("auto")
                            Text("始终使用主显示器").tag("primary")
                            Divider()
                            ForEach(coordinator.screens) { screen in
                                let diagText = screen.diagonalInches > 0
                                    ? String(format: " · %.1f\"", screen.diagonalInches)
                                    : ""
                                Text("\(screen.name)（\(screen.resolutionSummary)\(diagText)）")
                                    .tag("screen:\(screen.id)")
                            }
                            if preset.displayPreference.mode == .specific,
                               !isSpecificScreenConnected(preset.displayPreference) {
                                Divider()
                                Text("已记忆（当前未连接）：\(preset.displayPreference.displayName ?? preset.displayPreference.displayUUID ?? "未知屏幕")")
                                    .tag("disconnected")
                            }
                        }
                        .labelsHidden()
                    }

                    if let disp = resolvedDisp {
                        HStack(spacing: 6) {
                            Image(systemName: disp.fellBackToPrimary ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .foregroundStyle(disp.fellBackToPrimary ? .orange : .green)
                                .font(.system(size: 11))
                            Text("当前解析结果：\(disp.screen.name) · 可用区 \(disp.screen.visibleSummary)（\(disp.matchReason)）")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                    }

                    Divider()

                    HStack {
                        Text("场景快捷键")
                            .frame(width: 82, alignment: .leading)
                        let targetPresetID = preset.id
                        HotkeyRecorderView(
                            scopeID: targetPresetID.uuidString,
                            combo: preset.hotkey,
                            placeholder: "可选：为此场景设专属快捷键",
                            onChange: { combo in
                                coordinator.setPresetHotkey(combo, for: targetPresetID)
                            }
                        )
                        Spacer()
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Per-Slot App Bindings
            GroupBox("格位应用绑定") {
                VStack(spacing: 8) {
                    ForEach(preset.slots) { slot in
                        HStack(spacing: 10) {
                            Text(slot.role.displayName)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 40, alignment: .leading)

                            if let app = slot.app {
                                Image(nsImage: InstalledAppsCatalog.icon(for: app))
                                    .resizable()
                                    .frame(width: 24, height: 24)

                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 5) {
                                        Text(app.label)
                                            .font(.system(size: 12.5, weight: .medium))
                                        Circle()
                                            .fill(coordinator.isAppRunning(app.bundleID) ? Color.green : Color.secondary.opacity(0.35))
                                            .frame(width: 6, height: 6)
                                    }
                                    Text(app.bundleID)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            } else {
                                Image(systemName: "app.dashed")
                                    .font(.system(size: 18))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24, height: 24)
                                Text("未绑定应用")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Button("选择应用…") {
                                ui.pickingSlotRole = slot.role
                            }
                            .controlSize(.small)

                            if slot.app != nil {
                                Button {
                                    coordinator.assignAppToSlot(
                                        presetID: preset.id,
                                        role: slot.role,
                                        app: nil,
                                        swapExisting: false
                                    )
                                } label: {
                                    Image(systemName: "xmark.circle")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("清空此格位")
                                .accessibilityLabel("清空此格位")
                            }
                        }
                        if slot.role != preset.slots.last?.role {
                            Divider()
                        }
                    }

                    if coordinator.config.habitLearningEnabled {
                        Divider()
                        let hasEmptySlots = preset.slots.contains { $0.app == nil }
                        HStack(spacing: 10) {
                            Text(hasEmptySlots
                                 ? "可按使用习惯与已运行应用自动补全空缺格位"
                                 : "可按当前运行应用与使用习惯一键重新匹配全部格位")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                ui.draftStore.clear()
                                _ = coordinator.applySmartFill(for: preset.id, fillEmptyOnly: hasEmptySlots)
                            } label: {
                                Label("智能补位", systemImage: "sparkles")
                            }
                            .controlSize(.small)
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func minSizeBoundsSummary(
        mode: LayoutMode,
        bounds: GeometryEngine.QuadRatioBounds,
        threeColumnBounds: GeometryEngine.ThreeColumnRatioBounds
    ) -> String {
        if !coordinator.config.enforceMinSizeBounds {
            if mode == .threeColumns {
                return "已关闭限位：每列可自由拖拽至最小 15%，若超出应用最小宽度可能出现窗口重叠。"
            }
            return "已关闭限位：可自由拖拽至 25%~75%，若超出应用最小长宽可能出现窗口重叠。"
        }
        switch mode {
        case .quad2x2:
            if bounds.horizontalOverflow || bounds.verticalOverflow {
                return "当前屏幕可用区小于应用最小尺寸总和，部分窗口可能重叠。"
            }
            let minH = Int(round(bounds.minHorizontalRatio * 100))
            let maxH = Int(round(bounds.maxHorizontalRatio * 100))
            let minV = Int(round(bounds.minVerticalRatio * 100))
            let maxV = Int(round(bounds.maxVerticalRatio * 100))
            var details: [String] = []
            if let l = bounds.leftLimiter { details.append("\(l.appLabel)宽≥\(Int(round(l.requiredPoints)))") }
            if let r = bounds.rightLimiter { details.append("\(r.appLabel)宽≥\(Int(round(r.requiredPoints)))") }
            if let t = bounds.topLimiter { details.append("\(t.appLabel)高≥\(Int(round(t.requiredPoints)))") }
            if let b = bounds.bottomLimiter { details.append("\(b.appLabel)高≥\(Int(round(b.requiredPoints)))") }
            let suffix = details.isEmpty ? "" : "（" + details.joined(separator: "，") + "）"
            return "当前屏幕安全范围：左右 \(minH)%–\(maxH)% · 上下 \(minV)%–\(maxV)%\(suffix)"
        case .twoColumns:
            if bounds.horizontalOverflow {
                return "当前屏幕可用宽度小于两列应用最小宽度总和，部分窗口可能重叠。"
            }
            let minH = Int(round(bounds.minHorizontalRatio * 100))
            let maxH = Int(round(bounds.maxHorizontalRatio * 100))
            var details: [String] = []
            if let l = bounds.leftLimiter { details.append("\(l.appLabel)宽≥\(Int(round(l.requiredPoints)))") }
            if let r = bounds.rightLimiter { details.append("\(r.appLabel)宽≥\(Int(round(r.requiredPoints)))") }
            let suffix = details.isEmpty ? "" : "（" + details.joined(separator: "，") + "）"
            return "当前屏幕安全范围：左右 \(minH)%–\(maxH)%\(suffix)"
        case .threeColumns:
            if threeColumnBounds.overflow {
                return "当前屏幕可用宽度小于三列应用最小宽度总和，部分窗口可能重叠。"
            }
            let minL = Int(round(threeColumnBounds.minLeftWidthRatio * 100))
            let minC = Int(round(threeColumnBounds.minCenterWidthRatio * 100))
            let minR = Int(round(threeColumnBounds.minRightWidthRatio * 100))
            var details: [String] = []
            if let l = threeColumnBounds.leftLimiter { details.append("\(l.appLabel)宽≥\(Int(round(l.requiredPoints)))") }
            if let c = threeColumnBounds.centerLimiter { details.append("\(c.appLabel)宽≥\(Int(round(c.requiredPoints)))") }
            if let r = threeColumnBounds.rightLimiter { details.append("\(r.appLabel)宽≥\(Int(round(r.requiredPoints)))") }
            let suffix = details.isEmpty ? "" : "（" + details.joined(separator: "，") + "）"
            return "当前屏幕安全下限：左 ≥\(minL)% · 中 ≥\(minC)% · 右 ≥\(minR)%\(suffix)"
        }
    }

    private func displayPickerTag(for pref: DisplayPreference) -> String {
        switch pref.mode {
        case .autoExternal:
            return "auto"
        case .primary:
            return "primary"
        case .specific:
            if let matched = matchedConnectedScreen(for: pref) {
                return "screen:\(matched.id)"
            }
            return "disconnected"
        }
    }

    private func matchedConnectedScreen(for pref: DisplayPreference) -> ScreenDescriptor? {
        if let uuid = pref.displayUUID,
           let match = coordinator.screens.first(where: { $0.uuid?.caseInsensitiveCompare(uuid) == .orderedSame }) {
            return match
        }
        if let name = pref.displayName,
           let match = coordinator.screens.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            return match
        }
        return nil
    }

    private func isSpecificScreenConnected(_ pref: DisplayPreference) -> Bool {
        matchedConnectedScreen(for: pref) != nil
    }

    private func displayPreference(fromTag tag: String) -> DisplayPreference {
        if tag == "auto" { return .autoExternal }
        if tag == "primary" { return .primary }
        if tag.hasPrefix("screen:") {
            let screenID = String(tag.dropFirst("screen:".count))
            if let screen = coordinator.screens.first(where: { $0.id == screenID }) {
                return .specific(uuid: screen.uuid, name: screen.name)
            }
        }
        return selectedPreset.displayPreference
    }

    // MARK: - Tab 2: Shortcuts & Automation

    private var automationTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GroupBox("全局一键排布快捷键") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("一键排布当前场景")
                                .font(.system(size: 13, weight: .medium))
                            Spacer()
                            HotkeyRecorderView(
                                scopeID: "global",
                                combo: coordinator.config.globalHotkey,
                                onChange: { combo in
                                    coordinator.setGlobalHotkey(combo)
                                }
                            )
                            Button("恢复默认") {
                                coordinator.setGlobalHotkey(.defaultQuadHotkey)
                            }
                            .controlSize(.small)
                        }

                        if let err = coordinator.hotkeyError {
                            Label(err, systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.orange)
                        } else {
                            Text("使用 macOS 原生 Carbon 全局热键，无需开启「输入监控」权限。")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                GroupBox("自动拉起与自动归位") {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .center, spacing: 16) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("手动排布时自动拉起未运行的应用")
                                    .font(.system(size: 13, weight: .medium))
                                Text("点击「立即排布」或触发快捷键时，自动打开未启动的绑定应用并在后台等待主窗口出现后落位。")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 12)
                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { coordinator.config.autoLaunchMissingApps },
                                    set: { val in
                                        coordinator.config.autoLaunchMissingApps = val
                                        coordinator.persistConfig(immediate: true)
                                    }
                                )
                            )
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .accessibilityLabel("手动排布时自动拉起未运行的应用")
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .center, spacing: 16) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("外接显示器插拔 / 分辨率变化时防抖自动归位")
                                        .font(.system(size: 13, weight: .medium))
                                    Text("仅重新排布当前场景中已运行的窗口，不会在唤醒或插拔屏幕时意外拉起未打开的应用。")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 12)
                                Toggle(
                                    "",
                                    isOn: Binding(
                                        get: { coordinator.config.autoTileOnDisplayChange },
                                        set: { val in
                                            coordinator.config.autoTileOnDisplayChange = val
                                            coordinator.persistConfig(immediate: true)
                                        }
                                    )
                                )
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .accessibilityLabel("外接显示器插拔或分辨率变化时防抖自动归位")
                            }

                            if coordinator.config.autoTileOnDisplayChange {
                                HStack(spacing: 10) {
                                    Text("防抖延迟")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                    Slider(
                                        value: Binding(
                                            get: { coordinator.config.displayChangeDebounceSeconds },
                                            set: { val in
                                                coordinator.config.displayChangeDebounceSeconds = (val * 2).rounded() / 2
                                                coordinator.persistConfig(immediate: false)
                                            }
                                        ),
                                        in: 0.5...5.0,
                                        step: 0.5
                                    )
                                    .controlSize(.small)
                                    .frame(maxWidth: 220)
                                    Text(String(format: "%.1f 秒", coordinator.config.displayChangeDebounceSeconds))
                                        .font(.system(size: 12).monospacedDigit())
                                        .fixedSize(horizontal: true, vertical: false)
                                        .frame(width: 48, alignment: .trailing)
                                }
                                .padding(.leading, 12)
                            }
                        }

                        Divider()

                        HStack(alignment: .center, spacing: 16) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("绑定应用启动时自动归位（克制模式，默认关闭）")
                                    .font(.system(size: 13, weight: .medium))
                                Text("开启后，当当前场景绑定的某个应用刚启动时，仅将该应用主窗口落位到其对应格位，不干扰其他窗口。")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 12)
                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { coordinator.config.autoTileOnAppLaunch },
                                    set: { val in
                                        coordinator.config.autoTileOnAppLaunch = val
                                        coordinator.persistConfig(immediate: true)
                                    }
                                )
                            )
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .accessibilityLabel("绑定应用启动时自动归位")
                        }

                        Divider()

                        HStack(alignment: .center, spacing: 16) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("排布完成后将目标窗口置于前台")
                                    .font(.system(size: 13, weight: .medium))
                                Text("确保四个象限的窗口清晰可见、不被后台其他窗口遮挡。")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 12)
                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { coordinator.config.raiseTiledWindows },
                                    set: { val in
                                        guard coordinator.config.raiseTiledWindows != val else { return }
                                        coordinator.config.raiseTiledWindows = val
                                        coordinator.persistConfig(immediate: true)
                                    }
                                )
                            )
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .accessibilityLabel("排布完成后将目标窗口置于前台")
                        }

                        Divider()

                        HStack(alignment: .center, spacing: 16) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("拖拽分割线时实时联动窗口")
                                    .font(.system(size: 13, weight: .medium))
                                Text("默认关闭（最丝滑）：拖拽画布与滑块时仅极速跟手预览，松手瞬间精准排布桌面窗口；开启后拖拽期间同步缩放各窗口。")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 12)
                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { coordinator.config.liveResizeWhileDragging },
                                    set: { val in
                                        guard coordinator.config.liveResizeWhileDragging != val else { return }
                                        coordinator.config.liveResizeWhileDragging = val
                                        coordinator.persistConfig(immediate: true)
                                    }
                                )
                            )
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .accessibilityLabel("拖拽分割线时实时联动窗口")
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                GroupBox("本地习惯学习（纯离线）") {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .center, spacing: 16) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("启用本地习惯学习与智能推荐")
                                    .font(.system(size: 13, weight: .medium))
                                Text("按 14 天时间衰减在本地学习常用组合、单格 Top-3 与黄金比例，仅在有实质更好的方案时展示「✨ 猜你想要」。")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 12)
                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { coordinator.config.habitLearningEnabled },
                                    set: { val in
                                        coordinator.setHabitLearningEnabled(val)
                                    }
                                )
                            )
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .accessibilityLabel("启用本地习惯学习与智能推荐")
                        }

                        Divider()

                        HStack(alignment: .center, spacing: 16) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("静默记录手动拖窗位置")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(coordinator.config.habitLearningEnabled ? .primary : .secondary)
                                Text("仅存本机应用标识与象限，绝不读取窗口内容；切换应用停稳后低频低权重记录，不增加主线程负担。")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 12)
                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { coordinator.config.passiveWindowObservationEnabled },
                                    set: { val in
                                        coordinator.setPassiveWindowObservationEnabled(val)
                                    }
                                )
                            )
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .disabled(!coordinator.config.habitLearningEnabled)
                            .accessibilityLabel("静默记录手动拖窗位置")
                        }

                        Divider()

                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("本地学习数据状态")
                                    .font(.system(size: 12.5, weight: .medium))
                                Text("已记录 \(coordinator.habitSampleCount) 条样本 · 已记忆 \(coordinator.habitGoldenRatioCount) 组黄金比例（独立存储于本机 habits.json）")
                                    .font(.system(size: 11.5).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 12)
                            Button("清空学习记录", role: .destructive) {
                                ui.confirmClearHabits = true
                            }
                            .controlSize(.small)
                            .disabled(coordinator.habitSampleCount == 0)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(20)
        }
        .confirmationDialog(
            "确认清空所有学习记录？",
            isPresented: $ui.confirmClearHabits,
            titleVisibility: .visible
        ) {
            Button("清空学习记录", role: .destructive) {
                coordinator.clearHabitData()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除本机 habits.json 与内存中的习惯样本及黄金比例记忆，不会影响已保存的场景预设。")
        }
    }

    // MARK: - Tab 3: Permissions & General

    private var generalTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GroupBox("辅助功能（Accessibility）权限") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Image(systemName: coordinator.axTrusted ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                                .font(.system(size: 22))
                                .foregroundStyle(coordinator.axTrusted ? .green : .orange)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(coordinator.axTrusted ? "已获得辅助功能权限" : "尚未授予辅助功能权限")
                                    .font(.system(size: 13.5, weight: .semibold))
                                Text(coordinator.axTrusted
                                     ? "可正常通过 AXUIElement 精确移动与调整所有目标应用窗口。"
                                     : "macOS 要求在「隐私与安全性 → 辅助功能」勾选本应用后才能调整其他应用窗口。")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Button("重新检测") {
                                coordinator.refreshSystemState()
                            }

                            Button("打开系统设置") {
                                coordinator.requestAccessibilityPermission()
                            }
                            .buttonStyle(.borderedProminent)
                        }

                        Text("提示：本机安装包使用固定 Apple Development 证书与 Hardened Runtime 签名。若之前添加过旧版临时签名条目导致开关已开仍无效，请在辅助功能列表中先删除旧条目，再点击左下角「＋」重新添加。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                GroupBox("启动与系统集成") {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("登录 macOS 时自动启动")
                                    .font(.system(size: 13, weight: .medium))
                                Text(coordinator.loginItemStatusText)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { coordinator.loginItemEnabled },
                                    set: { coordinator.setLaunchAtLogin($0) }
                                )
                            )
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .accessibilityLabel("登录 macOS 时自动启动")
                        }

                        if let banner = coordinator.statusBannerMessage {
                            Text(banner)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.orange)
                        }

                        Divider()

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("台前调度（Stage Manager）兼容状态")
                                    .font(.system(size: 13, weight: .medium))
                                Text(coordinator.stageManagerEnabled
                                     ? "检测到已开启台前调度：排布时会自动合并目标窗口组后再落位。"
                                     : "当前未开启台前调度：直接通过 AXUIElement 高速落位。")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(coordinator.stageManagerEnabled ? "已开启" : "未开启")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                GroupBox("配置文件与恢复") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("配置文件路径")
                                    .font(.system(size: 12.5, weight: .medium))
                                Text(coordinator.store.fileURL.path)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            Button("在访达中显示") {
                                if !FileManager.default.fileExists(atPath: coordinator.store.fileURL.path) {
                                    coordinator.persistConfig(immediate: true)
                                }
                                NSWorkspace.shared.activateFileViewerSelecting([coordinator.store.fileURL])
                            }
                            .controlSize(.small)
                        }

                        Divider()

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("恢复默认场景与设置")
                                    .font(.system(size: 12.5, weight: .medium))
                                Text("重置为内置默认「四分屏默认」「AI 三等分（经典）」「AI 两等分（经典）」场景及默认快捷键。")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("恢复默认…", role: .destructive) {
                                ui.confirmResetAll = true
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(20)
        }
        .confirmationDialog(
            "确认恢复默认设置？",
            isPresented: $ui.confirmResetAll,
            titleVisibility: .visible
        ) {
            Button("恢复默认", role: .destructive) {
                coordinator.resetAllDefaults()
                ui.selectedPresetID = coordinator.config.activePresetID
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("自定义场景与比例将被重置为默认配置。")
        }
    }
}
