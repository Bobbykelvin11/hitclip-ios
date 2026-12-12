// swift-tools-version:5.9
// Lets CI (and any Mac or Linux box) run the HitClip core tests with `swift test`.
// The iOS app itself is built by XcodeGen + xcodebuild (Shared/Core is compiled straight into it).
import PackageDescription

let package = Package(
    name: "HitClipCore",
    platforms: [.macOS(.v13), .iOS(.v16)],
    targets: [
        .target(name: "HitClipCore", path: "Shared/Core"),
        .testTarget(name: "HitClipCoreTests", dependencies: ["HitClipCore"], path: "Tests/HitClipCoreTests"),
    ]
)
