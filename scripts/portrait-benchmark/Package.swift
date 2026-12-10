// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PortraitBenchmark",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../../FlatlyCore")],
    targets: [
        .executableTarget(name: "PortraitBenchmark",
                          dependencies: [.product(name: "FlatlyCore", package: "FlatlyCore")])
    ]
)
