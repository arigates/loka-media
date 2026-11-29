// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MediaProcessor",
    platforms: [.macOS(.v14)],
    targets: [
        // Pure processing engine: no UI, reusable and testable from the command line.
        // libwebp's encoder (macOS cannot write WebP itself). Needs `brew install webp` to build.
        .systemLibrary(name: "CWebP"),
        .target(
            name: "MediaCore",
            dependencies: ["CWebP"],
            // Linked statically so the finished app has no dependency on Homebrew.
            linkerSettings: [.unsafeFlags(["/opt/homebrew/lib/libwebp.a", "/opt/homebrew/lib/libsharpyuv.a"])]
        ),
        // The SwiftUI app.
        .executableTarget(name: "MediaProcessor", dependencies: ["MediaCore"]),
        // Command-line smoke test for the engine.
        .executableTarget(name: "SelfTest", dependencies: ["MediaCore"]),
    ]
)
