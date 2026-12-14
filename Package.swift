// swift-tools-version: 6.3

import PackageDescription

let package = Package(
    name: "MCP",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "JSONRPC",
            targets: ["JSONRPC"]
        ),
        .library(
            name: "MCP",
            targets: ["MCP"]
        ),
    ],
    dependencies: [
        .package(
            url: "https://github.com/swift-lco/Primitives.git",
            branch: "master"
        ),
    ],
    targets: [
        .target(
            name: "JSONRPC",
            dependencies: [
                .product(name: "Primitives", package: "Primitives"),
            ]
        ),
        .target(
            name: "MCP",
            dependencies: [
                "JSONRPC",
                .product(name: "Primitives", package: "Primitives"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)

for target in package.targets {
    switch target.type {
    case .regular, .executable, .test, .macro:
        var settings = target.swiftSettings ?? []

        settings.append(
            .treatAllWarnings(as: .error)
        )

        settings.append(
            .unsafeFlags(
                [
                    "-continue-building-after-errors"
                ]
            )
        )

        target.swiftSettings = settings

    case .plugin, .system, .binary:
        break

    @unknown default:
        break
    }
}
