// swift-tools-version:5.9
import PackageDescription

// One package, one app per system. Both compile Sources/Core (config, keys, page scripts; the
// scripts and default keys themselves are in shared/). The rest is per system: Sources/Lean is
// the macOS app (AppKit, WKWebView), linux/ the Linux app (GTK 4, WebKitGTK).
#if os(Linux)
let package = Package(
    name: "Lean",
    targets: [
        .systemLibrary(name: "CGtk", path: "linux/CGtk", pkgConfig: "gtk4 webkitgtk-6.0",
                       providers: [.apt(["libgtk-4-dev", "libwebkitgtk-6.0-dev"]), .yum(["gtk4-devel", "webkitgtk6.0-devel"])]),
        .executableTarget(name: "Lean", dependencies: ["CGtk"], path: ".",
                          exclude: ["Sources/Lean", "linux/CGtk", "linux/arch", "linux/build.sh", "linux/lean.desktop", "linux/apparmor-lean", "shared",
                                    "scripts", "bench", "docs", "site", "Resources", "README.md", "build.sh"],
                          sources: ["Sources/Core", "linux/Lean"])
    ]
)
#else
let package = Package(
    name: "Lean",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "Lean", path: "Sources", sources: ["Core", "Lean"])
    ]
)
#endif
