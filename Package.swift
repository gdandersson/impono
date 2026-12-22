// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Impono",
    defaultLocalization: "en",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "ImponoCore", targets: ["ImponoCore"])],
    dependencies: [.package(url: "https://github.com/Lakr233/libssh2-spm.git", exact: "2.0.3")],
    targets: [
        .target(name: "ImponoCore", path: "Core"),
        .testTarget(name: "ImponoCoreTests", dependencies: ["ImponoCore"])
    ]
)

#if os(macOS)
package.targets += [
    .executableTarget(name: "Impono", dependencies: ["ImponoCore", .product(name: "CSSH2", package: "libssh2-spm")], path: "App", resources: [.process("Localization")]),
    .testTarget(name: "ImponoTests", dependencies: ["Impono", "ImponoCore"])
]
#endif
