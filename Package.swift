// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MotionID",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "MotionIDCore", targets: ["MotionIDCore"]),
        .executable(name: "motionid-evaluate", targets: ["MotionIDEvaluate"])
    ],
    targets: [
        .target(name: "MotionIDCore"),
        .executableTarget(name: "MotionIDEvaluate", dependencies: ["MotionIDCore"]),
        .testTarget(name: "MotionIDCoreTests", dependencies: ["MotionIDCore"])
    ]
)
