// swift-tools-version: 6.3

import PackageDescription

let package = Package(
    name: "MCPTests",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(
            name: "t_mcp",
            targets: ["MCPTestFlows"]
        ),
    ],
    dependencies: [
        .package(
            url: "https://github.com/swift-tooling/TestFlows.git",
            branch: "master"
        ),
        .package(
            url: "https://github.com/swift-lco/Primitives.git",
            branch: "master"
        ),
        .package(path: ".."),
    ],
    targets: [
        .executableTarget(
            name: "MCPTestFlows",
            dependencies: [
                .product(name: "MCP", package: "MCP"),
                .product(name: "JSONRPC", package: "MCP"),
                .product(name: "Primitives", package: "Primitives"),
                .product(name: "TestFlows", package: "TestFlows"),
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

        target.swiftSettings = settings

    case .plugin, .system, .binary:
        break

    @unknown default:
        break
    }
}
