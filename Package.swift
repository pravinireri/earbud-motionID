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
        .target(name: "MotionIDEvaluation", dependencies: ["MotionIDCore"]),
        .executableTarget(name: "MotionIDEvaluate", dependencies: ["MotionIDEvaluation"]),
        .testTarget(name: "MotionIDCoreTests", dependencies: ["MotionIDCore"]),
        .testTarget(name: "MotionIDEvaluationTests", dependencies: ["MotionIDEvaluation", "MotionIDCore"])
    ]
)
