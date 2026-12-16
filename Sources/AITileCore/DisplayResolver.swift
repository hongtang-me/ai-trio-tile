import CoreGraphics
import Foundation

public struct ScreenDescriptor: Equatable, Hashable, Sendable, Identifiable {
    public var id: String { uuid ?? "\(displayID)-\(name)" }
    public let displayID: UInt32
    public let uuid: String?
    public let name: String
    public let diagonalInches: Double
    public let frameAppKit: CGRect
    public let visibleFrameAppKit: CGRect
    public let isPrimary: Bool

    public init(
        displayID: UInt32,
        uuid: String? = nil,
        name: String,
        diagonalInches: Double,
        frameAppKit: CGRect,
        visibleFrameAppKit: CGRect,
        isPrimary: Bool = false
    ) {
        self.displayID = displayID
        self.uuid = uuid
        self.name = name
        self.diagonalInches = diagonalInches
        self.frameAppKit = frameAppKit
        self.visibleFrameAppKit = visibleFrameAppKit
        self.isPrimary = isPrimary
    }

    public var resolutionSummary: String {
        "\(Int(round(frameAppKit.width)))×\(Int(round(frameAppKit.height)))"
    }

    public var visibleSummary: String {
        "\(Int(round(visibleFrameAppKit.width)))×\(Int(round(visibleFrameAppKit.height)))"
    }
}

public struct ResolvedDisplay: Equatable, Sendable {
    public let screen: ScreenDescriptor
    public let axVisibleRect: CGRect
    public let fellBackToPrimary: Bool
    public let matchReason: String

    public init(
        screen: ScreenDescriptor,
        axVisibleRect: CGRect,
        fellBackToPrimary: Bool,
        matchReason: String
    ) {
        self.screen = screen
        self.axVisibleRect = axVisibleRect
        self.fellBackToPrimary = fellBackToPrimary
        self.matchReason = matchReason
    }
}

public enum DisplayResolver {
    /// Finds the AppKit primary screen reference `maxY` (height of the zero-origin primary screen).
    public static func primaryScreenMaxY(in screens: [ScreenDescriptor]) -> CGFloat {
        if let primary = screens.first(where: { $0.isPrimary }) {
            return primary.frameAppKit.maxY
        }
        if let zeroOrigin = screens.first(where: { $0.frameAppKit.origin == .zero }) {
            return zeroOrigin.frameAppKit.maxY
        }
        return screens.first?.frameAppKit.maxY ?? 0
    }

    public static func primaryScreen(in screens: [ScreenDescriptor]) -> ScreenDescriptor? {
        screens.first(where: { $0.isPrimary })
            ?? screens.first(where: { $0.frameAppKit.origin == .zero })
            ?? screens.first
    }

    /// Resolves the target display given a preset's DisplayPreference and an optional CLI `--display` override.
    ///
    /// Rules:
    /// 1. If `cliDisplayQuery` is non-empty, match localized name (case-insensitive substring), picking widest match.
    /// 2. If `preference.mode == .specific`:
    ///    a) Exact UUID match
    ///    b) Exact case-insensitive name match
    ///    c) Substring case-insensitive name match
    ///    d) Graceful fallback to primary screen (`fellBackToPrimary = true`) when the pinned monitor is disconnected.
    /// 3. If `preference.mode == .primary`: always pick primary screen.
    /// 4. If `preference.mode == .autoExternal`:
    ///    a) Prefer external desktop displays (`diagonalInches >= 24.0`), picking widest visible width
    ///    b) Fallback to widest visible screen overall.
    public static func resolve(
        screens: [ScreenDescriptor],
        preference: DisplayPreference,
        cliDisplayQuery: String? = nil
    ) -> ResolvedDisplay? {
        guard !screens.isEmpty else { return nil }
        let primaryMaxY = primaryScreenMaxY(in: screens)

        func makeResult(_ screen: ScreenDescriptor, fellBack: Bool = false, reason: String) -> ResolvedDisplay {
            let axRect = GeometryEngine.appKitToAX(
                rect: screen.visibleFrameAppKit,
                primaryScreenMaxY: primaryMaxY
            )
            return ResolvedDisplay(
                screen: screen,
                axVisibleRect: axRect,
                fellBackToPrimary: fellBack,
                matchReason: reason
            )
        }

        // 1. CLI --display override
        if let query = cliDisplayQuery?.trimmingCharacters(in: .whitespacesAndNewlines),
           !query.isEmpty {
            let matched = screens.filter { $0.name.localizedCaseInsensitiveContains(query) }
            if let best = matched.max(by: { $0.visibleFrameAppKit.width < $1.visibleFrameAppKit.width }) {
                return makeResult(best, reason: "CLI 指定显示器「\(query)」")
            }
        }

        // 2. Preset preference
        switch preference.mode {
        case .primary:
            if let primary = primaryScreen(in: screens) {
                return makeResult(primary, reason: "主显示器")
            }

        case .specific:
            if let uuid = preference.displayUUID?.trimmingCharacters(in: .whitespacesAndNewlines),
               !uuid.isEmpty,
               let exactUUID = screens.first(where: { $0.uuid?.caseInsensitiveCompare(uuid) == .orderedSame }) {
                return makeResult(exactUUID, reason: "已绑定显示器（UUID 匹配）")
            }

            if let name = preference.displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
               !name.isEmpty {
                if let exactName = screens.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                    return makeResult(exactName, reason: "已绑定显示器（名称匹配）")
                }
                let partial = screens.filter { $0.name.localizedCaseInsensitiveContains(name) }
                if let bestPartial = partial.max(by: { $0.visibleFrameAppKit.width < $1.visibleFrameAppKit.width }) {
                    return makeResult(bestPartial, reason: "已绑定显示器（名称模糊匹配）")
                }
            }

            if let primary = primaryScreen(in: screens) {
                return makeResult(
                    primary,
                    fellBack: true,
                    reason: "绑定显示器未连接，已回退主屏"
                )
            }

        case .autoExternal:
            let externalDesktop = screens.filter { $0.diagonalInches >= 24.0 }
            if let bestDesktop = externalDesktop.max(by: { $0.visibleFrameAppKit.width < $1.visibleFrameAppKit.width }) {
                return makeResult(bestDesktop, reason: "自动选择外接大屏（≥24\"）")
            }
            if let widest = screens.max(by: { $0.visibleFrameAppKit.width < $1.visibleFrameAppKit.width }) {
                return makeResult(widest, reason: "自动选择最大可见屏")
            }
        }

        return makeResult(screens[0], reason: "默认主屏")
    }

    /// Generates a deterministic signature representing the current display topology
    /// so screen-change notifications only trigger auto-tile when monitors or visible frames genuinely changed.
    public static func topologySignature(for screens: [ScreenDescriptor]) -> String {
        screens
            .sorted { ($0.uuid ?? $0.name, $0.displayID) < ($1.uuid ?? $1.name, $1.displayID) }
            .map { s in
                let f = s.visibleFrameAppKit
                return "\(s.uuid ?? "\(s.displayID)"):\(s.name):\(Int(round(f.minX))),\(Int(round(f.minY))),\(Int(round(f.width)))x\(Int(round(f.height)))"
            }
            .joined(separator: "|")
    }
}
