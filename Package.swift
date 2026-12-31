// swift-tools-version: 6.2
import PackageDescription

// Approachable concurrency on every target (Swift 6 language mode is set package-wide).
let concurrency: [SwiftSetting] = [
  .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
  .enableUpcomingFeature("InferIsolatedConformances"),
]
// UI code defaults to the main actor; libraries, the daemon, and the CLI stay nonisolated.
let mainActorDefault: [SwiftSetting] = concurrency + [.defaultIsolation(MainActor.self)]

let package = Package(
  name: "b4app",
  platforms: [.macOS(.v26), .iOS(.v26)],
  products: [
    .library(name: "WorkspaceProtocol", targets: ["WorkspaceProtocol"]),
    .library(name: "WorkspaceClient", targets: ["WorkspaceClient"]),
    .library(name: "StreamingMarkdown", targets: ["StreamingMarkdown"]),
    .library(name: "CodeHighlight", targets: ["CodeHighlight"]),
    .library(name: "WorkspaceSecrets", targets: ["WorkspaceSecrets"]),
    .library(name: "WorkspaceSync", targets: ["WorkspaceSync"]),
    .library(name: "WorkspaceMirror", targets: ["WorkspaceMirror"]),
    .library(name: "WorkspacePlatform", targets: ["WorkspacePlatform"]),
    .library(name: "WorkspaceStorage", targets: ["WorkspaceStorage"]),
    .library(name: "CodexAdapter", targets: ["CodexAdapter"]),
    .library(name: "ClaudeAdapter", targets: ["ClaudeAdapter"]),
    .library(name: "B4Adapter", targets: ["B4Adapter"]),
    .library(name: "Coordinator", targets: ["Coordinator"]),
    .library(name: "NIOTransport", targets: ["NIOTransport"]),
    .library(name: "WorkspaceUI", targets: ["WorkspaceUI"]),
    .executable(name: "b4app-coordinator", targets: ["CoordinatorMain"]),
    .executable(name: "agent-workspace", targets: ["AgentWorkspaceCLI"]),
  ],
  dependencies: [
    .package(url: "https://github.com/apple/swift-nio.git", from: "2.104.0"),
    .package(url: "https://github.com/apple/swift-nio-extras.git", from: "1.35.0"),
    .package(url: "https://github.com/swiftlang/swift-subprocess.git", from: "1.0.2"),
    .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.2"),
  ],
  targets: [
    // Runtime-neutral: Foundation only, links on iOS.
    .target(name: "WorkspaceProtocol", swiftSettings: concurrency),
    .target(name: "WorkspaceClient", dependencies: ["WorkspaceProtocol"], swiftSettings: concurrency),
    // The append-only markdown block parser: Foundation only, links on both platforms.
    .target(name: "StreamingMarkdown", swiftSettings: concurrency),
    // The line-by-line code colouring for a reply's fenced blocks: Foundation only, links on both platforms.
    .target(name: "CodeHighlight", swiftSettings: concurrency),

    // Keychain-backed secret store: Foundation and Security only, links on both platforms.
    .target(name: "WorkspaceSecrets", swiftSettings: concurrency),
    // The hub wire types and HTTP client: Foundation only, links on both platforms.
    .target(name: "WorkspaceSync", dependencies: ["WorkspaceProtocol"], swiftSettings: concurrency),
    // The phone's SQLite mirror of the synced tables: local edits are queued for the hub, and the
    // hub's change feed updates it. Links on both platforms.
    .target(
      name: "WorkspaceMirror",
      dependencies: ["WorkspaceProtocol", "WorkspaceClient", "WorkspaceSync", "WorkspaceSecrets"],
      swiftSettings: concurrency, linkerSettings: [.linkedLibrary("sqlite3")]),

    // macOS-only infrastructure.
    .target(
      name: "WorkspacePlatform",
      dependencies: [
        "WorkspaceProtocol", "WorkspaceSecrets",
        .product(name: "Subprocess", package: "swift-subprocess"),
      ],
      swiftSettings: concurrency),
    // The workspace store on the private PostgreSQL cluster (D-041): libpq bound at runtime from
    // the bundled binaries, versioned SQL migrations as resources.
    .target(
      name: "WorkspaceStorage",
      dependencies: ["WorkspaceProtocol", "WorkspacePlatform"],
      resources: [.copy("SQL")],
      swiftSettings: concurrency),
    .target(
      name: "NIOTransport",
      dependencies: [
        "WorkspaceProtocol", "WorkspaceClient",
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "NIOExtras", package: "swift-nio-extras"),
      ],
      swiftSettings: concurrency),

    // Adapters translate native protocols into app commands and events.
    .target(
      name: "CodexAdapter", dependencies: ["WorkspaceProtocol", "WorkspacePlatform"],
      swiftSettings: concurrency),
    .target(
      name: "ClaudeAdapter", dependencies: ["WorkspaceProtocol", "WorkspacePlatform"],
      swiftSettings: concurrency),
    .target(
      name: "B4Adapter", dependencies: ["WorkspaceProtocol", "WorkspacePlatform"], swiftSettings: concurrency),

    // The coordinator: one per user, owns the private PostgreSQL store, serves GUI and CLI over a Unix socket.
    .target(
      name: "Coordinator",
      dependencies: [
        "WorkspaceProtocol", "WorkspaceClient", "WorkspacePlatform", "WorkspaceStorage", "WorkspaceSync",
        "CodexAdapter", "ClaudeAdapter", "B4Adapter", "NIOTransport",
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "NIOExtras", package: "swift-nio-extras"),
      ],
      swiftSettings: concurrency),
    .executableTarget(name: "CoordinatorMain", dependencies: ["Coordinator"], swiftSettings: concurrency),
    .executableTarget(
      name: "AgentWorkspaceCLI",
      dependencies: [
        "WorkspaceProtocol", "WorkspaceClient", "WorkspacePlatform", "Coordinator", "NIOTransport",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
      ],
      swiftSettings: concurrency),

    // SwiftUI shared by the macOS and iOS apps.
    .target(
      name: "WorkspaceUI",
      dependencies: ["WorkspaceProtocol", "WorkspaceClient", "StreamingMarkdown", "CodeHighlight"],
      resources: [.copy("Resources/Fonts"), .copy("Resources/Brand")],
      swiftSettings: mainActorDefault),

    // Tests.
    .target(
      name: "CodexTestSupport", dependencies: ["CodexAdapter", "WorkspacePlatform", "WorkspaceProtocol"],
      path: "Tests/CodexTestSupport", swiftSettings: concurrency),
    .testTarget(
      name: "WorkspaceProtocolTests", dependencies: ["WorkspaceProtocol"], swiftSettings: concurrency),
    .testTarget(name: "WorkspaceClientTests", dependencies: ["WorkspaceClient"], swiftSettings: concurrency),
    .testTarget(
      name: "StreamingMarkdownTests", dependencies: ["StreamingMarkdown"],
      resources: [.copy("Corpus")], swiftSettings: concurrency),
    .testTarget(name: "CodeHighlightTests", dependencies: ["CodeHighlight"], swiftSettings: concurrency),
    .testTarget(
      name: "AgentWorkspaceCLITests", dependencies: ["AgentWorkspaceCLI", "WorkspaceClient"],
      swiftSettings: concurrency),
    .testTarget(
      name: "WorkspaceSyncTests",
      dependencies: [
        "WorkspaceSync",
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "NIOHTTP1", package: "swift-nio"),
        .product(name: "NIOWebSocket", package: "swift-nio"),
      ],
      swiftSettings: concurrency),
    // Reads `Tests/Fixtures/sync/changes.json` in place (see `WireTests`), so it declares no resource.
    .testTarget(
      name: "WorkspaceMirrorTests", dependencies: ["WorkspaceMirror", "WorkspaceSync", "WorkspaceSecrets"],
      swiftSettings: concurrency),
    .testTarget(
      name: "WorkspacePlatformTests", dependencies: ["WorkspacePlatform"], swiftSettings: concurrency),
    .testTarget(
      name: "WorkspaceStorageTests", dependencies: ["WorkspaceStorage", "WorkspaceSync"],
      swiftSettings: concurrency),
    .testTarget(
      name: "CodexAdapterTests", dependencies: ["CodexAdapter", "CodexTestSupport"], exclude: ["Fixtures"],
      swiftSettings: concurrency),
    .testTarget(
      name: "ClaudeAdapterTests", dependencies: ["ClaudeAdapter"], exclude: ["Fixtures"],
      swiftSettings: concurrency),
    .testTarget(
      name: "B4AdapterTests", dependencies: ["B4Adapter"], exclude: ["Fixtures"], swiftSettings: concurrency),
    .testTarget(
      name: "CoordinatorTests",
      dependencies: ["Coordinator", "NIOTransport", "CodexAdapter", "ClaudeAdapter", "CodexTestSupport"],
      swiftSettings: concurrency),
    // Model-level tests of the shared UI against a real in-process coordinator (macOS only).
    .testTarget(
      name: "WorkspaceUITests",
      dependencies: [
        "WorkspaceUI", "Coordinator", "NIOTransport", "WorkspaceMirror", "WorkspaceSync", "WorkspaceSecrets",
        "WorkspacePlatform", "CodeHighlight", "CodexTestSupport",
      ],
      swiftSettings: mainActorDefault),
  ],
  swiftLanguageModes: [.v6]
)

// Each target depends on everything beneath it, not only on what it lists above. SwiftPM recompiles a
// target when a dependency it lists changes; one reached through another left old object files in
// place, which read a changed type by its old layout and crashed the tests. CI checks this with
// Scripts/check_target_dependencies.py.
func declareEverythingBeneath(_ targets: [Target]) {
  func names(_ target: Target) -> [String] {
    target.dependencies.compactMap { if case .byNameItem(let name, _) = $0 { name } else { nil } }
  }
  let direct = Dictionary(uniqueKeysWithValues: targets.map { ($0.name, names($0)) })
  for target in targets {
    var found = Set(names(target))
    var next = Array(found)
    while let name = next.popLast() {
      for below in direct[name] ?? [] where found.insert(below).inserted { next.append(below) }
    }
    target.dependencies += found.subtracting(names(target)).sorted().map { .byName(name: $0) }
  }
}
declareEverythingBeneath(package.targets)
