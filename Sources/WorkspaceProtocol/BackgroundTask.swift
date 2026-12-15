import Foundation

/// A long-running process a runtime started for a thread and left running (a shell, a monitor). One row
/// per task, kept by the coordinator and synced to the phone. Every field decodes leniently so a row from
/// a newer or older writer still reads.
public struct BackgroundTask: Codable, Sendable, Equatable, Identifiable {
  public var id: String
  public var threadId: String
  public var turnId: String?
  public var displayItemId: String?
  public var parentTaskId: String?
  /// "claude" or "codex".
  public var runtime: String
  /// "terminal".
  public var kind: String
  public var nativeId: String
  public var stopHandle: String?
  /// The raw status; read `state`.
  public var status: String
  /// Known values: `exited`, `userStop`, `modelStop`, `threadDeleted`, `runtimeStopped`, `runtimeExited`,
  /// `coordinatorRestarted`, `vanished`, `evicted`, `unknown`.
  public var endReason: String?
  public var title: String
  /// `{"v": 1, ...}`; read it through `url`, `command`, `exitCode` and `isMonitor`.
  public var details: JSONValue
  public var stopRequestedAt: String?
  public var startedAt: String
  public var endedAt: String?
  public var updatedAt: String

  public enum State: String, Sendable { case running, stopping, completed, failed, stopped, lost }

  public init(
    id: String, threadId: String, turnId: String? = nil, displayItemId: String? = nil,
    parentTaskId: String? = nil, runtime: String, kind: String = "terminal", nativeId: String,
    stopHandle: String? = nil, status: String = State.running.rawValue, endReason: String? = nil,
    title: String = "", details: JSONValue = .object([:]), stopRequestedAt: String? = nil,
    startedAt: String = Timestamp.now(), endedAt: String? = nil, updatedAt: String = Timestamp.now()
  ) {
    self.id = id
    self.threadId = threadId
    self.turnId = turnId
    self.displayItemId = displayItemId
    self.parentTaskId = parentTaskId
    self.runtime = runtime
    self.kind = kind
    self.nativeId = nativeId
    self.stopHandle = stopHandle
    self.status = status
    self.endReason = endReason
    self.title = title
    self.details = details
    self.stopRequestedAt = stopRequestedAt
    self.startedAt = startedAt
    self.endedAt = endedAt
    self.updatedAt = updatedAt
  }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
    threadId = try c.decodeIfPresent(String.self, forKey: .threadId) ?? ""
    turnId = try c.decodeIfPresent(String.self, forKey: .turnId)
    displayItemId = try c.decodeIfPresent(String.self, forKey: .displayItemId)
    parentTaskId = try c.decodeIfPresent(String.self, forKey: .parentTaskId)
    runtime = try c.decodeIfPresent(String.self, forKey: .runtime) ?? ""
    kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
    nativeId = try c.decodeIfPresent(String.self, forKey: .nativeId) ?? ""
    stopHandle = try c.decodeIfPresent(String.self, forKey: .stopHandle)
    status = try c.decodeIfPresent(String.self, forKey: .status) ?? ""
    endReason = try c.decodeIfPresent(String.self, forKey: .endReason)
    title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
    details = try c.decodeIfPresent(JSONValue.self, forKey: .details) ?? .object([:])
    stopRequestedAt = try c.decodeIfPresent(String.self, forKey: .stopRequestedAt)
    startedAt = try c.decodeIfPresent(String.self, forKey: .startedAt) ?? ""
    endedAt = try c.decodeIfPresent(String.self, forKey: .endedAt)
    updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? ""
  }

  /// An unknown status is `.running` while the task has no end, else `.stopped`.
  public var state: State {
    State(rawValue: status) ?? (endedAt == nil ? .running : .stopped)
  }

  public var isOpen: Bool { state == .running || state == .stopping }

  /// Failed, or lost because the process vanished or the runtime exited.
  public var isFailure: Bool {
    switch state {
    case .failed: true
    case .lost: endReason == "vanished" || endReason == "runtimeExited"
    default: false
    }
  }

  private var versionOne: [String: JSONValue]? {
    guard case .object(let members) = details, members["v"]?.numberValue == 1 else { return nil }
    return members
  }

  public var url: String? { versionOne?["url"]?.stringValue }
  public var command: String? { versionOne?["command"]?.stringValue }
  public var exitCode: Int? { versionOne?["exitCode"]?.numberValue.flatMap { Int(exactly: $0) } }
  public var isMonitor: Bool { versionOne?["monitor"]?.boolValue ?? false }
}

