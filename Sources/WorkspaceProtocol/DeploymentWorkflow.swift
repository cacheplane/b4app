import Foundation

/// Local-only request to execute a trusted project's installed packager.
/// An accepted folder pair is reusable even without a hosted smoke profile.
public enum DeploymentPack: WorkspaceCommand {
  public struct Params: Codable, Sendable, Equatable {
    public let project: String
    public let output: String
    public init(project: String, output: String) {
      self.project = project
      self.output = output
    }
  }
  public typealias Result = DeploymentPacked
  public static let method = Method.deploymentPack

  /// macOS has two public aliases for paths under /private. Resolve
  /// only these exact prefixes. Do not follow user-supplied links.
  public static func localPath(_ path: String) -> String {
    path.hasPrefix("/tmp/") || path.hasPrefix("/var/") ? "/private" + path : path
  }
}

public struct DeploymentPacked: Codable, Sendable, Equatable {
  public let stage: String
  public let report: String
  public let inspection: DeploymentInspection
  public let files: [String]
  public let profile: DeploymentProfile?
  public init(
    stage: String, report: String, inspection: DeploymentInspection, files: [String],
    profile: DeploymentProfile?
  ) {
    self.stage = stage
    self.report = report
    self.inspection = inspection
    self.files = files
    self.profile = profile
  }
}

public enum DeploymentProfile: String, Codable, Sendable {
  case hello
  case releaseNotes = "release-notes"

  public var title: String {
    switch self {
    case .hello: "Hello"
    case .releaseNotes: "Release Notes"
    }
  }

  public var probeDescription: String {
    let task =
      switch self {
      case .hello: "The owner asks Hello to greet Ada."
      case .releaseNotes: "The owner requests a draft for 1.0.0 using the synthetic changelog."
      }
    return task + " A second user and an anonymous caller must be denied thread access."
  }
}

/// Local socket only. These values are consumed by the coordinator's Keychain writer.
public enum DeploymentConfigure: WorkspaceCommand {
  public struct Params: Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let workspaceID: UUID
    package let apiKey: String
    package let modelKey: String
    public init(workspaceID: UUID, apiKey: String, modelKey: String) {
      self.workspaceID = workspaceID
      self.apiKey = apiKey
      self.modelKey = modelKey
    }
    public var description: String { "Deployment credentials (redacted)" }
    public var debugDescription: String { description }
  }
  public typealias Result = DeploymentConfigured
  public static let method = Method.deploymentConfigure
}

public struct DeploymentConfigured: Codable, Sendable, Equatable {
  public let workspaceID: UUID
  public init(workspaceID: UUID) { self.workspaceID = workspaceID }
}

public enum DeploymentPrepare: WorkspaceCommand {
  public struct Params: Codable, Sendable, Equatable {
    public let stage: String
    public let report: String
    public let workspaceID: UUID
    public let name: String
    public init(stage: String, report: String, workspaceID: UUID, name: String) {
      self.stage = stage
      self.report = report
      self.workspaceID = workspaceID
      self.name = name
    }
  }
  public typealias Result = DeploymentReceipt
  public static let method = Method.deploymentPrepare
}

public enum DeploymentSubmit: WorkspaceCommand {
  public struct Params: Codable, Sendable, Equatable {
    public let id: UUID
    public let stageSha256: String
    public init(id: UUID, stageSha256: String) {
      self.id = id
      self.stageSha256 = stageSha256
    }
  }
  public typealias Result = DeploymentReceipt
  public static let method = Method.deploymentSubmit
}

public struct DeploymentID: Codable, Sendable, Equatable {
  public let id: UUID
  public init(id: UUID) { self.id = id }
}

public enum DeploymentStatus: WorkspaceCommand {
  public typealias Params = DeploymentID
  public typealias Result = DeploymentReceipt
  public static let method = Method.deploymentStatus
}
public enum DeploymentReconcile: WorkspaceCommand {
  public typealias Params = DeploymentID
  public typealias Result = DeploymentReceipt
  public static let method = Method.deploymentReconcile
}
public enum DeploymentCleanup: WorkspaceCommand {
  public typealias Params = DeploymentID
  public typealias Result = DeploymentReceipt
  public static let method = Method.deploymentCleanup
}
public enum DeploymentList: WorkspaceCommand {
  public typealias Params = EmptyParams
  public typealias Result = DeploymentListing
  public static let method = Method.deploymentList
}
public struct DeploymentListing: Codable, Sendable, Equatable {
  public let receipts: [DeploymentReceipt]
  public init(receipts: [DeploymentReceipt]) { self.receipts = receipts }
}

public enum DeploymentPhase: String, Codable, Sendable, CaseIterable {
  case planned, submitting, uploading, deploying, verifying, verified, unconfirmed, failed, removing, removed

  public var reservesDestination: Bool {
    switch self {
    case .planned, .removed, .failed: false
    default: true
    }
  }
}

