import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspacePlatform

@Suite struct FlavorTests {
  /// A scratch `X.app` whose Info.plist optionally names a flavour, with a helper executable path
  /// at `Contents/Helpers/agent-workspace` (the file need not exist).
  private func makeApp(flavor: String?, pin: String? = nil) throws -> (root: URL, executable: URL) {
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("flavor-\(UUID().uuidString)", isDirectory: true)
    let contents = root.appendingPathComponent("X.app/Contents", isDirectory: true)
    try FileManager.default.createDirectory(
      at: contents.appendingPathComponent("Helpers"), withIntermediateDirectories: true)
    var plist: [String: Any] = ["CFBundleIdentifier": "com.example.x"]
    if let flavor { plist["B4AppFlavor"] = flavor }
    if let pin { plist["B4HostedOrigin"] = pin }
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
      .write(to: contents.appendingPathComponent("Info.plist"))
    return (root, contents.appendingPathComponent("Helpers/agent-workspace"))
  }

  @Test func resolvesFromEnvironmentFirst() throws {
    let app = try makeApp(flavor: "prod")
    defer { try? FileManager.default.removeItem(at: app.root) }
    #expect(Flavor.resolve(environment: ["B4APP_FLAVOR": "beta"], executableURL: app.executable) == .beta)
  }

  @Test func resolvesFromEnclosingApp() throws {
    let app = try makeApp(flavor: "prod")
    defer { try? FileManager.default.removeItem(at: app.root) }
    #expect(Flavor.resolve(environment: [:], executableURL: app.executable) == .prod)
  }

