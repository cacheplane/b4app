import CryptoKit
import Foundation
import WorkspaceProtocol

/// Offline transition rules for one reviewed LangSmith submission. Only the
/// trusted provider adapter may supply observations. It must correlate the
/// operation with the remote inventory independently of the latest revision.
struct LangSmithDeployment: Sendable {
  struct Attempt: Equatable, Sendable {
    var operationId: UUID
    var accountInstance: UUID
    var workspaceId: UUID
    var stageSha256: String
  }

  struct Revision: Equatable, Sendable {
    let deploymentId: UUID
    let revisionId: UUID
  }

  enum AccessProbe: CaseIterable, Sendable {
    case anonymousInvoke, anonymousReadThread, anonymousUpdateThread
    case unrelatedInvoke, unrelatedReadThread, unrelatedUpdateThread
  }

  struct Smoke: Sendable {
    var discovered: [UUID]
    var invoked: UUID
    var marker: UUID
    var authenticated: Bool
    var toolObserved: Bool
    var replyVerified: Bool
    var denied: Set<AccessProbe>
  }

  enum Observation: Sendable {
    case correlated(Revision)
    case serving(Revision)
    case smoke(Revision, [String: Smoke])
    case rejected
    case interrupted
  }

  enum Status: Sendable {
    case prepared, submitting, deploying, verifying, unconfirmed, failed, verified
  }

  enum Read: Equatable, Sendable {
    case lookup
    case inspect(Revision)
    case verify(Revision)
  }

  let attempt: Attempt
  private let marker: UUID
  private let routes: Set<String>
  private(set) var status = Status.prepared
  private(set) var observedAt: Date?
  private(set) var revision: Revision?
  private(set) var assistants: [String: UUID] = [:]

  init(
    pack: LangSmithPack, accountInstance: UUID, workspaceId: UUID, operationId: UUID, marker: UUID
  ) throws {
    guard Self.digest(pack.files) == pack.stageSha256 else { throw LangSmithPack.Invalid.report }
    self.attempt = Attempt(
      operationId: operationId, accountInstance: accountInstance, workspaceId: workspaceId,
      stageSha256: pack.stageSha256)
    self.marker = marker
    self.routes = Set(pack.graphs.keys)
  }

  /// A resumed observer can only inspect an existing submission. The caller
  /// decides when to reconcile an unconfirmed attempt.
  var nextRead: Read? {
    switch status {
    case .prepared, .verified, .failed: nil
    case .submitting, .unconfirmed: .lookup
    case .deploying: revision.map(Read.inspect)
    case .verifying: revision.map(Read.verify)
    }
  }

  /// The coordinator must persist this transition before dispatch.
  mutating func begin() -> Bool {
    guard status == .prepared else { return false }
    status = .submitting
    return true
  }

  /// Use the observation's time, not the callback delivery time. Interrupted
  /// requests and ambiguous observations never replace a pinned revision.
  mutating func observe(_ event: Observation, for scope: Attempt, at time: Date) {
    guard scope == attempt, nextRead != nil, time > (observedAt ?? .distantPast) else { return }
    observedAt = time
    switch event {
    case .interrupted:
      status = .unconfirmed
    case .rejected:
      status = .failed
    case .correlated(let receipt):
      guard revision == nil || revision == receipt else {
        status = .unconfirmed
        return
      }
      revision = receipt
      if status != .verifying { status = .deploying }
    case .serving(let active):
      guard revision == active, status == .deploying || status == .verifying else {
        status = .unconfirmed
        return
      }
      status = .verifying
    case .smoke(let active, let evidence):
      guard revision == active, status == .verifying else {
        status = .unconfirmed
        return
      }
      guard Set(evidence.keys) == routes,
        Set(evidence.values.map(\.invoked)).count == routes.count,
        evidence.values.allSatisfy({ result in
          result.discovered == [result.invoked] && result.marker == marker
            && result.authenticated && result.toolObserved && result.replyVerified
            && result.denied == Set(AccessProbe.allCases)
        })
      else {
        status = .failed
        return
      }
      assistants = evidence.mapValues(\.invoked)
      status = .verified
    }
  }

  /// Reproduce b4-project-tree-v1 over the CLI's inventory. Checking the
  /// bytes actually sent is a separate responsibility at the upload boundary.
  static func digest(_ files: [LangSmithPack.File]) -> String {
    var hash = SHA256()
    hash.update(data: Data("b4-project-tree-v1\n".utf8))
    for file in files.sorted(by: { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }) {
      let row = "\(file.path)\t\(file.sha256)\t\(file.size)\t\(file.executable ? 1 : 0)\n"
      hash.update(data: Data(row.utf8))
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
  }
}
