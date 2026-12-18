// swift-tools-version:5.9
// Everything that isn't a screen: plain Swift, so it is built and tested on Linux too.
import PackageDescription

let package = Package(
    name: "StashKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "StashKit", targets: ["StashKit"])],
    targets: [
        // Apple's systems have their own SQLite3 module.
        .systemLibrary(name: "CSQLite", providers: [.apt(["libsqlite3-dev"])]),
        .target(name: "StashKit", dependencies: [.target(name: "CSQLite", condition: .when(platforms: [.linux]))]),
        .testTarget(name: "StashKitTests", dependencies: ["StashKit"], resources: [.copy("Fixtures")]),
    ]
)
