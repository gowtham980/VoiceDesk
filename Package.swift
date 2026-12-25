// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "VoiceDesk", platforms: [.macOS(.v26)],
  targets: [
    .executableTarget(name: "VoiceDesk"),
    .testTarget(name: "VoiceDeskTests", dependencies: ["VoiceDesk"]),
  ], swiftLanguageModes: [.v5])
