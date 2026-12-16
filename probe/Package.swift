// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "btprobe",
    platforms: [.macOS(.v13)],
    products: [.library(name: "ProbeCore", targets: ["ProbeCore"])],
    targets: [
        .target(name: "ProbeCore"),
        .executableTarget(
            name: "btprobe",
            dependencies: ["ProbeCore"],
            exclude: ["Info.plist"],
            // macOS wants a Bluetooth usage text; a command-line tool carries it inside the binary.
            linkerSettings: [.unsafeFlags([
                "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                "-Xlinker", "\(Context.packageDirectory)/Sources/btprobe/Info.plist",
            ])]
        ),
        .testTarget(name: "ProbeCoreTests", dependencies: ["ProbeCore"]),
    ]
)
