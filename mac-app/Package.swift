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
            exclude: [
                "README_APP.md",
                "INSTALL.md",
                "INSTALL_JA.txt",
                "Info.plist",
                "VERSION",
                "build_app.sh",
                "package_app.sh",
                "install_dependencies.sh",
                "scripts",
                "dist",
                "VPNGateOneClick.app",
            ],
            sources: ["Sources"],
            resources: [
                .copy("Resources")
            ]
        )
    ]
)
