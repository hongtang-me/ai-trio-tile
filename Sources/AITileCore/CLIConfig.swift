import Foundation

public struct CLIOptions: Equatable, Sendable {
    public var verbose = false
    public var forceTwoColumns = false
    public var forceThreeColumns = false
    public var forceQuad = false
    public var tileNow = false
    public var dryRun = false
    public var showStatus = false
    public var noAutoLaunch = false
    public var presetQuery: String? = nil
    public var displayQuery: String? = nil
    public var renderUIPreviewDir: String? = nil
    public var runUnitTests = false
    public var showHelp = false

    public init() {}

    /// True if the process should execute a one-shot CLI action and exit,
    /// rather than launching the persistent menu bar app UI.
    public var isOneShotCLI: Bool {
        showHelp
            || runUnitTests
            || showStatus
            || dryRun
            || tileNow
            || forceTwoColumns
            || forceThreeColumns
            || forceQuad
            || presetQuery != nil
            || renderUIPreviewDir != nil
    }
}

public enum CLIParser {
    public static func parse(_ args: [String]) -> CLIOptions {
        var opts = CLIOptions()
        var i = 1
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--verbose", "-v":
                opts.verbose = true
            case "--2":
                opts.forceTwoColumns = true
            case "--3":
                opts.forceThreeColumns = true
            case "--4", "--quad":
                opts.forceQuad = true
            case "--tile":
                opts.tileNow = true
            case "--dry-run":
                opts.dryRun = true
            case "--status":
                opts.showStatus = true
            case "--no-launch":
                opts.noAutoLaunch = true
            case "--unit-test":
                opts.runUnitTests = true
            case "-h", "--help":
                opts.showHelp = true
            case "--display":
                if i + 1 < args.count {
                    let next = args[i + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !next.isEmpty {
                        opts.displayQuery = next
                    }
                    i += 1
                }
            case "--preset":
                if i + 1 < args.count {
                    let next = args[i + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !next.isEmpty {
                        opts.presetQuery = next
                    }
                    i += 1
                }
            case "--render-ui-preview":
                if i + 1 < args.count {
                    let next = args[i + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !next.isEmpty {
                        opts.renderUIPreviewDir = next
                    }
                    i += 1
                }
            default:
                if arg.hasPrefix("--display=") {
                    let value = String(arg.dropFirst("--display=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !value.isEmpty {
                        opts.displayQuery = value
                    }
                } else if arg.hasPrefix("--preset=") {
                    let value = String(arg.dropFirst("--preset=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !value.isEmpty {
                        opts.presetQuery = value
                    }
                } else if arg.hasPrefix("--render-ui-preview=") {
                    let value = String(arg.dropFirst("--render-ui-preview=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !value.isEmpty {
                        opts.renderUIPreviewDir = value
                    }
                }
            }
            i += 1
        }
        return opts
    }

    public static let usageText: String = """
    AI Trio Tile / AI四分屏 (v2.1) — Native macOS Quad & Trio Window Tiler Menu Bar App

    Usage:
      AITrioTile                  Launch persistent macOS menu bar app (default)
      AITrioTile [options]        Run a one-shot CLI command and exit

    Options:
      --4, --quad         Tile the default 2×2 quad preset (抖音 / Codex / Antigravity / Orca)
      --3                 Tile the classic 3-column preset (Codex / Gemini / Antigravity)
      --2                 Tile the classic 2-column preset (Codex / Antigravity, hides Gemini)
      --tile              Tile the currently active saved preset immediately
      --preset <name>     Tile a saved preset whose name contains <name>
      --display <name>    Override target display by localized name substring
      --no-launch         Do not auto-launch apps that are not currently running
      --status            Print Accessibility trust, displays, active preset, and live window frames
      --dry-run           Compute target rects and report without moving any windows
      --verbose, -v       Print diagnostic logs and final window frames
      --unit-test         Run built-in geometry/config self-check without touching desktop windows
      -h, --help          Show this help message
    """
}
