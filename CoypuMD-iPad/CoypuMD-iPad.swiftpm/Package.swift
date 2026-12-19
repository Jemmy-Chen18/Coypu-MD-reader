// swift-tools-version: 5.9

import PackageDescription
import AppleProductTypes

let package = Package(
    name: "CoypuMD-iPad",
    defaultLocalization: "zh-Hans",
    platforms: [
        .iOS("17.0")
    ],
    products: [
        .iOSApplication(
            name: "Coypu MD",
            targets: ["AppModule"],
            bundleIdentifier: "com.coypumd.ipad",
            teamIdentifier: "",
            displayVersion: "1.0.0",
            bundleVersion: "1",
            appIcon: .asset("AppIcon"),
            accentColor: .presetColor(.blue),
            supportedDeviceFamilies: [
                .pad,
                .phone
            ],
            supportedInterfaceOrientations: [
                .portrait,
                .landscapeRight,
                .landscapeLeft,
                .portraitUpsideDown
            ],
            additionalInfoPlistContentFilePath: "Info-Extra.plist"
        )
    ],
    targets: [
        .executableTarget(
            name: "AppModule",
            path: "Sources",
            resources: [
                .copy("Resources/WebAssets"),
                .copy("Resources/SampleOCR")
            ]
        )
    ]
)
