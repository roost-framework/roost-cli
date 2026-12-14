// swift-tools-version: 6.3

import PackageDescription
#if os(Linux)
import Foundation
#endif

let cli = Target.executableTarget(
    name: "RoostCLI",
    dependencies: [
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
        .product(name: "Noora", package: "Noora"),
    ]
)

let package = Package(
    name: "roost-cli",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .executable(name: "roost", targets: ["RoostCLI"]),
    ],
    dependencies: [
        .package(
            url: "https://github.com/apple/swift-argument-parser",
            from: "1.4.0"
        ),
        .package(
            url: "https://github.com/tuist/Noora",
            .upToNextMajor(from: "0.55.0")
        ),
    ],
    targets: [
        cli,
        .testTarget(name: "RoostCLITests", dependencies: ["RoostCLI"]),
    ]
)

// Match the Swift Build release that writes SwiftPM's cached descriptions.
// Swift 6.4.2 and 6.4.3 shipped the same Swift Build revision.
#if compiler(>=6.4) && !compiler(>=6.4.4) && (os(macOS) || os(Linux))
#if compiler(>=6.4.2)
let revision = "2d847030c63961cb1cf8cbb6ad2bc7245fdfeb09"
#elseif compiler(>=6.4.1)
let revision = "495f7280b7d9a2eba9230d016c1b3d97bd10b2a6"
#else
let revision = "807b9cd2dc7a447cafe9a6612df47f95313f2877"
#endif
#if os(Linux)
// llbuild links these system libraries. Minimal Swift images can still build the CLI.
let canBuildService = ["sqlite3.h", "ncurses.h"].allSatisfy {
    FileManager.default.fileExists(atPath: "/usr/include/" + $0)
}
#else
let canBuildService = true
#endif

if canBuildService {
    package.dependencies.append(.package(url: "https://github.com/swiftlang/swift-build.git", revision: revision))
    package.targets.append(
        .target(
            name: "RoostBuildSession",
            dependencies: [
                .product(name: "SwiftBuild", package: "swift-build"),
                .product(name: "SWBBuildService", package: "swift-build"),
            ]
        )
    )
    cli.dependencies.append("RoostBuildSession")
}
#endif
