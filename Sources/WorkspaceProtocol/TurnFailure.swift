import Foundation

/// Why a turn failed, in our words: finer than `ErrorCode`, which puts a usage limit, a rate limit and a
/// billing problem together. The adapter that knows says it on `turn.finished`; the coordinator keeps it with
/// the owner's message of that turn. A runtime's own words are never kept. A failure of no known cause, and
/// one of a turn the runtime started (which has no message), has none.
public enum TurnFailure: String, Codable, Sendable, CaseIterable {
  /// The plan's or the session's allowance is used up.
  case usageLimit = "usage_limit"
  /// Too many requests for now.
  case rateLimit = "rate_limit"
  /// Payment, credits or a spending cap.
  case billing
  case signedOut = "signed_out"
  /// The account cannot be used: on hold, or its organization refuses it.
  case accountRefused = "account_refused"
  case modelUnavailable = "model_unavailable"
  /// The provider is at capacity, or its servers failed.
  case providerBusy = "provider_busy"
  /// The connection to the provider failed or was lost.
  case connection
  /// The conversation, or one reply, is longer than the model takes.
  case tooLong = "too_long"
  /// The provider's or the workspace's policy refused it.
  case policyRefused = "policy_refused"
  /// The owner refused so many actions that the runtime gave up.
  case tooManyDenials = "too_many_denials"
  /// The runtime reached the limit on turns or spending it was given.
  case runtimeLimit = "runtime_limit"
  /// The runtime's process ended before the turn did.
  case runtimeExited = "runtime_exited"
  case runtimeMissing = "runtime_missing"
  case runtimeOutdated = "runtime_outdated"
  case sessionMissing = "session_missing"
  case accountChanged = "account_changed"

  /// Its place in the finish event's payload and in the message's.
  public static let payloadKey = "turnFailure"

  /// What an error code alone says. `allowanceExceeded` could be any of three, so it says nothing.
  public init?(_ code: ErrorCode) {
    switch code {
    case .authRequired: self = .signedOut
    case .endpointUnavailable: self = .connection
    case .missingExecutable: self = .runtimeMissing
    case .incompatibleVersion: self = .runtimeOutdated
    case .nativeSessionMissing: self = .sessionMissing
    case .identityChanged: self = .accountChanged
    default: return nil
    }
  }
}

extension DisplayItem {
  /// Why the turn this message made failed, when that is known.
  public var turnFailure: TurnFailure? {
    guard role == .user else { return nil }
    return payload[TurnFailure.payloadKey]?.stringValue.flatMap(TurnFailure.init(rawValue:))
  }
}