public struct DeploymentReceipt: Codable, Sendable, Equatable, Identifiable {
  public let id: UUID
  public let workspaceID: UUID
  public let name: String
  public package(set) var phase: DeploymentPhase
  public let inspection: DeploymentInspection
  public let files: [String]
  public let configured: Bool
  public package(set) var updatedAt: Date
  public package(set) var message: String
  public package(set) var deploymentID: UUID?
  public package(set) var revisionID: UUID?
  public package(set) var assistantID: UUID?

  public init(
    id: UUID, workspaceID: UUID, name: String, phase: DeploymentPhase,
    inspection: DeploymentInspection, files: [String], configured: Bool, updatedAt: Date, message: String,
    deploymentID: UUID? = nil, revisionID: UUID? = nil, assistantID: UUID? = nil
  ) {
    self.id = id
    self.workspaceID = workspaceID
    self.name = name
    self.phase = phase
    self.inspection = inspection
    self.files = files
    self.configured = configured
    self.updatedAt = updatedAt
    self.message = message
    self.deploymentID = deploymentID
    self.revisionID = revisionID
    self.assistantID = assistantID
  }

  /// Earlier receipts all represent Hello. The canonical route is already
  /// persisted and immutable, including after the coordinator restarts.
  public var profile: DeploymentProfile {
    inspection.graphs == ["/release-notes#agent"] ? .releaseNotes : .hello
  }
  public var consoleURL: URL? {
    URL(string: "https://smith.langchain.com/o/\(workspaceID.uuidString.lowercased())/deployments")
  }
  public var bindings: [String] { ["OPENAI_API_KEY", "B4_TRIAL_TOKEN", "B4_TRIAL_PEER_TOKEN"] }
  public var cost: String {
    "US Small Serverless, about $0.072 per running hour plus model and tracing costs. Charges may continue until cleanup."
  }
  public var canSubmit: Bool { phase == .planned && configured }
  public var canReconcile: Bool {
    switch phase {
    case .submitting, .uploading, .deploying, .verifying, .unconfirmed, .removing, .verified: true
    default: false
    }
  }
  public var canCleanup: Bool {
    deploymentID != nil && (phase == .verified || phase == .failed || phase == .unconfirmed)
  }
}

/// Local storage only. Credentials and signed upload URLs never enter the ledger.
package struct DeploymentRecord: Codable, Sendable, Equatable {
  package var receipt: DeploymentReceipt
  package var version: Int
  package let path: DeploymentInspect.Params
  package let credentialVersion: UUID
  package let marker: UUID
  package let threadID: UUID
  package var verificationStarted = false
  package var cleanupStarted = false
  package var checkedVacant = false

  package init(
    receipt: DeploymentReceipt, version: Int, path: DeploymentInspect.Params,
    credentialVersion: UUID, marker: UUID, threadID: UUID
  ) {
    self.receipt = receipt
    self.version = version
    self.path = path
    self.credentialVersion = credentialVersion
    self.marker = marker
    self.threadID = threadID
  }
}

public enum DeploymentFailure {
  public static func describe(_ code: ErrorCode, method: Method) -> String {
    if method == .deploymentPack {
      switch code {
      case .authRequired: return "Packing requires approval on this Mac to run project code."
      case .missingExecutable:
        return "Install Node 24 and the project's npm dependencies, including @b4run/cli."
      case .incompatibleVersion: return "Use Node 24 and a B4 CLI that produces v2 LangSmith packages."
      case .signedOut: return "Sign in again before packing this project."
      case .identityChanged: return "The selected folders changed. Choose the project and output again."
      case .ownedProcessConflict: return "Choose a new output folder outside the project."
      case .endpointUnavailable: return "Packing timed out. Check the output folder before retrying."
      case .unsupportedCapability:
        return "Check the standalone npm lock, supported routes and ownedThreads() policy."
      default:
        return
          "Check the project, local npm installation and new output folder. Run b4 pack locally for details."
      }
    }
    return switch code {
    case .authRequired: "Mac owner approval was canceled or unavailable. Try again on this Mac."
    case .credentialRejected: "Configure both workspace credentials and make a new plan."
    case .signedOut: "Sign in again on this Mac."
    case .identityChanged: "The reviewed package or destination changed. Create a new plan."
    case .notFound: "No matching deployment was found in this account."
    case .unsupportedCapability:
      "Choose a supported v2 Hello or Release Notes package with its test tool and marker."
    case .protocolInvalid where method == .deploymentConfigure:
      "Enter the LangSmith API key and OpenAI model key at the hidden prompts."
    case .protocolInvalid: "Check the workspace, name, original report and package folder."
    case .endpointUnavailable: "Check the deployment status before retrying. Reconcile an uncertain result."
    default:
      switch method {
      case .deploymentSubmit, .deploymentCleanup, .deploymentReconcile:
        "The result is uncertain. Check the existing receipt before taking further action."
      default: "Unable to complete this deployment request. Check the Mac coordinator."
      }
    }
  }
}
