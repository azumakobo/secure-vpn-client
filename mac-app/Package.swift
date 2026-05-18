// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VPNGateOneClick",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(
            name: "VPNGateOneClick",
            targets: ["VPNGateOneClick"]
        )
    ],
    targets: [
        .executableTarget(
            name: "VPNGateOneClick",
            path: ".",
            exclude: ["README_APP.md", "Info.plist", "build_app.sh", "VPNGateOneClick.app"],
            sources: ["Sources"],
            resources: [
                .copy("Resources")
            ]
        )
    ]
)