  /// `Scripts/install-cli.sh` puts the CLI on PATH as a symlink into the app: run through it, the CLI
  /// is the app's flavour, not the default.
  @Test func resolvesThroughASymlinkIntoTheApp() throws {
    let app = try makeApp(flavor: "prod")
    defer { try? FileManager.default.removeItem(at: app.root) }
    try Data().write(to: app.executable)
    let link = app.root.appendingPathComponent("agent-workspace")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: app.executable)
    #expect(
      Flavor.resolution(environment: [:], executableURL: link)
        == Flavor.Resolution(flavor: .prod, source: .bundle))
  }

  @Test func anUnknownEnvironmentValueFallsThroughToTheBundle() throws {
    let app = try makeApp(flavor: "beta")
    defer { try? FileManager.default.removeItem(at: app.root) }
    #expect(Flavor.resolve(environment: ["B4APP_FLAVOR": "staging"], executableURL: app.executable) == .beta)
  }

  @Test func anUnknownBundleValueFallsThroughToLocal() throws {
    let app = try makeApp(flavor: "nightly")
    defer { try? FileManager.default.removeItem(at: app.root) }
    #expect(Flavor.resolve(environment: [:], executableURL: app.executable) == .local)
  }

  @Test func defaultsToLocal() throws {
    let app = try makeApp(flavor: nil)
    defer { try? FileManager.default.removeItem(at: app.root) }
    #expect(Flavor.resolve(environment: [:], executableURL: app.executable) == .local)
    #expect(Flavor.resolve(environment: [:], executableURL: nil) == .local)
    #expect(
      Flavor.resolve(environment: [:], executableURL: URL(fileURLWithPath: "/usr/bin/true")) == .local)
  }

  /// `.build/debug/agent-workspace` run by a relative path: walking up must end (it used to climb
  /// `..` forever).
  @Test func aRelativeExecutableOutsideAnAppIsLocal() {
    #expect(
      Flavor.resolve(environment: [:], executableURL: URL(string: ".build/debug/agent-workspace")) == .local)
    #expect(
      Flavor.resolve(
        environment: [:], executableURL: URL(fileURLWithPath: "debug/agent-workspace", relativeTo: nil))
        == .local)
  }

  @Test func resolutionSaysWhereTheFlavourCameFrom() throws {
    let local = try makeApp(flavor: "local")
    let bare = try makeApp(flavor: nil)
    defer {
      try? FileManager.default.removeItem(at: local.root)
      try? FileManager.default.removeItem(at: bare.root)
    }
    func resolve(_ env: [String: String], _ url: URL?) -> Flavor.Resolution {
      Flavor.resolution(environment: env, executableURL: url)
    }
    #expect(
      resolve(["B4APP_FLAVOR": "local"], bare.executable)
        == Flavor.Resolution(flavor: .local, source: .environment))
    #expect(resolve([:], local.executable) == Flavor.Resolution(flavor: .local, source: .bundle))
    // The fallback is never explicit: no variable, no flavour in the bundle, an unknown value.
    #expect(resolve([:], bare.executable) == Flavor.Resolution(flavor: .local, source: .default))
    #expect(resolve([:], nil) == Flavor.Resolution(flavor: .local, source: .default))
    #expect(resolve(["B4APP_FLAVOR": "staging"], nil) == Flavor.Resolution(flavor: .local, source: .default))
    #expect(
      resolve(["B4APP_FLAVOR": "staging"], local.executable)
        == Flavor.Resolution(flavor: .local, source: .bundle))
  }

  @Test func hostedBundleKeepsItsOriginAndPathsDespiteInheritedSettings() throws {
    let app = try makeApp(flavor: "hosted")
    defer { try? FileManager.default.removeItem(at: app.root) }
    let choice = Flavor.resolution(environment: ["B4APP_FLAVOR": "prod"], executableURL: app.executable)
    #expect(choice == .init(flavor: .hosted, source: .bundle))
    let paths = PlatformPaths.resolve(environment: [
      "B4APP_FLAVOR": "hosted", "B4APP_DATA_DIR": "/prod", "B4APP_RUNTIME_DIR": "/prod",
      "B4APP_POSTGRES_SOCKET_DIR": "/prod", "B4APP_POSTGRES_DATABASE": "prod",
    ])
    #expect(paths.dataDir.hasSuffix("/b4app-hosted"))
    #expect(paths.runtimeDir.hasSuffix("/b4app-hosted"))
    #expect(paths.postgres.dataDir == paths.dataDir + "/pg")
    #expect(paths.postgres.database == "workspace")
    #expect(paths.threadFoldersDir.hasSuffix("/projects-hosted"))
  }

  @Test func hostedPortIsReservedAcrossMacFlavors() throws {
    for flavor in [Flavor.prod, .beta, .local] {
      for base in ["http://127.0.0.1:18083", "http://localhost:18083/", "http://[::1]:18083/other"] {
        #expect(throws: WorkspaceError.self) { try flavor.checkedHub(base) }
      }
      let ordinary = "http://127.0.0.1:8083"
      #expect(try flavor.checkedHub(ordinary).absoluteString == ordinary)
      let remote = "https://example.invalid:18083"
      #expect(try flavor.checkedHub(remote).absoluteString == remote)
    }
  }

  @Test func hostedMacAndHelperReadOnlyTheBakedHTTPSOrigin() throws {
    let origin = "https://abcd123456.execute-api.us-east-2.amazonaws.com"
    let app = try makeApp(flavor: "hosted", pin: origin)
    defer { try? FileManager.default.removeItem(at: app.root) }
    let main = app.root.appending(path: "X.app/Contents/MacOS/Agent Workspace")
    for binary in [app.executable, main] {
      #expect(Flavor.hostedHub(enclosing: binary)?.absoluteString == origin)
    }
    #expect(HubURL.hostedOrigin("https://preview.test.b4.run") != nil)
    let beta = Flavor.beta.hubURL.absoluteString
    let shared = try makeApp(flavor: "hosted", pin: beta)
    defer { try? FileManager.default.removeItem(at: shared.root) }
    #expect(Flavor.hostedHub(enclosing: shared.executable) == Flavor.beta.hubURL)
    let sharedMain = shared.root.appending(path: "X.app/Contents/MacOS/Agent Workspace")
    #expect(Flavor.hostedHub(enclosing: sharedMain) == Flavor.beta.hubURL)
    for invalid in [
      "", beta + "/", beta + ".invalid", beta + ":443", Flavor.prod.hubURL.absoluteString,
      "http://127.0.0.1:18083",
      origin + "/", origin + ":443", origin + "#", origin + "?x", origin + ".invalid", origin + "@other.net",
      origin.uppercased(), origin.replacingOccurrences(of: "east-2", with: "west-2"),
    ] {
      let wrong = try makeApp(flavor: "hosted", pin: invalid)
      defer { try? FileManager.default.removeItem(at: wrong.root) }
      #expect(Flavor.hostedHub(enclosing: wrong.executable) == nil)
    }
  }

  @Test func tableValues() {
    struct Row {
      var flavor: Flavor
      var hubURL: String
      var siteDomain: String
      var appleSignIn: Bool
      var dirSuffix: String
      var idSuffix: String
      var urlScheme: String
      var badge: String?
      var macBundleId: String
      var keychainGroupSuffix: String
    }
    let rows = [
      Row(
        flavor: .prod, hubURL: "https://hub.b4.run", siteDomain: "b4.run", appleSignIn: true,
        dirSuffix: "", idSuffix: "", urlScheme: "b4app", badge: nil,
        macBundleId: "com.cacheplane.b4app", keychainGroupSuffix: ""),
      Row(
        flavor: .beta, hubURL: "https://hub.test.b4.run", siteDomain: "test.b4.run", appleSignIn: true,
        dirSuffix: "-beta", idSuffix: ".beta", urlScheme: "b4app-beta", badge: "Test hub",
        macBundleId: "com.cacheplane.b4app.beta", keychainGroupSuffix: ".beta"),
      Row(
        flavor: .local, hubURL: "http://localhost:8080", siteDomain: "local.b4.run", appleSignIn: false,
        dirSuffix: "-local", idSuffix: ".local", urlScheme: "b4app-local", badge: "Local hub",
        macBundleId: "com.cacheplane.b4app.local", keychainGroupSuffix: ".local"),
      Row(
        flavor: .hosted, hubURL: "http://127.0.0.1:18083", siteDomain: "hosted.invalid", appleSignIn: false,
        dirSuffix: "-hosted", idSuffix: ".hosted", urlScheme: "b4app-hosted", badge: "Private hosted beta",
        macBundleId: "com.cacheplane.b4app.hosted", keychainGroupSuffix: ".hosted"),
    ]
    #expect(Set(rows.map(\.flavor)) == Set(Flavor.allCases))
    for row in rows {
      let flavor = row.flavor
      #expect(flavor.hubURL.absoluteString == row.hubURL)
      #expect(flavor.siteDomain == row.siteDomain)
      #expect(flavor.appleSignIn == row.appleSignIn)
      #expect(flavor.dirSuffix == row.dirSuffix)
      #expect(flavor.idSuffix == row.idSuffix)
      #expect(flavor.urlScheme == row.urlScheme)
      #expect(flavor.badge == row.badge)
      #expect(flavor.macBundleId == row.macBundleId)
      #expect(flavor.keychainGroupSuffix == row.keychainGroupSuffix)
    }
    #expect(Flavor.allCases.map(\.rawValue) == ["prod", "beta", "local", "hosted"])
  }

  @Test func dataDirectoriesFollowEachFlavour() {
    let cases: [(Flavor, String, String)] = [
      (.prod, "b4app", "/Users/a/.b4app/projects"),
      (.beta, "b4app-beta", "/Users/a/.b4app/projects-beta"),
      (.local, "b4app-local", "/Users/a/.b4app/projects-local"),
    ]
    for (flavor, directory, folders) in cases {
      #expect(PlatformPaths.directoryName(for: flavor) == directory)
      let paths = PlatformPaths.resolve(environment: ["B4APP_FLAVOR": flavor.rawValue, "TMPDIR": "/tmp/"])
      #expect(paths.dataDir.hasSuffix("/" + directory))
      #expect(paths.runtimeDir == "/tmp/" + directory)
      #expect(PlatformPaths.defaultThreadFoldersDir(flavor: flavor, home: "/Users/a") == folders)
    }
    let hosted = PlatformPaths.resolve(environment: [
      "B4APP_FLAVOR": Flavor.hosted.rawValue, "TMPDIR": "/tmp/",
    ])
    #expect(hosted.dataDir.hasSuffix("/" + PlatformPaths.directoryName(for: .hosted)))
    #expect(hosted.runtimeDir == "/tmp/" + PlatformPaths.directoryName(for: .hosted))
  }
}
