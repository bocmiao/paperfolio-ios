// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ScanBenchmark",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../../FlatlyCore")],
    targets: [
        .executableTarget(name: "ScanBenchmark",
                          dependencies: [.product(name: "FlatlyCore", package: "FlatlyCore")])
    ]
)
