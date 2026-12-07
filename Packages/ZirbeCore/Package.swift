// swift-tools-version:6.0
// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import PackageDescription

// ZirbeCore is the offline heart of the app: Zirbe-owned domain models, the
// client-side JWZ threading pass that turns a flat list of messages into
// conversations, and (later) the GRDB store. It depends on ZirbeMail only to
// map MailEnvelope values into domain Messages; the conversation model,
// storage, and UX are all ours.
let package = Package(
    name: "ZirbeCore",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(name: "ZirbeCore", targets: ["ZirbeCore"]),
    ],
    dependencies: [
        .package(path: "../ZirbeMail"),
        .package(path: "../ZirbeTrust"),
        // A dependency's exact pin applies only when that package is the root, so the root repeats it: see ZirbeMail/Package.swift.
        .package(url: "https://github.com/apple/swift-nio-imap", exact: "0.3.0"),
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.0.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.17.0"),
        // Klartext owns quote seam detection and trailer synthesis; QuotedText is
        // now the Zirbe-domain adapter over it.
        .package(url: "https://github.com/excelano/klartext", from: "1.10.2"),
    ],
    targets: [
        .target(
            name: "ZirbeCore",
            dependencies: [
                .product(name: "ZirbeMail", package: "ZirbeMail"),
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "Logging", package: "swift-log"),
                .product(name: "Klartext", package: "klartext"),
                .product(name: "ZirbeTrust", package: "ZirbeTrust"),
            ]
        ),
        // macOS-only example: fetch a real INBOX, store it, and print the
        // conversations the store produces. Not part of any app.
        .executableTarget(
            name: "sync-demo",
            dependencies: ["ZirbeCore"]
        ),
        // macOS-only: parse iCalendar files and print what InviteParser read.
        .executableTarget(
            name: "ics-check",
            dependencies: ["ZirbeCore"]
        ),
        .testTarget(
            name: "ZirbeCoreTests",
            dependencies: [
                "ZirbeCore",
                // The fake transports conform to ZirbeMail's protocols directly.
                .product(name: "ZirbeMail", package: "ZirbeMail"),
                .product(name: "ZirbeTrust", package: "ZirbeTrust"),
                .product(name: "Klartext", package: "klartext"),
                .product(name: "KlartextUI", package: "klartext"),
            ],
            // Real, redacted invites for the iCalendar parser.
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v5]
)
