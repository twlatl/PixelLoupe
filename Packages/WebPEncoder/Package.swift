// swift-tools-version: 6.0
// The WebP encoder that Export uses (GH-209): libwebp, built by Scripts/build-libwebp.sh into libwebp.xcframework (one
// static arm64 library with SharpYUV and mux), and a small C function that encodes a whole file with it. Only encoding
// is bundled; macOS decodes WebP itself.
import PackageDescription

let package = Package(
    name: "WebPEncoder",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "WebPEncoder", targets: ["WebPEncoder"]),
    ],
    targets: [
        .binaryTarget(name: "libwebp", path: "libwebp.xcframework"),
        .target(name: "WebPEncoder", dependencies: ["libwebp"]),
    ]
)
