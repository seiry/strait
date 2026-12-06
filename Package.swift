// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Strait",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Strait", targets: ["Strait"]),
        .executable(name: "strait-e2e", targets: ["StraitE2E"]),
        .executable(name: "strait-feel-e2e", targets: ["StraitFeelE2E"]),
    ],
    targets: [
        .target(name: "StraitCore"),
        .target(
            name: "VirtualDisplay",
            cSettings: [.unsafeFlags(["-fobjc-arc"])],
            linkerSettings: [.linkedFramework("CoreGraphics"), .linkedFramework("Foundation")]
        ),
        .target(name: "CShims", linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("ApplicationServices")]),
        .executableTarget(
            name: "Strait",
            dependencies: ["StraitCore", "CShims"],
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("ApplicationServices")]
        ),
        .executableTarget(
            name: "StraitE2E",
            dependencies: ["StraitCore", "CShims", "VirtualDisplay"],
            path: "Sources/strait-e2e",
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("ApplicationServices")]
        ),
        .executableTarget(
            name: "StraitFeelE2E",
            dependencies: ["StraitCore", "CShims"],
            path: "Sources/strait-feel-e2e",
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("ApplicationServices")]
        ),
    ],
    swiftLanguageModes: [.v5]
)
