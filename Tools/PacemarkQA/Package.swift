// swift-tools-version: 6.0
import PackageDescription

let package = Package(name: "PacemarkQA", platforms: [.macOS(.v15)], dependencies: [
    .package(name: "Pacemark", path: "../..")
], targets: [
    .target(name: "Display", cSettings: [.unsafeFlags(["-fobjc-arc"])]),
    .executableTarget(name: "PacemarkQA", dependencies: [
        "Display", .product(name: "PacemarkSharedUI", package: "Pacemark")
    ]),
    .testTarget(name: "PacemarkQATests", dependencies: ["PacemarkQA"])
])
