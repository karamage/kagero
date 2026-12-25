// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Kagero",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "Kagero", targets: ["Kagero"]),
        .executable(name: "kagero", targets: ["kagero-cli"]),
        .executable(name: "KageroViewer", targets: ["KageroViewer"]),
    ],
    targets: [
        // Shaders are copied verbatim and compiled at run time, so the package builds with
        // the Command Line Tools alone — no Xcode, no Metal toolchain, no dependencies.
        .target(name: "Kagero", resources: [.copy("Shaders")]),
        .target(name: "KageroGallery", dependencies: ["Kagero"]),
        .executableTarget(name: "kagero-cli", dependencies: ["Kagero", "KageroGallery"]),
        .executableTarget(name: "KageroViewer", dependencies: ["Kagero", "KageroGallery"]),
        .testTarget(name: "KageroTests", dependencies: ["Kagero", "KageroGallery"]),
    ]
)
