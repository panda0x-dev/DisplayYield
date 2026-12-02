// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DisplayYield",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "DisplayYield", targets: ["DisplayYield"])
    ],
    targets: [
        .executableTarget(
            name: "DisplayYield",
            path: "Sources/DisplayYield",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("IOKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement")
            ]
        )
    ]
)
