// swift-tools-version: 6.0
import Foundation
import PackageDescription

let cltTestingPluginDir = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let testSwiftSettings: [SwiftSetting] = FileManager.default.fileExists(
    atPath: cltTestingPluginDir + "/libTestingMacros.dylib"
) ? [.unsafeFlags(["-plugin-path", cltTestingPluginDir])] : []

let package = Package(
    name: "AITrioTile",
    platforms: [
        .macOS(.v13),
    ],
    products: [
        .library(
            name: "AITileCore",
            targets: ["AITileCore"]
        ),
        .executable(
            name: "AITrioTile",
            targets: ["AITrioTile"]
        ),
    ],
    targets: [
        .target(
            name: "AITileCore",
            path: "Sources/AITileCore"
        ),
        .executableTarget(
            name: "AITrioTile",
            dependencies: ["AITileCore"],
            path: "Sources/AITrioTile",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        .testTarget(
            name: "AITileCoreTests",
            dependencies: ["AITileCore"],
            path: "Tests/AITileCoreTests",
            swiftSettings: testSwiftSettings
        ),
    ]
)
