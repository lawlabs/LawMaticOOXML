// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "LawMaticOOXML",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "LawMaticOOXML", targets: ["LawMaticOOXML"])
    ],
    dependencies: [
        .package(
            url: "https://github.com/weichsel/ZIPFoundation.git",
            exact: "0.9.20"
        )
    ],
    targets: [
        .target(
            name: "LawMaticOOXML",
            dependencies: ["ZIPFoundation"]
        ),
        .testTarget(
            name: "LawMaticOOXMLTests",
            dependencies: ["LawMaticOOXML", "ZIPFoundation"]
        )
    ]
)
