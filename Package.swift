// swift-tools-version: 5.8
import PackageDescription

let package = Package(
    name: "Kagi",
    platforms: [
        .macOS(.v13)
    ],
    dependencies: [
        .package(url: "https://github.com/Bouke/HAP.git", branch: "master")
    ],
    targets: [
        .executableTarget(
            name: "Kagi",
            dependencies: [
                .product(name: "HAP", package: "HAP")
            ]
        )
    ]
)
