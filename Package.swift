// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "SnapWorkbench",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "SnapWorkbench", targets: ["SnapWorkbench"])],
    targets: [
        .executableTarget(name: "SnapWorkbench", path: "Sources/SnapWorkbench"),
        .testTarget(name: "SnapWorkbenchTests", dependencies: ["SnapWorkbench"], path: "Tests/SnapWorkbenchTests")
    ],
    swiftLanguageModes: [.v5]
)
