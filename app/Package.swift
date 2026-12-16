// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "KPlugCPS",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../probe")],
    targets: [
        .target(name: "KPlugUI", dependencies: [.product(name: "ProbeCore", package: "probe")]),
        .executableTarget(name: "KPlugCPS", dependencies: ["KPlugUI"]),
        .testTarget(name: "KPlugTests", dependencies: ["KPlugUI", .product(name: "ProbeCore", package: "probe")]),
    ]
)
