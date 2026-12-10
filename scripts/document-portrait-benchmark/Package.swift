// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DocumentPortraitBenchmark",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../../FlatlyCore")],
    targets: [
        .executableTarget(name: "DocumentPortraitBenchmark",
                          dependencies: [.product(name: "FlatlyCore", package: "FlatlyCore")])
    ]
)
