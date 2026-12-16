import AITileCore
import AppKit
import SwiftUI

@MainActor
private final class MenuBarPopoverUIState: ObservableObject {
    @Published var showFineTune: Bool
    @Published var showResultDetails: Bool

    init(showFineTune: Bool = false, showResultDetails: Bool = false) {
        self.showFineTune = showFineTune
        self.showResultDetails = showResultDetails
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
        onOpenSettings: @escaping (SlotRole?) -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.coordinator = coordinator
        self.onOpenSettings = onOpenSettings
        self.onQuit = onQuit
        self._ui = StateObject(
            wrappedValue: MenuBarPopoverUIState(
                showFineTune: initialShowFineTune,
                showResultDetails: initialShowResultDetails
            )
        )
    }

    private var preset: TilePreset {
        coordinator.activePreset
    }

    private var resolvedDisplay: ResolvedDisplay? {
        coordinator.activeResolvedDisplay
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection

            if !coordinator.axTrusted {
                accessibilityWarningCard
            }

            presetPickerSection

            canvasSection

            primaryActionSection

            quickTogglesSection

            Divider()

            footerSection
        }
        .padding(16)
        .frame(width: 400)
        .onAppear {
            coordinator.refreshSystemState()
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
        let targetRect = resolvedDisplay?.axVisibleRect ?? CGRect(x: 0, y: 0, width: 2560, height: 1440)
        return VStack(alignment: .leading, spacing: 10) {
            QuadCanvasView(
                preset: preset,
                displayRect: targetRect,
                runningBundleIDs: coordinator.runningBundleIDs,
                isCompact: true,
                canvasHeight: 208,
                onSplitChanged: { updatedSplit in
                    coordinator.updateSplit(updatedSplit, for: preset.id)
                },
                onResetSplit: {
                    coordinator.resetSplit(for: preset.id)
                },
                onSlotTapped: { role in
                    onOpenSettings(role)
                }
            )

            HStack(spacing: 6) {
                if preset.layoutMode == .quad2x2 {
                    let hPct = Int(round(preset.split.horizontalRatio * 100))
                    let vPct = Int(round(preset.split.verticalRatio * 100))
                    Text("左右 \(hPct)%:\(100 - hPct)%")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text("·")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                    Text("上下 \(vPct)%:\(100 - vPct)%")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    let cols = preset.layoutMode == .threeColumns ? 3 : 2
                    Text("\(cols) 列等宽 · 间距 \(Int(preset.split.gap)) pt · 边距 \(Int(preset.split.outerPadding)) pt")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 6)

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        ui.showFineTune.toggle()
                    }
                } label: {
                    Label(
                        ui.showFineTune ? "收起" : "精调",
                        systemImage: ui.showFineTune ? "chevron.up" : "slider.horizontal.3"
                    )
                    .font(.system(size: 11))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if preset.layoutMode == .quad2x2 {
                    Button("重置 50%") {
                        coordinator.resetSplit(for: preset.id)
                    }
                    .font(.system(size: 11))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(preset.split.horizontalRatio == 0.5 && preset.split.verticalRatio == 0.5)
                }
            }

            if ui.showFineTune {
                fineTuneControls
            }
        }
    }

    private var fineTuneControls: some View {
        VStack(spacing: 7) {
            if preset.layoutMode == .quad2x2 {
                HStack(spacing: 8) {
                    Text("左右")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { preset.split.horizontalRatio },
                            set: { val in
                                var s = preset.split
                                s.horizontalRatio = (val * 100).rounded() / 100
                                coordinator.updateSplit(s, for: preset.id)
                            }
                        ),
                        in: SplitConfiguration.minRatio...SplitConfiguration.maxRatio
                    )
                    .controlSize(.small)
                    Text("\(Int(round(preset.split.horizontalRatio * 100)))%")
                        .font(.system(size: 11.5).monospacedDigit())
                        .frame(width: 36, alignment: .trailing)
                }

                HStack(spacing: 8) {
                    Text("上下")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { preset.split.verticalRatio },
                            set: { val in
                                var s = preset.split
                                s.verticalRatio = (val * 100).rounded() / 100
                                coordinator.updateSplit(s, for: preset.id)
                            }
                        ),
                        in: SplitConfiguration.minRatio...SplitConfiguration.maxRatio
                    )
                    .controlSize(.small)
                    Text("\(Int(round(preset.split.verticalRatio * 100)))%")
                        .font(.system(size: 11.5).monospacedDigit())
                        .frame(width: 36, alignment: .trailing)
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
                            get: { preset.split.gap },
                            set: { val in
                                var s = preset.split
                                s.gap = val.rounded()
                                coordinator.updateSplit(s, for: preset.id)
                            }
                        ),
                        in: 0...32
                    )
                    .controlSize(.small)
                    Text("\(Int(preset.split.gap))")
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
                            get: { preset.split.outerPadding },
                            set: { val in
                                var s = preset.split
                                s.outerPadding = val.rounded()
                                coordinator.updateSplit(s, for: preset.id)
                            }
                        ),
                        in: 0...32
                    )
                    .controlSize(.small)
                    Text("\(Int(preset.split.outerPadding))")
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
                        withAnimation(.easeInOut(duration: 0.15)) {
                            ui.showResultDetails.toggle()
                        }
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
