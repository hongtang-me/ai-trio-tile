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

struct AppPickerSheet: View {
    let slotRole: SlotRole
    let currentBinding: AppBinding?
    var onSelect: (AppBinding?) -> Void
    var onCancel: () -> Void

    @StateObject private var model = AppPickerModel()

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
        filteredApps.filter(\.isRunning)
    }

    private var installedApps: [DiscoveredApp] {
        filteredApps.filter { !$0.isRunning }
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
                    if runningApps.isEmpty && installedApps.isEmpty {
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
