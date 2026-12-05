// swift-tools-version:6.0
// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import PackageDescription

let package = Package(
    name: "ZirbeTrust",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(name: "ZirbeTrust", targets: ["ZirbeTrust"]),
    ],
    targets: [
        .target(name: "ZirbeTrust"),
        .testTarget(
            name: "ZirbeTrustTests",
            dependencies: ["ZirbeTrust"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
