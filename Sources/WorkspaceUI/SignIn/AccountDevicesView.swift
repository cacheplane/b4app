import AuthenticationServices
import Foundation
import SwiftUI
import WorkspaceProtocol

extension WorkspaceModel {
  /// The sync cache is for presence. Only a fresh owner-scoped list can drive removal.
  public func refreshAccountDevices() async {
    guard accountState == .signedIn else { return }
    deviceRequest += 1
    let request = deviceRequest
    loadingDevices = true
    deviceLoadFailed = false
    // Keep the card at its current height during refresh. Its rows are read-only until the reply.
    if stepUpCodeOffer?.isDevice == true { stepUpCodeOffer = nil }
    defer { if request == deviceRequest { loadingDevices = false } }
    do {
      let rows = try await accountCalls().devices()
      guard request == deviceRequest else { return }
      accountDevices = rows.filter { $0.revokedAt == nil }.sorted {
        $0.isCurrent == true && $1.isCurrent != true
      }
    } catch {
      guard request == deviceRequest else { return }
      accountDevices = nil
      deviceLoadFailed = true
    }
  }

  func canRevoke(_ device: AccountDevice) -> Bool {
    !loadingDevices && showsDeviceRemoval(device)
  }

  func showsDeviceRemoval(_ device: AccountDevice) -> Bool {
    guard signInConfiguration.hostedOrigin == nil, device.isCurrent == false,
      device.revision?.isEmpty == false,
      let rows = accountDevices, rows.contains(device)
    else { return false }
    return rows.filter { $0.isCurrent == true }.count == 1
  }

  func revokeDevice(
    _ device: AccountDevice, passkey: any PasskeyCeremony,
    apple: any AppleCeremony, code: String? = nil
  ) async {
    guard !accountSettingsBusy, canRevoke(device), let revision = device.revision else { return }
    let generation = accountGeneration
    let request = deviceRequest
    accountSettingsBusy = true
    deviceOutcome = nil
    defer { if generation == accountGeneration { accountSettingsBusy = false } }
    do {
      let proof = try await stepUp(for: .revokeDevice(device), code: code, passkey: passkey, apple: apple)
      guard generation == accountGeneration, request == deviceRequest, canRevoke(device) else { return }
      try await accountCalls().revokeDevice(.init(deviceId: device.id, revision: revision, stepUp: proof))
      guard generation == accountGeneration else { return }
      accountDevices?.removeAll { $0.id == device.id }
      deviceOutcome = "Device removed."
    } catch is SignInCanceled {
      return
    } catch is CancellationError {
      return
    } catch {
      guard generation == accountGeneration else { return }
      let failure = WorkspaceError.from(error)
      if failure.code == .notFound {
        deviceOutcome = "The device list changed. Review it again."
      } else if failure.code == .invalidCode || failure.code == .stepUpRequired || error is PasskeySheetFailed
      {
        deviceOutcome =
          error is PasskeySheetFailed ? SignInCopy.passkeySheetFailed : AccountCopy.failure(for: failure)
        if failure.code == .stepUpRequired { await refreshIdentities() }
        return
      } else {
        deviceOutcome = "Couldn’t confirm removal. Check the device list before trying again."
      }
    }
    await refreshAccountDevices()
  }
}

private extension AccountDevice {
  var removalImpact: String {
    if platform == "ios" {
      return
        "Data may remain visible offline. When B4 signs out, it clears the local copy. Unsynced edits will be lost."
    }
    return "Local files may remain on this device."
  }

  var details: String {
    let platformName =
      switch platform {
      case "macos": "Mac"
      case "ios": "iOS"
      case "cli": "Command line"
      default: platform
      }
    let seen =
      lastSeenAt.flatMap(Timestamp.date(from:)).map {
        "Last seen " + $0.formatted(date: .abbreviated, time: .shortened)
      } ?? "Never seen"
    return "\(platformName) · \(id.suffix(8)) · \(seen)"
  }
}

struct AccountDevicesView: View {
  @Bindable var model: WorkspaceModel
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession
  @State private var removing: AccountDevice?

  var body: some View {
    VStack(alignment: .leading, spacing: LLA.Space.m) {
      LLASectionHead(
        "Devices",
        intro:
          "Devices stay registered after logout. Match the last eight characters on each device to tell them apart."
      )
      LLACard {
        VStack(alignment: .leading, spacing: LLA.Space.m) {
          if let devices = model.accountDevices {
            ForEach(devices) { device in
              HStack(alignment: .center, spacing: LLA.Space.m) {
                VStack(alignment: .leading, spacing: LLA.Space.s) {
                  Text(verbatim: device.name).llaBody().lineLimit(2)
                  if device.isCurrent == true { Text("This device").llaBody() }
                  Text(verbatim: device.details).llaMuted().fixedSize(horizontal: false, vertical: true)
                }.accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                if model.showsDeviceRemoval(device) {
                  Button("Remove…") { removing = device }
                    .buttonStyle(.llaSecondary)
                    .disabled(model.accountSettingsBusy || model.loadingDevices)
                    .accessibilityLabel("Remove \(device.name), \(device.details)")
                    .accessibilityIdentifier("account.device.remove.\(device.id)")
                }
              }
              Hairline()
            }
            if !devices.contains(where: { $0.isCurrent == true }) {
              Text("Update the hub to manage these devices.").llaMuted()
            }
          }
          if let outcome = model.deviceOutcome { Text(outcome).llaBody() }
          if model.deviceLoadFailed { Text("Couldn’t refresh devices. Try again.").llaMuted() }
          if case .revokeDevice(let device) = model.stepUpCodeOffer {
            Text("Confirm removal of \(device.name) · \(device.id.suffix(8))").llaBody()
            StepUpCodeRow(model: model)
          }
          HStack {
            Button("Refresh devices") { Task { await model.refreshAccountDevices() } }
              .buttonStyle(.llaSecondary)
              .disabled(model.accountSettingsBusy || model.loadingDevices)
            if model.loadingDevices {
              ProgressView().controlSize(.small).accessibilityLabel("Checking devices")
            }
          }
        }
      }
    }
    .task(id: model.accountStatus?.account?.id) {
      removing = nil
      await model.refreshAccountDevices()
    }
    .alert(
      "Remove this device?",
      isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing
    ) { device in
      Button("Remove Device", role: .destructive) {
        Task {
          await model.revokeDevice(
            device, passkey: SystemPasskeyCeremony(),
            apple: SystemAppleCeremony(session: webAuthenticationSession))
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: { device in
      Text(
        "\(device.name)\n\(device.details)\n\nAccess ends until the next sign-in. Synced history stays in your account. \(device.removalImpact)"
      )
    }
  }
}
