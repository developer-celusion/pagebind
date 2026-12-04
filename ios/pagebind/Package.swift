// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "pagebind",
    platforms: [
        .iOS("14.0")
    ],
    products: [
        .library(name: "pagebind", targets: ["pagebind"])
    ],
    dependencies: [],
    targets: [
        .target(
            name: "pagebind",
            dependencies: [],
            resources: [
                .process("PrivacyInfo.xcprivacy")
            ]
        )
    ]
)
