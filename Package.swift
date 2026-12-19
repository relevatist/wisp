// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Wisp",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .library(name: "WispCore", targets: ["WispCore"]),
        .executable(name: "Wisp", targets: ["Wisp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio", from: "2.64.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl", from: "2.24.0"),
        .package(url: "https://github.com/apple/swift-nio-imap.git", from: "0.5.0"),
        .package(url: "https://github.com/apple/swift-nio-transport-services.git", from: "1.20.0"),
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
    ],
    targets: [
        .target(
            name: "WispCore",
            dependencies: [
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "NIOIMAP", package: "swift-nio-imap"),
                .product(name: "NIOTransportServices", package: "swift-nio-transport-services"),
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
        .executableTarget(
            name: "Wisp",
            dependencies: [
                "WispCore",
            ]
        ),
        .testTarget(
            name: "WispTests",
            dependencies: [
                "WispCore",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOEmbedded", package: "swift-nio"),
                .product(name: "NIOIMAP", package: "swift-nio-imap"),
            ]
        ),
    ]
)
