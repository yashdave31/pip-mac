// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Pip",
    platforms: [.macOS(.v13)],
    targets: [
        // Tiny always-on menu bar agent: AppKit + Carbon only, to keep idle memory minimal.
        .executableTarget(name: "Pip", path: "Sources/Agent"),
        // The real app (SwiftUI window, capture, upload). Started on demand, quits when idle.
        .executableTarget(name: "PipCore", path: "Sources/Core"),
    ]
)
