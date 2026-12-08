// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "LawMaticOOXML",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        .library(name: "LawMaticOOXML", targets: ["LawMaticOOXML"]),
        .library(name: "LawMaticOOXMLCore", targets: ["LawMaticOOXMLCore"]),
        .library(name: "LegalDocumentKit", targets: ["LegalDocumentKit"])
    ],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.20")
    ],
    targets: [
        .target(name: "LawMaticOOXML", dependencies: ["LawMaticOOXMLCore"]),
        .target(name: "LawMaticOOXMLCore", dependencies: ["ZIPFoundation"]),
        .target(
            name: "LegalDocumentKit",
            dependencies: [
                "LawMaticOOXMLCore",
                // Existing macOS consumers import the editor module through this product.
                .target(name: "LawMaticOOXML", condition: .when(platforms: [.macOS]))
            ]
        ),
        .testTarget(
            name: "LegalDocumentKitTests",
            dependencies: ["LegalDocumentKit", "LawMaticOOXMLCore"],
            resources: [.copy("Templates")]
        ),
        .testTarget(
            name: "LawMaticOOXMLTests",
            dependencies: ["LawMaticOOXML", "ZIPFoundation"]
        ),
        .testTarget(name: "LawMaticOOXMLCoreTests", dependencies: ["LawMaticOOXMLCore"])
    ]
)
