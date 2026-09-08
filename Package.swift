// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "LawMaticOOXML",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "LawMaticOOXML", targets: ["LawMaticOOXML"]),
        .library(name: "LegalDocumentKit", targets: ["LegalDocumentKit"])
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
        .target(
            name: "LegalDocumentKit",
            dependencies: ["LawMaticOOXML"]
        ),
        .testTarget(
            name: "LegalDocumentKitTests",
            dependencies: ["LegalDocumentKit", "LawMaticOOXML", "ZIPFoundation"],
            resources: [.copy("Templates")]
        ),
        .testTarget(
            name: "LawMaticOOXMLTests",
            dependencies: ["LawMaticOOXML", "ZIPFoundation"]
        )
    ]
)
