// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "SnapWorkbench",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "SnapWorkbench", targets: ["SnapWorkbench"])],
    dependencies: [.package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1")],
    targets: [
        .executableTarget(name: "SnapWorkbench", dependencies: [.product(name: "Sparkle", package: "Sparkle")], path: "Sources/SnapWorkbench", linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        .testTarget(name: "SnapWorkbenchTests", dependencies: ["SnapWorkbench"], path: "Tests/SnapWorkbenchTests")
    ],
    swiftLanguageModes: [.v5]
)
