// swift-tools-version: 5.9
import Foundation
import PackageDescription

// El motor se compila aparte con cmake (engine/build).
let engine = URL(fileURLWithPath: Context.packageDirectory).appendingPathComponent("../../engine/build").standardized.path

let package = Package(
    name: "PipoBox",
    platforms: [.macOS(.v14)],
    targets: [
        .systemLibrary(name: "CPipoBox", path: "Sources/CPipoBox"),
        .executableTarget(
            name: "PipoBox",
            dependencies: ["CPipoBox"],
            path: "Sources/PipoBox",
            linkerSettings: [.unsafeFlags(["-L", engine,
                                           "-Xlinker", "-rpath", "-Xlinker", engine,
                                           "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        )
    ]
)
