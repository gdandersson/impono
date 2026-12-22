// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Impono",
    defaultLocalization: "en",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "ImponoCore", targets: ["ImponoCore"])],
    targets: [
        .target(name: "ImponoCore", path: "Core"),
        .testTarget(name: "ImponoCoreTests", dependencies: ["ImponoCore"])
    ]
)

#if os(macOS)
package.targets += [
    .executableTarget(name: "Impono", dependencies: ["ImponoCore"], path: "App", resources: [.process("Localization")]),
    .testTarget(name: "ImponoTests", dependencies: ["Impono", "ImponoCore"])
]
#endif
