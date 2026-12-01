// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacMonitor",
    platforms: [.macOS(.v14)],
    targets: [
        // 只有一个头文件：声明系统自带的 libIOReport 里的函数（苹果没有公开头文件）。
        .target(
            name: "CIOReport",
            linkerSettings: [.linkedLibrary("IOReport")]
        ),
        .target(
            name: "MonitorCore",
            dependencies: ["CIOReport"],
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("SystemConfiguration"), .linkedFramework("CoreWLAN")]
        ),
        .executableTarget(
            name: "MacMonitor",
            dependencies: ["MonitorCore"]
        ),
        .testTarget(
            name: "MonitorCoreTests",
            dependencies: ["MonitorCore"]
        ),
    ],
    swiftLanguageModes: [.v5]
)
