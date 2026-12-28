// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "AppTunnelProbe",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "TunnelCore"),
        .executableTarget(name: "AppTunnelProbe", dependencies: ["TunnelCore"]),
        .target(name: "ChromeLink"),
        .executableTarget(name: "ChromeBridge", dependencies: ["ChromeLink"]),
        .executableTarget(name: "AppTunnel", dependencies: ["ChromeLink", "TunnelCore"]),
        .testTarget(name: "AppTunnelProbeTests", dependencies: ["AppTunnelProbe", "TunnelCore", "AppTunnel"])
    ]
)
