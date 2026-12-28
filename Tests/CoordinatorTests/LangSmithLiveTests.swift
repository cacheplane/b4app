import Darwin
import Foundation
import Synchronization
import Testing
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage

@testable import Coordinator

/// Operator-only acceptance test. Use a dedicated, empty workspace and a
/// private one-shot pipe. Never pass key values via arguments.
struct LangSmithLiveTests {
  private enum TrialError: Error { case input, timeout, verification, cleanup }
  private static let env = ProcessInfo.processInfo.environment
  private static let team = env["B4APP_LIVE_LANGSMITH"] == "private-project-us-with-cleanup"
  private static let interrupt =
    team || env["B4APP_LIVE_LANGSMITH"] == "private-release-notes-us-with-cleanup"
  private static let enabled =
    (interrupt || env["B4APP_LIVE_LANGSMITH"] == "private-hello-us-with-cleanup")
    && env["CI"] == nil && env["GITHUB_ACTIONS"] == nil

  private func readKeys(_ path: String, workspace: UUID) throws -> DeploymentConfigure.Params {
    let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw TrialError.input }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? file.close() }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_uid == getuid(),
      info.st_mode & S_IFMT == S_IFIFO, info.st_mode & 0o777 == 0o600,
      let bytes = try file.readToEnd(),
      let keys = try? JSONDecoder().decode(DeploymentConfigure.Params.self, from: bytes),
      keys.workspaceID == workspace
    else { throw TrialError.input }
    return keys
  }

  private func announce(_ value: String) {
    FileHandle.standardError.write(Data("LangSmith acceptance · \(value)\n".utf8))
  }

  private func settled(_ service: DeploymentService, id: UUID) async throws -> DeploymentReceipt {
    var phase: DeploymentPhase?
    for _ in 0..<480 {
      let receipt = try await service.status(id: id)
      if receipt.phase != phase {
        announce(receipt.phase.rawValue + " · " + receipt.message)
        phase = receipt.phase
      }
      switch receipt.phase {
      case .ready, .verified, .failed, .unconfirmed, .removed: return receipt
      default: try await Task.sleep(for: .seconds(2))
      }
    }
    throw TrialError.timeout
  }

  @Test(.enabled(if: Self.enabled))
  func deployRestartReconcileAndRemove() async throws {
    guard Self.enabled,
      let workspace = Self.env["B4APP_TRIAL_WORKSPACE"].flatMap(UUID.init(uuidString:)),
      let stage = Self.env["B4APP_TRIAL_STAGE"], let report = Self.env["B4APP_TRIAL_REPORT"],
      let digest = Self.env["B4APP_TRIAL_DIGEST"], digest.count == 64,
      let pipe = Self.env["B4APP_TRIAL_PIPE"]
    else { throw TrialError.input }
    let keys = try readKeys(pipe, workspace: workspace)
    let db = try WorkspaceDatabase.temporary()
    defer { try? db.close() }
    let secrets = MemorySecretStore()
    let completedInvocations = Mutex<[UUID]>([])
    let expectedCount = Self.team ? 2 : 1
    func session() -> DeploymentService {
      DeploymentService(
        database: db, secrets: secrets, gate: ScopeGate(), account: "acceptance",
        cloud: LangSmithCloud { request in
          let response = try await LangSmithCloud.transmit(request)
          // Never log provider bodies, addresses, credentials or signed URLs.
          let kind =
            request.url?.host == "api.host.langchain.com"
            ? "control" : (request.httpMethod == "PUT" ? "storage" : "runtime")
          announce("\(kind) \(request.httpMethod ?? "-") \(response.0)")
          if kind == "runtime", request.url?.path.hasSuffix("/runs/wait") == true,
            response.0 == 200
          {
            guard let body = request.httpBody,
              let data = try? JSONCoding.decoder.decode(JSONValue.self, from: body),
              let assistant = data["assistant_id"]?.stringValue.flatMap(UUID.init(uuidString:))
            else { throw TrialError.verification }
            let count = completedInvocations.withLock { ids in
              ids.append(assistant)
              return ids.count
            }
            if Self.interrupt && count == expectedCount {
              // Lose the successful owner response at the client boundary.
              // Recovery must find the exact tool call and draft in saved state.
              announce("Dropping the owner response after HTTP success.")
              throw CloudFailure.unavailable
            }
          }
          return response
        },
        approve: { reason in
          reason.contains(workspace.uuidString) && reason.contains(digest) && reason.contains("b4-smoke-")
        })
    }
    var service = session()
    _ = try await service.configure(keys)
    let id = UUID()
    let plan = try await service.plan(
      .init(stage: stage, report: report, workspaceID: workspace, name: "b4-smoke"), id: id)
    let profile: DeploymentProfile = Self.team ? .project : (Self.interrupt ? .releaseNotes : .hello)
    guard plan.canSubmit, plan.profile == profile,
      plan.inspection.stageSha256 == digest
    else { throw TrialError.input }
    if Self.team {
      guard plan.graphs.map(\.route) == ["/hello#agent", "/ops/triage_today#agent", "/release-notes#agent"],
        plan.graphs.map(\.graphID) == ["hello", "ops_striage_utoday", "release-notes"],
        plan.graphs.map(\.probe) == [.hello, nil, .releaseNotes]
      else { throw TrialError.input }
    }
    announce(plan.name)
    let request = DeploymentSubmit.Params(id: id, stageSha256: digest)
    var verified = false
    do {
      _ = try await service.submit(request)
      let initial = try await settled(service, id: id)
      if initial.phase == (Self.interrupt ? .unconfirmed : .verified), initial.revisionID != nil,
        initial.deploymentID != nil, (initial.assistantID == nil) == Self.interrupt,
        completedInvocations.withLock({ $0.count }) == expectedCount
      {
        if Self.team {
          guard initial.graphs.map({ $0.assistantID != nil }) == [true, true, false]
          else { throw TrialError.verification }
          announce("Two of three agent checks saved before restart.")
        }
        await service.shutdown()
        service = session()
        try await service.recoverInterrupted()
        let duplicate = try await service.submit(request)
        guard duplicate == initial else { throw TrialError.verification }
        _ = try await service.reconcile(id: id)
        let recovered = try await settled(service, id: id)
        let received = recovered.graphs.compactMap(\.assistantID)
        let invoked = recovered.graphs.filter { $0.probe != nil }.compactMap(\.assistantID)
        let calls = completedInvocations.withLock { $0 }
        verified =
          recovered.phase == (Self.team ? .ready : .verified)
          && recovered.deploymentID == initial.deploymentID
          && recovered.revisionID == initial.revisionID
          && recovered.graphs.map(\.route) == plan.graphs.map(\.route)
          && Set(received).count == plan.graphs.count
          && invoked == calls && calls.count == expectedCount
          && zip(initial.graphs, recovered.graphs).allSatisfy { old, new in
            old.assistantID == nil || old.assistantID == new.assistantID
          }
        if verified {
          announce(
            "Matched \(received.count) assistants and \(calls.count) successful invocations after restart.")
        }
      }
    } catch {
      announce("Verification interrupted. Checking for cleanup.")
    }
    let receipt = try await service.status(id: id)
    guard receipt.canCleanup else { throw TrialError.cleanup }
    _ = try await service.cleanup(id: id)
    let removed = try await settled(service, id: id)
    await service.shutdown()
    guard removed.phase == .removed else { throw TrialError.cleanup }
    guard verified else { throw TrialError.verification }
  }
}
