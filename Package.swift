// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Masthead",
    platforms: [.macOS(.v14)],
    targets: [
        // Shared by the app and the hook helper: wire format, payload parsing, hook output, socket helpers.
        .target(name: "MastheadCore"),
        // The notch app.
        .executableTarget(name: "Masthead", dependencies: ["MastheadCore"]),
        // The small command Claude Code runs as a hook; it asks the app and prints the answer.
        .executableTarget(name: "notch-hook", dependencies: ["MastheadCore"]),
        // Checks for MastheadCore. The command line tools ship no XCTest, so this stands in for `swift test`.
        .executableTarget(name: "masthead-selftest", dependencies: ["MastheadCore"]),
    ]
)
