// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "RoostBuildSession",
    platforms: [.macOS(.v15)],
    dependencies: [
        // swift-6.4.0-RELEASE. The build description format is toolchain-specific.
        .package(url: "https://github.com/swiftlang/swift-build.git", revision: "807b9cd2dc7a447cafe9a6612df47f95313f2877"),
    ],
    targets: [
        .executableTarget(name: "RoostBuildSession", dependencies: [
            .product(name: "SwiftBuild", package: "swift-build"),
            .product(name: "SWBBuildService", package: "swift-build"),
        ]),
    ]
)
