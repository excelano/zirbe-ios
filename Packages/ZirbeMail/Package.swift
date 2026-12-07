// swift-tools-version:6.0
// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import PackageDescription

// ZirbeMail is Zirbe's thin adapter over Cocoanetics/SwiftMail. SwiftMail does
// the IMAP/SMTP work; ZirbeMail exposes only the Zirbe-owned value types the
// rest of the app uses, so the underlying engine stays swappable.
let package = Package(
    name: "ZirbeMail",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(name: "ZirbeMail", targets: ["ZirbeMail"]),
    ],
    dependencies: [
        // SwiftMail 1.18.0, by its commit: it pins swift-nio-imap to an unreleased
        // revision, which SwiftPM refuses beneath a version requirement.
        .package(url: "https://github.com/Cocoanetics/SwiftMail", revision: "3b09f6e7de8273c19fb5c8f296cd2bdecc55c99e"),
        // Klartext reduces an HTML body to text (MailEngine's fetch path). Content
        // only, on-device, SwiftSoup-backed.
        .package(url: "https://github.com/excelano/klartext", from: "1.10.2"),
    ],
    targets: [
        .target(
            name: "ZirbeMail",
            dependencies: [
                .product(name: "SwiftMail", package: "SwiftMail"),
                .product(name: "Klartext", package: "klartext"),
            ]
        ),
        // macOS-only example. Exercises the adapter against a real account
        // using IMAP_* environment variables; not part of any app.
        .executableTarget(
            name: "imap-demo",
            dependencies: ["ZirbeMail"]
        ),
        // macOS-only: dump recent messages' iCalendar parts as parser fixtures.
        .executableTarget(
            name: "ics-dump",
            dependencies: [.product(name: "SwiftMail", package: "SwiftMail")]
        ),
        .testTarget(
            name: "ZirbeMailTests",
            dependencies: [
                "ZirbeMail",
                // The attachment tests build SwiftMail MessagePart fixtures to
                // exercise the adapter's MIME-structure extraction directly.
                .product(name: "SwiftMail", package: "SwiftMail"),
            ]
        ),
    ],
    swiftLanguageModes: [.v5]
)
