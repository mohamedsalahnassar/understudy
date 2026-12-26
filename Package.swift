// swift-tools-version:6.0
import PackageDescription

// Module map (see docs/development/architecture.md):
//   UnderstudyCore  – shared value types + protocols (no deps). The contract every module codes against.
//   PlaybookKit     – .feature.md (YAML front-matter + Markdown-with-Gherkin) parser, importers, converters.
//   DeviceKit       – device drivers: iOS simulator (simctl + an XCTest helper), Android (adb + a companion app).
//   ModelKit        – model providers per lane: heuristic, MLX sidecar (local), Codex CLI (frontier).
//   ReportKit       – RunResult -> HTML, JUnit, CTRF, Markdown, Allure, …
//   DesignSystem    – generated tokens (from design/tokens.json) for the reports.
//   GovernanceKit   – for organisations: policy lock, egress records, audit chain, signed run manifests, roles.
//   ToolKit         – tool catalogue (.suite/tools.yaml): script/OpenAPI/MCP adapters, tool search, policy, secrets, audit.
//   Engine          – orchestrator: step executor, lane router, settle, decision memory, evidence.
//   UnderstudyMCP   – Model Context Protocol server (stdio) for coding agents.
//   UnderstudyCLI   – the `understudy` command.
let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
  name: "Understudy",
  platforms: [.macOS("15.0")],
  products: [
    .executable(name: "understudy", targets: ["UnderstudyCLI"]),
    .library(name: "Engine", targets: ["Engine"]),
  ],
  dependencies: [
    .package(url: "https://github.com/jpsim/Yams.git", from: "5.1.0"),
    .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
  ],
  targets: [
    .target(name: "UnderstudyCore", swiftSettings: v5),
    .target(name: "PlaybookKit", dependencies: ["UnderstudyCore", .product(name: "Yams", package: "Yams")], swiftSettings: v5),
    .target(name: "DeviceKit", dependencies: ["UnderstudyCore"], swiftSettings: v5),
    .target(name: "GovernanceKit", dependencies: ["UnderstudyCore", .product(name: "Yams", package: "Yams")], swiftSettings: v5),
    .target(name: "ModelKit", dependencies: ["UnderstudyCore", "GovernanceKit"], swiftSettings: v5),
    .target(name: "DesignSystem", swiftSettings: v5),
    .target(name: "ReportKit", dependencies: ["UnderstudyCore", "DesignSystem", "GovernanceKit"], swiftSettings: v5),
    .target(name: "ToolKit", dependencies: ["UnderstudyCore", "GovernanceKit", .product(name: "Yams", package: "Yams")], swiftSettings: v5),
    .target(name: "Engine", dependencies: ["UnderstudyCore", "PlaybookKit", "DeviceKit", "ModelKit", "ReportKit", "ToolKit", "GovernanceKit"], swiftSettings: v5),
    .executableTarget(name: "UnderstudyCLI", dependencies: ["Engine", "PlaybookKit", "UnderstudyMCP", .product(name: "ArgumentParser", package: "swift-argument-parser")], swiftSettings: v5),
    .target(name: "UnderstudyMCP", dependencies: ["UnderstudyCore", "DeviceKit", "Engine", "PlaybookKit"], swiftSettings: v5),
    .testTarget(name: "PlaybookKitTests", dependencies: ["PlaybookKit"], resources: [.copy("Fixtures")], swiftSettings: v5),
    .testTarget(name: "EngineTests", dependencies: ["Engine"], swiftSettings: v5),
    .testTarget(name: "ReportKitTests", dependencies: ["ReportKit"], swiftSettings: v5),
    .testTarget(name: "ModelKitTests", dependencies: ["ModelKit"], swiftSettings: v5),
    .testTarget(name: "DeviceKitTests", dependencies: ["DeviceKit"], swiftSettings: v5),
    .testTarget(name: "GovernanceKitTests", dependencies: ["GovernanceKit"], swiftSettings: v5),
    .testTarget(name: "ToolKitTests", dependencies: ["ToolKit"], exclude: ["Fixtures"], swiftSettings: v5),
    .testTarget(name: "UnderstudyMCPTests", dependencies: ["UnderstudyMCP", "UnderstudyCLI"], swiftSettings: v5),
  ]
)