/// What an adapter says about one background task. The coordinator maps `nativeId` to its own row.
public struct BackgroundTaskReport: Codable, Sendable, Equatable {
  public enum Phase: String, Codable, Sendable { case started, updated, ended }
  public var nativeId: String
  /// "terminal".
  public var kind: String
  public var phase: Phase
  public var nativeItemId: String?
  public var nativeTurnId: String?
  public var title: String?
  public var details: JSONValue?
  public var stopHandle: String?
  public var outputPath: String?
  /// `completed`, `failed`, `stopped` or `lost`.
  public var outcome: String?
  public var endReason: String?
  public var outputDelta: String?

  public init(
    nativeId: String, kind: String = "terminal", phase: Phase, nativeItemId: String? = nil,
    nativeTurnId: String? = nil, title: String? = nil, details: JSONValue? = nil, stopHandle: String? = nil,
    outputPath: String? = nil, outcome: String? = nil, endReason: String? = nil, outputDelta: String? = nil
  ) {
    self.nativeId = nativeId
    self.kind = kind
    self.phase = phase
    self.nativeItemId = nativeItemId
    self.nativeTurnId = nativeTurnId
    self.title = title
    self.details = details
    self.stopHandle = stopHandle
    self.outputPath = outputPath
    self.outcome = outcome
    self.endReason = endReason
    self.outputDelta = outputDelta
  }
}

extension AdapterEvent {
  /// An adapter's report of one task. Adapters emit it; the coordinator folds it into the task's row and
  /// tells clients with `backgroundTaskChanged`, so no client sees this kind.
  public static func backgroundTaskReported(
    connectionId: String, nativeThreadId: String, adapterGeneration: Int, _ report: BackgroundTaskReport
  ) -> AdapterEvent {
    AdapterEvent(
      kind: .backgroundTaskReported, connectionId: connectionId, nativeIds: ["threadId": nativeThreadId],
      adapterGeneration: adapterGeneration,
      // Encoding a struct of strings and JSON cannot fail.
      payload: (try? JSONValue(encoding: report)) ?? .object([:]))
  }

  /// The tasks the runtime says are open now (`nativeIds`), and whether the adapter has reported each of
  /// them. The coordinator ends the ones it holds open that are not named. Adapter to coordinator only.
  public static func backgroundTaskSnapshot(
    connectionId: String, nativeThreadId: String, adapterGeneration: Int, nativeIds: [String], reported: Bool
  ) -> AdapterEvent {
    AdapterEvent(
      kind: .backgroundTaskSnapshot, connectionId: connectionId, nativeIds: ["threadId": nativeThreadId],
      adapterGeneration: adapterGeneration,
      payload: ["nativeIds": .array(nativeIds.map(JSONValue.string)), "reported": .bool(reported)])
  }

  /// The report this event carries; nil for any other kind.
  public var backgroundTaskReport: BackgroundTaskReport? {
    guard kind == .backgroundTaskReported else { return nil }
    return try? payload.decode(BackgroundTaskReport.self)
  }

  /// A task's row changed. `payload["backgroundTask"]` is the row.
  public static func backgroundTaskChanged(
    _ task: BackgroundTask, connectionId: String
  ) throws -> AdapterEvent {
    AdapterEvent(
      kind: .backgroundTaskChanged, connectionId: connectionId, threadId: task.threadId,
      payload: ["backgroundTask": try JSONValue(encoding: task)])
  }

  /// A task's row was removed (its thread was deleted, or it aged out).
  public static func backgroundTaskRemoved(id: String, threadId: String, connectionId: String) -> AdapterEvent
  {
    AdapterEvent(
      kind: .backgroundTaskRemoved, connectionId: connectionId, threadId: threadId,
      payload: ["id": .string(id), "threadId": .string(threadId)])
  }
}
