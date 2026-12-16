import AITileCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
private final class AppPickerModel: ObservableObject {
    @Published var searchText = ""
    @Published var discoveredApps: [DiscoveredApp] = []
    @Published var isLoading = false
}

@MainActor
private final class AppPickerRowHoverState: ObservableObject {
    @Published var isHovered = false
}

/// Isolated leaf row for recommended apps in `AppPickerSheet`.
private struct AppPickerRecommendedRowView: View {
    let slotRole: SlotRole
    let item: SlotRecommendationItem
    let isSelected: Bool
    var onSelect: (AppBinding) -> Void

    @StateObject private var hoverState = AppPickerRowHoverState()

    var body: some View {
        Button {
            onSelect(item.binding)
        } label: {
            HStack(spacing: 10) {
                Image(nsImage: InstalledAppsCatalog.icon(for: item.binding))
                    .resizable()
                    .frame(width: 26, height: 26)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(item.binding.label)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.primary)
                        if item.isRunning {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 6, height: 6)
                        }
                    }
                    Text(item.binding.bundleID)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 8)

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                } else {
                    Text(item.reason)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hoverState.isHovered ? Color.accentColor.opacity(0.08) : Color.clear)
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

struct AppPickerSheet: View {
    let slotRole: SlotRole
    let currentBinding: AppBinding?
    let recommendations: [SlotRecommendationItem]
    var onSelect: (AppBinding?) -> Void
    var onCancel: () -> Void

    @StateObject private var model = AppPickerModel()

    init(
        slotRole: SlotRole,
        currentBinding: AppBinding?,
        recommendations: [SlotRecommendationItem] = [],
        onSelect: @escaping (AppBinding?) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.slotRole = slotRole
        self.currentBinding = currentBinding
        self.recommendations = recommendations
        self.onSelect = onSelect
        self.onCancel = onCancel
    }

    private var isSearching: Bool {
        !model.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var visibleRecommendations: [SlotRecommendationItem] {
        isSearching ? [] : recommendations
    }

    private var recommendedBundleIDs: Set<String> {
        Set(visibleRecommendations.map(\.id))
    }

    private var filteredApps: [DiscoveredApp] {
        let query = model.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return model.discoveredApps }
        return model.discoveredApps.filter { app in
            app.label.localizedCaseInsensitiveContains(query)
                || app.bundleID.localizedCaseInsensitiveContains(query)
                || app.path.localizedCaseInsensitiveContains(query)
        }
    }

    private var runningApps: [DiscoveredApp] {
        let excluded = recommendedBundleIDs
        return filteredApps.filter { $0.isRunning && !excluded.contains($0.bundleID) }
    }

    private var installedApps: [DiscoveredApp] {
        let excluded = recommendedBundleIDs
        return filteredApps.filter { !$0.isRunning && !excluded.contains($0.bundleID) }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("为「\(slotRole.displayName)」选择应用")
                        .font(.headline)
                    Text("按 Bundle ID 精确匹配（例如 Codex 对应 com.openai.codex）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") { onCancel() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(14)

            Divider()

            // Search bar + Browse button
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜索应用名称或 Bundle ID…", text: $model.searchText)
                        .textFieldStyle(.plain)
                    if !model.searchText.isEmpty {
                        Button {
                            model.searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清除搜索")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))

                Button("浏览 .app…") {
                    chooseFromFinder()
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            // List
            List {
                if !visibleRecommendations.isEmpty {
                    Section {
                        ForEach(visibleRecommendations) { rec in
                            AppPickerRecommendedRowView(
                                slotRole: slotRole,
                                item: rec,
                                isSelected: currentBinding?.bundleID == rec.binding.bundleID,
                                onSelect: { binding in onSelect(binding) }
                            )
                        }
                    } header: {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                            Text("猜你想放")
                        }
                    }
                }

                if model.isLoading && model.discoveredApps.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在扫描已安装应用…")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 32)
                } else {
                    if !runningApps.isEmpty {
                        Section("正在运行") {
                            ForEach(runningApps) { app in
                                appRow(app)
                            }
                        }
                    }
                    if !installedApps.isEmpty {
                        Section("已安装应用") {
                            ForEach(installedApps) { app in
                                appRow(app)
                            }
                        }
                    }
                    if visibleRecommendations.isEmpty && runningApps.isEmpty && installedApps.isEmpty {
                        Text("没有找到匹配的应用")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 24)
                    }
                }
            }
            .listStyle(.inset)

            Divider()

            HStack {
                if currentBinding != nil {
                    Button("清空此格位", role: .destructive) {
                        onSelect(nil)
                    }
                }
                Spacer()
                Text(model.isLoading && model.discoveredApps.isEmpty ? "正在加载…" : "共 \(model.discoveredApps.count) 个应用")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .frame(width: 460, height: 480)
        .onAppear {
            if let cached = InstalledAppsCatalog.cachedDiscoveredAppsSnapshot() {
                model.discoveredApps = cached
                model.isLoading = false
            } else {
                model.isLoading = true
                InstalledAppsCatalog.discoverAppsAsync { apps in
                    model.discoveredApps = apps
                    model.isLoading = false
                }
            }
        }
    }

    @ViewBuilder
    private func appRow(_ app: DiscoveredApp) -> some View {
        let isSelected = currentBinding?.bundleID == app.bundleID
        Button {
            onSelect(app.binding)
        } label: {
            HStack(spacing: 10) {
                Image(nsImage: InstalledAppsCatalog.icon(for: app.binding))
                    .resizable()
                    .frame(width: 26, height: 26)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(app.label)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.primary)
                        if app.isRunning {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 6, height: 6)
                        }
                    }
                    Text("\(app.bundleID)  ·  \(app.path)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                }
            }
            .contentShape(Rectangle())
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
    }

    private func chooseFromFinder() {
        let panel = NSOpenPanel()
        panel.title = "选择应用程序 (.app)"
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK, let url = panel.url,
           let discovered = InstalledAppsCatalog.appFromBundleURL(url) {
            onSelect(discovered.binding)
        }
    }
}
