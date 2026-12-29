import SwiftUI
import WorkspaceSync
import WorkspaceUI

@main
struct B4Status: App {
  private static let origin = Bundle.main.object(forInfoDictionaryKey: "B4HostedOrigin") as? String ?? ""
  @State private var status = PhonePreviewStatus(origin: B4Status.origin)

  var body: some Scene {
    WindowGroup {
      if let status {
        PreviewStatusView(status: status, origin: Self.origin)
      } else {
        LLAEmptyState(
          "Missing beta service",
          text: "Install the B4 Status build for your private beta. This build cannot read project status.")
      }
    }
  }
}

private struct PreviewStatusView: View {
  let status: PhonePreviewStatus
  let origin: String
  @State private var code = ""
  @State private var scanning = false
  @Environment(\.scenePhase) private var phase

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: LLA.Space.xl) {
        Text("B4 Projects · Private beta").llaSmallMuted()
        if let issue = status.issue {
          Text(message(issue)).font(LLAFont.bodyStrong).foregroundStyle(LLA.Color.danger)
            .accessibilityIdentifier("status.error")
        }
        if let summary = status.summary {
          details(summary)
        } else if status.checking {
          ProgressView("Checking status…")
          Button("Cancel") { status.forget() }.buttonStyle(.llaSecondary)
        } else {
          connect
        }
      }
      .frame(maxWidth: 480, alignment: .leading)
      .padding(LLA.Metrics.margin)
      .frame(maxWidth: .infinity)
    }
    .background(LLA.Color.bg)
    .tint(LLA.Color.accent)
    .privacySensitive()
    .accessibilityHidden(phase != .active)
    .overlay { if phase != .active { LLA.Color.bg.ignoresSafeArea() } }
    .sheet(isPresented: $scanning) {
      QRScannerView(deniedMessage: "Allow camera access in Settings or enter the phone code by hand.") {
        code = $0
      }
    }
    .onChange(of: phase) { _, phase in
      if phase == .background { code = "" }
      status.expire()
    }
    .task(id: status.summary?.expiresAt) {
      guard let summary = status.summary else { return }
      // A slow device clock must never extend the server's remaining grant lifetime.
      let end = summary.expiresAt
      let remaining = min(end.timeIntervalSinceNow, end.timeIntervalSince(summary.observedAt))
      try? await Task.sleep(for: .seconds(max(0, remaining)))
      if !Task.isCancelled { status.expire(at: end) }
    }
  }

  @ViewBuilder private var connect: some View {
    LLASectionHead(
      "Check a private preview",
      intro: "On your Mac, open Project sync and choose Show phone code. The code lasts 15 minutes.")
    if QRScannerView.isAvailable {
      Button("Scan QR code") { scanning = true }.buttonStyle(.llaSecondary)
        .accessibilityIdentifier("status.scan")
    }
    VStack(alignment: .leading, spacing: LLA.Space.s) {
      Text("Phone code").llaBody()
      LLAField("Enter code", text: $code, secure: true)
        .textContentType(.oneTimeCode)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .accessibilityLabel("Phone code")
        .accessibilityIdentifier("status.code")
      Text("Read-only access to one project through \(origin)").llaSmallMuted()
    }
    Button("View status") {
      let value = code
      code = ""
      Task { await status.open(value) }
    }
    .buttonStyle(.llaPrimary)
    .disabled(code.isEmpty)
    .accessibilityIdentifier("status.open")
  }

  @ViewBuilder private func details(_ summary: PhonePreviewStatus.Summary) -> some View {
    VStack(alignment: .leading, spacing: LLA.Space.s) {
      Text("Private preview").llaSmallMuted()
      Text(title(summary.previewState)).llaDisplay().accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("status.state")
      Text("Last checked \(summary.observedAt, style: .relative) ago").llaMuted()
        .accessibilityIdentifier("status.age")
    }
    LLACard(fill: .surface) {
      VStack(alignment: .leading, spacing: LLA.Space.l) {
        VStack(alignment: .leading, spacing: LLA.Space.xs) {
          Text("Project").llaSmallMuted()
          Text(verbatim: summary.projectId.uuidString.lowercased()).font(LLAFont.codeSmall)
            .fixedSize(horizontal: false, vertical: true)
        }
        Hairline()
        LLAFacts {
          LLAFact("Generation") { Text(String(summary.generation)) }
          LLAFact("Checked") { Text(summary.observedAt.formatted(date: .abbreviated, time: .standard)) }
          LLAFact("Access ends") { Text(summary.expiresAt.formatted(date: .omitted, time: .standard)) }
        }
      }
      .llaBody()
    }
    Text(
      "Read-only. Refresh to check this generation’s preview job. An earlier preview may still be serving."
    )
    .llaSmallMuted()
    Button(status.checking ? "Checking…" : "Refresh") {
      Task { await status.refresh() }
    }
    .buttonStyle(.llaPrimary)
    .disabled(status.checking)
    .accessibilityIdentifier("status.refresh")
    Button("Forget code") { status.forget() }.buttonStyle(.llaLink)
      .accessibilityIdentifier("status.forget")
  }

  private func title(_ state: PhonePreviewStatus.Summary.State) -> String {
    switch state {
    case .disabled: "No preview requested"
    case .queued: "Queued"
    case .building: "Building"
    case .submitting: "Submitting"
    case .unconfirmed: "Awaiting confirmation"
    case .failed: "Preview failed"
    case .ready: "Preview ready"
    case .superseded: "Superseded"
    case .removing: "Removing preview"
    case .removed: "Preview removed"
    }
  }

  private func message(_ issue: PhonePreviewStatus.Issue) -> String {
    switch issue {
    case .invalidCode: "Use the phone code for this project."
    case .expired: "Access ended. Get a new phone code on your Mac."
    case .unavailable:
      status.summary == nil
        ? "Couldn’t reach the service. Check your connection and enter the code again."
        : "Refresh failed. Showing the last known status."
    case .invalidResponse: "Couldn’t verify this status. Check your device clock and beta service."
    }
  }
}
