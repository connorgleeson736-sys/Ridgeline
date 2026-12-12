// swift-tools-version:5.9
// The app's pure logic (Razorback/Core) as a package, so it builds and its tests run
// on Linux too (`swift test` in native-wgpu/ios); the app compiles the same files.
import PackageDescription

let package = Package(
    name: "RazorbackCore",
    products: [.library(name: "RazorbackCore", targets: ["RazorbackCore"])],
    targets: [
        .target(name: "RazorbackCore", path: "Razorback/Core"),
        .testTarget(name: "CoreTests", dependencies: ["RazorbackCore"], path: "CoreTests"),
    ]
)
