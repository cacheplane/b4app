import Foundation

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
    switch code {
    case .authRequired: "Mac owner approval was canceled or unavailable. Try again on this Mac."
    case .credentialRejected: "Configure both workspace credentials and make a new plan."
    case .signedOut: "Sign in again on this Mac."
    case .identityChanged: "The reviewed package or destination changed. Create a new plan."
    case .notFound: "No matching deployment was found in this account."
    case .unsupportedCapability: "Choose a v2 Hello package with the greeting tool and a build marker."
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
