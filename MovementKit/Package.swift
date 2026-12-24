// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MovementKit",
    platforms: [.iOS(.v17), .tvOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "MovementKit", targets: ["MotionCore", "Arena", "MotionCapture", "GameCore", "GameRender", "PoseLink", "VideoLink"]),
    ],
    targets: [
        // Pure tracking math: no camera, no UI, fully testable.
        .target(name: "MotionCore"),
        // Space, bodies and solid things: one coordinate system for graphics and collisions.
        .target(name: "Arena", dependencies: ["MotionCore"]),
        // Camera and Apple Vision body detection.
        .target(name: "MotionCapture", dependencies: ["MotionCore"]),
        // Game rules, charts and scoring.
        .target(name: "GameCore", dependencies: ["Arena", "MotionCore"]),
        // Draws a game snapshot. Knows nothing about cameras or networking.
        .target(name: "GameRender", dependencies: ["Arena", "GameCore", "MotionCore"]),
        // Sends small packets from the phone to a TV app on the same network.
        .target(name: "PoseLink"),
        // Mac tool that measures the real detector + tracker against known joint positions.
        .executableTarget(name: "trackbench", dependencies: ["GameCore", "MotionCore", "MotionCapture"], swiftSettings: [.swiftLanguageMode(.v5)]),
        // Camera pictures from the phone to the Mac: hardware codec, pieces, pairing with bodies. Knows no sockets.
        .target(name: "VideoLink", dependencies: ["MotionCore"]),
        // Mac tool that measures the video link over loopback with drawn figures. Uses no camera.
        .executableTarget(name: "linkbench", dependencies: ["MotionCore", "MotionCapture", "PoseLink", "VideoLink"], swiftSettings: [.swiftLanguageMode(.v5)]),
        // Mac tool that draws the games without a window or a camera: pictures, films and speed.
        .executableTarget(name: "stagebench", dependencies: ["Arena", "GameCore", "GameRender", "MotionCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "MotionCoreTests", dependencies: ["MotionCore"]),
        .testTarget(name: "ArenaTests", dependencies: ["Arena", "MotionCore"]),
        .testTarget(name: "GameCoreTests", dependencies: ["Arena", "GameCore", "MotionCore"]),
        .testTarget(name: "PoseLinkTests", dependencies: ["PoseLink"]),
        .testTarget(name: "VideoLinkTests", dependencies: ["VideoLink", "PoseLink", "MotionCore"]),
        .testTarget(name: "GameRenderTests", dependencies: ["Arena", "GameCore", "GameRender", "MotionCore"]),
    ]
)
