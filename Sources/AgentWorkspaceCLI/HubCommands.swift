import ArgumentParser
import Foundation
import WorkspaceClient
import WorkspacePlatform
import WorkspaceProtocol

/// `hub join | status | leave` (M8a). The enrollment code is read with a hidden prompt (or one line
/// of a piped stdin), never from an argument, and goes to the coordinator over the local socket.
struct HubCommand: AsyncParsableCommand {
  static var configuration: CommandConfiguration {
    if Flavor.current == .hosted, Flavor.hosted.hubURL != HubURL.hostedBeta {
      return CommandConfiguration(
        commandName: "hub", abstract: "Manage this Mac's private beta connection.",
        subcommands: [HostedJoin.self, Status.self, Leave.self])
    }
    return CommandConfiguration(
      commandName: "hub", abstract: "Mirror this Mac's conversations to a hub, read-only (M8a).",
      subcommands: [Join.self, Status.self, Leave.self])
  }

  struct HostedJoin: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      commandName: "join", abstract: "Connect this Mac with a private one-time invite.")
    @Flag(
      help:
        "Sync this beta profile’s existing and future conversations. Project backups need separate approval.")
    var confirmConversationSync = false

    mutating func validate() throws {
      guard confirmConversationSync else {
        throw ValidationError("Review the sync scope with hub join --help before confirming.")
      }
    }

    func run() async throws {
      guard Flavor.current == .hosted, confirmConversationSync,
        let origin = HubURL.hostedOrigin(Flavor.hosted.hubURL.absoluteString)
      else { throw ValidationError("Open the private hosted beta.") }
      guard let invite = HubURL.hostedInvite(try HiddenPrompt.read("Invite for \(origin.absoluteString): "))
      else { throw ValidationError("Check the eight characters in your invite.") }
      do {
        let client = try await Link.open()
        let status = try await client.request(
          HubJoin.self, .init(url: origin.absoluteString, code: invite, deviceName: HubURL.hostedMacLabel()),
          options: Link.mutation(timeout: .seconds(300)))
        await client.close()
        guard status.joined, status.url == origin.absoluteString else {
          throw WorkspaceError(.protocolInvalid, "Could not confirm enrollment.")
        }
        print("Connected to the private beta. Finish any profile prompt in the app.")
      } catch {
        let message: String =
          switch WorkspaceError.from(error).code {
          case .authRequired, .credentialRejected: "This invite is invalid, expired or already used."
          case .rateLimited: "Too many tries. Wait a minute before trying again."
          default: "Could not confirm enrollment. Check the hosted app and your connection."
          }
        throw ValidationError(message)
      }
    }
  }

  static func describe(_ status: HubStatus.Result) -> String {
    let notice = status.notice.map { "\n\($0)" } ?? ""
    guard status.joined else {
      return "not joined (\(status.unsyncedChanges) change(s) recorded locally)" + notice
    }
    var lines = ["hub        \(status.url ?? "")"]
    lines.append("device     \(status.deviceName ?? "") (\(status.deviceId ?? ""))")
    lines.append("account    \(status.username ?? "")@\(status.orgSlug ?? "")")
    lines.append("unsynced   \(status.unsyncedChanges) change(s)")
    lines.append("last push  \(status.lastPushAt ?? "never")")
    if let error = status.lastError { lines.append("last error \(error)") }
    if let link = status.link {
      var line = "relay      \(link.state.rawValue)"
      if let since = link.since { line += " since \(since)" }
      if let error = link.lastError { line += " (\(error))" }
      lines.append(line)
    }
    if let held = status.keepAwakeHeld { lines.append("awake      \(held ? "kept awake" : "not held")") }
    if let notice = status.notice { lines.append(notice) }
    return lines.joined(separator: "\n")
  }

  struct Join: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Join a hub with a one-time enrollment code, then push this Mac's history.")
    @OptionGroup var global: GlobalOptions
    @Argument(help: "The hub URL (https, or http for localhost).") var url: String
    @Option(name: .long, help: "This device's name at the hub (default: the Mac's name).") var name: String?

    func run() async throws {
      do {
        let code = try HiddenPrompt.read("Enrollment code: ")
        let client = try await Link.open()
        let status = try await client.request(
          HubJoin.self, HubJoin.Params(url: url, code: code, deviceName: name),
          options: Link.mutation(timeout: .seconds(300)))
        await client.close()
        print(global.json ? try Format.jsonOk(status) : HubCommand.describe(status))
      } catch {
        Output.fail(error, json: global.json)
      }
    }
  }

  struct Status: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Show the hub this Mac joined and how much is left to push.")
    @OptionGroup var global: GlobalOptions
    func run() async throws {
      do {
        let client = try await Link.open()
        let status = try await client.request(HubStatus.self, EmptyParams())
        // A notice is shown once here, then dismissed: the person has now been told.
        if status.notice != nil {
          _ = try? await client.request(AccountDismissNotice.self, EmptyParams(), options: Link.mutation())
        }
        await client.close()
        print(global.json ? try Format.jsonOk(status) : HubCommand.describe(status))
      } catch {
        Output.fail(error, json: global.json)
      }
    }
  }

  struct Leave: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract:
        "Revoke this device at the hub and sign out; uploaded history stays on the hub. To keep the device, use `account logout`."
    )
    @OptionGroup var global: GlobalOptions
    func run() async throws {
      do {
        let client = try await Link.open()
        let status = try await client.request(HubLeave.self, EmptyParams(), options: Link.mutation())
        await client.close()
        print(global.json ? try Format.jsonOk(status) : HubCommand.describe(status))
      } catch {
        Output.fail(error, json: global.json)
      }
    }
  }
}
