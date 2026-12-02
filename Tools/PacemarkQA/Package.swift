// swift-tools-version: 6.0
import PackageDescription

let package = Package(name: "PacemarkQA", platforms: [.macOS(.v15)], targets: [
    .target(name: "Display", cSettings: [.unsafeFlags(["-fobjc-arc"])]),
    .executableTarget(name: "PacemarkQA", dependencies: ["Display"]),
    .testTarget(name: "PacemarkQATests", dependencies: ["PacemarkQA"])
])
