import Observation
import SwiftUI
import UIKit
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
  @State private var entry = PhoneCodeEntry()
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
        entry.fill($0)
      }
    }
    .onChange(of: phase) { _, phase in
      if phase == .background {
        entry.fill(nil)
        if status.checking { status.forget() }
      }
      status.expire()
    }
    .task(id: entry.hasInput) {
      guard entry.hasInput else { return }
      try? await Task.sleep(for: .seconds(900))
      if !Task.isCancelled { entry.fill(nil) }
    }
  }

  @ViewBuilder private var connect: some View {
    LLASectionHead(
      "Check a private preview",
      intro: "On your Mac, open Project sync and choose Show phone code. The code lasts 15 minutes.")
    if QRScannerView.isAvailable {
      Button("Scan QR code") {
        entry.fill(nil)
        scanning = true
      }.buttonStyle(.llaSecondary)
        .accessibilityIdentifier("status.scan")
    }
    VStack(alignment: .leading, spacing: LLA.Space.s) {
      Text("Phone code").llaBody()
      PhoneCodeField(entry: entry)
        .padding(.horizontal, 10)
        .frame(minHeight: LLA.Metrics.control)
        .background(LLA.Color.surface, in: RoundedRectangle(cornerRadius: LLA.Radius.input))
      Text("Read-only access to one project through \(origin)").llaSmallMuted()
    }
    Button("View status") {
      Task { await status.open { entry.take() } }
    }
    .buttonStyle(.llaPrimary)
    .disabled(!entry.hasInput)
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

/// Only the native secure field holds draft text. The view can observe whether it is empty.
@MainActor
@Observable
private final class PhoneCodeEntry {
  @ObservationIgnored weak var field: UITextField?
  var hasInput = false

  func fill(_ value: String?) {
    field?.text = value
    hasInput = field?.hasText == true
  }

  func take() -> String {
    defer { fill(nil) }
    return field?.text ?? ""
  }
}

private struct PhoneCodeField: UIViewRepresentable {
  let entry: PhoneCodeEntry

  func makeUIView(context: Context) -> UITextField {
    let field = UITextField()
    field.isSecureTextEntry = true
    field.autocapitalizationType = .none
    field.autocorrectionType = .no
    field.textContentType = .oneTimeCode
    field.keyboardType = .asciiCapable
    field.adjustsFontForContentSizeCategory = true
    field.font = .preferredFont(forTextStyle: .body)
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    field.placeholder = "Enter code"
    field.accessibilityLabel = "Phone code"
    field.accessibilityIdentifier = "status.code"
    entry.field = field
    field.addAction(
      UIAction { [weak entry] _ in
        entry?.hasInput = entry?.field?.hasText == true
      }, for: .editingChanged)
    return field
  }

  func updateUIView(_ field: UITextField, context: Context) {}

  static func dismantleUIView(_ field: UITextField, coordinator: ()) {
    field.text = nil
  }
}
