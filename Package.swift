// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "deslopify",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Deslopify", targets: ["Deslopify"]),
        .executable(name: "deslop", targets: ["deslop"]),
    ],
    targets: [
        .target(name: "DeslopCore", resources: [.copy("Resources")]),
        .executableTarget(name: "deslop", dependencies: ["DeslopCore"]),
        .executableTarget(name: "Deslopify", dependencies: ["DeslopCore"]),
    ],
    swiftLanguageModes: [.v5]
)
