// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MarinerKit",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
        .tvOS(.v18),
    ],
    products: [
        .library(name: "MarinerKit", targets: ["MarinerKit"]),
    ],
    targets: [
        .target(
            name: "MarinerKit",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "MarinerKitTests",
            dependencies: ["MarinerKit"],
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
