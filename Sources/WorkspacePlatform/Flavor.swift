import Foundation
import WorkspaceProtocol

/// A build flavour: which hub the app talks to and which names it owns, so that a production app, a
/// beta app and a local development build can run side by side on one Mac (sign-in plan, Task 1).
///
/// The private hosted app and its helpers are pinned to their bundle, even with a stale environment.
/// Otherwise the flavour is chosen at run time: the `B4APP_FLAVOR` environment variable, then
/// `B4AppFlavor` in the `Info.plist` of the enclosing `.app` (a CLI in `Contents/Helpers/` walks up to
/// its app), then `local`. An unknown value in either place is ignored.
public enum Flavor: String, Sendable, CaseIterable {
  case prod, beta, local, hosted

  /// Where a resolved flavour came from. Only `.environment` and `.bundle` are explicit choices;
  /// `.default` is the fallback for a binary outside any app bundle and no `B4APP_FLAVOR`, which says
  /// nothing about what the owner meant to run.
  public enum Source: Sendable, Equatable { case environment, bundle, `default` }

  public struct Resolution: Sendable, Equatable {
    public var flavor: Flavor
    public var source: Source
    public init(flavor: Flavor, source: Source) {
      self.flavor = flavor
      self.source = source
    }
  }

  /// The flavour of this process, resolved once.
  public static let current: Flavor = currentResolution.flavor

  /// How the flavour of this process was resolved, resolved once.
  public static let currentResolution: Resolution = resolution(
    environment: ProcessInfo.processInfo.environment, executableURL: Bundle.main.executableURL)

  public static func resolve(environment: [String: String], executableURL: URL?) -> Flavor {
    resolution(environment: environment, executableURL: executableURL).flavor
  }

  public static func resolution(environment: [String: String], executableURL: URL?) -> Resolution {
    let bundled = executableURL.flatMap { bundleInfo(enclosing: $0)?["B4AppFlavor"] as? String }
      .flatMap(Flavor.init(rawValue:))
    if bundled == .hosted { return Resolution(flavor: .hosted, source: .bundle) }
    if let value = environment["B4APP_FLAVOR"], let flavor = Flavor(rawValue: value),
      flavor != .hosted || bundled == nil
    {
      return Resolution(flavor: flavor, source: .environment)
    }
    if let bundled { return Resolution(flavor: bundled, source: .bundle) }
    return Resolution(flavor: .local, source: .default)
  }

  /// Read the enclosing app for both the Mac executable and its bundled CLI.
  private static func bundleInfo(enclosing url: URL) -> [String: Any]? {
    // From an absolute, standardised path: a relative one (a binary run as `.build/debug/x`) would
    // otherwise climb through `..` without end. Symlinks are followed first, since the CLI on PATH is
    // one into its app (`Scripts/install-cli.sh`).
    let absolute = URL(
      fileURLWithPath: url.path, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    )
    .resolvingSymlinksInPath().standardizedFileURL
    var directory = absolute.deletingLastPathComponent()
    while true {
      if directory.pathExtension == "app" {
        let plist = directory.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
          let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
          let dictionary = object as? [String: Any]
        else { return nil }
        return dictionary
      }
      let parent = directory.deletingLastPathComponent()
      if parent.path == directory.path { return nil }
      directory = parent
    }
  }

  /// Require the matching Mac bundle and, for hosted builds, its own account hub.
  public func allowsMacProtocolExecution(accountHubURL: String?) -> Bool {
    allowsMacProtocolExecution(
      accountHubURL: accountHubURL, bundleID: Bundle.main.bundleIdentifier,
      bundleFlavor: Bundle.main.infoDictionary?["B4AppFlavor"] as? String)
  }

  package func allowsMacProtocolExecution(
    accountHubURL: String?, bundleID: String?, bundleFlavor: String?
  ) -> Bool {
    guard bundleFlavor == rawValue,
      bundleID == macBundleId || bundleID == macBundleId + ".coordinator"
    else { return false }
    switch self {
    case .local: return true
    case .beta, .prod, .hosted:
      guard let accountHubURL else { return false }
      return (try? HubURL.canonical(accountHubURL)) == hubURL.absoluteString
    }
  }

  /// An absent destination identifies the SSH rehearsal. A malformed pin must never
  /// downgrade a tester build to the loopback listener.
  static func hostedHub(enclosing executable: URL?) -> URL? {
    guard let executable, let info = bundleInfo(enclosing: executable),
      info["B4AppFlavor"] as? String == "hosted", let pin = info["B4HostedOrigin"]
    else { return HubURL.hostedBeta }
    guard let value = pin as? String else { return nil }
    return HubURL.hostedOrigin(value)
  }

  private static let hostedHubURL = hostedHub(enclosing: Bundle.main.executableURL)

  public var hubURL: URL {
    switch self {
    case .prod: URL(string: "https://hub.b4.run")!
    case .beta: URL(string: "https://hub.test.b4.run")!
    case .local: URL(string: "http://localhost:8080")!
    case .hosted: Self.hostedHubURL ?? URL(string: "https://hosted.invalid")!
    }
  }

  /// The passkey relying-party domain.
  public var siteDomain: String {
    switch self {
    case .prod: "b4.run"
    case .beta: "test.b4.run"
    case .local: "local.b4.run"
    case .hosted: "hosted.invalid"
    }
  }

  public var appleSignIn: Bool { self == .prod || self == .beta }

  /// The Mac-only pilot never accepts a URL from the user or a restored account on another hub.
  package func checkedHub(_ url: String) throws -> URL {
    let base = try HubURL.validate(url)
    let reserved = HubURL.isLoopback(base) && base.port == HubURL.hostedBeta.port
    guard self == .hosted ? base.absoluteString == Self.hostedHubURL?.absoluteString : !reserved else {
      throw WorkspaceError(.protocolInvalid, "The private beta requires its own Hub.")
    }
    return base
  }

  /// Appended to directory names and the URL scheme.
  public var dirSuffix: String {
    switch self {
    case .prod: ""
    case .beta: "-beta"
    case .local: "-local"
    case .hosted: "-hosted"
    }
  }

  /// Appended to reverse-DNS identifiers (bundle ids, the LaunchAgent label, keychain groups).
  public var idSuffix: String {
    switch self {
    case .prod: ""
    case .beta: ".beta"
    case .local: ".local"
    case .hosted: ".hosted"
    }
  }

  public var urlScheme: String { "b4app" + dirSuffix }

  /// What the UI shows to mark a non-production hub; nil for production.
  public var badge: String? {
    switch self {
    case .prod: nil
    case .beta: "Test hub"
    case .local: "Local hub"
    case .hosted: "Private hosted beta"
    }
  }

  public var macBundleId: String { "com.cacheplane.b4app" + idSuffix }

  /// The part of the shared keychain access group between the team id and `.shared`.
  public var keychainGroupSuffix: String { idSuffix }
}
